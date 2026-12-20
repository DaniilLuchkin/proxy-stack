# shellcheck shell=bash
# Proxy project, part 2: Telegram WEB proxy.
#   Caddy (WEB host) -> tproxy-server 127.0.0.1:8080 -> official MTProxy 127.0.0.1:2398
# Built from the official sources pinned in lib/versions.sh. The official MTProxy
# builds only on x86_64, so the WEB proxy is not available on ARM servers.
# The WEB proxy port is fixed to 443 by the protocol.

TPROXY_SRC=/opt/tproxy-server

webproxy_supported() { [[ "$(uname -m)" == x86_64 ]]; }

webproxy_link() {
	printf 'tg://webproxy?server=%s&secret=%s\n' "$(web_host)" "$WEB_SECRET"
}

webproxy_go() {
	local g
	if have go; then
		g="$(go env GOVERSION 2>/dev/null | sed -E 's/^go1\.([0-9]+).*/\1/')"
		if [[ "$g" =~ ^[0-9]+$ ]] && ((g >= 20)); then
			command -v go
			return
		fi
	fi
	if [[ ! -x "/opt/go$GO_VERSION/bin/go" ]]; then
		info "installing Go $GO_VERSION (build only)"
		local tmp
		tmp="$(mktemp -d)"
		download "$(go_url amd64)" "$tmp/go.tgz" "$GO_SHA256_amd64"
		tar -C "$tmp" -xzf "$tmp/go.tgz"
		mv "$tmp/go" "/opt/go$GO_VERSION"
		rm -rf "$tmp"
	fi
	echo "/opt/go$GO_VERSION/bin/go"
}

webproxy_install() {
	webproxy_supported || die "the WEB proxy needs an x86_64 server (official MTProxy does not build on ARM)"
	apt-get install -y -q --no-install-recommends git build-essential libssl-dev zlib1g-dev >/dev/null

	if [[ ! -d "$TPROXY_SRC/.git" ]]; then
		git clone -q "$TPROXY_REPO" "$TPROXY_SRC"
	fi
	if [[ "$(git -C "$TPROXY_SRC" rev-parse HEAD)" != "$TPROXY_COMMIT" ]]; then
		git -C "$TPROXY_SRC" fetch -q origin
		git -C "$TPROXY_SRC" checkout -q "$TPROXY_COMMIT"
	fi

	# Official MTProxy: built and configured by tproxy-server's own script.
	bash "$TPROXY_SRC/deploy/install-mtproxy.sh"

	system_users tproxy
	if [[ ! -x "$PS_BIN_DIR/tproxy-server" ]] || [[ "$(cat /opt/tproxy-server.built 2>/dev/null)" != "$TPROXY_COMMIT" ]]; then
		info "building tproxy-server (takes a few minutes on a small server)"
		local go
		go="$(webproxy_go)"
		(cd "$TPROXY_SRC" && GOFLAGS=-p=1 "$go" build -trimpath -ldflags='-s -w' \
			-o "$PS_BIN_DIR/tproxy-server" ./cmd/tproxy-server)
		chmod 0755 "$PS_BIN_DIR/tproxy-server"
		echo "$TPROXY_COMMIT" >/opt/tproxy-server.built
	fi

	install -d -o root -g tproxy -m 0750 /etc/tproxy-server
	bash "$TPROXY_SRC/deploy/ensure-token-key.sh" /etc/tproxy-server/token.key

	local u
	for u in mtproxy.service tproxy-server.service refresh-mtproxy-config.service refresh-mtproxy-config.timer; do
		install -m 0644 "$TPROXY_SRC/deploy/$u" /etc/systemd/system/
	done
	install -m 0755 "$TPROXY_SRC/deploy/refresh-mtproxy-config.sh" /usr/local/sbin/refresh-mtproxy-config
	# Upstream firewall unit: drops external traffic to MTProxy ports 2398/8888.
	install -m 0644 "$TPROXY_SRC/deploy/tproxy-firewall.service" /etc/systemd/system/
	install -m 0644 "$TPROXY_SRC/deploy/firewall.nft" /etc/tproxy-server/firewall.nft
	# The relay serves our generated cover site.
	install -d /etc/systemd/system/tproxy-server.service.d
	printf '[Service]\nReadOnlyPaths=\nReadOnlyPaths=-%s\n' "$PS_SITE_DIR" \
		>/etc/systemd/system/tproxy-server.service.d/proxy-stack.conf

	[[ -n "${WEB_SECRET:-}" ]] || state_set WEB_SECRET "$(rand_hex 16)"
}

