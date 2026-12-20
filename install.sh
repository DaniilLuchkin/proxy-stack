#!/usr/bin/env bash
# One-command installer:
#   curl -fsSL https://raw.githubusercontent.com/<owner>/<repo>/main/install.sh | sudo bash
#   curl -fsSL .../install.sh | sudo bash -s -- --components all --domains "a.example b.example"
# Or from a clone:  sudo ./install.sh [options]   (options: see 'proxyctl help')
set -euo pipefail

REPO_URL="${PROXY_STACK_REPO:-https://github.com/DaniilLuchkin/proxy-stack.git}"
REPO_REF="${PROXY_STACK_REF:-main}"
DEST="${PROXY_STACK_DIR:-/opt/proxy-stack}"

if [[ "$(id -u)" -ne 0 ]]; then
	echo "error: run as root, e.g.: curl -fsSL <url>/install.sh | sudo bash" >&2
	exit 1
fi

self="${BASH_SOURCE[0]:-}"
if [[ -n "$self" && -f "$self" && -x "$(dirname "$self")/bin/proxyctl" ]]; then
	# Running from a checkout.
	root="$(cd "$(dirname "$self")" && pwd)"
	if [[ "$root" != "$DEST" ]]; then
		mkdir -p "$DEST"
		cp -a "$root/." "$DEST/"
	fi
else
	# Piped from curl: fetch the repository.
	export DEBIAN_FRONTEND=noninteractive
	command -v git >/dev/null || { apt-get update -q && apt-get install -y -q git ca-certificates; }
	if [[ -d "$DEST/.git" ]]; then
		git -C "$DEST" fetch -q origin "$REPO_REF"
		git -C "$DEST" checkout -q FETCH_HEAD
	else
		git clone -q --branch "$REPO_REF" "$REPO_URL" "$DEST"
	fi
fi

exec "$DEST/bin/proxyctl" install "$@"
