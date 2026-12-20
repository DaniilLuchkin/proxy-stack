#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034,SC2317  # globals are read by sourced libraries
# Unit tests: pure functions and generated configs. No root, no network.
# If caddy / haproxy / xray / mtg binaries are found (PATH or $TEST_BIN_DIR),
# generated configs are also validated by them.
set -euo pipefail
PS_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PS_ROOT
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export PS_BOT_DB="$TMP/bot-users.json"
export PS_ETC="$TMP/etc" PS_STATE_DIR="$TMP/state" PS_LOG_DIR="$TMP/log" PS_SITE_DIR="$TMP/site" PS_LOCK="$TMP/lock"

# shellcheck source=../lib/common.sh
source "$PS_ROOT/lib/common.sh"
for f in versions system frontend dns oci rotate vpnip watch health; do
	# shellcheck source=/dev/null
	source "$PS_ROOT/lib/$f.sh"
done
# shellcheck source=../modules/proxy/mtg.sh
source "$PS_ROOT/modules/proxy/mtg.sh"
# shellcheck source=../modules/proxy/webproxy.sh
source "$PS_ROOT/modules/proxy/webproxy.sh"
# shellcheck source=../modules/vpn/xray.sh
source "$PS_ROOT/modules/vpn/xray.sh"
# shellcheck source=../modules/bot/bot.sh
source "$PS_ROOT/modules/bot/bot.sh"

pass=0 fail=0
ok() {
	pass=$((pass + 1))
	printf '  ok   %s\n' "$1"
}
bad() {
	fail=$((fail + 1))
	printf '  FAIL %s\n' "$1"
}
eq() { # eq <name> <expected> <actual>
	if [[ "$2" == "$3" ]]; then ok "$1"; else bad "$1: expected '$2', got '$3'"; fi
}
t() { # t <name> <command...>
	if ("${@:2}") >/dev/null 2>&1; then ok "$1"; else bad "$1"; fi
}
nt() {
	if ("${@:2}") >/dev/null 2>&1; then bad "$1 (should fail)"; else ok "$1"; fi
}
bin() { # bin <name> -> path or empty
	if [[ -n "${TEST_BIN_DIR:-}" && -x "$TEST_BIN_DIR/$1" ]]; then
		echo "$TEST_BIN_DIR/$1"
	else command -v "$1" || true; fi
}

echo "common"
eq "rand_hex length" 32 "$(rand_hex 16 | tr -d '\n' | wc -c)"
t "rand_uuid format" grep -Eq '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' <<<"$(rand_uuid)"
eq "str_to_hex" "6578616d706c652e636f6d" "$(str_to_hex example.com)"
t "valid_hostname ok" valid_hostname proxy.example.com
nt "valid_hostname rejects bare label" valid_hostname localhost
nt "valid_hostname rejects upper case" valid_hostname Proxy.Example.com
t "valid_ipv4 ok" valid_ipv4 192.0.2.10
nt "valid_ipv4 rejects 256" valid_ipv4 192.0.2.256
t "valid_port" valid_port 2053
nt "valid_port rejects 70000" valid_port 70000

echo "kv files"
mkdir -p "$PS_ETC"
f="$PS_ETC/test.env"
kv_set "$f" FOO "a b 'c' \$d"
kv_set "$f" BAR 1
kv_set "$f" FOO "second"
eq "kv overwrite" second "$(kv_get "$f" FOO)"
eq "kv other key kept" 1 "$(kv_get "$f" BAR)"
kv_set "$f" Q 'x"; touch /tmp/pwned; "'
eq "kv value with quotes" 'x"; touch /tmp/pwned; "' "$(kv_get "$f" Q)"

echo "mtg"
s="$(mtg_make_secret example.com 00112233445566778899aabbccddeeff)"
eq "mtg secret" "ee00112233445566778899aabbccddeeff6578616d706c652e636f6d" "$s"
eq "mtg secret keeps key on new host" \
	"ee00112233445566778899aabbccddeeff$(str_to_hex b.example.org)" "$(mtg_secret_for_host "$s" b.example.org)"
t "mtg secret new key when empty" grep -Eq '^ee[0-9a-f]{32}' <<<"$(mtg_secret_for_host "" a.example)"

echo "rotation choices"
DOMAINS="a.example b.example c.example d.example" PROXY_DOMAIN=a.example VPN_DOMAIN=b.example BURNED_DOMAINS=c.example
eq "next_domain skips used and burned" d.example "$(next_domain)"
BURNED_DOMAINS="c.example d.example"
nt "next_domain empty pool fails" next_domain
PORT_POOL="443 2053 2083"
eq "next_port" 2053 "$(next_port 443)"
eq "next_port wraps" 443 "$(next_port 2083)"
eq "next_port unknown current" 443 "$(next_port 9999)"
PORT_POOL="443"
nt "next_port single port fails" next_port 443

