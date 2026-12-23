#!/bin/bash
# Runs the app in an iPhone simulator, gives it photos the way the share sheet does, and watches a simulated TV.
set -euo pipefail
cd "$(dirname "$0")/.."
ID=com.dchen.screentotv; ID=$(sed -n 's/^APP_ID = //p' Config.xcconfig)
PHONE=$(xcrun simctl list devices available -j | python3 -c 'import json,sys; print([d["udid"] for r,v in sorted(json.load(sys.stdin)["devices"].items()) if "iOS" in r for d in v if "iPhone" in d["name"]][-1])')
xcrun simctl boot "$PHONE" & 
xcodebuild -project ScreenToTV.xcodeproj -scheme ScreenToTV -destination "id=$PHONE" -derivedDataPath build-sim \
  CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= CODE_SIGN_STYLE=Manual build > sim.log 2>&1 || { grep -E 'error' sim.log || tail -30 sim.log; exit 1; }
wait; xcrun simctl bootstatus "$PHONE" >/dev/null
xcrun simctl install "$PHONE" build-sim/Build/Products/Debug-iphonesimulator/ScreenToTV.app
BOX=$(xcrun simctl get_app_container "$PHONE" "$ID" groups | awk '{print $2}'); test -d "$BOX"
mkdir -p "$BOX/Library/Preferences" "$BOX/photos/arrived"
plutil -create binary1 "$BOX/Library/Preferences/group.$ID.plist" && plutil -insert code -string 4821 "$BOX/Library/Preferences/group.$ID.plist"
node Tests/simulator.js make "$BOX/photos/arrived/0000.png" '#c00000'
xcrun simctl launch "$PHONE" "$ID"
node Tests/simulator.js watch A & WATCH=$!
wait $WATCH
xcrun simctl io "$PHONE" screenshot phone.png >/dev/null && sips -Z 900 -s format jpeg -s formatOptions 45 phone.png --out phone.jpg >/dev/null && echo "SHOT $(base64 -i phone.jpg | tr -d '\n')"
# A second batch arrives while the app is open, as when coming back from Google Photos.
mkdir -p "$BOX/photos/next" && node Tests/simulator.js make "$BOX/photos/next/0000.png" '#0000c0' && mv "$BOX/photos/next" "$BOX/photos/arrived"
node Tests/simulator.js watch C
test ! -e "$BOX/photos" && echo "shared folder emptied"
