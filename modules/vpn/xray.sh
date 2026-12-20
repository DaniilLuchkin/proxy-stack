# shellcheck shell=bash
# VPN project: Xray, VLESS + Reality ("steal from self").
# Reality presents the real certificate of our own VPN hostname: unauthenticated
# connections are passed to Caddy, which serves the cover site for that host.

vpn_link() {
	local name="${VPN_LINK_NAME:-vpn}"
	printf 'vless://%s@%s:%s?encryption=none&flow=xtls-rprx-vision&security=reality&sni=%s&fp=chrome&pbk=%s&sid=%s&type=tcp#%s\n' \
		"$VPN_UUID" "$(vpn_host)" "${VPN_PORT:-443}" "$(vpn_host)" "$VPN_PUBLIC_KEY" "$VPN_SHORT_ID" "$name"
}

# Parse `xray x25519` output (format differs between Xray versions).
xray_keypair() { # prints "<private> <public>"
	local out priv pub
	out="$("$PS_BIN_DIR/xray" x25519)"
	priv="$(sed -n 's/^Private[ ]*[Kk]ey:[ ]*//p' <<<"$out" | head -n1)"
	pub="$(sed -n -e 's/^Public[ ]*[Kk]ey:[ ]*//p' -e 's/^Password (PublicKey):[ ]*//p' -e 's/^Password:[ ]*//p' <<<"$out" | head -n1)"
	[[ -n "$priv" && -n "$pub" ]] || die "cannot parse 'xray x25519' output"
	printf '%s %s\n' "$priv" "$pub"
}

render_xray_config() {
	cat <<-EOF
		{
		  "log": { "loglevel": "warning" },
		  "inbounds": [
		    {
		      "tag": "vless-reality",
		      "listen": "127.0.0.1",
		      "port": $PS_PORT_XRAY,
		      "protocol": "vless",
		      "settings": {
		        "clients": [ { "id": "$VPN_UUID", "flow": "xtls-rprx-vision", "email": "default" } ],
		        "decryption": "none"
		      },
		      "streamSettings": {
		        "network": "tcp",
		        "security": "reality",
		        "sockopt": { "acceptProxyProtocol": true },
		        "realitySettings": {
		          "target": "127.0.0.1:$PS_PORT_CADDY_TLS",
		          "xver": 0,
		          "serverNames": [ "$(vpn_host)" ],
		          "privateKey": "$VPN_PRIVATE_KEY",
		          "shortIds": [ "$VPN_SHORT_ID" ]
		        }
		      },
		      "sniffing": { "enabled": true, "destOverride": [ "http", "tls", "quic" ] }
		    }
		  ],
		  "outbounds": [
		    { "tag": "direct", "protocol": "freedom"$(vpn_split && printf ', "sendThrough": "%s"' "$VPN_BIND_IP") },
		    { "tag": "block", "protocol": "blackhole" }
		  ],
		  "routing": {
		    "rules": [
		      { "ip": [ "geoip:private" ], "outboundTag": "block" },
		      { "protocol": [ "bittorrent" ], "outboundTag": "block" }
		    ]
		  }
		}
	EOF
}

xray_install() {
	local a tmp sumvar
	a="$(arch)"
	if [[ ! -x "$PS_BIN_DIR/xray" ]] || ! "$PS_BIN_DIR/xray" version 2>/dev/null | grep -q "Xray $XRAY_VERSION"; then
		info "installing Xray $XRAY_VERSION"
		tmp="$(mktemp -d)"
		sumvar="XRAY_SHA256_$a"
		download "$(xray_url "$a")" "$tmp/xray.zip" "${!sumvar}"
		unzip -q -o "$tmp/xray.zip" -d "$tmp/x"
		install -m 0755 "$tmp/x/xray" "$PS_BIN_DIR/xray"
		install -d -m 0755 /usr/local/share/xray
		install -m 0644 "$tmp/x/geoip.dat" "$tmp/x/geosite.dat" /usr/local/share/xray/
		rm -rf "$tmp"
	fi
	system_users xray
	install -d -o root -g xray -m 0750 /etc/xray
	install -m 0644 "$PS_ROOT/systemd/xray.service" /etc/systemd/system/xray.service

	[[ -n "${VPN_UUID:-}" ]] || state_set VPN_UUID "$(rand_uuid)"
	if [[ -z "${VPN_PRIVATE_KEY:-}" ]]; then
		local kp
		kp="$(xray_keypair)"
		state_set VPN_PRIVATE_KEY "${kp%% *}"
		state_set VPN_PUBLIC_KEY "${kp##* }"
	fi
	[[ -n "${VPN_SHORT_ID:-}" ]] || state_set VPN_SHORT_ID "$(rand_hex 8)"
	[[ -n "${VPN_PORT:-}" ]] || state_set VPN_PORT 443
}

# Render the config into a temporary file and validate it; prints the file path.
# Xray picks the config format from the file extension: the name must end in .json.
xray_render_checked() {
	local tmp
	tmp="$(mktemp --suffix=.json)"
	render_xray_config >"$tmp"
	if ! XRAY_LOCATION_ASSET="${XRAY_ASSETS:-/usr/local/share/xray}" "$PS_BIN_DIR/xray" run -test -c "$tmp" >&2; then
		rm -f "$tmp"
		return 1
	fi
	printf '%s\n' "$tmp"
}

xray_apply() {
	local tmp
	tmp="$(xray_render_checked)" || die "Xray rejected its configuration"
	install -m 0640 -g xray "$tmp" /etc/xray/config.json
	rm -f "$tmp"
	systemctl daemon-reload
	systemctl enable -q xray.service
	systemctl restart xray.service
}

# End-to-end: run a local Xray client with the published link parameters and
# fetch a page through it. Verifies Reality keys, UUID, SNI and routing.
xray_check() {
	local tmp port=10808 code
	systemctl is-active -q xray.service || {
		warn "xray is not running"
		return 1
	}
	tmp="$(mktemp -d)"
	cat >"$tmp/client.json" <<-EOF
		{
		  "log": { "loglevel": "none" },
		  "inbounds": [ { "listen": "127.0.0.1", "port": $port, "protocol": "socks", "settings": { "udp": false } } ],
		  "outbounds": [ {
		    "protocol": "vless",
		    "settings": { "vnext": [ { "address": "$(host_addr "$(vpn_host)")", "port": ${VPN_PORT:-443},
		      "users": [ { "id": "$VPN_UUID", "flow": "xtls-rprx-vision", "encryption": "none" } ] } ] },
		    "streamSettings": { "network": "tcp", "security": "reality",
		      "realitySettings": { "serverName": "$(vpn_host)", "fingerprint": "chrome",
		        "publicKey": "$VPN_PUBLIC_KEY", "shortId": "$VPN_SHORT_ID" } }
		  } ]
		}
	EOF
	"$PS_BIN_DIR/xray" run -c "$tmp/client.json" >/dev/null 2>&1 &
	local pid=$!
	sleep 2
	code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 \
		--socks5-hostname "127.0.0.1:$port" https://www.gstatic.com/generate_204 || true)"
	kill "$pid" 2>/dev/null || true
	wait "$pid" 2>/dev/null || true
	rm -rf "$tmp"
	if [[ "$code" != 204 ]]; then
		warn "VLESS+Reality end-to-end check failed (HTTP $code)"
		return 1
	fi
	info "VPN: end-to-end check passed"
}

xray_remove() {
	systemctl disable -q --now xray.service 2>/dev/null || true
	rm -f /etc/systemd/system/xray.service "$PS_BIN_DIR/xray"
	rm -rf /etc/xray /usr/local/share/xray
}