echo "dns"
eq "duckdns_name" foo "$(duckdns_name foo.duckdns.org)"
eq "duckdns_name sub" foo "$(duckdns_name www.foo.duckdns.org)"
nt "duckdns_name other" duckdns_name foo.example.com

echo "oci"
ss="$(oci_signing_string POST iaas.eu-frankfurt-1.oraclecloud.com /20160918/publicIps 'Thu, 01 Jan 2026 00:00:00 GMT' SHA 42)"
eq "oci signing string" "(request-target): post /20160918/publicIps
date: Thu, 01 Jan 2026 00:00:00 GMT
host: iaas.eu-frankfurt-1.oraclecloud.com
x-content-sha256: SHA
content-type: application/json
content-length: 42" "$ss"

echo "links and configs"
ENABLE_MTG=yes ENABLE_WEBPROXY=yes ENABLE_VPN=yes
PROXY_DOMAIN=p.example.com VPN_DOMAIN=v.example.com WEB_LABEL=www
MTG_PORT=443 VPN_PORT=2053 PUBLIC_IP=192.0.2.10
MTG_SECRET="$(mtg_make_secret p.example.com 00112233445566778899aabbccddeeff)"
WEB_SECRET=00112233445566778899aabbccddeeff
VPN_UUID=11111111-2222-4333-8444-555555555555 VPN_SHORT_ID=0123456789abcdef
VPN_PRIVATE_KEY=aJ6OEY9sqm42OjddBw8QYqllXqrXJfCTM8UiDVOjolE VPN_PUBLIC_KEY=MjC852DU5odcs3OlGP-uAMzhKtG3yZqdr4cQHCsfnBY
eq "active_hosts" "p.example.com v.example.com www.p.example.com" "$(active_hosts | xargs)"
eq "mtg link" "tg://proxy?server=p.example.com&port=443&secret=$MTG_SECRET" "$(mtg_link)"
eq "web link" "tg://webproxy?server=www.p.example.com&secret=$WEB_SECRET" "$(webproxy_link)"
t "vless link" grep -q '^vless://11111111-2222-4333-8444-555555555555@v.example.com:2053?.*security=reality.*sni=v.example.com.*pbk=MjC852' <<<"$(vpn_link)"
t "links json" jq -e '.mtproto and .webproxy and .vless' <<<"$(links_json)"
ENABLE_VPN=no
t "links json omits disabled" jq -e 'has("vless") | not' <<<"$(links_json)"
ENABLE_VPN=yes

render_haproxy >"$TMP/haproxy.cfg"
t "haproxy: frontend 443" grep -q 'frontend public_443' "$TMP/haproxy.cfg"
t "haproxy: frontend 2053" grep -q 'frontend public_2053' "$TMP/haproxy.cfg"
t "haproxy: mtg by SNI" grep -q 'use_backend mtg if { req_ssl_sni -i p.example.com }' "$TMP/haproxy.cfg"
render_caddyfile >"$TMP/Caddyfile"
t "caddy: cover sites" grep -q '^p.example.com v.example.com {' "$TMP/Caddyfile"
t "caddy: web proxy site" grep -q '^www.p.example.com {' "$TMP/Caddyfile"
render_mtg_config >"$TMP/mtg.toml"
t "mtg: loopback bind" grep -q "bind-to = \"127.0.0.1:$PS_PORT_MTG\"" "$TMP/mtg.toml"
render_xray_config >"$TMP/xray.json"
t "xray: valid json" jq -e . "$TMP/xray.json"
t "xray: only the shared key without a bot" jq -e '.inbounds[0].settings.clients == [{"id":"11111111-2222-4333-8444-555555555555","flow":"xtls-rprx-vision","email":"default"}]' "$TMP/xray.json"
cat >"$PS_BOT_DB" <<'JSON'
{"users": [], "invites": [], "vpn": {
 "tg:1001": "aaaaaaaa-1111-4222-8333-444444444444",
 "mail:Carol@Example.org": "bbbbbbbb-1111-4222-8333-444444444444",
 "tg:1002": "not-a-uuid\", \"id\": \"x",
 "tg:1003\"}]": "cccccccc-1111-4222-8333-444444444444",
 "tg:1004": 5}}
