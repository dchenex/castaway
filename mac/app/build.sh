#!/bin/bash
# Builds "Wi-Fi Screen Share.app" for Apple and Intel Macs. Run on a Mac with Xcode's tools.
set -euo pipefail
cd "$(dirname "$0")"
NODE=v24.12.0
rm -rf build; mkdir build
APP="build/Wi-Fi Screen Share.app"; RES="$APP/Contents/Resources"
mkdir -p "$APP/Contents/MacOS" "$RES"
curl -sSfL "https://nodejs.org/dist/$NODE/SHASUMS256.txt" -o build/sums
for arch in arm64 x64; do
  file="node-$NODE-darwin-$arch.tar.gz"
  curl -sSfL "https://nodejs.org/dist/$NODE/$file" -o "build/$file"
  (cd build && grep " $file\$" sums | shasum -a 256 -c - && tar xzf "$file" "node-$NODE-darwin-$arch/bin/node" "node-$NODE-darwin-$arch/LICENSE")
done
lipo -create build/node-*/bin/node -output "$RES/node"
cp "build/node-$NODE-darwin-arm64/LICENSE" "$RES/node-LICENSE.txt"
for arch in arm64 x86_64; do swiftc -O -target "$arch-apple-macos13.5" main.swift -o "build/app-$arch"; done
lipo -create build/app-* -output "$APP/Contents/MacOS/WiFiScreenShare"
cp Info.plist "$APP/Contents/"; cp ../server.js "$RES/"; cp -R ../public "$RES/"
codesign --force -s - "$RES/node"; codesign --force -s - "$APP"
codesign --verify --deep --strict "$APP"
ditto -c -k --keepParent "$APP" build/WiFiScreenShare.zip
ls -lh build/WiFiScreenShare.zip
