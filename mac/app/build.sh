#!/bin/bash
# Builds "Wi-Fi Screen Share.app" for Apple and Intel Macs. Run on a Mac with Xcode's tools.
set -euo pipefail
cd "$(dirname "$0")"
CORE="../../iphone"; SHARED=("$CORE"/StreamCore/*.swift "$CORE"/Broadcast/VideoPipeline.swift "$CORE"/Broadcast/SampleAudio.swift)
rm -rf build; mkdir build
APP="build/Wi-Fi Screen Share.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -parse-as-library -target "$arch-apple-macos14.0" App.swift Sharer.swift PhotoShow.swift PhotoRenderer.swift GooglePhotos.swift "${SHARED[@]}" -o "build/app-$arch" &
done
swiftc -O -swift-version 5 Tests/main.swift PhotoRenderer.swift "${SHARED[@]}" -o build/feed &
swiftc -O -swift-version 5 -parse-as-library Tests/google.swift GooglePhotos.swift -o build/google &
for job in $(jobs -p); do wait "$job"; done
lipo -create build/app-arm64 build/app-x86_64 -output "$APP/Contents/MacOS/WiFiScreenShare"
cp Info.plist "$APP/Contents/"; cp "$CORE/StreamCore/tv.html" "$APP/Contents/Resources/"
codesign --force -s - "$APP"; codesign --verify --deep --strict "$APP"
ditto -c -k --keepParent "$APP" build/WiFiScreenShare.zip
ls -lh build/WiFiScreenShare.zip
