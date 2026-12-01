#!/bin/zsh
# Regenerates docs/demo.gif and docs/settings.png from the real views.
set -e
cd "$(dirname "$0")/.."
OUT=$(mktemp -d)
swiftc -D RENDER -swift-version 5 -target arm64-apple-macos14 -o "$OUT/render" main.swift tools/render.swift
"$OUT/render" --render "$PWD/docs"
