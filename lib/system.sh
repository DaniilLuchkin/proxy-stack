# shellcheck shell=bash
# Base system: packages, swap, sysctl, host firewall.

system_packages() {
	info "installing packages"
	export DEBIAN_FRONTEND=noninteractive
	apt-get update -q
	apt-get install -y -q --no-install-recommends \
		ca-certificates curl jq unzip openssl iproute2 nftables haproxy \
		bind9-dnsutils util-linux coreutils
}

# Swap for 1 GB machines (Oracle E2.1.Micro). Building tproxy-server and running
# Caddy + mtg + MTProxy + tproxy-server + Xray do not fit in 1 GB without it.
system_swap() {
	local size_mb="${SWAP_SIZE_MB:-}" mem_mb
	mem_mb="$(awk '/^MemTotal:/ {print int($2/1024)}' /proc/meminfo)"
	if [[ -z "$size_mb" ]]; then
		if ((mem_mb < 2048)); then size_mb=2048; else size_mb=0; fi
	fi
	if ((size_mb == 0)); then
		return 0
	fi
	if swapon --show=NAME --noheadings | grep -q .; then
		info "swap already present"
		return 0
	fi
	info "creating ${size_mb} MB swap file /swapfile"
	if ! fallocate -l "${size_mb}M" /swapfile 2>/dev/null; then
		dd if=/dev/zero of=/swapfile bs=1M count="$size_mb" status=none
	fi
	chmod 0600 /swapfile
	mkswap /swapfile >/dev/null
	swapon /swapfile
	grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' >>/etc/fstab
	cat >/etc/sysctl.d/90-proxy-stack-swap.conf <<-'EOF'
		vm.swappiness = 10
		vm.vfs_cache_pressure = 50
	EOF
	sysctl -q --system >/dev/null || true
}

system_sysctl() {
	cat >/etc/sysctl.d/90-proxy-stack-net.conf <<-'EOF'
		net.core.default_qdisc = fq
		net.ipv4.tcp_congestion_control = bbr
		net.ipv4.tcp_fastopen = 3
	EOF
	sysctl -q --system >/dev/null 2>&1 || true
}

# Ports that must be open from the internet right now.
public_ports() {
	local ports="80 443"
	is_true "${ENABLE_MTG:-}" && ports="$ports ${MTG_PORT:-443}"
	is_true "${ENABLE_VPN:-}" && ports="$ports ${VPN_PORT:-443}"
	tr ' ' '\n' <<<"$ports" | sort -un | tr '\n' ' '
}

# Oracle's Ubuntu images ship iptables rules that REJECT everything but SSH.
# Insert ACCEPT rules for our ports before that REJECT and persist them.
system_firewall() {
	local p ports
	ports="$(public_ports) ${PORT_POOL:-}"
	ports="$(tr ' ' '\n' <<<"$ports" | grep -E '^[0-9]+$' | sort -un | tr '\n' ' ')"

	if have iptables && iptables -S INPUT 2>/dev/null | grep -q -- '-j REJECT'; then
		info "opening ports in iptables: $ports"
		local pos
		for p in $ports; do
			iptables -C INPUT -p tcp --dport "$p" -m state --state NEW -j ACCEPT 2>/dev/null && continue
			pos="$(iptables -L INPUT --line-numbers -n | awk '$2 == "REJECT" {print $1; exit}')"
			iptables -I INPUT "${pos:-1}" -p tcp --dport "$p" -m state --state NEW -j ACCEPT
		done
		if have netfilter-persistent; then
			netfilter-persistent save >/dev/null 2>&1 || warn "netfilter-persistent save failed"
		elif [[ -d /etc/iptables ]]; then
			iptables-save >/etc/iptables/rules.v4
		fi
	fi
	if have ufw && ufw status 2>/dev/null | grep -q 'Status: active'; then
		for p in $ports; do ufw allow "$p/tcp" >/dev/null; done
	fi

	# Second boundary: internal loopback services are never reachable from outside.
	local internal
	internal="$(tr ' ' ',' <<<"$PS_INTERNAL_PORTS")"
	cat >"$PS_ETC/firewall.nft" <<-EOF
		table inet proxy_stack {
			chain input {
				type filter hook input priority -10; policy accept;
				iifname != "lo" tcp dport { $internal } drop
			}
		}
	EOF
	install -m 0644 "$PS_ROOT/systemd/proxy-stack-firewall.service" /etc/systemd/system/
	systemctl daemon-reload
	systemctl enable -q proxy-stack-firewall.service
	systemctl restart proxy-stack-firewall.service
}

system_users() {
	local u
	for u in "$@"; do
		id "$u" >/dev/null 2>&1 || useradd --system --home /nonexistent --shell /usr/sbin/nologin "$u"
	done
}
