#!/bin/bash
# Erzeugt FotoSync.xcodeproj aus project.yml mit einer festen, geprüften XcodeGen-Version.
# Ersetzt "brew install xcodegen" auf GitHub: Homebrew blieb dort bis zum Zeitlimit hängen.
set -euo pipefail

VERSION=2.44.1
SHA256=a2e905fb68446e9bb4008cdfe2e13e3f176d0cbcca828b71770f8e53fca91b73
DIR=$(mktemp -d)

curl --fail --silent --show-error --location --retry 5 --retry-all-errors --connect-timeout 20 --max-time 120 \
  --output "$DIR/xcodegen.zip" \
  "https://github.com/yonaskolb/XcodeGen/releases/download/$VERSION/xcodegen.zip"
echo "$SHA256  $DIR/xcodegen.zip" | shasum -a 256 --check
unzip -q "$DIR/xcodegen.zip" -d "$DIR"
"$DIR/xcodegen/bin/xcodegen"
