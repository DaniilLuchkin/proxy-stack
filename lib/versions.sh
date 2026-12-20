# shellcheck shell=bash
# Pinned upstream versions and SHA-256 checksums of release archives.
# Update together: version, then checksums for every architecture.

MTG_VERSION=2.3.0
MTG_SHA256_amd64=11c038ea5eeebd5d49148048975c24f7b0c4fa4c1cf4f15a2410203e2da01812
MTG_SHA256_arm64=86e0fc6f50bfb453b7a6e8b91497c6661a7d64a3f607828e0e42f534d795ac5a

XRAY_VERSION=26.11.9
XRAY_SHA256_amd64=b651f7e1d9966ee2c1b1ee1bf8b52c72771824d3065dce96bbc8bcc19ed95f82
XRAY_SHA256_arm64=64ed6858982a7f5eb85d88b811089063bd4f17561f4c8f44e0f1dc8e6f6430be

CADDY_VERSION=2.11.9
CADDY_SHA256_amd64=5b8cb7faf8726a2028ad96a66e54e6e81e8f361bc6175e5d22bbd997cc5177fb
CADDY_SHA256_arm64=5e377cff994fc9362a6fcf695c53f226cfca3a3ef85bd3a3687cf252d6310165

# tproxy-server (official WEB proxy relay) is built from source at this commit.
# Its own deploy/install-mtproxy.sh builds the official MTProxy (x86_64 only).
TPROXY_REPO=https://github.com/telegramdesktop/tproxy-server.git
TPROXY_COMMIT=c8adb8b7c6b7fc46c12ae3acb68be9070c26a8e8

# Go toolchain for building tproxy-server (same pin as tproxy-server's installer).
GO_VERSION=1.26.5
GO_SHA256_amd64=5c2c3b16caefa1d968a94c1daca04a7ca301a496d9b086e17ad77bb81393f053

mtg_url() { echo "https://github.com/9seconds/mtg/releases/download/v${MTG_VERSION}/mtg-${MTG_VERSION}-linux-$1.tar.gz"; }
xray_url() {
	local a=64
	[[ "$1" == arm64 ]] && a=arm64-v8a
	echo "https://github.com/XTLS/Xray-core/releases/download/v${XRAY_VERSION}/Xray-linux-${a}.zip"
}
caddy_url() { echo "https://github.com/caddyserver/caddy/releases/download/v${CADDY_VERSION}/caddy_${CADDY_VERSION}_linux_$1.tar.gz"; }
go_url() { echo "https://go.dev/dl/go${GO_VERSION}.linux-$1.tar.gz"; }
