# shellcheck shell=bash
# Common helpers: logging, paths, config/state files, random values.
# Sourced by bin/proxyctl; never executed directly.

PS_ETC="${PS_ETC:-/etc/proxy-stack}"
PS_STATE_DIR="${PS_STATE_DIR:-/var/lib/proxy-stack}"
PS_LOG_DIR="${PS_LOG_DIR:-/var/log/proxy-stack}"
PS_CONFIG="$PS_ETC/config.env"
PS_SECRETS="$PS_ETC/secrets.env"
PS_STATE="$PS_STATE_DIR/state.env"
PS_LOCK="${PS_LOCK:-/run/proxy-stack.lock}"
PS_HOOKS_DIR="$PS_ETC/hooks.d"
PS_SITE_DIR="${PS_SITE_DIR:-/srv/proxy-stack-site}"
PS_BIN_DIR="${PS_BIN_DIR:-/usr/local/bin}"

# Internal loopback ports. Never exposed: nftables drops them on non-lo.
PS_PORT_CADDY_TLS=18443
PS_PORT_MTG=13128
PS_PORT_XRAY=10443
PS_PORT_TPROXY=8080
PS_PORT_TPROXY_ADMIN=8081
PS_PORT_MTPROXY=2398
PS_PORT_MTPROXY_STATS=8888
PS_INTERNAL_PORTS="$PS_PORT_CADDY_TLS $PS_PORT_MTG $PS_PORT_XRAY $PS_PORT_TPROXY $PS_PORT_TPROXY_ADMIN $PS_PORT_MTPROXY $PS_PORT_MTPROXY_STATS 2019"

if [[ -t 2 ]]; then
	_c_red=$'\e[31m' _c_yel=$'\e[33m' _c_grn=$'\e[32m' _c_off=$'\e[0m'
else
	_c_red='' _c_yel='' _c_grn='' _c_off=''
fi

log() { printf '%s\n' "$*" >&2; }
info() { printf '%s==>%s %s\n' "$_c_grn" "$_c_off" "$*" >&2; }
warn() { printf '%swarning:%s %s\n' "$_c_yel" "$_c_off" "$*" >&2; }
die() {
	printf '%serror:%s %s\n' "$_c_red" "$_c_off" "$*" >&2
	exit 1
}

require_root() {
	[[ "${EUID:-$(id -u)}" -eq 0 ]] || die "run as root (sudo)"
}

have() { command -v "$1" >/dev/null 2>&1; }

# --- random values -----------------------------------------------------------

rand_hex() { # rand_hex <bytes>
	head -c "$1" /dev/urandom | od -An -tx1 -v | tr -d ' \n'
}

rand_uuid() {
	if [[ -r /proc/sys/kernel/random/uuid ]]; then
		cat /proc/sys/kernel/random/uuid
	else
		local h
		h="$(rand_hex 16)"
		printf '%s-%s-4%s-%x%s-%s\n' "${h:0:8}" "${h:8:4}" "${h:13:3}" \
			$((0x${h:16:1} & 0x3 | 0x8)) "${h:17:3}" "${h:20:12}"
	fi
}

str_to_hex() { printf '%s' "$1" | od -An -tx1 -v | tr -d ' \n'; }

# --- key=value files -----------------------------------------------------------
# Files hold lines KEY=<shell-quoted value> and are only ever written by us.

kv_load() { # kv_load <file>
	[[ -f "$1" ]] || return 0
	# shellcheck disable=SC1090
	source "$1"
}

kv_set() { # kv_set <file> <KEY> <value>
	local file="$1" key="$2" value="$3" tmp
	[[ "$key" =~ ^[A-Z][A-Z0-9_]*$ ]] || die "bad key: $key"
	tmp="$(mktemp "${file}.XXXXXX")"
	if [[ -f "$file" ]]; then
		grep -v -E "^${key}=" "$file" >"$tmp" || true
		chmod --reference="$file" "$tmp"
	fi
	printf '%s=%q\n' "$key" "$value" >>"$tmp"
	mv -f "$tmp" "$file"
	printf -v "$key" '%s' "$value"
}

kv_get() { # kv_get <file> <KEY>  -> prints value (empty if missing)
	(
		kv_load "$1"
		printf '%s' "${!2:-}"
	)
}

load_all() {
	kv_load "$PS_CONFIG"
	kv_load "$PS_SECRETS"
	kv_load "$PS_STATE"
}

cfg_set() { kv_set "$PS_CONFIG" "$@"; }
secret_set() { kv_set "$PS_SECRETS" "$@"; }
state_set() { kv_set "$PS_STATE" "$@"; }