JSON
render_xray_config >"$TMP/xray-keys.json"
t "keys: config is valid json" jq -e . "$TMP/xray-keys.json"
eq "keys: shared + 3 well-formed personal keys" "11111111-2222-4333-8444-555555555555 aaaaaaaa-1111-4222-8333-444444444444 bbbbbbbb-1111-4222-8333-444444444444 cccccccc-1111-4222-8333-444444444444" \
	"$(jq -r '[.inbounds[0].settings.clients[].id] | sort | join(" ")' "$TMP/xray-keys.json")"
eq "keys: labels cleaned" "default mail:carol@example.org tg:1001 tg:1003___" \
	"$(jq -r '[.inbounds[0].settings.clients[].email] | sort | join(" ")' "$TMP/xray-keys.json")"
eq "keys: check uses the shared key" 11111111-2222-4333-8444-555555555555 "$(vpn_check_uuid)"
VPN_SHARED_UUID=no
render_xray_config >"$TMP/xray-keys.json"
nt "keys: shared key off" jq -e '.inbounds[0].settings.clients[] | select(.id == "11111111-2222-4333-8444-555555555555")' "$TMP/xray-keys.json"
eq "keys: check uses a personal key" aaaaaaaa-1111-4222-8333-444444444444 "$(vpn_check_uuid)"
echo '{"users": [], "vpn": {}}' >"$PS_BOT_DB"
eq "keys: shared kept when nobody has a key" 11111111-2222-4333-8444-555555555555 \
	"$(render_xray_config 2>/dev/null | jq -r '.inbounds[0].settings.clients[0].id')"
echo 'broken' >"$PS_BOT_DB"
eq "keys: unreadable bot file -> shared key only" 1 "$(render_xray_config 2>/dev/null | jq '.inbounds[0].settings.clients | length')"
VPN_SHARED_UUID=""
rm -f "$PS_BOT_DB"
render_tproxy_config >"$TMP/tproxy.json"
t "tproxy: valid json" jq -e '.public_hostname == "www.p.example.com"' "$TMP/tproxy.json"
generate_site "$PS_SITE_DIR"
t "cover site generated" test -s "$PS_SITE_DIR/index.html"


echo "rotation flows (services stubbed)"
(
	mkdir -p "$PS_STATE_DIR"
	: >"$PS_STATE"
	apply_all() { :; }
	check_all() { :; }
	links_publish() { :; }
	links_text() { :; }
	dns_update() { echo "$*" >>"$TMP/dns.calls"; }
	dns_wait() { :; }
	public_ipv4() { echo 192.0.2.10; }
	DOMAINS="a.example b.example c.example" PROXY_DOMAIN=a.example VPN_DOMAIN=b.example BURNED_DOMAINS=""
	ENABLE_MTG=yes ENABLE_WEBPROXY=no ENABLE_VPN=yes
	PORT_POOL="443 2053" MTG_PORT=443 VPN_PORT=443 PUBLIC_IP=192.0.2.10 FORCE=0 ROTATE_MIN_INTERVAL=600
	rotate_domain proxy >/dev/null 2>&1
	load_all
	eq "rotate domain: new proxy domain" c.example "$(kv_get "$PS_STATE" PROXY_DOMAIN)"
	eq "rotate domain: old one burned" a.example "$(kv_get "$PS_STATE" BURNED_DOMAINS)"
	t "rotate domain: DNS updated for new hosts" grep -q 'c.example' "$TMP/dns.calls"
	nt "rotate domain: pool exhausted" rotate_domain vpn
	rotate_port vpn >/dev/null 2>&1
	load_all
	eq "rotate port: vpn moved" 2053 "$(kv_get "$PS_STATE" VPN_PORT)"
	nt "rotate port: rate limited" rotate_port vpn
	FORCE=1
	rotate_port vpn >/dev/null 2>&1
	eq "rotate port --force: back to 443" 443 "$(kv_get "$PS_STATE" VPN_PORT)"
	t "journal written" grep -q 'rotate-port project=vpn' "$PS_LOG_DIR/events.log"
	echo "$pass $fail" >"$TMP/sub.counts"
)
read -r pass fail <"$TMP/sub.counts"

