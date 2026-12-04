#!/bin/bash
# Builds a universal (Apple silicon + Intel) release and publishes it on GitHub.
#   scripts/release.sh            # uses the version in Sources/walle/main.swift
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=$(grep -m1 'let version' Sources/walle/main.swift | sed 's/.*"\(.*\)".*/\1/')
OUT=.build/dist/walle
rm -rf .build/dist && mkdir -p "$OUT"

APP=$(UNIVERSAL=1 scripts/bundle-app.sh "$OUT/walle.app")
cp "$APP/Contents/Resources/walle" "$OUT/walle"
cp skills/walle/SKILL.md "$OUT/SKILL.md"
codesign --force --sign - "$OUT/walle" >/dev/null 2>&1 || true
tar -C .build/dist -czf .build/dist/walle-macos.tar.gz walle
shasum -a 256 .build/dist/walle-macos.tar.gz | tee .build/dist/walle-macos.tar.gz.sha256

[[ "${DRY:-}" == 1 ]] && exit 0
gh release create "v$VERSION" .build/dist/walle-macos.tar.gz .build/dist/walle-macos.tar.gz.sha256 \
  --title "walle $VERSION" --notes "Install: curl -fsSL https://raw.githubusercontent.com/sidharthrajaram/walle/main/install.sh | bash"
