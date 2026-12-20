#!/bin/sh
# Build a local development bundle without installing or launching it.
set -eu
cd "$(dirname "$0")/.."
sh scripts/check-barkit.sh
build_product() {
    swift build --disable-automatic-resolution --product "$1"
}
build_product Ripcord
bin=$(swift build --disable-automatic-resolution --show-bin-path)
app="build/Ripcord.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
cp "Resources/Info.plist" "$contents/Info.plist"
cp "$bin/Ripcord" "$contents/MacOS/Ripcord"
printf 'Built %s\n' "$app"