echo "separate VPN IP: configs"
(
	ENABLE_MTG=yes ENABLE_WEBPROXY=yes ENABLE_VPN=yes
	PROXY_DOMAIN=p.example.com VPN_DOMAIN=v.example.com WEB_LABEL=www MTG_PORT=443 VPN_PORT=2053
	VPN_BIND_IP=172.16.5.50 PRIMARY_BIND_IP=172.16.5.10
	render_haproxy >"$TMP/haproxy.split.cfg"
	t "split: proxy bound to primary IP" grep -q '^    bind 172.16.5.10:443$' "$TMP/haproxy.split.cfg"
	t "split: VPN bound to VPN IP on its port" grep -q '^    bind 172.16.5.50:2053$' "$TMP/haproxy.split.cfg"
	t "split: VPN IP also on 443 (cover site)" grep -q '^    bind 172.16.5.50:443$' "$TMP/haproxy.split.cfg"
	nt "split: no wildcard binds" grep -q '^    bind :' "$TMP/haproxy.split.cfg"
	eq "split: mtg only on the proxy frontend" "frontend proxy_443" \
		"$(grep -B5 'use_backend mtg' "$TMP/haproxy.split.cfg" | grep '^frontend')"
	eq "split: xray only on the VPN frontend" "frontend vpn_2053" \
		"$(grep -B5 'use_backend xray' "$TMP/haproxy.split.cfg" | grep '^frontend')"
	eq "host_addr vpn" 172.16.5.50 "$(host_addr v.example.com)"
	eq "host_addr proxy" 172.16.5.10 "$(host_addr www.p.example.com)"
	VPN_UUID=u VPN_SHORT_ID=s VPN_PRIVATE_KEY=k
	t "split: Xray egress via VPN IP" jq -e '.outbounds[0].sendThrough == "172.16.5.50"' <<<"$(render_xray_config)"
	VPN_BIND_IP=""
	t "no split: Xray without sendThrough" jq -e '.outbounds[0] | has("sendThrough") | not' <<<"$(render_xray_config)"
	eq "no split: host_addr loopback" 127.0.0.1 "$(host_addr v.example.com)"
	b="$(bin haproxy)"
	if [[ -n "$b" ]]; then
		sed -e '/^    user /d' -e '/^    group /d' -e '/^    log /d' "$TMP/haproxy.split.cfg" >"$TMP/haproxy.split.test.cfg"
		t "split: haproxy -c" "$b" -c -q -f "$TMP/haproxy.split.test.cfg"
	fi
	echo "$pass $fail" >"$TMP/sub.counts"
)
read -r pass fail <"$TMP/sub.counts"

echo "separate VPN IP: DNS and ip-sync"
(
	: >"$TMP/dns.calls"
	dns_update() { echo "$1 ${*:2}" >>"$TMP/dns.calls"; }
	dns_wait() { :; }
	apply_all() { echo apply >>"$TMP/dns.calls"; }
	after_rotation() { :; }
	vpnip_ensure() { :; }
	ENABLE_MTG=yes ENABLE_WEBPROXY=yes ENABLE_VPN=yes
	PROXY_DOMAIN=p.example.com VPN_DOMAIN=v.example.com WEB_LABEL=www
	PUBLIC_IP=198.51.100.1 VPN_PUBLIC_IP=198.51.100.2 VPN_BIND_IP=172.16.5.50 PRIMARY_BIND_IP=172.16.5.10
	dns_point_all
	t "dns: proxy hosts -> main IP" grep -qx '198.51.100.1 p.example.com www.p.example.com' "$TMP/dns.calls"
	t "dns: VPN host -> VPN IP" grep -qx '198.51.100.2 v.example.com' "$TMP/dns.calls"
	: >"$TMP/dns.calls"
	public_ipv4() { if [[ "${1:-}" == 172.16.5.50 ]]; then echo 198.51.100.9; else echo 198.51.100.1; fi; }
	ip_sync --quiet >/dev/null 2>&1
	eq "ip-sync: new VPN IP stored" 198.51.100.9 "$(kv_get "$PS_STATE" VPN_PUBLIC_IP)"
	t "ip-sync: VPN host repointed" grep -qx '198.51.100.9 v.example.com' "$TMP/dns.calls"
	nt "ip-sync: VPN-only change does not restart services" grep -qx apply "$TMP/dns.calls"
	: >"$TMP/dns.calls"
	ip_sync --quiet >/dev/null 2>&1
	nt "ip-sync: nothing changed -> no DNS calls" grep -q . "$TMP/dns.calls"
	VPN_BIND_IP=""
	dns_point_all
	t "no split: all hosts -> main IP" grep -qx '198.51.100.1 p.example.com v.example.com www.p.example.com' "$TMP/dns.calls"
	echo "$pass $fail" >"$TMP/sub.counts"
)
read -r pass fail <"$TMP/sub.counts"

