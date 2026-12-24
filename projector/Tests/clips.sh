#!/bin/bash
# Makes the test pictures again: picture.jpg (a photo, see check.py), zoomed.jpg (4K noise), photo.h264 (a 4K still), video.h264 (1080p) and
# portrait.h264 (a red portrait photo). Needs ffmpeg and Pillow.
set -euo pipefail
cd "$(dirname "$0")"; T=$(mktemp -d)
python3 - "$T/still.png" picture.jpg zoomed.jpg <<'P'
import sys
from PIL import Image
im = Image.new('RGB', (3840, 2160), (32, 64, 192)); im.paste((255, 0, 0), (0, 0, 1280, 720))
px = im.load()
for y in range(800, 1200):
    for x in range(1500, 2300): px[x, y] = (0, 0, 0) if x % 2 == 0 else (255, 255, 255)
im.save(sys.argv[1])
im = Image.new('RGB', (1920, 1080), (32, 64, 192)); im.paste((255, 0, 0), (0, 0, 640, 360))
px = im.load()
for y in range(400, 600):
    for x in range(750, 1150): px[x, y] = (0, 0, 0) if x % 2 == 0 else (255, 255, 255)
im.paste((0, 160, 0), (1280, 0, 1920, 360)); im.save(sys.argv[2], quality=95) # green, to tell it from the video
Image.effect_noise((3840, 2160), 60).convert('RGB').save(sys.argv[3], quality=90) # noise, so that it is large and slow to read
P
ffmpeg -v error -y -loop 1 -i "$T/still.png" -frames:v 30 -r 15 -vf scale=out_color_matrix=bt709,format=yuv420p \
  -colorspace bt709 -color_primaries bt709 -color_trc bt709 -c:v libx264 -profile:v high -level 5.1 -bf 0 -g 30 -crf 12 \
  -x264-params slices=1:sliced-threads=0:repeat-headers=1 -f h264 photo.h264
ffmpeg -v error -y -f lavfi -i testsrc2=size=1920x1080:rate=30:duration=1 -c:v libx264 -profile:v main -pix_fmt yuv420p -bf 0 -g 30 -b:v 3M \
  -x264-params slices=1:sliced-threads=0:repeat-headers=1 -f h264 video.h264
ffmpeg -v error -y -f lavfi -i color=red:size=1216x2160:rate=15:duration=2 -c:v libx264 -profile:v high -pix_fmt yuv420p -bf 0 -g 30 \
  -x264-params slices=1:sliced-threads=0:repeat-headers=1 -f h264 portrait.h264
