#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2317  # globals are read by sourced libraries
# Local end-to-end test of the traffic chain, without systemd or real domains:
#   HAProxy :443/:2053 (SNI) -> mtg / Xray Reality / Caddy (internal CA)
# Checks: SNI routing, mtg domain fronting to the cover site, VLESS+Reality tunnel.
# Needs root (edits /etc/hosts) and caddy, mtg, xray, haproxy in $TEST_BIN_DIR or PATH.
set -euo pipefail
PS_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PS_ROOT
TMP="$(mktemp -d)"
pids=()
cleanup() {
	kill "${pids[@]}" 2>/dev/null || true
	wait 2>/dev/null || true
	rm -rf "$TMP"
}
trap cleanup EXIT
export PS_ETC="$TMP/etc" PS_STATE_DIR="$TMP/state" PS_LOG_DIR="$TMP/log" PS_SITE_DIR="$TMP/site"

bin() {
	if [[ -n "${TEST_BIN_DIR:-}" && -x "$TEST_BIN_DIR/$1" ]]; then echo "$TEST_BIN_DIR/$1"; else command -v "$1"; fi
}
CADDY="$(bin caddy)" MTG="$(bin mtg)" XRAY="$(bin xray)" HAPROXY="$(bin haproxy)"

# shellcheck source=../lib/common.sh
source "$PS_ROOT/lib/common.sh"
for f in versions frontend rotate vpnip health; do
	# shellcheck source=/dev/null
	source "$PS_ROOT/lib/$f.sh"
done
# shellcheck source=../modules/proxy/mtg.sh
source "$PS_ROOT/modules/proxy/mtg.sh"
# shellcheck source=../modules/proxy/webproxy.sh
source "$PS_ROOT/modules/proxy/webproxy.sh"
# shellcheck source=../modules/vpn/xray.sh
source "$PS_ROOT/modules/vpn/xray.sh"

ENABLE_MTG=yes ENABLE_WEBPROXY=yes ENABLE_VPN=yes
PROXY_DOMAIN=p.test VPN_DOMAIN=v.test WEB_LABEL=www MTG_PORT=443 VPN_PORT=2053 PUBLIC_IP=127.0.0.1
# CHAIN_SPLIT=1: VPN on its own IP (127.0.0.2), proxy on 127.0.0.1, as with VPN_BIND_IP.
if [[ "${CHAIN_SPLIT:-}" == 1 ]]; then VPN_BIND_IP=127.0.0.2 PRIMARY_BIND_IP=127.0.0.1; fi
MTG_SECRET="$(mtg_make_secret p.test)" WEB_SECRET="$(rand_hex 16)"
VPN_UUID="$(rand_uuid)" VPN_SHORT_ID="$(rand_hex 8)"
PS_BIN_DIR="$(dirname "$XRAY")"
kp="$(xray_keypair)"
VPN_PRIVATE_KEY="${kp%% *}" VPN_PUBLIC_KEY="${kp##* }"

for h in p.test v.test www.p.test; do grep -q " $h\$" /etc/hosts || echo "127.0.0.1 $h" >>/etc/hosts; done

generate_site "$PS_SITE_DIR"
# Test-only: Caddy's internal CA instead of ACME; no geoip file for Xray.
# Public 443/80 are moved to 20443/20080 so the test does not clash with other services.
render_caddyfile | sed -e 's/^    admin localhost:2019$/    admin localhost:2019\n    local_certs\n    skip_install_trust/' \
	-e 's/^    http_port 80$/    http_port 20080/' >"$TMP/Caddyfile"
render_haproxy | sed -e 's/^    bind \(.*\):443$/    bind \1:20443/' -e '/^    bind :::443 /d' -e '/^    user /d' -e '/^    group /d' -e '/^    log /d' -e '/^    daemon$/d' >"$TMP/haproxy.cfg"
render_mtg_config >"$TMP/mtg.toml"
render_xray_config | sed -e 's/"geoip:private"/"10.0.0.0\/8"/' -e 's/"loglevel": "warning"/"loglevel": "info"/' >"$TMP/xray.json"

HOME="$TMP" XDG_DATA_HOME="$TMP/data" "$CADDY" run --config "$TMP/Caddyfile" >"$TMP/caddy.log" 2>&1 &
pids+=($!)
"$MTG" run "$TMP/mtg.toml" >"$TMP/mtg.log" 2>&1 &
pids+=($!)
"$XRAY" run -c "$TMP/xray.json" >"$TMP/xray.log" 2>&1 &
pids+=($!)
"$HAPROXY" -db -f "$TMP/haproxy.cfg" >"$TMP/haproxy.log" 2>&1 &
pids+=($!)
sleep 4