echo "separate VPN IP: Oracle API flow (simulated)"
(
	O="$TMP/oci"
	mkdir -p "$O"
	echo '[{"id":"priv-main","ipAddress":"172.16.5.10","isPrimary":true,"displayName":"main"}]' >"$O/privs.json"
	echo '{"id":"pub-main","ipAddress":"192.0.2.1","lifetime":"EPHEMERAL","privateIpId":"priv-main"}' >"$O/pub-priv-main.json"
	echo 0 >"$O/n"
	sleep() { :; }
	oci_call() { # fake OCI: state in files
		local m="$1" path="$2" body="${3:-}" n
		echo "$m $path" >>"$O/calls"
		case "$m $path" in
		"GET /20160918/vnicAttachments"*) echo '[{"lifecycleState":"ATTACHED","vnicId":"vnic1"}]' ;;
		"GET /20160918/privateIps?vnicId=vnic1") cat "$O/privs.json" ;;
		"POST /20160918/privateIps")
			jq -c --argjson b "$body" '. + [{id: "priv-vpn", ipAddress: "172.16.5.50", isPrimary: false, displayName: $b.displayName}]' \
				"$O/privs.json" >"$O/p.tmp" && mv "$O/p.tmp" "$O/privs.json"
			jq -c '.[-1]' "$O/privs.json"
			;;
		"POST /20160918/publicIps/actions/getByPrivateIpId")
			n="$(jq -r .privateIpId <<<"$body")"
			[[ -f "$O/pub-$n.json" ]] || return 1
			cat "$O/pub-$n.json"
			;;
		"POST /20160918/publicIps")
			n=$(($(cat "$O/n") + 1))
			echo "$n" >"$O/n"
			jq -c --arg ip "203.0.113.$n" '{id: ("pub-" + $ip), ipAddress: $ip, lifetime: .lifetime, privateIpId: .privateIpId, displayName: .displayName}' \
				<<<"$body" >"$O/pub-$(jq -r .privateIpId <<<"$body").json"
			cat "$O/pub-$(jq -r .privateIpId <<<"$body").json"
			;;
		"DELETE /20160918/publicIps/"*)
			grep -l "\"id\":\"${path##*/}\"" "$O"/pub-*.json | xargs rm -f
			;;
		*) return 1 ;;
		esac
	}
	OCI_COMPARTMENT_OCID=c OCI_INSTANCE_OCID=i
	eq "first run creates private + reserved IP" "172.16.5.50 203.0.113.1" "$(oci_vpn_ip 2>/dev/null)"
	t "reserved IP has the label" jq -e '.lifetime == "RESERVED" and .displayName == "proxy-stack-vpn"' "$O/pub-priv-vpn.json"
	eq "second run is idempotent" "172.16.5.50 203.0.113.1" "$(oci_vpn_ip 2>/dev/null)"
	eq "only one secondary private IP" 2 "$(jq length "$O/privs.json")"
	eq "--swap gives a new public IP" "172.16.5.50 203.0.113.2" "$(oci_vpn_ip swap 2>/dev/null)"
	t "main ephemeral IP untouched" jq -e '.ipAddress == "192.0.2.1"' "$O/pub-priv-main.json"
	nt "main public IP never deleted" grep -q 'DELETE /20160918/publicIps/pub-main' "$O/calls"
	echo "$pass $fail" >"$TMP/sub.counts"
)
read -r pass fail <"$TMP/sub.counts"

