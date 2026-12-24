#!/bin/bash
# Builds Castaway and puts it on a connected iPhone. Run on a Mac with Xcode, signed in to an Apple account
# (Xcode > Settings > Accounts). With a free account, run it again every 7 days.
#   iphone/install.sh          build and install
#   iphone/install.sh check    only see whether it compiles, without an account or an iPhone
# Add "safari" to either for the version with only the Safari extension, which needs no app group.
set -euo pipefail
cd "$(dirname "$0")"
TO=generic/platform=iOS
NAME=ScreenToTV; case " $* " in *" safari "*) NAME=Castaway;; esac
APP=build/Build/Products/Release-iphoneos/$NAME.app
build() { xcodebuild -project ScreenToTV.xcodeproj -scheme "$NAME" -configuration Release -destination "$TO" -derivedDataPath build "$@" build > build.log 2>&1 \
  || { grep -E 'error:' build.log | sort -u || tail -40 build.log; echo "FAILED. Full log: $PWD/build.log"; exit 1; }; }
if [ "${1:-}" = check ]; then
  build CODE_SIGNING_ALLOWED=NO; grep -E 'warning:' build.log | sort -u | head -30 || true
  for f in manifest.json worker.js page.js status.html status.js background.js read.js watch.js player.js icons/48.png; do test -f "$APP/PlugIns/SafariLink.appex/$f" || { echo "FAILED: $f is not in the Safari extension."; exit 1; }; done
  if [ "$NAME" = Castaway ]; then
    test "$(ls "$APP/PlugIns")" = SafariLink.appex && test -z "$(plutil -extract AppGroup raw "$APP/Info.plist")" && test -f "$APP/tv.html" && test -f "$APP/Assets.car"
    echo "PASSED: it compiles, with only the Safari extension inside and no app group."; exit 0
  fi
  for part in "" PlugIns/Broadcast.appex/ PlugIns/Share.appex/; do plutil -extract AppGroup raw "$APP/${part}Info.plist"; done
  test -f "$APP/PlugIns/Broadcast.appex/tv.html" && test -f "$APP/tv.html" && test -f "$APP/Assets.car"
  echo "PASSED: it compiles, and all three extensions are inside."; exit 0
fi
TEAM=${TEAM:-$(defaults read com.apple.dt.Xcode 2>/dev/null | sed -nE 's/^ *teamID = "?([A-Z0-9]{10})"?;.*/\1/p' | sort -u | head -1)}
[ -n "$TEAM" ] || { echo "No Apple account found. In Xcode, open Settings > Accounts and sign in, then run this again."; exit 1; }
LIST=$(mktemp); xcrun devicectl list devices --json-output "$LIST" >/dev/null
# An iPhone has two names: one for installing, and its UDID, for which Apple makes the permission to run the app.
FOUND=$(python3 -c 'import json,sys
for d in json.load(open(sys.argv[1]))["result"]["devices"]:
    h = d.get("hardwareProperties", {})
    if h.get("platform") != "iOS" or h.get("reality") == "simulated" or d.get("connectionProperties", {}).get("pairingState") != "paired": continue
    if sys.argv[2] in ("", d["identifier"], h.get("udid")): print(d["identifier"], h.get("udid", "")); break' "$LIST" "${PHONE:-}")
read -r PHONE UDID <<< "$FOUND" || true
[ -n "$PHONE" ] || { echo "No iPhone found. Plug it in, unlock it and tap Trust."; exit 1; }
[ -n "$UDID" ] || { echo "Xcode does not know this iPhone well enough yet. Unlock it, keep it near the Mac, and run this again."; exit 1; }
TO="id=$UDID" # a build for no iPhone in particular would not register a new one with Apple
echo "Building for team $TEAM"
build -allowProvisioningUpdates -allowProvisioningDeviceRegistration DEVELOPMENT_TEAM="$TEAM"
xcrun devicectl device install app --device "$PHONE" "$APP"
echo "Installed. The first time, allow it on the iPhone: Settings > General > VPN & Device Management."
