#!/bin/bash
# Installs the app from the server on a running 4K Android TV emulator, uses it with the remote's keys,
# and checks the picture pixel by pixel. The emulator sees this computer as 10.0.2.2.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=${OUT:-build/shots}; mkdir -p "$OUT"
APP=com.dchen.castaway
adb logcat -c || true
adb shell wm density 320 # as on a Chromecast: menus are drawn at 1080p while the output is 4K
curl -sf localhost:8080/app -o build/downloaded.apk
adb install -r build/downloaded.apk
said() { for _ in $(seq "$2"); do adb logcat -d -s Castaway | grep -qE "$1" && return; sleep 2; done; echo "never said: $1"; shot stuck; adb logcat -d | grep -E ' Castaway|AndroidRuntime' | grep -v katniss | tail -40; exit 1; }
shot() { adb exec-out screencap -p > "$OUT/$1.png"; }
output() { # what leaves the emulator at its full 4K size, unlike a screenshot taken inside Android
  rm -rf build/output; mkdir build/output; adb emu screenrecord screenshot "$PWD/build/output"; sleep 4
  mv build/output/*.png "$OUT/$1.png"; python3 Tests/check.py "$OUT/$1.png" "$1"
}

echo "opens from the home screen, finds the server by itself"
adb shell am start -W -a android.intent.action.MAIN -c android.intent.category.LEANBACK_LAUNCHER -n $APP/.MainActivity
sleep 3; shot looking
said 'found .*10\.0\.2\.2:8080' 40
sleep 3; shot choose # the emulator has a second address for this computer, so the app asks which one
adb shell input keyevent DPAD_CENTER; sleep 4; shot code
echo "wrong code is refused"
adb shell input text 0000; sleep 5; shot wrong
echo "the right code, typed with the arrow keys: 4 8 2 1"
adb shell input keyevent DPAD_RIGHT DPAD_RIGHT DPAD_RIGHT DPAD_CENTER
adb shell input keyevent DPAD_RIGHT DPAD_RIGHT DPAD_RIGHT DPAD_RIGHT DPAD_CENTER
adb shell input keyevent DPAD_LEFT DPAD_LEFT DPAD_LEFT DPAD_LEFT DPAD_LEFT DPAD_LEFT DPAD_CENTER
adb shell input keyevent DPAD_LEFT DPAD_CENTER
said 'showing 3840x2160' 60
sleep 12; output picture
echo "switches to a 1080p video and back to the photo without reconnecting"
adb logcat -c; printf video > build/play; said 'showing 1920x1080' 20; sleep 3; shot video
adb logcat -c; rm build/play; said 'showing 3840x2160' 20; sleep 8; output again
echo "draws a photo as a picture over the video, and takes it away again"
adb logcat -c; printf picture > build/play; said 'photo 7, 1920x1080' 30; sleep 8; output drawn
echo "a zoomed photo that comes late does not replace the next one"
adb logcat -c; printf late > build/play; said 'photo 8 came after 9' 30; said 'photo 9, 1920x1080' 30; sleep 8; output drawn
adb logcat -c; rm build/play; sleep 12; output again
echo "keeps showing the photo when the sender still plays video below it"
printf both > build/play; sleep 15; output drawn
rm build/play; sleep 12
echo "keeps the shape of a portrait photo"
adb logcat -c; printf portrait > build/play; said 'showing 1216x2160' 20; sleep 8; output portrait
rm build/play
if adb logcat -d -s Castaway | grep -q 'stream ended'; then echo "it reconnected"; exit 1; fi
echo "comes back after the server restarts, without asking again"
adb logcat -c
kill "$(cat build/feed.pid)"; sleep 8; shot lost
build/feed ../iphone/StreamCore/tv.html Tests/photo.h264 build/Castaway.apk Tests/video.h264 Tests/portrait.h264 Tests/picture.jpg Tests/zoomed.jpg > build/feed.log & echo $! > build/feed.pid
said 'showing 3840x2160' 60
echo "opens from a link, and closes cleanly"
adb shell input keyevent HOME; sleep 2; adb logcat -c
adb shell am start -W -a android.intent.action.VIEW -d castaway://10.0.2.2:8080/4821
said 'showing 3840x2160' 60
if adb logcat -d -s AndroidRuntime | grep -q FATAL; then adb logcat -d -s AndroidRuntime; exit 1; fi
echo "all good"