echo "watcher on another machine: restart through the Oracle API (simulated)"
(
	W="$TMP/watch"
	mkdir -p "$W"
	python3 -c 'import socket,sys,time
s=socket.socket(); s.bind(("127.0.0.1",0)); s.listen(5)
open(sys.argv[1],"w").write(str(s.getsockname()[1])); time.sleep(30)' "$W/port" &
	lsn=$!
	for _ in {1..50}; do [[ -s "$W/port" ]] && break; sleep 0.1; done
	WATCH_STATE="$W/state" WATCH_HOST=proxy.example.com WATCH_PORTS="443" WATCH_URL=""
	WATCH_FAILS=3 WATCH_COOLDOWN=600 WATCH_SWAP_IP=1
	OCI_INSTANCE_OCID=inst1 OCI_COMPARTMENT_OCID=c
	echo RUNNING >"$W/vm"
	echo up >"$W/net"
	info() { :; }
	watch_probe_tcp() { echo "$1:$2" >>"$W/probes"; [[ "$(cat "$W/net")" == up ]]; }
	watch_notify() { echo "$1" >>"$W/notes"; }
	oci_call() {
		echo "$1 $2" >>"$W/calls"
		case "$1 $2" in
		"GET /20160918/instances/inst1") jq -nc --arg s "$(cat "$W/vm")" '{lifecycleState: $s}' ;;
		"POST /20160918/instances/inst1?action="*) [[ "$(cat "$W/vm")" != REFUSE ]] ;;
		*) return 1 ;;
		esac
	}
	oci_swap_ip() { echo 203.0.113.9; }
	run() { WATCH_NOW="$1" watch_once 2>/dev/null || true; }
	eq "healthy -> ok" ok "$(run 1000)"
	t "probes the configured host and port" grep -qx 'proxy.example.com:443' "$W/probes"
	echo down >"$W/net"
	eq "1st failure: only counted" "fail 1" "$(run 1100)"
	eq "2nd failure: only counted" "fail 2" "$(run 1200)"
	nt "no Oracle call before WATCH_FAILS" test -s "$W/calls"
	eq "3rd failure -> SOFTRESET" SOFTRESET "$(run 1300)"
	t "action sent to the instance" grep -qx 'POST /20160918/instances/inst1?action=SOFTRESET' "$W/calls"
	t "owner told about the action" grep -q 'proxy.example.com is down (no TCP connection to port 443); instance state RUNNING, sent SOFTRESET' "$W/notes"
	eq "within cooldown: no new action" "fail 4" "$(run 1500)"
	eq "after cooldown -> RESET" RESET "$(run 1900)"
	eq "next -> new public IP" SWAP_IP "$(run 2500)"
	t "owner told the new IP" grep -q 'new public IP 203.0.113.9' "$W/notes"
	eq "then RESET again" RESET "$(run 3100)"
	echo STOPPED >"$W/vm"
	eq "stopped instance -> START" START "$(run 3700)"
	echo STARTING >"$W/vm"
	eq "instance busy -> wait" wait "$(run 4300)"
	echo up >"$W/net"
	eq "back up -> recovered" recovered "$(run 4400)"
	t "owner told about recovery" grep -qx 'proxy.example.com is working again' "$W/notes"
	eq "state reset" "WS_FAILS=0 WS_STEP=0 WS_LAST=0" "$(tr '\n' ' ' <"$W/state" | sed 's/ $//')"
	eq "healthy again -> ok, no new note" "ok 6" "$(run 4500) $(wc -l <"$W/notes")"
	echo down >"$W/net"
	WATCH_SWAP_IP=0
	echo RUNNING >"$W/vm"
	run 5000 >/dev/null; run 5100 >/dev/null; run 5200 >/dev/null; run 5900 >/dev/null
	eq "without WATCH_SWAP_IP step 3 is RESET" RESET "$(run 6600)"
	echo REFUSE >"$W/vm"
	: >"$W/notes"
	oci_call() { echo "$1 $2" >>"$W/calls"; [[ "$1" == GET ]] && echo '{"lifecycleState":"RUNNING"}' && return 0; die "OCI request failed"; }
	eq "API error on the action does not stop the watcher" RESET "$(run 7300)"
	t "owner told the action was refused" grep -q 'RESET was refused' "$W/notes"
	oci_call() { return 1; }
	eq "Oracle API down -> wait" wait "$(run 8000)"
	t "owner told the API did not answer" grep -q 'Oracle API did not answer' "$W/notes"

	WATCH_URL=https://proxy.example.com/
	echo up >"$W/net"
	watch_probe_url() { [[ "$(cat "$W/url")" == up ]]; }
	echo down >"$W/url"
	WATCH_REASON=""; watch_healthy || true
	eq "URL probe failure has a reason" "no HTTPS answer from https://proxy.example.com/" "$WATCH_REASON"
	echo up >"$W/url"
	t "URL probe passes" watch_healthy
	WATCH_URL=""
	# shellcheck source=../lib/watch.sh
	source "$PS_ROOT/lib/watch.sh" # the real probes and notify again
	WATCH_STATE="$W/state"
	WATCH_TCP_TIMEOUT=2
	t "real TCP probe: open port passes" watch_probe_tcp 127.0.0.1 "$(cat "$W/port")"
	nt "real TCP probe: closed port fails" watch_probe_tcp 127.0.0.1 1

	echo '123:secret-token' >"$W/tg.token"
	chmod 600 "$W/tg.token"
	curl() { printf '%s\n' "$*" >"$W/curl.args"; cat >"$W/curl.stdin"; }
	WATCH_TG_TOKEN_FILE="$W/tg.token" WATCH_TG_CHAT=42 watch_notify "test" 2>/dev/null
	t "telegram: token passed on stdin" grep -q 'bot123:secret-token/sendMessage' "$W/curl.stdin"
	nt "telegram: token not in arguments" grep -q 'secret-token' "$W/curl.args"
	t "telegram: chat id and text sent" grep -q 'chat_id=42 --data-urlencode text=\[proxy-watch\] test' "$W/curl.args"
	kill "$lsn" 2>/dev/null || true
	echo "$pass $fail" >"$TMP/sub.counts"
)
read -r pass fail <"$TMP/sub.counts"

