#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
Scripts/build-app.sh

stage=$(mktemp -d "$PWD/dist/.release.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
Scripts/sparkle-sdk.sh "$stage/sdk"
bin="$stage/sdk/bin"
info=dist/RouteMenu.app/Contents/Info.plist
account=$(plutil -extract CFBundleIdentifier raw "$info")
public_key=$("$bin/generate_keys" --account "$account" -p)
[[ $public_key == "$(plutil -extract SUPublicEDKey raw "$info")" ]] || { echo "Signing key mismatch" >&2; exit 1; }
version=$(plutil -extract CFBundleShortVersionString raw "$info")
build=$(plutil -extract CFBundleVersion raw "$info")
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && $build =~ ^[0-9]+$ ]]
assets="$stage/assets"
mkdir "$assets"
archive="RouteMenu-$version-arm64.zip"
prefix="https://github.com/kettarry/route-menu/releases/download/v$version/"
ditto -c -k --sequesterRsrc --keepParent dist/RouteMenu.app "$assets/$archive"
feed="$assets/appcast.xml"
"$bin/generate_appcast" --account "$account" --maximum-deltas 0 --download-url-prefix "$prefix" -o "$feed" "$assets"
"$bin/sign_update" --account "$account" --verify "$feed"
signature=$(xmllint --xpath 'string(/rss/channel/item/enclosure/@*[local-name()="edSignature"])' "$feed")
[[ $(xmllint --xpath 'string(/rss/channel/item/enclosure/@url)' "$feed") == "$prefix$archive" ]]
[[ $(xmllint --xpath 'string(/rss/channel/item/*[local-name()="version"])' "$feed") == "$build" ]]
[[ $(xmllint --xpath 'string(/rss/channel/item/*[local-name()="hardwareRequirements"])' "$feed") == arm64 ]] || {
    echo "Expected arm64 hardware requirement in appcast.xml" >&2
    exit 1
}
"$bin/sign_update" --account "$account" --verify "$assets/$archive" "$signature"
mkdir -p dist/releases
xcrun swift Scripts/install-build.swift "$assets" "dist/releases/v$version"
echo "dist/releases/v$version"