fail=0
subject() { # subject <port> <sni>
	echo | timeout 10 openssl s_client -connect "$(host_addr "$2"):$1" -servername "$2" 2>/dev/null |
		openssl x509 -noout -ext subjectAltName 2>/dev/null | grep -o "DNS:[^,]*" | head -n1
}
expect() { # expect <name> <expected> <actual>
	if [[ "$2" == "$3" ]]; then echo "  ok   $1"; else
		echo "  FAIL $1: expected '$2', got '$3'"
		fail=1
	fi
}

expect "443 SNI p.test -> mtg -> fronted to cover site" "DNS:p.test" "$(subject 20443 p.test)"
expect "443 SNI www.p.test -> Caddy (WEB proxy host)" "DNS:www.p.test" "$(subject 20443 www.p.test)"
expect "2053 SNI v.test -> Xray Reality -> cover site" "DNS:v.test" "$(subject 2053 v.test)"
if [[ -n "${VPN_BIND_IP:-}" ]]; then
	expect "split: VPN domain not served on the proxy IP" "" "$(echo | timeout 5 openssl s_client -connect 127.0.0.1:2053 -servername v.test 2>/dev/null | openssl x509 -noout 2>/dev/null && echo served)"
fi
# VLESS+Reality tunnel: local Xray client -> HAProxy :2053 -> Xray server -> Caddy :80
cat >"$TMP/client.json" <<EOF
{
  "log": { "loglevel": "warning" },
  "inbounds": [ { "listen": "127.0.0.1", "port": 10808, "protocol": "socks" } ],
  "outbounds": [ { "protocol": "vless",
    "settings": { "vnext": [ { "address": "$(host_addr v.test)", "port": 2053,
      "users": [ { "id": "$VPN_UUID", "flow": "xtls-rprx-vision", "encryption": "none" } ] } ] },
    "streamSettings": { "network": "tcp", "security": "reality",
      "realitySettings": { "serverName": "v.test", "fingerprint": "chrome",
        "publicKey": "$VPN_PUBLIC_KEY", "shortId": "$VPN_SHORT_ID" } } } ]
}
EOF
"$XRAY" run -c "$TMP/client.json" >"$TMP/client.log" 2>&1 &
pids+=($!)
sleep 2
curl -s -o /dev/null --max-time 5 --noproxy '' --socks5-hostname 127.0.0.1:10808 http://tunnel-ok.test/ || true
# Xray blocks loopback targets by design, so the request itself cannot succeed
# here; the server log proves that the authenticated tunnel reached routing.
grep -q 'accepted tcp:tunnel-ok.test:80 \[vless-reality >> direct\]' "$TMP/xray.log" &&
	echo "  ok   VLESS+Reality tunnel authenticated and routed" || {
	echo "  FAIL VLESS+Reality tunnel did not reach the server's routing"
	fail=1
}

# Wrong short id must not open a tunnel.
sed "s/\"shortId\": \"$VPN_SHORT_ID\"/\"shortId\": \"0000000000000000\"/; s/10808/10809/" "$TMP/client.json" >"$TMP/client-bad.json"
"$XRAY" run -c "$TMP/client-bad.json" >/dev/null 2>&1 &
pids+=($!)
sleep 2
curl -s -o /dev/null --max-time 5 --noproxy '' --socks5-hostname 127.0.0.1:10809 http://tunnel-bad.test/ || true
! grep -q 'tunnel-bad.test' "$TMP/xray.log" && echo "  ok   wrong Reality short id is rejected" || {
	echo "  FAIL wrong short id opened a tunnel"
	fail=1
}

# proxyctl health probes against the real services (a real TLS answer through each).
expect "health: Caddy answers" ok "$(health_probe_caddy && echo ok)"
expect "health: mtg answers (PROXY protocol + domain fronting)" ok "$(health_probe_mtg && echo ok)"
expect "health: Xray answers (PROXY protocol + Reality fallback)" ok "$(health_probe_xray && echo ok)"

# mtg is really in the path: without it the mtg host gets no answer.
kill "${pids[1]}"
sleep 1
expect "443 SNI p.test without mtg -> no cover site" "" "$(subject 20443 p.test)"
expect "health: stopped mtg is noticed" fail "$(health_probe_mtg && echo ok || echo fail)"

if ((fail)); then
	for l in caddy mtg xray haproxy client; do
		echo "--- $l.log"
		tail -n 15 "$TMP/$l.log"
	done
fi
exit "$fail"