render_tproxy_config() {
	cat <<-EOF
		{
		  "public_hostname": "$(web_host)",
		  "base_path": "",
		  "listen": "127.0.0.1:$PS_PORT_TPROXY",
		  "admin_listen": "127.0.0.1:$PS_PORT_TPROXY_ADMIN",
		  "public_dir": "$PS_SITE_DIR",
		  "static_routes": "exact",
		  "token_key_file": "/etc/tproxy-server/token.key",
		  "profiles_file": "/run/credentials/tproxy-server.service/profiles.json"
		}
	EOF
}

# MTProxy behind Oracle's 1:1 NAT silently fails without --nat-info local:public.
mtproxy_nat_args() {
	local local_ip
	local_ip="$(local_ipv4)"
	if [[ -n "$local_ip" && -n "${PUBLIC_IP:-}" && "$local_ip" != "$PUBLIC_IP" ]]; then
		printf -- '--nat-info %s:%s' "$local_ip" "$PUBLIC_IP"
	fi
}

webproxy_apply() {
	render_tproxy_config >/etc/tproxy-server/config.json
	printf '{"profiles":[{"name":"default","secret":"%s","backend":"127.0.0.1:%s","carrier_mode":"%s"}]}\n' \
		"$WEB_SECRET" "$PS_PORT_MTPROXY" "${WEB_CARRIER_MODE:-websocket}" >/etc/tproxy-server/profiles.json
	chown root:tproxy /etc/tproxy-server/config.json /etc/tproxy-server/profiles.json
	chmod 0640 /etc/tproxy-server/config.json
	chmod 0400 /etc/tproxy-server/profiles.json

	cat >/etc/mtproxy/mtproxy.env <<-EOF
		MTPROXY_SECRET=$WEB_SECRET
		MTPROXY_WORKERS=1
		MTPROXY_MAX_CONNECTIONS=4096
		MTPROXY_NAT_ARGS=$(mtproxy_nat_args)
	EOF
	chown root:mtproxy /etc/mtproxy/mtproxy.env
	chmod 0640 /etc/mtproxy/mtproxy.env

	"$PS_BIN_DIR/tproxy-server" -config /etc/tproxy-server/config.json \
		-profiles-file /etc/tproxy-server/profiles.json -check >/dev/null ||
		die "tproxy-server rejected its configuration"

	systemctl daemon-reload
	systemctl enable -q tproxy-firewall.service mtproxy.service tproxy-server.service refresh-mtproxy-config.timer
	systemctl start tproxy-firewall.service
	systemctl restart mtproxy.service tproxy-server.service
	systemctl start refresh-mtproxy-config.timer
}

webproxy_check() {
	local ok=0 i
	systemctl is-active -q mtproxy.service || {
		warn "mtproxy is not running"
		ok=1
	}
	for ((i = 0; i < 10; i++)); do
		curl -fs -o /dev/null "http://127.0.0.1:$PS_PORT_TPROXY_ADMIN/readyz" && break
		sleep 1
	done
	((i < 10)) || {
		warn "tproxy-server is not ready"
		ok=1
	}
	if journalctl -u mtproxy --since -5min 2>/dev/null | grep -q 'Disconnected from RPC Middle-End'; then
		warn "MTProxy keeps losing middle-end connections: check --nat-info in /etc/mtproxy/mtproxy.env"
		ok=1
	fi
	return "$ok"
}

webproxy_remove() {
	systemctl disable -q --now tproxy-server.service mtproxy.service refresh-mtproxy-config.timer tproxy-firewall.service 2>/dev/null || true
	rm -f /etc/systemd/system/{tproxy-server,mtproxy,refresh-mtproxy-config,tproxy-firewall}.{service,timer}
	rm -rf /etc/systemd/system/tproxy-server.service.d /etc/tproxy-server /etc/mtproxy
	rm -f "$PS_BIN_DIR/tproxy-server" /usr/local/sbin/refresh-mtproxy-config /opt/tproxy-server.built
	rm -rf "$TPROXY_SRC" /opt/MTProxy
}
