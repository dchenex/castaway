#!/bin/bash
# Needs node with Playwright. Shows no windows, and uses its own port, so a Castaway in use on this Mac is left alone.
# Runs the app in an iPhone simulator, gives it photos the way the share sheet does, and watches a simulated TV.
set -euo pipefail
cd "$(dirname "$0")/.."
ID=$(sed -n 's/^APP_ID = //p' Config.xcconfig)
export SIMCTL_CHILD_CASTAWAY_PORT=8095
KIND=$(xcrun simctl list devicetypes | grep -oE 'com\.apple\.CoreSimulator\.SimDeviceType\.iPhone-[0-9]+-Pro ' | tail -1 | tr -d ' ')
PHONE=$(xcrun simctl create "Castaway Test" "$KIND") || { echo "FAILED: no iPhone simulator is installed in Xcode."; exit 1; }
trap 'xcrun simctl shutdown "$PHONE" 2>/dev/null || true; xcrun simctl delete "$PHONE"' EXIT
xcrun simctl boot "$PHONE" &
xcodebuild -project ScreenToTV.xcodeproj -scheme ScreenToTV -destination "id=$PHONE" -derivedDataPath build-sim \
  CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= CODE_SIGN_STYLE=Manual build > sim.log 2>&1 || { grep -E 'error' sim.log || tail -30 sim.log; exit 1; }
wait; xcrun simctl bootstatus "$PHONE" >/dev/null
xcrun simctl install "$PHONE" build-sim/Build/Products/Debug-iphonesimulator/ScreenToTV.app
BOX=$(xcrun simctl get_app_container "$PHONE" "$ID" groups | awk '{print $2}'); echo "group: $BOX"; test -d "$BOX"
mkdir -p "$BOX/Library/Preferences" "$BOX/photos/arrived"
plutil -create binary1 "$BOX/Library/Preferences/group.$ID.plist" && plutil -insert code -string 4821 "$BOX/Library/Preferences/group.$ID.plist"
node Tests/simulator.js make "$BOX/photos/arrived/0000.png" '#c00000'
xcrun simctl launch "$PHONE" "$ID"
node Tests/simulator.js watch A & WATCH=$!
wait $WATCH
xcrun simctl io "$PHONE" screenshot build-sim/photo.png >/dev/null
# A second batch arrives while the app is open, as when coming back from Google Photos.
mkdir -p "$BOX/photos/next" && node Tests/simulator.js make "$BOX/photos/next/0000.png" '#0000c0' && mv "$BOX/photos/next" "$BOX/photos/arrived"
node Tests/simulator.js watch C
test ! -e "$BOX/photos" && echo "shared folder emptied"
# Without photos, the first screen. Then one more start, to see that the port is free again.
xcrun simctl terminate "$PHONE" "$ID"; xcrun simctl launch "$PHONE" "$ID"; sleep 4
xcrun simctl io "$PHONE" screenshot build-sim/home.png >/dev/null
test "$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8095/4821)" = 200 && echo "PASSED. Pictures of the app: $PWD/build-sim/photo.png and home.png"
