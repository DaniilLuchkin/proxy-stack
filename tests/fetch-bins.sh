#!/usr/bin/env bash
# Download the pinned caddy, mtg and xray (checksums from lib/versions.sh) into $1.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/common.sh
source "$root/lib/common.sh"
# shellcheck source=../lib/versions.sh
source "$root/lib/versions.sh"
dest="${1:?usage: fetch-bins.sh DIR}"
a="$(arch)"
mkdir -p "$dest"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
s="CADDY_SHA256_$a"; download "$(caddy_url "$a")" "$tmp/caddy.tgz" "${!s}"
tar -C "$dest" -xzf "$tmp/caddy.tgz" caddy
s="MTG_SHA256_$a"; download "$(mtg_url "$a")" "$tmp/mtg.tgz" "${!s}"
tar -C "$tmp" -xzf "$tmp/mtg.tgz" && cp "$tmp"/mtg-*/mtg "$dest/"
s="XRAY_SHA256_$a"; download "$(xray_url "$a")" "$tmp/xray.zip" "${!s}"
unzip -q -o "$tmp/xray.zip" xray geoip.dat geosite.dat -d "$dest"
ls -l "$dest"
