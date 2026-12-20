# shellcheck shell=bash
# Oracle Cloud (OCI): replace the instance's ephemeral public IPv4.
#
# Needs an API signing key (User settings -> API keys):
#   OCI_TENANCY_OCID, OCI_USER_OCID, OCI_FINGERPRINT, OCI_KEY_FILE (PEM, no passphrase),
#   OCI_REGION (e.g. eu-frankfurt-1), OCI_INSTANCE_OCID, OCI_COMPARTMENT_OCID.
# On the instance itself region/instance/compartment come from the metadata service.
#
# IMPORTANT: an instance whose only public IP is removed loses internet access,
# so it cannot ask OCI for a new IP itself. The swap is run from another machine
# (tools/oci-ip-swap); the server notices its new IP by itself (proxyctl ip-sync).

oci_metadata() { # fills OCI_REGION, OCI_INSTANCE_OCID, OCI_COMPARTMENT_OCID if empty
	local md
	md="$(curl -fsS --max-time 3 -H 'Authorization: Bearer Oracle' \
		http://169.254.169.254/opc/v2/instance/ 2>/dev/null)" || return 1
	: "${OCI_REGION:=$(jq -r '.canonicalRegionName // empty' <<<"$md")}"
	: "${OCI_INSTANCE_OCID:=$(jq -r '.id // empty' <<<"$md")}"
	: "${OCI_COMPARTMENT_OCID:=$(jq -r '.compartmentId // empty' <<<"$md")}"
}

# Text that OCI signs (draft-cavage HTTP signatures, as required by OCI).
oci_signing_string() { # <method> <host> <path?query> <date> [body-sha256 body-length]
	local method="${1,,}" host="$2" target="$3" date="$4"
	printf '(request-target): %s %s\ndate: %s\nhost: %s' "$method" "$target" "$date" "$host"
	if [[ $# -ge 6 ]]; then
		printf '\nx-content-sha256: %s\ncontent-type: application/json\ncontent-length: %s' "$5" "$6"
	fi
}

oci_request() { # oci_request <METHOD> <path?query> [json-body]  -> prints response body
	local method="$1" target="$2" body="${3:-}" host date sig headers sha len ss
	host="iaas.${OCI_REGION:?OCI_REGION is not set}.oraclecloud.com"
	date="$(LC_ALL=C TZ=GMT date '+%a, %d %b %Y %H:%M:%S GMT')"
	local curl_args=(-sS --max-time 30 -X "$method" -H "date: $date")
	if [[ "$method" == POST || "$method" == PUT ]]; then
		sha="$(printf '%s' "$body" | openssl dgst -binary -sha256 | base64 -w0)"
		len="$(printf '%s' "$body" | wc -c)"
		ss="$(oci_signing_string "$method" "$host" "$target" "$date" "$sha" "$len")"
		headers="(request-target) date host x-content-sha256 content-type content-length"
		curl_args+=(-H "x-content-sha256: $sha" -H 'content-type: application/json' --data-binary "$body")
	else
		ss="$(oci_signing_string "$method" "$host" "$target" "$date")"
		headers="(request-target) date host"
	fi
	sig="$(printf '%s' "$ss" | openssl dgst -sha256 -sign "${OCI_KEY_FILE:?OCI_KEY_FILE is not set}" | base64 -w0)"
	curl_args+=(-H "Authorization: Signature version=\"1\",keyId=\"${OCI_TENANCY_OCID:?}/${OCI_USER_OCID:?}/${OCI_FINGERPRINT:?}\",algorithm=\"rsa-sha256\",headers=\"$headers\",signature=\"$sig\"")
	curl "${curl_args[@]}" -w '\n%{http_code}' "https://$host$target"
}

# Split "body\nstatus" from oci_request; fail on non-2xx.
oci_call() { # oci_call <METHOD> <path> [body] -> body on stdout
	local out code
	out="$(oci_request "$@")" || die "OCI request failed: $1 $2"
	code="${out##*$'\n'}"
	out="${out%$'\n'*}"
	if [[ ! "$code" =~ ^2 ]]; then
		printf '%s\n' "$out" >&2
		return 1
	fi
	printf '%s\n' "$out"
}

oci_primary_vnic() {
	local vnic
	vnic="$(oci_call GET "/20160918/vnicAttachments?compartmentId=${OCI_COMPARTMENT_OCID:?}&instanceId=${OCI_INSTANCE_OCID:?}" |
		jq -r '[.[] | select(.lifecycleState == "ATTACHED")][0].vnicId // empty')"
	[[ -n "$vnic" ]] || die "no attached VNIC found for the instance"
	printf '%s\n' "$vnic"
}

oci_primary_private_ip() {
	oci_call GET "/20160918/privateIps?vnicId=$(oci_primary_vnic)" | jq -r '[.[] | select(.isPrimary)][0].id // empty'
}

oci_public_ip_of() { # <private-ip-ocid> -> JSON or empty
	oci_call POST /20160918/publicIps/actions/getByPrivateIpId "{\"privateIpId\":\"$1\"}" 2>/dev/null || true
}

oci_swap_ip() { # prints the new IPv4
	local priv cur cur_id lifetime i new
	priv="$(oci_primary_private_ip)"
	[[ -n "$priv" ]] || die "primary private IP not found"
	cur="$(oci_public_ip_of "$priv")"
	if [[ -n "$cur" ]]; then
		cur_id="$(jq -r '.id' <<<"$cur")"
		lifetime="$(jq -r '.lifetime' <<<"$cur")"
		[[ "$lifetime" == EPHEMERAL ]] || die "the public IP is $lifetime; only an ephemeral IP can be replaced"
		info "deleting ephemeral IP $(jq -r '.ipAddress' <<<"$cur")"
		oci_call DELETE "/20160918/publicIps/$cur_id" >/dev/null || die "cannot delete the public IP"
		for ((i = 0; i < 30; i++)); do
			[[ -z "$(oci_public_ip_of "$priv")" ]] && break
			sleep 2
		done
	fi
	for ((i = 0; i < 5; i++)); do
		new="$(oci_call POST /20160918/publicIps \
			"{\"compartmentId\":\"$OCI_COMPARTMENT_OCID\",\"lifetime\":\"EPHEMERAL\",\"privateIpId\":\"$priv\"}" |
			jq -r '.ipAddress // empty')" && [[ -n "$new" ]] && break
		warn "creating a new public IP failed, retrying"
		sleep 5
	done
	[[ -n "$new" ]] || die "could not assign a new public IP — assign one in the Oracle console"
	printf '%s\n' "$new"
}

# --- separate public IP for the VPN ---------------------------------------------------
# A secondary private IP on the primary VNIC, labelled OCI_VPN_LABEL, with a
# RESERVED public IP (an ephemeral one can only sit on the primary private IP).
# Reserved public IPs cost nothing; the limit is 50 per region.
OCI_VPN_LABEL="${OCI_VPN_LABEL:-proxy-stack-vpn}"

oci_vpn_private_ip() { # -> JSON of the labelled secondary private IP; created if missing
	local vnic found
	vnic="$(oci_primary_vnic)"
	found="$(oci_call GET "/20160918/privateIps?vnicId=$vnic" |
		jq -c --arg l "$OCI_VPN_LABEL" '[.[] | select(.displayName == $l and (.isPrimary | not))][0] // empty')"
	if [[ -z "$found" ]]; then
		info "creating secondary private IP '$OCI_VPN_LABEL'"
		found="$(oci_call POST /20160918/privateIps \
			"$(jq -nc --arg v "$vnic" --arg l "$OCI_VPN_LABEL" '{vnicId: $v, displayName: $l}')" | jq -c .)" ||
			die "cannot create a secondary private IP"
	fi
	printf '%s\n' "$found"
}

