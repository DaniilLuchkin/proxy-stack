# shellcheck shell=bash
# Rotation: port, domain, public IP. One command each; links are regenerated,
# published to $PS_STATE_DIR/links.{txt,json} and passed to hooks (bot, mail).

# --- links -----------------------------------------------------------------------

links_text() {
	is_true "${ENABLE_MTG:-}" && printf 'MTProto proxy: %s\n' "$(mtg_link)"
	is_true "${ENABLE_WEBPROXY:-}" && printf 'WEB proxy:     %s\n' "$(webproxy_link)"
	is_true "${ENABLE_VPN:-}" && printf 'VPN (VLESS):   %s\n' "$(vpn_link)"
	return 0
}

links_json() {
	jq -n \
		--arg mtg "$(is_true "${ENABLE_MTG:-}" && mtg_link)" \
		--arg web "$(is_true "${ENABLE_WEBPROXY:-}" && webproxy_link)" \
		--arg vpn "$(is_true "${ENABLE_VPN:-}" && vpn_link)" \
		--arg updated "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
		'{updated: $updated, mtproto: $mtg, webproxy: $web, vless: $vpn} | with_entries(select(.value != ""))'
}

links_publish() {
	links_text | install -m 0600 /dev/stdin "$PS_STATE_DIR/links.txt"
	links_json | install -m 0600 /dev/stdin "$PS_STATE_DIR/links.json"
}

# --- apply everything from config + state ----------------------------------------

apply_all() {
	system_firewall
	apply_frontend
	is_true "${ENABLE_MTG:-}" && mtg_apply
	is_true "${ENABLE_WEBPROXY:-}" && webproxy_apply
	is_true "${ENABLE_VPN:-}" && xray_apply
	links_publish
}

check_all() {
	local rc=0 h
	for h in $(active_hosts); do
		if echo | timeout 10 openssl s_client -connect "$(host_addr "$h"):443" -servername "$h" \
			-verify_hostname "$h" -verify_return_error >/dev/null 2>&1; then
			info "TLS certificate OK: $h"
		else
			warn "no valid certificate yet for $h (DNS must point here; Caddy retries automatically)"
			rc=1
		fi
	done
	if is_true "${ENABLE_MTG:-}"; then mtg_check || rc=1; fi
	if is_true "${ENABLE_WEBPROXY:-}"; then webproxy_check || rc=1; fi
	if is_true "${ENABLE_VPN:-}"; then xray_check || rc=1; fi
	return "$rc"
}

# --- DNS for both public IPs -------------------------------------------------------

# Point every hostname at its public IP: the VPN host at VPN_PUBLIC_IP when the
# VPN has its own IP, everything else at PUBLIC_IP.
dns_point_all() {
	if vpn_split && [[ -n "${VPN_PUBLIC_IP:-}" ]]; then
		dns_update "$PUBLIC_IP" $(proxy_hosts)
		dns_update "$VPN_PUBLIC_IP" $(vpn_hosts)
	else
		dns_update "$PUBLIC_IP" $(active_hosts)
	fi
}

dns_wait_all() {
	local t="${DNS_WAIT_TIMEOUT:-600}"
	if vpn_split && [[ -n "${VPN_PUBLIC_IP:-}" ]]; then
		dns_wait "$PUBLIC_IP" "$t" $(proxy_hosts) && dns_wait "$VPN_PUBLIC_IP" "$t" $(vpn_hosts)
	else
		dns_wait "$PUBLIC_IP" "$t" $(active_hosts)
	fi
}

# --- choosing the next domain / port ----------------------------------------------

next_domain() { # next_domain — first pool domain not in use and not burned
	local d
	for d in ${DOMAINS:-}; do
		contains_word "${BURNED_DOMAINS:-}" "$d" && continue
		[[ "$d" == "${PROXY_DOMAIN:-}" || "$d" == "${VPN_DOMAIN:-}" ]] && continue
		printf '%s\n' "$d"
		return 0
	done
	return 1
}

next_port() { # next_port <current> — next port in PORT_POOL after current (cyclic)
	local cur="$1" p first="" take=0
	for p in ${PORT_POOL:-}; do
		[[ -z "$first" && "$p" != "$cur" ]] && first="$p"
		if ((take)) && [[ "$p" != "$cur" ]]; then
			printf '%s\n' "$p"
			return 0
		fi
		[[ "$p" == "$cur" ]] && take=1
	done
	[[ -n "$first" ]] || return 1
	printf '%s\n' "$first"
}

# --- guards ------------------------------------------------------------------------

rate_limit() { # rate_limit <key>
	local var="LAST_ROTATE_${1^^}" now last
	var="${var//[^A-Z0-9_]/_}"
	now="$(date +%s)"
	last="${!var:-0}"
	if ((!${FORCE:-0})) && ((now - last < ${ROTATE_MIN_INTERVAL:-600})); then
		die "rotation '$1' was done $((now - last))s ago; minimum interval is ${ROTATE_MIN_INTERVAL:-600}s (use --force)"
	fi
	state_set "$var" "$now"
}

