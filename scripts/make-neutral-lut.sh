#!/usr/bin/env bash
# Writes the LUT that ships with the app. Run it again after a change to the normal view. A Linux test compares them.
set -euo pipefail
cd "$(dirname "$0")/.."
out=App/Resources/LUTs/neutral709.cube
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$(dirname "$out")"
find Packages/CamCore/Sources -name '*.swift' -print0 \
  | xargs -0 swiftc -O -swift-version 6 -o "$work/make" scripts/make-neutral-lut/main.swift
"$work/make" "$out"
echo "Wrote $out"
