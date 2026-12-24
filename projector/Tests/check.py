# The test picture has a red top-left corner on blue, and lines one pixel wide in the middle.
import sys
from PIL import Image
shot = Image.open(sys.argv[1]).convert('RGB')
print('screen', shot.size)
assert shot.size == (3840, 2160), 'this is not the 4K output'
if sys.argv[2] == 'portrait': # red, 1216 of 3840 wide, in the middle of black
    row = [shot.getpixel((x, 1000)) for x in range(3840)]
    red = [x for x, p in enumerate(row) if p[0] > 180]
    print('red from', red[0], 'to', red[-1])
    assert abs(red[0] - 1312) < 4 and abs(red[-1] - 2527) < 4 and max(row[1000]) < 20 and max(row[2800]) < 20, 'wrong shape'
    assert all(shot.getpixel((1920, y))[0] > 180 for y in (4, 2155)), 'not full height'
    sys.exit()
if sys.argv[2] in ('drawn', 'again'): # the green corner is only in the JPEG file
    green = shot.getpixel((3600, 300))
    print('green corner', green)
    assert (green[1] > 120 and green[2] < 60) == (sys.argv[2] == 'drawn'), 'the photo should ' + ('' if sys.argv[2] == 'drawn' else 'not ') + 'cover the video'
red, blue = shot.getpixel((200, 200)), shot.getpixel((3600, 1500))
print('corner', red, 'background', blue)
assert red[0] > 180 and red[2] < 90 and blue[2] > 130 and blue[0] < 90
row = [shot.getpixel((x, 1000))[1] for x in range(1700, 2100)]
step = 2 if sys.argv[2] == 'drawn' else 1 # photos are drawn in 1080p, and the emulator softens them when it makes them larger
contrast = sum(abs(a - b) for a, b in zip(row, row[step:])) / (len(row) - step)
print('one-pixel lines, neighbour contrast', round(contrast), 'of 255')
assert contrast > (110 if step == 2 else 150), 'fine detail was lost'
