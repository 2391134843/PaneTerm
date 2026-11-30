#!/bin/bash
set -euo pipefail
library_dir=$(cd "$(dirname "$0")" && pwd)
build_dir=${1:?Pass a build directory}
mkdir -p "$build_dir"
arch=${ARCH:-$(uname -m)}
deployment=${MACOSX_DEPLOYMENT_TARGET:-13.0}
sources=()
while IFS= read -r -d '' source; do
    sources+=("$source")
done < <(find "$library_dir/Vendor/Sources/SwiftTerm" \( -name 'iOS' -o -name '*.docc' \) -prune -o -type f -name '*.swift' -print0)
xcrun swiftc -file-prefix-map "$library_dir=PaneTerm/Terminal" -file-compilation-dir . -swift-version 5 -target "$arch-apple-macosx$deployment" -Osize -whole-module-optimization -parse-as-library -emit-library -static -emit-module -module-name SwiftTerm -emit-module-path "$build_dir/SwiftTerm.swiftmodule" -module-cache-path "$build_dir/cache" -o "$build_dir/libSwiftTerm.a" "$library_dir/BuildInfo.swift" "${sources[@]}"