project_of() { # validates project argument
	case "${1:-}" in
	proxy)
		is_true "${ENABLE_MTG:-}" || is_true "${ENABLE_WEBPROXY:-}" || die "the proxy project is not installed"
		;;
	vpn) is_true "${ENABLE_VPN:-}" || die "the VPN project is not installed" ;;
	*) die "project must be 'proxy' or 'vpn'" ;;
	esac
}

# Right after a change (new IP, restarted services, new certificate) checks can
# fail for a minute or two. Retry quietly until CHECK_RETRY_TIMEOUT, then report.
check_with_retry() {
	local deadline=$(($(date +%s) + ${CHECK_RETRY_TIMEOUT:-180})) delay="${CHECK_RETRY_DELAY:-20}"
	while (($(date +%s) + delay < deadline)); do
		check_all >/dev/null 2>&1 && return 0
		info "checks not passing yet; retrying in ${delay}s"
		sleep "$delay"
	done
	check_all # last attempt, with output
}

after_rotation() { # after_rotation <event> <details>
	local rc=0
	check_with_retry || rc=1
	links_publish
	journal "$1" "$2" "check=$([[ $rc == 0 ]] && echo ok || echo failed)"
	run_hooks "$1" "$PS_STATE_DIR/links.json" "$2"
	links_text
	return "$rc"
}

# --- rotations ---------------------------------------------------------------------

rotate_port() { # rotate_port <proxy|vpn>
	local project="$1" var cur new
	project_of "$project"
	if [[ "$project" == proxy ]]; then
		is_true "${ENABLE_MTG:-}" || die "port rotation for the proxy project applies to mtg only (WEB proxy is fixed to 443)"
		var=MTG_PORT
	else
		var=VPN_PORT
	fi
	cur="${!var:-443}"
	new="$(next_port "$cur")" || die "PORT_POOL has no other port (now: '${PORT_POOL:-}')"
	rate_limit "port_$project"
	info "$project: port $cur -> $new"
	state_set "$var" "$new"
	apply_all
	after_rotation "rotate-port" "project=$project from=$cur to=$new"
}

rotate_domain() { # rotate_domain <proxy|vpn>
	local project="$1" var cur new
	project_of "$project"
	[[ "$project" == proxy ]] && var=PROXY_DOMAIN || var=VPN_DOMAIN
	cur="${!var:-}"
	new="$(next_domain)" || die "no unused domain left in the pool (DOMAINS); add more with 'proxyctl config domains'"
	rate_limit "domain_$project"
	info "$project: domain $cur -> $new"
	[[ -n "${PUBLIC_IP:-}" ]] || state_set PUBLIC_IP "$(public_ipv4)"
	state_set "$var" "$new"
	dns_point_all
	dns_wait_all || warn "continuing; certificates will be issued once DNS updates"
	[[ -n "$cur" ]] && state_set BURNED_DOMAINS "$(xargs -n1 <<<"${BURNED_DOMAINS:-} $cur" | sort -u | xargs)"
	apply_all
	after_rotation "rotate-domain" "project=$project from=$cur to=$new"
}

# Bring DNS and configs in line with the current public IPs (after an IP swap by
# tools/oci-ip-swap or tools/oci-vpn-ip --swap, a change in the console, or a move).
ip_sync() { # ip_sync [--quiet]
	local ip vip="" changed="" old="${PUBLIC_IP:-}" old_v="${VPN_PUBLIC_IP:-}"
	vpnip_ensure
	if vpn_split; then
		ip="$(public_ipv4 "$(primary_bind_ip)")" || die "cannot determine the public IP"
		vip="$(public_ipv4 "$VPN_BIND_IP")" || warn "cannot determine the VPN public IP (being replaced?)"
	else
		ip="$(public_ipv4)" || die "cannot determine the public IP"
	fi
	if [[ "$ip" != "$old" ]]; then
		info "public IP: ${old:-none} -> $ip"
		state_set PUBLIC_IP "$ip"
		changed="proxy"
	fi
	if [[ -n "$vip" && "$vip" != "$old_v" ]]; then
		info "VPN public IP: ${old_v:-none} -> $vip"
		state_set VPN_PUBLIC_IP "$vip"
		changed="$changed vpn"
	fi
	if [[ -z "$changed" ]]; then
		[[ "${1:-}" == --quiet ]] || info "public IP unchanged: $ip${vip:+, VPN: $vip}"
		return 0
	fi
	dns_point_all
	# Configs depend on the primary IP only (MTProxy --nat-info, mtg public-ipv4).
	[[ "$changed" == proxy* ]] && apply_all
	dns_wait_all || true
	after_rotation "ip-changed" "proxy=$old->$ip vpn=${old_v:--}->${vip:-${old_v:--}}"
}

rotate_ip() {
	cat >&2 <<-'EOF'
		An Oracle instance loses internet access while its only public IP is
		being replaced, so the IP cannot be swapped from this server itself.

		Run the swap from another machine (main server, probe VPS, OCI Cloud Shell):
		    tools/oci-ip-swap --config /path/to/oci.env          # proxy (primary) IP
		    tools/oci-vpn-ip  --config /path/to/oci.env --swap   # VPN IP, if separate
		This server then notices the new IP within a minute (proxy-stack-ipwatch.timer)
		and updates DNS, MTProxy --nat-info and the configs by itself.
	EOF
	return 2
}
