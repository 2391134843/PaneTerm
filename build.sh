#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")" && pwd)"
out="${1:-$root/build}"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
stage="$(mktemp -d "${TMPDIR:-/tmp}/paneterm-build.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT

bundle="$stage/PaneTerm.app/Contents"
mkdir -p "$bundle/MacOS" "$bundle/Resources" "$stage/lib"
"$root/Terminal/build-library.sh" "$stage/lib"
xcrun swiftc -swift-version 5 -Osize -whole-module-optimization \
    -file-prefix-map "$root=PaneTerm" -file-compilation-dir . \
    -target "$(uname -m)-apple-macosx13.0" -module-name PaneTerm \
    -module-cache-path "$stage/modules" -I "$stage/lib" -L "$stage/lib" -lSwiftTerm \
    -Xlinker -dead_strip "$root/App/main.swift" "$root"/UI/*.swift \
    "$root"/Control/*.swift "$root/Terminal/PaneTerminal.swift" -o "$bundle/MacOS/PaneTerm"
strip -x "$bundle/MacOS/PaneTerm"
cp "$root/Resources/Info.plist" "$bundle/Info.plist"
cp "$root/Resources/PaneTerm.icns" "$bundle/Resources/"
cp "$root/Terminal/Vendor/LICENSE" "$bundle/Resources/SwiftTerm-LICENSE.txt"
cp "$root/LICENSE" "$root/THIRD_PARTY_NOTICES.md" "$bundle/Resources/"
ditto "$root/Licenses" "$bundle/Resources/Licenses"
codesign --force --sign - "$stage/PaneTerm.app"
ditto "$stage/PaneTerm.app" "$out/PaneTerm.app"
codesign --verify --strict "$out/PaneTerm.app"
echo "$out/PaneTerm.app"