ensure_dirs() {
	install -d -m 0750 "$PS_ETC" "$PS_HOOKS_DIR"
	install -d -m 0700 "$PS_STATE_DIR"
	install -d -m 0750 "$PS_LOG_DIR"
	[[ -f "$PS_CONFIG" ]] || install -m 0640 /dev/null "$PS_CONFIG"
	[[ -f "$PS_SECRETS" ]] || install -m 0600 /dev/null "$PS_SECRETS"
	[[ -f "$PS_STATE" ]] || install -m 0600 /dev/null "$PS_STATE"
}

# --- small utilities -------------------------------------------------------------

is_true() { [[ "${1:-}" =~ ^(1|y|yes|true|on)$ ]]; }

valid_hostname() {
	[[ "$1" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$ ]] && ((${#1} <= 253))
}

valid_port() { [[ "$1" =~ ^[1-9][0-9]{0,4}$ ]] && (("$1" <= 65535)); }

valid_ipv4() {
	local IFS=. a
	[[ "$1" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || return 1
	for a in $1; do ((a <= 255)) || return 1; done
}

contains_word() { # contains_word "<list>" <word>
	local w
	for w in $1; do [[ "$w" == "$2" ]] && return 0; done
	return 1
}

arch() {
	case "$(uname -m)" in
	x86_64 | amd64) echo amd64 ;;
	aarch64 | arm64) echo arm64 ;;
	*) die "unsupported CPU architecture: $(uname -m)" ;;
	esac
}

# Read from the terminal even when the script itself arrives on stdin (curl | bash).
ask() { # ask <var> <prompt> [default]
	local __var="$1" __prompt="$2" __def="${3:-}" __ans=""
	if [[ -n "$__def" ]]; then __prompt="$__prompt [$__def]"; fi
	if [[ -r /dev/tty ]]; then
		read -r -p "$__prompt: " __ans </dev/tty || true
	fi
	printf -v "$__var" '%s' "${__ans:-$__def}"
}

ask_secret() { # ask_secret <var> <prompt>
	local __var="$1" __ans=""
	if [[ -r /dev/tty ]]; then
		read -r -s -p "$2: " __ans </dev/tty || true
		echo >&2
	fi
	printf -v "$__var" '%s' "$__ans"
}

download() { # download <url> <dest> [sha256]
	local url="$1" dest="$2" sum="${3:-}"
	curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 \
		--retry 3 --output "$dest" "$url" || die "download failed: $url"
	if [[ -n "$sum" ]]; then
		[[ "$(sha256sum "$dest" | awk '{print $1}')" == "$sum" ]] || die "checksum mismatch: $url"
	fi
}

public_ipv4() { # public_ipv4 [source-private-ip] — public IP seen from outside
	local probe ip src=()
	[[ -n "${1:-}" ]] && src=(--interface "$1")
	for probe in https://api.ipify.org https://icanhazip.com https://ifconfig.co/ip; do
		ip="$(curl --fail --silent --ipv4 "${src[@]}" --max-time 10 "$probe" 2>/dev/null | tr -d '[:space:]')" || continue
		if valid_ipv4 "$ip"; then
			printf '%s\n' "$ip"
			return 0
		fi
	done
	return 1
}

local_ipv4() {
	ip -4 route get 1.1.1.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p' | head -n1
}

default_iface() {
	ip -4 route get 1.1.1.1 2>/dev/null | sed -n 's/.* dev \([^ ]*\).*/\1/p' | head -n1
}

iface_prefix() { # iface_prefix <iface> — prefix length of its primary IPv4 address
	ip -4 -o addr show dev "$1" 2>/dev/null | awk '{split($4, a, "/"); print a[2]; exit}'
}

with_lock() { # with_lock <command...>
	exec 9>"$PS_LOCK"
	flock -n 9 || die "another proxy-stack operation is running"
	"$@"
}

journal() { # journal <event> <details...>
	install -d -m 0750 "$PS_LOG_DIR"
	printf '%s %s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "${*:2}" >>"$PS_LOG_DIR/events.log"
}

run_hooks() { # run_hooks <event> [args...]  — executables in hooks.d get the event and args
	local h
	[[ -d "$PS_HOOKS_DIR" ]] || return 0
	for h in "$PS_HOOKS_DIR"/*; do
		[[ -x "$h" && -f "$h" ]] || continue
		"$h" "$@" || warn "hook failed: $h"
	done
}