echo "health: hung services are restarted (simulated)"
(
	H="$TMP/health"
	mkdir -p "$H"
	PS_HEALTH_STATE="$H/state"
	ENABLE_MTG=yes ENABLE_WEBPROXY=yes ENABLE_VPN=yes
	HEALTH_FAILS=2 HEALTH_MAX_RESTARTS=3
	info() { :; }
	journal() { :; }
	health_notify() { echo "$1" >>"$H/notes"; }
	systemctl() {
		case "$1" in
		restart) echo "$2" >>"$H/restarts" ;;
		is-enabled) [[ -f "$H/bot-enabled" ]] ;;
		is-active) echo active ;;
		esac
	}
	for s in caddy mtg mtproxy tproxy-server xray haproxy proxy-stack-bot; do
		eval "health_probe_$s() { ! grep -qx $s \"\$H/down\" 2>/dev/null; }"
	done
	: >"$H/down"
	eq "services, bot not installed" "caddy mtg mtproxy tproxy-server xray haproxy" "$(health_services | xargs)"
	touch "$H/bot-enabled"
	eq "services with the bot" "caddy mtg mtproxy tproxy-server xray haproxy proxy-stack-bot" "$(health_services | xargs)"
	t "all answer -> ok" health_once
	echo xray >"$H/down"
	eq "1st failure: counted only" "xray fail 1" "$(HEALTH_NOW=1000 health_once | grep xray)"
	nt "no restart after one failure" test -s "$H/restarts"
	eq "2nd failure: restart" "xray restarted" "$(HEALTH_NOW=1120 health_once | grep xray)"
	eq "only xray restarted" xray.service "$(cat "$H/restarts")"
	t "owner told" grep -q 'xray did not answer 2 checks in a row (state: active); restarted it' "$H/notes"
	nt "others untouched" grep -qv xray "$H/restarts"
	HEALTH_NOW=1240 health_once >/dev/null || true
	HEALTH_NOW=1360 health_once >/dev/null || true
	HEALTH_NOW=1480 health_once >/dev/null || true
	HEALTH_NOW=1600 health_once >/dev/null || true
	eq "three restarts within the hour" 3 "$(wc -l <"$H/restarts")"
	HEALTH_NOW=1720 health_once >/dev/null || true
	eq "limit reached: gives up" "xray gave-up" "$(HEALTH_NOW=1840 health_once | grep xray)"
	HEALTH_NOW=1960 health_once >/dev/null || true
	HEALTH_NOW=2080 health_once >/dev/null || true
	eq "no more restarts after giving up" 3 "$(wc -l <"$H/restarts")"
	eq "one give-up message" 1 "$(grep -c 'not restarting it again' "$H/notes")"
	: >"$H/down"
	eq "answers again" "xray ok" "$(HEALTH_NOW=2200 health_once | grep xray)"
	t "owner told it is back" grep -qx 'xray answers again' "$H/notes"
	echo proxy-stack-bot >"$H/down"
	HEALTH_NOW=5000 health_once >/dev/null || true
	eq "hung bot restarted" "proxy-stack-bot restarted" "$(HEALTH_NOW=5120 health_once | grep bot)"
	echo xray >"$H/down"
	HEALTH_NOW=9000 health_once >/dev/null || true
	eq "an hour later restarts are allowed again" "xray restarted" "$(HEALTH_NOW=9120 health_once | grep xray)"
	n="$(wc -l <"$H/restarts")"
	eq "check-only reports" "xray FAIL" "$(health_check_only | grep xray)"
	eq "check-only restarts nothing" "$n" "$(wc -l <"$H/restarts")"
	echo "$pass $fail" >"$TMP/sub.counts"
)
read -r pass fail <"$TMP/sub.counts"

echo "health: real probes"
(
	HEALTH_TIMEOUT=3
	PS_BOT_HEARTBEAT="$TMP/hb"
	nt "bot heartbeat missing -> fail" health_probe_proxy-stack-bot
	touch "$PS_BOT_HEARTBEAT"
	t "fresh heartbeat -> ok" health_probe_proxy-stack-bot
	touch -d '10 minutes ago' "$PS_BOT_HEARTBEAT"
	nt "old heartbeat -> fail" health_probe_proxy-stack-bot
	nt "closed port -> fail" health_tcp 127.0.0.1 1
	nt "no HTTP answer -> fail" health_http_code http://127.0.0.1:1/
	echo "$pass $fail" >"$TMP/sub.counts"
)
read -r pass fail <"$TMP/sub.counts"

