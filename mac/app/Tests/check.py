#!/usr/bin/env python3
"""Makes ../check.html, the colour check for a TV. Needs numpy, Pillow and ffmpeg with libx264. Commit the result.

Each band of the chart is the same from top to bottom. The page covers the upper half of each band with the chart as a web
picture and leaves the video in the lower half, so a TV that treats the two differently shows a seam."""
import base64, io, os, subprocess, tempfile
import numpy as np
from PIL import Image

W, H, BAND = 3840, 2160, 440
row = [np.zeros((W, 3)) for _ in range(4)]
for i in range(16): row[0][i * 240:(i + 1) * 240] = i * 17
colours = [(241, 194, 167), (198, 134, 104), (120, 78, 58), (60, 38, 30), (110, 160, 210), (60, 100, 160), (90, 130, 70), (40, 70, 35),
           (200, 40, 40), (230, 140, 40), (240, 210, 70), (40, 150, 80), (40, 60, 170), (130, 60, 150), (235, 235, 230), (30, 30, 34)]
for i, c in enumerate(colours): row[1][i * 240:(i + 1) * 240] = c
x = np.arange(W)
row[2][:1920] = (x[:1920] / 1919 * 255)[:, None]                                   # black to white
row[2][1920:] = np.outer(x[:1920] / 1919, [120, 170, 235]) + np.outer(1 - x[:1920] / 1919, [235, 150, 110])  # a sunset
row[3][:] = 128
for i, (a, b) in enumerate([(100, 156), (60, 196), (20, 235)]):                    # edges, where sharpening leaves outlines
    for k in range(4): row[3][i * 640 + k * 160:i * 640 + (k + 1) * 160] = a if k % 2 else b
for i, w in enumerate([4, 8, 16]):                                                 # fine lines
    s = 1920 + i * 640; row[3][s:s + 640] = np.where((np.arange(640) // w) % 2, 70, 186)[:, None]
chart = np.zeros((H, W, 3))
for i in range(4): chart[i * 540:i * 540 + BAND] = row[i]
chart = chart.round()

def file_of(ending): return os.path.join(work, ending)
def video(name, inside, box):
    r, g, b = chart[..., 0], chart[..., 1], chart[..., 2]
    y = 0.2126 * r + 0.7152 * g + 0.0722 * b
    planes = [16 + y * 219 / 255] + [(128 + c[::2, ::2] * 224 / 255) for c in ((b - y) / 1.8556, (r - y) / 1.5748)]
    if name == 'a':
        with open(file_of('raw'), 'wb') as f:
            for _ in range(20):
                for p in planes: f.write(p.round().astype(np.uint8).tobytes())
    params = 'aud=0:scenecut=0'
    if inside: params += ':colorprim=bt709:colormatrix=bt709' + (':transfer=bt709' if inside == 3 else '')
    subprocess.run(['ffmpeg', '-v', 'error', '-y', '-f', 'rawvideo', '-pix_fmt', 'yuv420p', '-s', f'{W}x{H}', '-r', '10', '-i', file_of('raw'), '-c:v', 'libx264',
                    '-profile:v', 'high', '-level', '5.1', '-crf', '1', '-bf', '0', '-g', '20', '-x264-params', params,
                    '-movflags', 'empty_moov+default_base_moof+frag_keyframe', file_of(name + '.mp4')], check=True)
    d = open(file_of(name + '.mp4'), 'rb').read()
    at = d.find(b'colr')
    if at > 0: d = d[:at] + b'free' + d[at + 4:]
    if box: # the same box as Castaway's own, inside avc1, right after avcC
        add = (19).to_bytes(4, 'big') + b'colrnclx' + bytes([0, 1, 0, 1, 0, 1, 0]); a = d.find(b'avcC') - 4
        a += int.from_bytes(d[a:a + 4], 'big'); d = bytearray(d[:a] + add + d[a:])
        for box_name in (b'moov', b'trak', b'mdia', b'minf', b'stbl', b'stsd', b'avc1'):
            p = d.find(box_name) - 4; d[p:p + 4] = (int.from_bytes(d[p:p + 4], 'big') + 19).to_bytes(4, 'big')
    return base64.b64encode(bytes(d)).decode()

here = os.path.dirname(os.path.abspath(__file__))
with tempfile.TemporaryDirectory() as work:
    clips = [video('a', 0, False), video('b', 2, True), video('c', 3, True)]
picture = io.BytesIO(); Image.fromarray(chart.astype(np.uint8)).save(picture, 'PNG', optimize=True)
page = open(os.path.join(here, 'check-template.html')).read()
page = page.replace('PICTURE', base64.b64encode(picture.getvalue()).decode()).replace('CLIPS', ', '.join(f"'{c}'" for c in clips))
open(os.path.join(here, '..', 'check.html'), 'w').write(page)
print(len(page) // 1000, 'kB, clips', [len(c) // 1000 for c in clips])
