# shellcheck shell=bash
# Separate public IP for the VPN project (server side).
# The secondary private IP (created in Oracle by tools/oci-vpn-ip) is not brought
# up by Oracle's Ubuntu image: proxy-stack-vpn-ip.service adds it at boot, and
# ip-sync (every minute) re-adds it if the network stack dropped it.

PS_VPN_IP_ENV="$PS_ETC/vpn-ip.env"

vpnip_ensure() { # make sure VPN_BIND_IP is configured on the interface
	[[ -n "${VPN_BIND_IP:-}" ]] || return 0
	[[ -f "$PS_VPN_IP_ENV" ]] || return 0
	ip -4 -o addr show | grep -q " inet ${VPN_BIND_IP}/" && return 0
	warn "VPN private IP $VPN_BIND_IP was missing; adding it again"
	systemctl restart proxy-stack-vpn-ip.service
}

vpnip_enable() { # vpnip_enable <private-ip>
	local addr="${1:-}" iface prefix pub
	valid_ipv4 "$addr" || die "usage: proxyctl vpn-ip enable <secondary-private-ip>  (printed by tools/oci-vpn-ip)"
	is_true "${ENABLE_VPN:-}" || die "the VPN project is not installed"
	iface="$(default_iface)"
	prefix="$(iface_prefix "$iface")"
	[[ -n "$iface" && -n "$prefix" ]] || die "cannot determine the network interface"
	[[ "$addr" != "$(local_ipv4)" ]] || die "$addr is the primary private IP; give the secondary one"

	printf 'IFACE=%s\nADDR=%s/%s\n' "$iface" "$addr" "$prefix" >"$PS_VPN_IP_ENV"
	chmod 0644 "$PS_VPN_IP_ENV"
	install -m 0644 "$PS_ROOT/systemd/proxy-stack-vpn-ip.service" /etc/systemd/system/
	install -d /etc/systemd/system/haproxy.service.d
	printf '[Unit]\nWants=proxy-stack-vpn-ip.service\nAfter=proxy-stack-vpn-ip.service\n' \
		>/etc/systemd/system/haproxy.service.d/proxy-stack-vpn-ip.conf
	# HAProxy may start before the address appears (e.g. after a network restart).
	echo 'net.ipv4.ip_nonlocal_bind = 1' >/etc/sysctl.d/90-proxy-stack-vpn-ip.conf
	sysctl -q -w net.ipv4.ip_nonlocal_bind=1
	systemctl daemon-reload
	systemctl enable -q proxy-stack-vpn-ip.service
	systemctl restart proxy-stack-vpn-ip.service
	ip -4 -o addr show | grep -q " inet ${addr}/" || die "could not add $addr to $iface"

	pub="$(public_ipv4 "$addr")" ||
		die "no internet through $addr: is a public IP attached to it in Oracle (tools/oci-vpn-ip)?"
	[[ "$pub" != "${PUBLIC_IP:-}" ]] || die "$addr goes out through the proxy's public IP; check tools/oci-vpn-ip"
	cfg_set VPN_BIND_IP "$addr"
	state_set VPN_PUBLIC_IP "$pub"
	info "VPN: private $addr, public $pub"

	dns_point_all
	apply_all
	dns_wait_all || true
	after_rotation "vpn-ip-enabled" "public=$pub"
}

vpnip_disable() {
	[[ -n "${VPN_BIND_IP:-}" ]] || {
		info "separate VPN IP is not enabled"
		return 0
	}
	cfg_set VPN_BIND_IP ""
	state_set VPN_PUBLIC_IP ""
	systemctl disable -q --now proxy-stack-vpn-ip.service 2>/dev/null || true
	rm -f /etc/systemd/system/proxy-stack-vpn-ip.service \
		/etc/systemd/system/haproxy.service.d/proxy-stack-vpn-ip.conf "$PS_VPN_IP_ENV"
	systemctl daemon-reload
	dns_point_all
	apply_all
	dns_wait_all || true
	after_rotation "vpn-ip-disabled" "public=${PUBLIC_IP:-}"
	info "the private and public IP stay in Oracle; release them there if no longer needed"
}
