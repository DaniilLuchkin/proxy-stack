# shellcheck shell=bash
# Watcher for a proxy server, run from ANOTHER machine (e.g. a second Oracle
# instance on ARM). Each run checks the watched server; after WATCH_FAILS failed
# runs in a row it acts through the Oracle API, step by step:
#   instance STOPPED            -> START
#   step 1                      -> SOFTRESET (ACPI reboot)
#   step 2                      -> RESET (hard reboot)
#   step 3, WATCH_SWAP_IP=1     -> new public IP (the server updates DNS itself)
#   later steps                 -> RESET again
# Between actions it waits WATCH_COOLDOWN seconds. The owner is told about every
# action and about recovery (Telegram bot and/or the mail command, both optional).
#
# Config (watch.env, chmod 600, never in git), in addition to oci.env values:
#   WATCH_HOST=proxy.example.com     host to check (domain or IP)
#   WATCH_PORTS="443"                TCP ports that must accept connections
#   WATCH_URL=https://proxy.example.com/   optional: must answer over HTTPS
#   WATCH_FAILS=3  WATCH_COOLDOWN=900  WATCH_SWAP_IP=0
#   WATCH_TG_TOKEN_FILE=/etc/proxy-watch/tg.token  (file with the bot token, chmod 600)
#   WATCH_TG_CHAT=123456789          chat id of the owner
#   WATCH_STATE=/var/lib/proxy-watch/state

WATCH_STATE="${WATCH_STATE:-/var/lib/proxy-watch/state}"

watch_probe_tcp() { # <host> <port>
	# shellcheck disable=SC2016  # $1/$2 expand in the inner bash
	timeout "${WATCH_TCP_TIMEOUT:-5}" bash -c 'exec 3<>"/dev/tcp/$1/$2"' _ "$1" "$2" 2>/dev/null
}

watch_probe_url() { # <url>: any HTTP answer counts, a TLS or connect error does not
	local code
	code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time "${WATCH_HTTP_TIMEOUT:-10}" "$1" 2>/dev/null)" || return 1
	[[ "$code" =~ ^[1-5][0-9][0-9]$ ]]
}

watch_healthy() { # 0 when every configured probe passes
	local p
	for p in ${WATCH_PORTS:-443}; do
		watch_probe_tcp "${WATCH_HOST:?WATCH_HOST is not set}" "$p" || {
			WATCH_REASON="no TCP connection to port $p"
			return 1
		}
	done
	if [[ -n "${WATCH_URL:-}" ]]; then
		watch_probe_url "$WATCH_URL" || {
			WATCH_REASON="no HTTPS answer from $WATCH_URL"
			return 1
		}
	fi
	return 0
}

oci_instance_state() {
	oci_call GET "/20160918/instances/${OCI_INSTANCE_OCID:?}" | jq -r '.lifecycleState // empty'
}

oci_instance_action() ( # <START|STOP|SOFTRESET|RESET|SOFTSTOP>; a subshell, so die() only fails the call
	oci_call POST "/20160918/instances/${OCI_INSTANCE_OCID:?}?action=$1" "" >/dev/null
)

watch_notify() { # <text>; failures here never stop the watcher
	local text="[proxy-watch] $1" token
	if [[ -n "${WATCH_TG_TOKEN_FILE:-}" && -n "${WATCH_TG_CHAT:-}" && -r "$WATCH_TG_TOKEN_FILE" ]]; then
		token="$(tr -d ' \r\n' <"$WATCH_TG_TOKEN_FILE")"
		# The token goes through stdin (curl -K -), so it never shows in the process list.
		printf 'url = "https://api.telegram.org/bot%s/sendMessage"\n' "$token" |
			curl -sS -o /dev/null --max-time 15 -K - \
				--data-urlencode "chat_id=$WATCH_TG_CHAT" --data-urlencode "text=$text" ||
			warn "telegram notification failed"
	fi
	if [[ -n "${WATCH_MAIL_TO:-}" ]] && have mail; then
		printf '%s\n' "$text" | mail -s "proxy-watch" "$WATCH_MAIL_TO" || warn "mail notification failed"
	fi
	info "$text"
}

watch_state_load() {
	WS_FAILS=0 WS_STEP=0 WS_LAST=0
	if [[ -f "$WATCH_STATE" ]]; then
		WS_FAILS="$(kv_get "$WATCH_STATE" WS_FAILS)"
		WS_STEP="$(kv_get "$WATCH_STATE" WS_STEP)"
		WS_LAST="$(kv_get "$WATCH_STATE" WS_LAST)"
	fi
	WS_FAILS="${WS_FAILS:-0}" WS_STEP="${WS_STEP:-0}" WS_LAST="${WS_LAST:-0}"
}

watch_state_save() {
	mkdir -p "$(dirname "$WATCH_STATE")"
	printf 'WS_FAILS=%s\nWS_STEP=%s\nWS_LAST=%s\n' "$WS_FAILS" "$WS_STEP" "$WS_LAST" >"$WATCH_STATE"
}

# One pass. Prints what it did: ok | recovered | fail <n> | wait | <action>.
watch_once() {
	local now state action ip
	now="${WATCH_NOW:-$(date +%s)}"
	watch_state_load
	WATCH_REASON=""
	if watch_healthy; then
		if ((WS_STEP > 0)); then
			watch_notify "${WATCH_HOST} is working again"
			echo recovered
		else
			echo ok
		fi
		WS_FAILS=0 WS_STEP=0 WS_LAST=0
		watch_state_save
		return 0
	fi
	WS_FAILS=$((WS_FAILS + 1))
	if ((WS_FAILS < ${WATCH_FAILS:-3})) || ((now - WS_LAST < ${WATCH_COOLDOWN:-900})); then
		watch_state_save
		echo "fail $WS_FAILS"
		return 1
	fi
	state="$(oci_instance_state)" || state=""
	case "$state" in
	STOPPED) action=START ;;
	RUNNING)
		case "$WS_STEP" in
		0) action=SOFTRESET ;;
		1) action=RESET ;;
		2) if [[ "${WATCH_SWAP_IP:-0}" == 1 ]]; then action=SWAP_IP; else action=RESET; fi ;;
		*) action=RESET ;;
		esac
		;;
	"")
		watch_state_save
		watch_notify "${WATCH_HOST} is down ($WATCH_REASON) and the Oracle API did not answer"
		echo wait
		return 1
		;;
	*) # STARTING, STOPPING, PROVISIONING, TERMINATED...
		watch_state_save
		echo wait
		return 1
		;;
	esac
	if [[ "$action" == SWAP_IP ]]; then
		if ip="$(oci_swap_ip)"; then
			watch_notify "${WATCH_HOST} is down ($WATCH_REASON); new public IP $ip, the server updates DNS itself"
		else
			watch_notify "${WATCH_HOST} is down ($WATCH_REASON); changing the public IP failed"
		fi
	elif oci_instance_action "$action"; then
		watch_notify "${WATCH_HOST} is down ($WATCH_REASON); instance state $state, sent $action"
	else
		watch_notify "${WATCH_HOST} is down ($WATCH_REASON); $action was refused by the Oracle API"
	fi
	WS_STEP=$((WS_STEP + 1)) WS_LAST="$now"
	watch_state_save
	echo "$action"
	return 1
}
