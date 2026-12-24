# The test picture has a red top-left corner on blue, and lines one pixel wide in the middle.
import sys
from PIL import Image
shot = Image.open(sys.argv[1]).convert('RGB')
print('screen', shot.size)
assert shot.size == (3840, 2160), 'this is not the 4K output'
red, blue = shot.getpixel((200, 200)), shot.getpixel((3600, 300))
print('corner', red, 'background', blue)
assert red[0] > 180 and red[2] < 90 and blue[2] > 130 and blue[0] < 90
row = [shot.getpixel((x, 1000))[1] for x in range(1700, 2100)]
contrast = sum(abs(a - b) for a, b in zip(row, row[1:])) / (len(row) - 1)
print('one-pixel lines, neighbour contrast', round(contrast), 'of 255')
assert contrast > 150, 'fine detail was lost'
