#!/usr/bin/env bash
#
# Rebuilds Silica/Resources/mermaid-sequence.min.js, which draws the sequence diagrams
# in the Markdown preview, and the licenses that go with it. Needs Node.js.
#
#   scripts/mermaid/build.sh
#
# Mermaid doesn't publish a file with only its sequence diagrams, so this bundles one
# from its packages: about a quarter of the size of all of Mermaid. The versions and
# checksums are pinned in package-lock.json. To move to another version, change it in
# package.json, run `npm install --package-lock-only` in this folder, then this script,
# and run the tests.

set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
RESOURCES=$(cd "$HERE/../../Silica/Resources" && pwd)

# Installed outside the repository, so no node_modules is left in it.
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
cp "$HERE"/{entry.js,package.json,package-lock.json} "$WORK"
cd "$WORK"
npm ci --ignore-scripts --no-audit --no-fund

VERSION=$(node -p 'require("./package-lock.json").packages["node_modules/@mermaid-js/mermaid-base"].version')
# Safari 18 is the JavaScriptCore of macOS 15, the oldest Silica runs on.
npx esbuild entry.js --bundle --minify --format=iife --target=safari18 --legal-comments=none \
  --banner:js="/* Mermaid $VERSION (sequence diagrams only), MIT License. Built by scripts/mermaid/build.sh. */" \
  --outfile="$RESOURCES/mermaid-sequence.min.js"

cp node_modules/@mermaid-js/mermaid-base/LICENSE "$RESOURCES/Licenses/mermaid-LICENSE.txt"
cp node_modules/@mermaid-js/core/THIRD_PARTY_NOTICES "$RESOURCES/Licenses/mermaid-THIRD-PARTY-NOTICES.txt"
chmod 644 "$RESOURCES/mermaid-sequence.min.js" "$RESOURCES"/Licenses/mermaid-*.txt