oci_vpn_reserved_create() { # <private-ip-ocid> -> new public IPv4
	oci_call POST /20160918/publicIps \
		"$(jq -nc --arg c "$OCI_COMPARTMENT_OCID" --arg p "$1" --arg l "$OCI_VPN_LABEL" \
			'{compartmentId: $c, lifetime: "RESERVED", privateIpId: $p, displayName: $l}')" |
		jq -r '.ipAddress // empty'
}

# Make sure the VPN IP exists; with "swap", replace its public IP by a new one.
# Prints "<private-ip> <public-ip>". Touches nothing but the labelled private IP
# of this instance and the public IP on it.
oci_vpn_ip() { # oci_vpn_ip [swap]
	local priv priv_id priv_addr cur new i
	priv="$(oci_vpn_private_ip)"
	priv_id="$(jq -r '.id' <<<"$priv")"
	priv_addr="$(jq -r '.ipAddress' <<<"$priv")"
	cur="$(oci_public_ip_of "$priv_id")"
	if [[ -n "$cur" && "${1:-}" == swap ]]; then
		[[ "$(jq -r '.lifetime' <<<"$cur")" == RESERVED ]] || die "unexpected public IP type on the VPN private IP"
		info "deleting VPN public IP $(jq -r '.ipAddress' <<<"$cur")"
		oci_call DELETE "/20160918/publicIps/$(jq -r '.id' <<<"$cur")" >/dev/null || die "cannot delete the VPN public IP"
		for ((i = 0; i < 30; i++)); do
			[[ -z "$(oci_public_ip_of "$priv_id")" ]] && break
			sleep 2
		done
		cur=""
	fi
	if [[ -n "$cur" ]]; then
		new="$(jq -r '.ipAddress' <<<"$cur")"
	else
		info "creating reserved public IP '$OCI_VPN_LABEL'"
		for ((i = 0; i < 5; i++)); do
			new="$(oci_vpn_reserved_create "$priv_id")" && [[ -n "$new" ]] && break
			warn "creating the reserved public IP failed, retrying"
			sleep 5
		done
		[[ -n "$new" ]] || die "could not create a reserved public IP"
	fi
	printf '%s %s\n' "$priv_addr" "$new"
}
