#!/bin/bash
# Needs node with Playwright. Shows no windows, and uses its own port, so a Castaway in use on this Mac is left alone.
# Runs the app in an iPhone simulator, hands it photos the way the Safari extension does, and watches a simulated TV.
set -euo pipefail
cd "$(dirname "$0")/.."
ID=$(sed -n 's/^APP_ID = //p' Config.xcconfig)
export SIMCTL_CHILD_CASTAWAY_PORT=8095 SIMCTL_CHILD_CASTAWAY_CODE=4821
KIND=$(xcrun simctl list devicetypes | grep -oE 'com\.apple\.CoreSimulator\.SimDeviceType\.iPhone-[0-9]+-Pro\)' | sed -n 1p | tr -d ')') # newest first
PHONE=$(xcrun simctl create "Castaway Test" "$KIND") || { echo "FAILED: no iPhone simulator is installed in Xcode."; exit 1; }
trap 'xcrun simctl shutdown "$PHONE" 2>/dev/null || true; xcrun simctl delete "$PHONE"' EXIT
xcrun simctl boot "$PHONE" &
xcodebuild -project ScreenToTV.xcodeproj -scheme Castaway -destination "id=$PHONE" -derivedDataPath build-sim \
  CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= CODE_SIGN_STYLE=Manual build > sim.log 2>&1 || { grep -E 'error' sim.log || tail -30 sim.log; exit 1; }
wait; xcrun simctl bootstatus "$PHONE" >/dev/null
xcrun simctl install "$PHONE" build-sim/Build/Products/Debug-iphonesimulator/Castaway.app
xcrun simctl launch "$PHONE" "$ID"; sleep 5
xcrun simctl io "$PHONE" screenshot build-sim/home.png >/dev/null
hand() { curl -sf -m 10 -X POST -H 'Origin: null' -H "X-Seq: $(date +%s)000" --data-binary "@$1" 'http://127.0.0.1:47813/photo?step=2'; echo; }
node Tests/simulator.js make build-sim/red.png '#c00000'; node Tests/simulator.js make build-sim/blue.png '#0000c0'
# Safari is in front, first for a moment and then for two minutes.
xcrun simctl openurl "$PHONE" https://example.com; sleep 6
hand build-sim/red.png; node Tests/simulator.js watch A
sleep 120; hand build-sim/blue.png; node Tests/simulator.js watch C
xcrun simctl terminate "$PHONE" "$ID"; rm -rf build-sim/photos; mkdir build-sim/photos; node Tests/simulator.js photos build-sim/photos
SIMCTL_CHILD_CASTAWAY_SWIPE="$PWD/build-sim/photos" xcrun simctl launch "$PHONE" "$ID"
SWIPED=0; node Tests/simulator.js swipe "$PHONE" || SWIPED=1
xcrun simctl io "$PHONE" screenshot build-sim/swiped.png >/dev/null
echo "Notes the app took:"; cat "$(xcrun simctl get_app_container "$PHONE" "$ID" data)/Documents/notes.txt"
[ $SWIPED = 0 ] || { echo "FAILED: swiping"; exit 1; }
echo "PASSED. Picture of the app: $PWD/build-sim/home.png"
