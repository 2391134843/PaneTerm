#!/bin/bash
# Usage: ./package-dmg.sh /path/to/PaneTerm.app /path/to/PaneTerm.dmg
set -euo pipefail

if [[ $# -ne 2 || ! -d "$1/Contents" || "$2" != *.dmg ]]; then
    echo "Usage: $0 PaneTerm.app OUTPUT.dmg" >&2
    exit 2
fi
app="${1%/}"
output="$2"
if [[ -e "$output" || -L "$output" ]]; then
    echo "Output already exists: $output" >&2
    exit 1
fi
codesign --verify --deep --strict "$app"
mkdir -p "$(dirname "$output")"
stage=$(mktemp -d "${TMPDIR:-/tmp}/paneterm-dmg.XXXXXXXX")
mountpoint="$stage/volume"
mounted=false
cleanup() {
    if [[ "$mounted" == true ]]; then
        hdiutil detach "$mountpoint" >/dev/null || {
            echo "Unmount $mountpoint before removing $stage" >&2
            return
        }
    fi
    rm -rf "$stage"
}
trap cleanup EXIT

mkdir "$stage/root" "$mountpoint"
ditto "$app" "$stage/root/PaneTerm.app"
ln -s /Applications "$stage/root/Applications"
hdiutil create -format UDZO -fs HFS+ -volname '栖窗 PaneTerm' \
    -srcfolder "$stage/root" "$stage/installer.dmg"
hdiutil verify "$stage/installer.dmg"
hdiutil attach -readonly -nobrowse -mountpoint "$mountpoint" "$stage/installer.dmg"
mounted=true

[[ -L "$mountpoint/Applications" && "$(readlink "$mountpoint/Applications")" == /Applications ]]
mountedApp="$mountpoint/PaneTerm.app"
info="$mountedApp/Contents/Info.plist"
name=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$info")
cmp "$app/Contents/Info.plist" "$info"
codesign --verify --deep --strict "$mountedApp"
ditto "$mountedApp" "$stage/installed/PaneTerm.app"
codesign --verify --deep --strict --verbose=1 "$stage/installed/PaneTerm.app"
cmp "$app/Contents/MacOS/$name" "$stage/installed/PaneTerm.app/Contents/MacOS/$name"
echo "Version $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$info")"
echo "Minimum macOS $(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$info")"
echo "Architecture $(lipo -archs "$mountedApp/Contents/MacOS/$name")"
hdiutil detach "$mountpoint"
mounted=false
mv "$stage/installer.dmg" "$output"
shasum -a 256 "$output"
