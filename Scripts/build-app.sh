#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
mkdir -p dist
stage=$(mktemp -d "$PWD/dist/.route-menu.XXXXXXXX")
target="$PWD/dist/RouteMenu.app"
cleanup() {
    if [[ -d "$stage/previous.app" && ! -e "$target" ]]; then
        mv "$stage/previous.app" "$target" || return
    fi
    rm -rf "$stage"
}
trap cleanup EXIT
app="$stage/RouteMenu.app"
resources="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$resources"
sdk="$stage/sdk"
Scripts/sparkle-sdk.sh "$sdk"
mkdir "$app/Contents/Frameworks"
ditto "$sdk/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
install -m 644 "$sdk/LICENSE" "$resources/Sparkle-LICENSE"

for arch in arm64 x86_64; do
    triple="$arch-apple-macosx13.0"
    args=(-c release --triple "$triple")
    swift build "${args[@]}" --product RouteMenu -Xswiftc -DRELEASE_UPDATER \
        -Xswiftc -F -Xswiftc "$sdk" -Xlinker -F -Xlinker "$sdk" \
        -Xlinker -rpath -Xlinker @executable_path/../Frameworks
    bin_dir=$(swift build "${args[@]}" --show-bin-path)
    cp "$bin_dir/RouteMenu" "$stage/RouteMenu-$arch"
done
lipo -create "$stage/RouteMenu-arm64" "$stage/RouteMenu-x86_64" -output "$app/Contents/MacOS/RouteMenu"
# Remove the linker's local object paths before signing the distributed executable.
strip -S "$app/Contents/MacOS/RouteMenu"
install -m 644 Packaging/Info.plist "$app/Contents/Info.plist"
ditto "$bin_dir/RouteMenu_RouteMenu.bundle" "$resources/RouteMenu_RouteMenu.bundle"

iconset="$stage/RouteMenu.iconset"
mkdir "$iconset"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" Packaging/RouteMenuIcon.png \
        --out "$iconset/icon_${size}x${size}.png" >/dev/null
    double=$((2 * size))
    sips -z "$double" "$double" Packaging/RouteMenuIcon.png \
        --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns -o "$resources/RouteMenu.icns" "$iconset"
plutil -lint "$app/Contents/Info.plist" >/dev/null
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"

if [[ -e "$target" ]]; then
    identifier=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$target/Contents/Info.plist")
    [[ "$identifier" == io.gitlab.f0wk3s.routemenu ]] || { echo "Unexpected app in dist" >&2; exit 1; }
    mv "$target" "$stage/previous.app"
fi
mv "$app" "$target"
echo "$target"