echo "checks after a change are retried"
(
	n=0
	sleep() { :; }
	info() { :; }
	check_all() { n=$((n + 1)); echo "$n" >"$TMP/checks"; ((n >= 3)); }
	CHECK_RETRY_TIMEOUT=180 CHECK_RETRY_DELAY=20
	t "passes once checks turn green" check_with_retry
	n=0; check_with_retry >/dev/null 2>&1
	eq "third attempt was enough" 3 "$(cat "$TMP/checks")"
	check_all() { return 1; }
	CHECK_RETRY_TIMEOUT=1
	nt "still failing -> error" check_with_retry
	echo "$pass $fail" >"$TMP/sub.counts"
)
read -r pass fail <"$TMP/sub.counts"

echo "bot module (shell side)"
sudo_cmds="$(bot_sudo_commands)"
eq "sudoers: 5 action units + 2 read-only commands" 7 "$(tr ',' '\n' <<<"$sudo_cmds" | wc -l)"
t "sudoers: no bare proxyctl rotate" bash -c '! grep -q "proxyctl rotate" <<<"$1"' _ "$sudo_cmds"
t "sudoers: every entry is an absolute path" bash -c 'tr , "\n" <<<"$1" | grep -qv "^/" && exit 1 || exit 0' _ "$sudo_cmds"
t "bot_action refuses unknown action" bash -c '! (source "$1/lib/common.sh"; source "$1/modules/bot/bot.sh"; bot_action rotate_ip)' _ "$PS_ROOT"
t "sudoers: vpn_keys unit" grep -q 'proxy-stack-action@vpn_keys.service' <<<"$sudo_cmds"
t "bot_action refuses empty action" bash -c '! (source "$1/lib/common.sh"; source "$1/modules/bot/bot.sh"; bot_action "")' _ "$PS_ROOT"
t "action unit runs proxyctl bot-action %i" grep -qx 'ExecStart=/usr/local/bin/proxyctl bot-action %i' "$PS_ROOT/systemd/proxy-stack-action@.service"
# The hook: an executable in hooks.d gets <event> <links.json> <details> and passes them to bot.py notify.
mkdir -p "$PS_HOOKS_DIR"
cat >"$PS_HOOKS_DIR/50-notify" <<HOOK
#!/bin/sh
printf '%s|' "\$@" >"$TMP/hook.args"
HOOK
chmod +x "$PS_HOOKS_DIR/50-notify"
run_hooks rotate-port "$PS_STATE_DIR/links.json" "project=proxy from=443 to=8443"
eq "hook gets event, links.json, details" "rotate-port|$PS_STATE_DIR/links.json|project=proxy from=443 to=8443|" "$(cat "$TMP/hook.args")"
rm -f "$PS_HOOKS_DIR/50-notify"
if have python3; then
	t "bot.py python tests" python3 -m unittest discover -s "$PS_ROOT/tests" -p 'test_*.py'
fi

echo "validation by upstream binaries (skipped if missing)"
b="$(bin haproxy)"
if [[ -n "$b" ]]; then
	sed -e '/^    user /d' -e '/^    group /d' -e '/^    log /d' -e 's/^    daemon$//' "$TMP/haproxy.cfg" >"$TMP/haproxy.test.cfg"
	t "haproxy -c" "$b" -c -q -f "$TMP/haproxy.test.cfg"
fi
b="$(bin caddy)"
[[ -n "$b" ]] && t "caddy validate" "$b" validate --config "$TMP/Caddyfile" --adapter caddyfile
b="$(bin xray)"
if [[ -n "$b" ]]; then
	sed 's/"geoip:private"/"10.0.0.0\/8"/' "$TMP/xray.json" >"$TMP/xray.test.json"
	t "xray run -test" "$b" run -test -c "$TMP/xray.test.json"
	PS_BIN_DIR="$(dirname "$b")"
	# Same path as on the server: temp file + xray -test (format comes from the extension).
	XRAY_ASSETS="$(dirname "$b")"
	t "xray_render_checked: temp config accepted by xray" xray_render_checked
	t "xray_keypair parses" grep -Eq '^[A-Za-z0-9_-]{43} [A-Za-z0-9_-]{43}$' <<<"$(xray_keypair)"
fi

echo
echo "passed: $pass, failed: $fail"
((fail == 0))
