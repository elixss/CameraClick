#!/usr/bin/env python3
# clicks_gif.py - draws docs/clicks.gif and docs/clicks.de.gif, the animation in the README. Needs Pillow, macOS fonts.
import math, os, sys
from PIL import Image, ImageDraw, ImageFont
W, H, S, FPS, PART = 640, 400, 3, 25, 3.0
BG, BODY, EDGE, TEXT, DIM, GOLD, RED = '#12131a', '#15161d', '#4a4d5e', '#ffffff', '#6f7386', '#ffc13d', '#ff453a'
LABELS = {'clicks.gif': ('Action Button', 'Silent Mode', 'Camera Control'), 'clicks.de.gif': ('Aktionstaste', 'Stummmodus', 'Kamerasteuerung')}
clamp = lambda x, a=0.0, b=1.0: max(a, min(b, x))
ease = lambda x: (lambda t: t * t * (3 - 2 * t))(clamp(x))
def spring(x): return 1 - math.exp(-7 * x) * math.cos(9 * x) if x > 0 else 0.0
def rgb(c): return tuple(int(c[i:i + 2], 16) for i in (1, 3, 5))
def mix(a, b, t): a, b = rgb(a), rgb(b); t = clamp(t); return tuple(round(x + (y - x) * t) for x, y in zip(a, b))
def font(size, weight):
    f = ImageFont.truetype('/System/Library/Fonts/SFNS.ttf', round(size * S))
    try: f.set_variation_by_axes([{'Width': 100, 'Optical Size': 17, 'GRAD': 400, 'Weight': weight}.get(a['name'].decode() if isinstance(a['name'], bytes) else a['name'], a['default']) for a in f.get_variation_axes()])
    except OSError: pass
    return f
F, FB = font(16, 500), font(16, 700)

class Pen:
    def __init__(s, im): s.d = ImageDraw.Draw(im)
    def box(s, x, y, w, h, r, fill=None, edge=None, line=0): s.d.rounded_rectangle([x * S, y * S, (x + w) * S, (y + h) * S], min(r, w / 2, h / 2) * S, fill, edge, round(line * S))
    def dot(s, x, y, r, fill=None, edge=None, line=0): s.d.ellipse([(x - r) * S, (y - r) * S, (x + r) * S, (y + r) * S], fill, edge, round(line * S))
    def poly(s, p, fill): s.d.polygon([(x * S, y * S) for x, y in p], fill)
    def line(s, p, fill, w):
        s.d.line([(x * S, y * S) for x, y in p], fill, round(w * S), joint='curve')
        for x, y in (p[0], p[-1]): s.dot(x, y, w / 2, fill)
    def arc(s, x, y, r, a, b, fill, w):
        at = lambda r, i: (x + r * math.cos(math.radians(a + (b - a) * i / 48)), y + r * math.sin(math.radians(a + (b - a) * i / 48)))
        s.poly([at(r + w / 2, i) for i in range(49)] + [at(r - w / 2, i) for i in range(48, -1, -1)], fill)
        for i in (0, 48): s.dot(*at(r, i), w / 2, fill)

# the three pictures, about 2 * k wide around x, y
def action(p, x, y, k, c, back):        # two tiles, as in Shortcuts
    for dx, dy in ((-.28, -.28), (.28, .28)): p.box(x + (dx - .62) * k - .1 * k, y + (dy - .62) * k - .1 * k, 1.44 * k, 1.44 * k, .42 * k, back); p.box(x + (dx - .62) * k, y + (dy - .62) * k, 1.24 * k, 1.24 * k, .34 * k, c)
def bell(p, x, y, k, c, back, slash, swing=0.0):
    a = math.radians(swing); turn = lambda u, v: (x + (u * math.cos(a) - (v + .9) * math.sin(a)) * k, y + (u * math.sin(a) + (v + .9) * math.cos(a) - .9) * k)
    top = [(.55 * math.cos(math.radians(t)), -.3 + .6 * math.sin(math.radians(t))) for t in range(180, 361, 12)]
    p.poly([turn(u, v) for u, v in top + [(.6, .2), (.85, .5), (-.85, .5), (-.6, .2)]], c); p.dot(*turn(0, -.92), .13 * k, c); p.dot(*turn(0, .72), .2 * k, c)
    if slash > 0:
        q = lambda t, o: (x + (-.85 + 1.7 * t) * k + o * k, y + (-.95 + 1.8 * t) * k - o * k)
        p.line([q(0, .12), q(slash, .12)], back, .17 * k); p.line([q(0, 0), q(slash, 0)], c, .17 * k)
