# shellcheck shell=bash
# DNS providers: point hostnames at this server's public IPv4.
#   DNS_PROVIDER=manual      — nothing is changed; the user keeps A records up to date
#   DNS_PROVIDER=duckdns     — DUCKDNS_TOKEN; hosts under <name>.duckdns.org
#                              (DuckDNS also answers for any *.<name>.duckdns.org)
#   DNS_PROVIDER=cloudflare  — CLOUDFLARE_API_TOKEN with Zone.DNS edit; records are DNS-only

# foo.duckdns.org, www.foo.duckdns.org -> foo
duckdns_name() {
	local h="${1%.duckdns.org}"
	[[ "$h" != "$1" ]] || return 1
	printf '%s\n' "${h##*.}"
}

dns_duckdns_update() { # <ip> <host...>
	local ip="$1" names=() h n resp
	shift
	for h in "$@"; do
		n="$(duckdns_name "$h")" || die "not a duckdns.org hostname: $h"
		contains_word "${names[*]:-}" "$n" || names+=("$n")
	done
	local IFS=,
	resp="$(curl -fsS --max-time 20 \
		"https://www.duckdns.org/update?domains=${names[*]}&token=${DUCKDNS_TOKEN:?DUCKDNS_TOKEN is not set}&ip=$ip")" ||
		die "DuckDNS request failed"
	[[ "$resp" == OK* ]] || die "DuckDNS refused the update (check the token and subdomains)"
}

cf_api() { # cf_api <method> <path> [json]
	local args=(-fsS --max-time 20 -X "$1" -H "Authorization: Bearer ${CLOUDFLARE_API_TOKEN:?CLOUDFLARE_API_TOKEN is not set}"
		-H 'Content-Type: application/json')
	[[ -n "${3:-}" ]] && args+=(--data "$3")
	curl "${args[@]}" "https://api.cloudflare.com/client/v4$2"
}

cf_zone_id() { # cf_zone_id <host> — longest matching zone
	local name="$1" id
	while [[ "$name" == *.* ]]; do
		id="$(cf_api GET "/zones?name=$name" | jq -r '.result[0].id // empty')"
		if [[ -n "$id" ]]; then
			printf '%s\n' "$id"
			return 0
		fi
		name="${name#*.}"
	done
	return 1
}

dns_cloudflare_update() { # <ip> <host...>
	local ip="$1" h zone rec body
	shift
	for h in "$@"; do
		zone="$(cf_zone_id "$h")" || die "no Cloudflare zone for $h"
		rec="$(cf_api GET "/zones/$zone/dns_records?type=A&name=$h" | jq -r '.result[0].id // empty')"
		body="$(jq -nc --arg n "$h" --arg ip "$ip" '{type:"A",name:$n,content:$ip,ttl:60,proxied:false}')"
		if [[ -n "$rec" ]]; then
			cf_api PUT "/zones/$zone/dns_records/$rec" "$body" >/dev/null || die "Cloudflare update failed: $h"
		else
			cf_api POST "/zones/$zone/dns_records" "$body" >/dev/null || die "Cloudflare create failed: $h"
		fi
	done
}

dns_update() { # dns_update <ip> <host...>
	local ip="$1"
	shift
	(($#)) || return 0
	case "${DNS_PROVIDER:-manual}" in
	duckdns) dns_duckdns_update "$ip" "$@" ;;
	cloudflare) dns_cloudflare_update "$ip" "$@" ;;
	manual)
		warn "DNS_PROVIDER=manual: make sure these A records point to $ip: $*"
		;;
	*) die "unknown DNS_PROVIDER: $DNS_PROVIDER" ;;
	esac
}

dns_resolve() { # dns_resolve <host> — A records seen by public resolvers
	local r
	for r in 1.1.1.1 8.8.8.8; do
		dig +short +time=3 +tries=1 A "$1" "@$r" 2>/dev/null | grep -E '^[0-9.]+$' && return 0
	done
	return 1
}

dns_wait() { # dns_wait <ip> <timeout-seconds> <host...>
	local ip="$1" timeout="$2" h start
	shift 2
	start="$(date +%s)"
	info "waiting up to ${timeout}s for DNS: $* -> $ip"
	for h in "$@"; do
		until dns_resolve "$h" | grep -qx "$ip"; do
			if (($(date +%s) - start > timeout)); then
				warn "$h does not resolve to $ip yet"
				return 1
			fi
			sleep 10
		done
	done
}
