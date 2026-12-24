"""Draws the pictures for the 4K check (CheckActivity.java) into res/raw. Needs Pillow and ffmpeg.

Each card has a plain gray box between two boxes of black and white lines, one pixel wide. When every pixel
reaches the screen, the lines give off half the light of white, and so does the gray (188 of 255, because
screens are not linear). A picture shrunk to 1080p on the way turns the lines into gray 128, clearly darker.
"""
import pathlib, subprocess, sys, tempfile
from PIL import Image, ImageDraw, ImageFont

out = pathlib.Path(__file__).resolve().parent.parent / 'res/raw'
out.mkdir(parents=True, exist_ok=True)
font = lambda size: ImageFont.truetype('DejaVuSans-Bold.ttf', size)

def card(number):
    im = Image.new('L', (3840, 2160), 0)
    d = ImageDraw.Draw(im)
    d.text((1920, 330), f'{number} of 5', 255, font(200), 'mm')
    d.rectangle((720, 640, 3119, 1439), 188)
    px = im.load()
    for y in range(640, 1440):
        for x in range(720, 1520): px[x, y] = 255 * (x % 2)
        for x in range(2320, 3120): px[x, y] = 255 * (y % 2)
    d.text((1920, 1620), 'Do all three boxes look equally bright?', 255, font(90), 'mm')
    d.text((1920, 1790), 'Look from your usual seat, not up close.', 170, font(64), 'mm')
    d.text((1920, 1920), 'Right and left: next and previous.   Back: done.', 170, font(64), 'mm')
    return im

with tempfile.TemporaryDirectory() as t:
    def ffmpeg(*args): subprocess.run(['ffmpeg', '-v', 'error', '-y', *map(str, args)], check=True)
    for n in range(1, 6):
        png = f'{t}/{n}.png'
        card(n).save(png)
        if n == 1:
            ffmpeg('-loop', 1, '-i', png, '-frames:v', 4, '-r', 15, '-vf', 'scale=out_color_matrix=bt709,format=yuv420p', '-colorspace', 'bt709',
                   '-color_primaries', 'bt709', '-color_trc', 'bt709', '-c:v', 'libx264', '-profile:v', 'high', '-level', '5.1', '-bf', 0, '-g', 1, '-crf', 6,
                   '-x264-params', 'slices=1:sliced-threads=0:repeat-headers=1', '-f', 'h264', out / 'card1.h264')
        elif n == 4:
            Image.open(png).convert('RGB').save(out / 'card4.jpg', quality=95, subsampling='4:2:0')
        else:
            Image.open(png).save(out / f'card{n}.png', optimize=True)
