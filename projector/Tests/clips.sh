#!/bin/bash
# Makes the two test clips again: photo.h264 (a 4K still, see check.py) and video.h264 (1080p). Needs ffmpeg and Pillow.
set -euo pipefail
cd "$(dirname "$0")"; T=$(mktemp -d)
python3 - "$T/still.png" <<'P'
import sys
from PIL import Image
im = Image.new('RGB', (3840, 2160), (32, 64, 192)); im.paste((255, 0, 0), (0, 0, 1280, 720))
px = im.load()
for y in range(800, 1200):
    for x in range(1500, 2300): px[x, y] = (0, 0, 0) if x % 2 == 0 else (255, 255, 255)
im.save(sys.argv[1])
P
ffmpeg -v error -y -loop 1 -i "$T/still.png" -frames:v 30 -r 15 -vf scale=out_color_matrix=bt709,format=yuv420p \
  -colorspace bt709 -color_primaries bt709 -color_trc bt709 -c:v libx264 -profile:v high -level 5.1 -bf 0 -g 30 -crf 12 \
  -x264-params slices=1:sliced-threads=0:repeat-headers=1 -f h264 photo.h264
ffmpeg -v error -y -f lavfi -i testsrc2=size=1920x1080:rate=30:duration=1 -c:v libx264 -profile:v main -pix_fmt yuv420p -bf 0 -g 30 -b:v 3M \
  -x264-params slices=1:sliced-threads=0:repeat-headers=1 -f h264 video.h264
