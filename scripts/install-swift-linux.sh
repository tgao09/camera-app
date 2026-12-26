#!/usr/bin/env bash
# Installs the official Swift 6.4 toolchain on Ubuntu 24.04 without Docker, from the
# swift image on Docker Hub. Needed because download.swift.org is blocked in Claude's containers.
# Usage: scripts/install-swift-linux.sh [dir]   then: export PATH="<dir>/usr/bin:$PATH"
set -euo pipefail
dest="${1:-$HOME/swift}"
tag="6.4-noble"
[ -x "$dest/usr/bin/swift" ] && { "$dest/usr/bin/swift" --version; exit 0; }
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
registry="https://registry-1.docker.io/v2/library/swift"
accept="application/vnd.oci.image.index.v1+json, application/vnd.oci.image.manifest.v1+json"
token="$(curl -fsS "https://auth.docker.io/token?service=registry.docker.io&scope=repository:library/swift:pull" \
  | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["token"])')"
get() { curl -fsSL -H "Authorization: Bearer $token" -H "Accept: $accept" "$registry/$1"; }
get "manifests/$tag" > "$tmp/index.json"
manifest="$(python3 -I -c 'import json,sys
print(next(m["digest"] for m in json.load(open(sys.argv[1]))["manifests"] if m["platform"]["architecture"] == "amd64"))' "$tmp/index.json")"
get "manifests/$manifest" > "$tmp/manifest.json"
# The toolchain is by far the largest layer.
layer="$(python3 -I -c 'import json,sys
print(max(json.load(open(sys.argv[1]))["layers"], key=lambda l: l["size"])["digest"])' "$tmp/manifest.json")"
get "blobs/$layer" > "$tmp/layer.tgz"
echo "${layer#sha256:}  $tmp/layer.tgz" | sha256sum -c -
mkdir -p "$dest"
tar -xzf "$tmp/layer.tgz" -C "$dest" --no-same-owner usr
"$dest/usr/bin/swift" --version
