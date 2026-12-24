#!/bin/bash
# Marks this build as a very old one, lets it update itself from GitHub, and checks that the newest
# release opened in its place. Needs GH_TOKEN. Skips when nothing has been released yet.
set -euo pipefail
cd "$(dirname "$0")/.."
pkill -x WiFiScreenShare || true
NEWEST=$(gh api "repos/$GITHUB_REPOSITORY/releases/latest" --jq .tag_name 2>/dev/null) || { echo "no release yet, nothing to update to"; exit 0; }
NAME=$(cd build && ls -d *.app); RULE='identifier "com.example.wifiscreenshare"'
KEY="$HOME/Library/Application Support/com.example.wifiscreenshare/github-key"
DIR=$(mktemp -d); APP="$DIR/$NAME"
trap 'pkill -x WiFiScreenShare; rm -rf "$DIR" "$KEY"' EXIT
build() { defaults read "$APP/Contents/Info" CFBundleVersion; }
ditto "build/$NAME" "$APP"
plutil -replace CFBundleVersion -string 1 "$APP/Contents/Info.plist"
codesign --force -s - -r="designated => $RULE" "$APP"

"$APP/Contents/MacOS/WiFiScreenShare" --update > "$DIR/log" 2>&1 & OLD=$!
for i in $(seq 30); do grep -q '^update:' "$DIR/log" && break; sleep 1; done
grep '^update:' "$DIR/log" | tee /dev/stderr | grep -q needsKey; echo "without a key it asks for one"
screencapture -x "$DIR/shot.png" && sips -Z 1100 -s format jpeg -s formatOptions 45 "$DIR/shot.png" --out "$DIR/shot.jpg" >/dev/null && echo "SHOT $(base64 -i "$DIR/shot.jpg" | tr -d '\n')" || true
test "$(build)" = 1; kill $OLD; wait $OLD 2>/dev/null || true

mkdir -p "$(dirname "$KEY")"; (umask 077; printf github_pat_wrong > "$KEY")
"$APP/Contents/MacOS/WiFiScreenShare" --update > "$DIR/log" 2>&1 & OLD=$!
for i in $(seq 30); do grep -q '^update:' "$DIR/log" && break; sleep 1; done
grep '^update:' "$DIR/log" | tee /dev/stderr | grep -qE "does not know that key|limiting requests"; echo "a wrong key is refused" # GitHub's Macs share addresses, which can hit the limit
kill $OLD; wait $OLD 2>/dev/null || true

(umask 077; printf %s "$GH_TOKEN" > "$KEY")
"$APP/Contents/MacOS/WiFiScreenShare" --update > "$DIR/log" 2>&1 & OLD=$!
for i in $(seq 60); do kill -0 $OLD 2>/dev/null || break; sleep 1; done
cat "$DIR/log"
test "$(build)" = "${NEWEST##*-}"; echo "build 1 became $(build)"
codesign --verify --deep --strict -R="$RULE" "$APP"; echo "it still meets the rule macOS ties permissions to"
codesign -d -r- "$APP" 2>&1 | grep designated
xattr -p com.apple.quarantine "$APP" 2>/dev/null && { echo "macOS would block it"; exit 1; }
for i in $(seq 30); do pgrep -f "$APP" >/dev/null && curl -sf localhost:8080/4821 | grep -q "Press OK" && { echo "the new version opened by itself"; exit 0; }; sleep 1; done
echo "the new version did not open"; exit 1
