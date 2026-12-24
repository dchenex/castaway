#!/bin/sh
# Tests the streaming code without an iPhone. Needs swiftc, ffmpeg, Node and Playwright.
set -e
cd "$(dirname "$0")/.."; T=${TMP_OUT:-$(mktemp -d)}
swiftc -O StreamCore/*.swift Tests/main.swift -o "$T/feed" &
for c in portrait:498x1080 landscape:1920x886; do
  ffmpeg -v error -y -f lavfi -i "testsrc2=size=${c#*:}:rate=30:duration=8" -c:v libx264 -profile:v main -level 4.0 -pix_fmt yuv420p \
    -bf 0 -g 120 -b:v 6M -x264-params aud=1:repeat-headers=1 -f h264 "$T/${c%:*}.h264" &
done
ffmpeg -v error -y -f lavfi -i testsrc2=size=1920x1080 -frames:v 1 "$T/still.jpg"
wait
export STILL="$T/still.jpg"
node Tests/tv.js "$T/feed" StreamCore/tv.html "$T/portrait.h264" "$T/landscape.h264" $SHOTS
