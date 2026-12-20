# shellcheck shell=bash
# Liveness of the services on this server: not only "is the unit running" but
# "does it answer". A hung service (running, not answering) is restarted, with a
# limit, and the owner is told through the bot (if it is installed).
#
#   haproxy        TCP connect to the public port 443 (where local checks connect)
#   caddy          TLS + HTTP answer on its internal port
#   mtg            TLS through mtg (PROXY protocol, FakeTLS domain fronting -> Caddy answers)
#   xray           TLS through Xray (PROXY protocol, Reality passes it to Caddy)
#   tproxy-server  /readyz on its admin port;  mtproxy: TCP connect
#   bot            its heartbeat file is fresh (it writes it after every Telegram poll)
#
# Settings (config.env): HEALTH_FAILS=2 checks in a row before a restart,
# HEALTH_MAX_RESTARTS=3 restarts of one service per hour, then only a message.

PS_HEALTH_STATE="${PS_HEALTH_STATE:-$PS_STATE_DIR/health.state}"
PS_BOT_HEARTBEAT="${PS_BOT_HEARTBEAT:-/var/lib/proxy-stack-bot/heartbeat}"

health_http_code() { # health_http_code <curl args...>: any HTTP status counts as an answer
	local code
	code="$(curl -sk -o /dev/null -w '%{http_code}' --max-time "${HEALTH_TIMEOUT:-8}" "$@" 2>/dev/null)" || true
	[[ "$code" =~ ^[1-5][0-9][0-9]$ ]]
}

health_tcp() { # <host> <port>
	timeout "${HEALTH_TIMEOUT:-8}" bash -c 'exec 3<>"/dev/tcp/$1/$2"' _ "$1" "$2" 2>/dev/null
}

health_probe_haproxy() {
	local h
	h="$(active_hosts | head -n1)"
	health_tcp "$(host_addr "$h")" 443
}

health_probe_caddy() {
	local h
	h="$(active_hosts | head -n1)"
	health_http_code --resolve "$h:$PS_PORT_CADDY_TLS:127.0.0.1" "https://$h:$PS_PORT_CADDY_TLS/"
}

health_probe_mtg() {
	health_http_code --haproxy-protocol --resolve "$(mtg_host):$PS_PORT_MTG:127.0.0.1" "https://$(mtg_host):$PS_PORT_MTG/"
}

health_probe_xray() {
	health_http_code --haproxy-protocol --resolve "$(vpn_host):$PS_PORT_XRAY:127.0.0.1" "https://$(vpn_host):$PS_PORT_XRAY/"
}

health_probe_tproxy-server() {
	health_http_code "http://127.0.0.1:$PS_PORT_TPROXY_ADMIN/readyz"
}

health_probe_mtproxy() {
	health_tcp 127.0.0.1 "$PS_PORT_MTPROXY"
}

health_probe_proxy-stack-bot() {
	local age
	[[ -f "$PS_BOT_HEARTBEAT" ]] || return 1
	age=$(($(date +%s) - $(stat -c %Y "$PS_BOT_HEARTBEAT")))
	((age < ${HEALTH_BOT_MAX_AGE:-300}))
}

health_services() { # the services this server runs, in check order
	echo caddy
	is_true "${ENABLE_MTG:-}" && echo mtg
	is_true "${ENABLE_WEBPROXY:-}" && printf '%s\n' mtproxy tproxy-server
	is_true "${ENABLE_VPN:-}" && echo xray
	echo haproxy
	systemctl is-enabled -q proxy-stack-bot.service 2>/dev/null && echo proxy-stack-bot
	return 0
}

health_notify() { # <text>: to the owner through the bot, if there is one
	journal health "$1"
	[[ -f "$PS_ETC/bot.env" && -f "${PS_BOT_PY:-$PS_ROOT/modules/bot/bot.py}" ]] || return 0
	python3 "${PS_BOT_PY:-$PS_ROOT/modules/bot/bot.py}" owner-note "$1" >/dev/null 2>&1 || warn "owner notification failed"
}

# State per service: "<svc> <fails> <restart-times,comma> <gave-up 0|1>"
health_state_get() { # <svc> -> "fails times gaveup"
	local line f t g
	line="$(grep -m1 "^$1 " "$PS_HEALTH_STATE" 2>/dev/null || true)"
	read -r _ f t g <<<"${line:-x 0 - 0}"
	printf '%s %s %s\n' "${f:-0}" "${t:--}" "${g:-0}"
}

health_state_put() { # <svc> <fails> <times> <gaveup>
	local tmp
	install -d -m 0700 "$(dirname "$PS_HEALTH_STATE")"
	tmp="$(mktemp "$PS_HEALTH_STATE.XXXXXX")"
	grep -v "^$1 " "$PS_HEALTH_STATE" 2>/dev/null >"$tmp" || true
	printf '%s %s %s %s\n' "$1" "$2" "$3" "$4" >>"$tmp"
	mv "$tmp" "$PS_HEALTH_STATE"
}

# One pass over all services. Prints "<svc> ok|fail N|restarted|gave-up" per service.
# Returns 1 if anything is not healthy.
health_once() {
	local svc fails times gaveup now rc=0 recent t
	now="${HEALTH_NOW:-$(date +%s)}"
	for svc in $(health_services); do
		read -r fails times gaveup <<<"$(health_state_get "$svc")"
		if "health_probe_$svc"; then
			if ((gaveup)) || [[ "$fails" -ge "${HEALTH_FAILS:-2}" ]]; then
				health_notify "$svc answers again"
			fi
			health_state_put "$svc" 0 "$times" 0
			echo "$svc ok"
			continue
		fi
		rc=1
		fails=$((fails + 1))
		if ((fails < ${HEALTH_FAILS:-2})); then
			health_state_put "$svc" "$fails" "$times" "$gaveup"
			echo "$svc fail $fails"
			continue
		fi
		recent=""
		for t in ${times//,/ }; do
			[[ "$t" =~ ^[0-9]+$ ]] && ((now - t < 3600)) && recent="${recent:+$recent,}$t"
		done
		if [[ -n "$recent" ]] && (($(tr ',' '\n' <<<"$recent" | wc -l) >= ${HEALTH_MAX_RESTARTS:-3})); then
			if ((!gaveup)); then
				health_notify "$svc does not answer after ${HEALTH_MAX_RESTARTS:-3} restarts in an hour; not restarting it again for now. See: journalctl -u $svc"
			fi
			health_state_put "$svc" "$fails" "${recent:--}" 1
			echo "$svc gave-up"
			continue
		fi
		systemctl restart "$svc.service" 2>/dev/null || true
		recent="${recent:+$recent,}$now"
		health_state_put "$svc" 0 "$recent" "$gaveup"
		journal health-restart "$svc"
		health_notify "$svc did not answer ${fails} checks in a row (state: $(systemctl is-active "$svc.service" 2>/dev/null || true)); restarted it"
		echo "$svc restarted"
	done
	return "$rc"
}

health_check_only() { # proxyctl health --check: report, change nothing
	local svc rc=0
	for svc in $(health_services); do
		if "health_probe_$svc"; then echo "$svc ok"; else echo "$svc FAIL"; rc=1; fi
	done
	return "$rc"
}
