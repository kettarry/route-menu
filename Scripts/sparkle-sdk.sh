#!/bin/bash
# Called from the project root. Extract the pinned release into an empty staging directory.
set -euo pipefail
version=2.10.1
sha256=1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27
destination=${1:?missing SDK staging directory}
mkdir "$destination"
archive="dist/sdk-cache/Sparkle-$version.tar.xz"
if [[ ! -f $archive ]]; then
    mkdir -p dist/sdk-cache
    curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 \
        "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-$version.tar.xz" -o "$destination/download"
    echo "$sha256  $destination/download" | shasum -a 256 -c - >&2
    mv "$destination/download" "$archive"
fi
echo "$sha256  $archive" | shasum -a 256 -c - >&2
tar -xf "$archive" -C "$destination" ./Sparkle.framework ./bin ./LICENSE
