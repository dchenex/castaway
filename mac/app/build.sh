#!/bin/bash
# Builds "Castaway.app" for Apple and Intel Macs. Run on a Mac with Xcode's tools.
# BUILD is the number the app compares when it looks for updates; GitHub counts it up.
set -euo pipefail
cd "$(dirname "$0")"
CORE="../../iphone"; SHARED=("$CORE"/StreamCore/*.swift "$CORE"/Video/VideoPipeline.swift "$CORE"/Broadcast/SampleAudio.swift)
rm -rf build; mkdir build
version() { plutil -extract version raw "../extension/$1.json"; }
[ "$(version manifest)" = "$(version manifest-firefox)" ] || { echo "The two extension manifests need the same version."; exit 1; }
APP="build/Castaway.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -parse-as-library -target "$arch-apple-macos14.0" App.swift Sharer.swift FilmPlayer.swift PhotoFollower.swift PhotoLink.swift TVs.swift Updater.swift "$CORE"/Video/PhotoRenderer.swift "${SHARED[@]}" -o "build/app-$arch" &
done
swiftc -O -swift-version 5 Tests/main.swift "$CORE"/Video/PhotoRenderer.swift "${SHARED[@]}" -o build/feed &
swiftc -swift-version 5 TVs.swift Tests/tvs/main.swift -o build/tvs &
for job in $(jobs -p); do wait "$job"; done
lipo -create build/app-arm64 build/app-x86_64 -output "$APP/Contents/MacOS/WiFiScreenShare"
cp Info.plist "$APP/Contents/"; plutil -replace CFBundleVersion -string "${BUILD:-0}" "$APP/Contents/Info.plist"
cp icon.icns "$CORE/StreamCore/tv.html" "$APP/Contents/Resources/"; mkdir "$APP/Contents/Resources/extension"
cp -R ../extension/{manifest.json,background.js,read.js,watch.js,icons} "$APP/Contents/Resources/extension/"
mkdir build/firefox; cp -R ../extension/{background.js,read.js,watch.js,icons} build/firefox/; cp ../extension/manifest-firefox.json build/firefox/manifest.json
(cd build/firefox && zip -qrX "../photos.xpi" manifest.json background.js read.js watch.js icons); cp build/photos.xpi "$APP/Contents/Resources/"
# The app for Android TVs and projectors, which they download from this one at /app. It is kept built
# in the repository, so that building for the Mac needs no Android tools.
cp ../../projector/Castaway.apk "$APP/Contents/Resources/projector.apk"
# macOS ties the screen recording permission to this rule. The usual one for an app without a paid
# certificate changes with every build, which would make macOS ask again after every update.
codesign --force -s - -r='designated => identifier "com.example.wifiscreenshare"' "$APP"
codesign --verify --deep --strict "$APP"
ditto -c -k --keepParent "$APP" build/WiFiScreenShare.zip
ls -lh build/WiFiScreenShare.zip
