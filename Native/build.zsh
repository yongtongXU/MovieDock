#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
B="$PWD/.build/native"
mkdir -p "$B/cache"
args=(-swift-version 5 -target arm64-apple-macosx14.0 -module-cache-path "$B/cache" -file-prefix-map "$PWD=." -debug-prefix-map "$PWD=.")
if [[ ${1:-} == release ]]; then
  args+=(-O -whole-module-optimization)
else
  args+=(-j 4)
fi

# Always assemble a clean bundle. Never include the local NAS configuration or vendored tools.
stage="$(mktemp -d "$B/stage.XXXXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
app="$stage/MovieDock.app"
dest="$app/Contents"
mkdir -p "$dest/MacOS" "$dest/Helpers" "$dest/Resources"
xcrun swiftc $args Native/*.swift -o "$dest/MacOS/MovieDock"
xcrun swiftc $args Native/SSHChannel.swift Native/Askpass/main.swift -o "$dest/Helpers/MovieDockAskpass"
cp Native/MovieDock.icns Native/brands.json config.example.json receiver.py LICENSE "$dest/Resources/"
cp Native/Info.plist "$dest/"
codesign --force --sign - "$dest/Helpers/MovieDockAskpass"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
if [[ -e "$B/MovieDock.app" ]]; then
  mv "$B/MovieDock.app" "$stage/previous.app"
fi
mv "$app" "$B/MovieDock.app"
du -sh "$B/MovieDock.app"
