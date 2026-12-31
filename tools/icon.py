#!/usr/bin/env python3
# Draws the app icon: the right edge of a phone from the front, close up. Above the side button, below it, with a wide gap
# as on iPhone Duo, Camera Control being clicked. The phone runs out of the picture on the other three sides.
import math, sys
from PIL import Image, ImageDraw, ImageFilter
S = 3; N = 1024; W = N * S
def lerp(a, b, t): return tuple(int(x + (y - x) * t) for x, y in zip(a, b))
def ramp(w, h, a, b):
    g = Image.new('RGB', (1, 256)); [g.putpixel((0, i), lerp(a, b, i / 255)) for i in range(256)]; return g.resize((w, h), Image.BILINEAR)
def shape(im, box, r, a, b=None):           # r: one radius, or (left, right)
    x0, y0, x1, y1 = [round(v * S) for v in box]; w, h = x1 - x0, y1 - y0; m = Image.new('L', (w, h), 0); d = ImageDraw.Draw(m)
    l, q = r if isinstance(r, tuple) else (r, r)
    d.rounded_rectangle([0, 0, w * .6, h - 1], l * S, fill=255, corners=(True, False, False, True)); d.rounded_rectangle([w * .4, 0, w - 1, h - 1], q * S, fill=255, corners=(False, True, True, False))
    im.paste(ramp(w, h, a, b or a), (x0, y0), m)
im = ramp(W, W, (52, 62, 94), (18, 21, 34))
X = 530                                     # the edge
side = (X - 30, 96, X + 48, 356); cam = (X - 30, 588, X + 54, 868)
shape(im, side, 24, (214, 220, 232), (150, 158, 176))
g = Image.new('L', (W, W), 0); ImageDraw.Draw(g).rounded_rectangle([(cam[0] - 6) * S, (cam[1] - 26) * S, (cam[2] + 22) * S, (cam[3] + 26) * S], 40 * S, fill=205)
im.paste(Image.new('RGB', (W, W), (255, 186, 36)), (0, 0), g.filter(ImageFilter.GaussianBlur(32 * S)))
shape(im, cam, 27, (255, 220, 100), (255, 170, 16))
shape(im, (-200, -40, X, N + 40), 0, (228, 233, 243), (140, 148, 168))        # frame
shape(im, (-200, -40, X - 40, N + 40), 0, (8, 9, 14))                         # black border
shape(im, (-200, -40, X - 78, N + 40), 0, (104, 132, 255), (92, 58, 190))     # screen
d = ImageDraw.Draw(im); cy = (cam[1] + cam[3]) / 2; cx = cam[2] - 170; w = 44
for r, c in ((266, (255, 204, 66)), (376, (208, 162, 62))):
    d.arc([(cx - r) * S, (cy - r) * S, (cx + r) * S, (cy + r) * S], -30, 30, fill=c, width=w * S)
    for e in (-30, 30):
        q = math.radians(e); x, y, h = cx + (r - w / 2) * math.cos(q), cy + (r - w / 2) * math.sin(q), w / 2; d.ellipse([(x - h) * S, (y - h) * S, (x + h) * S, (y + h) * S], fill=c)
im.resize((N, N), Image.LANCZOS).save(sys.argv[1])