def camera(p, x, y, k, c, back):
    p.poly([(x - .42 * k, y - .45 * k), (x - .25 * k, y - .78 * k), (x + .25 * k, y - .78 * k), (x + .42 * k, y - .45 * k)], c); p.box(x - .95 * k, y - .55 * k, 1.9 * k, 1.3 * k, .28 * k, c); p.dot(x, y + .08 * k, .42 * k, back); p.dot(x, y + .08 * k, .27 * k, c)

PX, PY, PW, PH = 78, 26, 172, 348          # the phone
BY, BH = PY + 214, 46                      # Camera Control
def frame(t, labels):
    im = Image.new('RGB', (W * S, H * S), BG); p = Pen(im); part = int(t // PART) % 3; u = t % PART; n = part + 1
    times = [.35 + .3 * i for i in range(n)]; done = times[-1] + .12; show = spring((u - done) * 1.1) * (1 - ease((u - 2.45) / .3)); push = max(math.exp(-((u - q) / .07) ** 2) for q in times)
    # rings that leave the button with every click
    bx, by = PX + PW, BY + BH / 2
    for q in times:
        a = (u - q) / .75
        if 0 < a < 1:
            for lag in (0, .28):
                b = (a - lag) / (1 - lag)
                if b > 0: p.arc(bx - 14, by, 24 + 40 * b, -38, 38, mix(GOLD, BG, .15 + .85 * b), 4)
    p.box(bx - 6, BY, 11 - 4.5 * push, BH, 4, mix('#aeb3c6', GOLD, push * 1.4)); p.box(PX - 4, PY + 78, 8, 26, 3, '#8a8fa3'); p.box(PX - 4, PY + 116, 8, 40, 3, '#8a8fa3'); p.box(PX - 4, PY + 164, 8, 40, 3, '#8a8fa3'); p.box(bx - 4, PY + 92, 8, 58, 3, '#8a8fa3')
    p.box(PX, PY, PW, PH, 32, BODY, EDGE, 3)
    # home screen: tiles, in the icon's blue and violet
    cam = ease((u - done) / .22) * (1 - ease((u - 2.5) / .28)) if part == 2 else 0.0
    for r in range(5):
        for c in range(4): p.box(PX + 20 + c * 36, PY + 66 + r * 42, 24, 24, 7, mix(mix_hex(r), BODY, .12 + .1 * r))
    p.box(PX + 12, PY + PH - 54, PW - 24, 40, 18, '#262938')
    for c in range(4): p.box(PX + 20 + c * 36, PY + PH - 46, 24, 24, 7, '#5b5f78')
    if cam > 0:         # the camera app grows out of the button
        x0, y0 = PX + 3 + (PW - 6) * (1 - cam), PY + 3 + (BY - PY) * (1 - cam); w, h = (PW - 6) * cam, 30 + (PH - 36) * cam; p.box(x0, y0, w, h, 29, '#000000')
        if cam > .97:
            top, bot = PY + 52, PY + 262; p.box(PX + 8, top, PW - 16, bot - top, 10, '#3f6ea8'); p.dot(PX + 122, top + 44, 15, '#ffd76a')
            p.poly([(PX + 8, bot - 46), (PX + 58, bot - 104), (PX + 98, bot - 58), (PX + 124, bot - 84), (PX + PW - 8, bot - 40), (PX + PW - 8, bot - 8), (PX + 8, bot - 8)], '#274a5e'); p.box(PX + 8, bot - 42, PW - 16, 42, 10, '#1f3b46')
            p.box(PX + 8, bot - 42, PW - 16, 22, 0, '#1f3b46'); f = 40 - 8 * ease((u - done - .3) / .3); cx, cy = PX + PW / 2, top + 104
            for sx in (-1, 1):
                for sy in (-1, 1): p.line([(cx + sx * f, cy + sy * (f - 11)), (cx + sx * f, cy + sy * f), (cx + sx * (f - 11), cy + sy * f)], GOLD, 2.2)
            p.dot(PX + PW / 2, PY + PH - 44, 20, None, '#ffffff', 3); p.dot(PX + PW / 2, PY + PH - 44, 14.5, '#ffffff')
    # Dynamic Island: grows for the action, back to the pill afterwards
    g = show if part < 2 else 0.0; iw, ih = 50 + 90 * g, 15 + 17 * g; p.box(PX + PW / 2 - iw / 2, PY + 13, iw, ih, 20, '#000000')
    if g > .8:
        x, y = PX + PW / 2 - iw / 2 + 16, PY + 13 + ih / 2
        if part == 0: action(p, x + 2, y, 8, GOLD, '#000000'); q = clamp((u - done - .35) / .25); v = PX + PW / 2 + iw / 2 - 16; pts = [(v - 5, y), (v - 1.5, y + 4), (v + 5.5, y - 4)]; p.line(pts if q == 1 else [pts[0], (pts[0][0] + 3.5 * clamp(q * 2), y + 4 * clamp(q * 2))] + ([(pts[1][0] + 7 * (q * 2 - 1), pts[1][1] - 8 * (q * 2 - 1))] if q > .5 else []), '#5fd068', 2.2)
        else: s = u - done; bell(p, x + 2, y, 8.5, RED, '#000000', ease((s - .3) / .25), 16 * math.sin(s * 26) * math.exp(-4 * s)); p.d.text(((PX + PW / 2 + iw / 2 - 12) * S, y * S), {'Silent Mode': 'Silent'}.get(labels[1], 'Stumm'), RED, font_small, anchor='rm')
    # what each number of clicks does
    for i, pic in enumerate((action, bell, camera)):
        on = ease((u - .1) / .25) * (1 - ease((u - 2.75) / .22)) if i == part else 0.0; y = 88 + i * 112; back = mix('#1a1c26', '#2c2a2b', on); p.box(318, y - 40, 292, 80, 22, back, mix('#262938', GOLD, on * .9), 1.6)
        for j in range(3):
            lit = on * ease((u - times[j]) / .08) if i == part and j <= i else 0.0
            if j <= i: p.dot(346 + (j - i / 2) * 17 + 14, y, 5.2 + 1.8 * (math.exp(-((u - times[j] - .05) / .09) ** 2) if i == part else 0), mix('#565a6e', GOLD, lit))
        c = mix('#8a8fa3', '#ffffff', on)
        if pic is bell: bell(p, 420, y + 1, 12, c, back, 1.0)
        elif pic is action: action(p, 420, y, 10.5, c, back)
        else: camera(p, 420, y, 13, c, back)
        p.d.text((448 * S, y * S), labels[i], c, FB if on > .5 else F, anchor='lm')
    return im.resize((W, H), Image.LANCZOS)
def mix_hex(r): return ('#6a82ff', '#6673ee', '#6263dd', '#5e52cc', '#5c42bd')[r]
font_small = font(12, 700)

if __name__ == '__main__':
    out = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'docs'); N = round(3 * PART * FPS)
    if len(sys.argv) > 2: frame(float(sys.argv[1]), LABELS['clicks.gif']).save(sys.argv[2]); sys.exit()
    for name, labels in LABELS.items():
        fs = [frame(i / FPS, labels) for i in range(N)]
        sheet = Image.new('RGB', (W * 3, H * 3 + 100))
        for i in range(9): sheet.paste(fs[round((i // 3 * PART + (.45, 1.3, 2.0)[i % 3]) * FPS)], (i % 3 * W, i // 3 * H + 100))
        d = ImageDraw.Draw(sheet)        # colours that cover little, so that they get a place in the palette
        for i, c in enumerate((RED, '#5fd068', GOLD, '#ffffff')):
            for j in range(4): d.rectangle([i * 160, j * 25, i * 160 + 159, j * 25 + 24], mix(c, '#000000', j * .28))
        for j in range(10): d.rectangle([640 + j * 128, 0, 640 + j * 128 + 127, 99], mix(GOLD, BG, .1 + j * .09))        # the fading rings
        pal = sheet.quantize(128, method=Image.Quantize.MEDIANCUT); q = [f.quantize(palette=pal, dither=Image.Dither.NONE) for f in fs]
        q[0].save(os.path.join(out, name), save_all=True, append_images=q[1:], duration=round(1000 / FPS), loop=0, optimize=True, disposal=1); print(name, os.path.getsize(os.path.join(out, name)) // 1024, 'KB', N, 'frames')
