#!/usr/bin/env python3
"""Erzeugt das App-Icon (1024x1024, RGB, ohne Transparenz) reproduzierbar. Aufruf: python3 tools/make_icon.py"""
import math, os
from PIL import Image, ImageDraw

S, OUT = 4096, 1024
img = Image.new("RGB", (S, S))
d = ImageDraw.Draw(img)
top, bot = (10, 14, 19), (22, 29, 38)
for y in range(S):
    t = y / (S - 1)
    d.line([(0, y), (S, y)], fill=tuple(round(top[i] + (bot[i] - top[i]) * t) for i in range(3)))

cx, cy = S / 2, S * 0.55
r_out, r_in = S * 0.38, S * 0.30
N, a0, a1 = 28, 150.0, 390.0       # 240° Bogen, unten offen (y nach unten)
lit = round(N * 0.65)
g0, g1 = (22, 163, 74), (74, 222, 128)
step = (a1 - a0) / N
for k in range(N):
    t0, t1 = math.radians(a0 + k * step + 0.7), math.radians(a0 + (k + 1) * step - 0.7)
    pts = [(cx + r * math.cos(t), cy + r * math.sin(t)) for r, t in ((r_in, t0), (r_out, t0), (r_out, t1), (r_in, t1))]
    if k < lit:
        f = k / max(1, lit - 1)
        col = tuple(round(g0[i] + (g1[i] - g0[i]) * f) for i in range(3))
    else:
        col = (42, 50, 60)
    d.polygon(pts, fill=col)

# Sieben-Segment-Ziffern "100"
SEG = {"0": "abcdef", "1": "bc"}
def digit(ch, x, y, w, h, th, col):
    hw = th / 2
    def hbar(yc): return [(x + hw, yc), (x + hw + hw, yc - hw), (x + w - hw - hw, yc - hw), (x + w - hw, yc), (x + w - hw - hw, yc + hw), (x + hw + hw, yc + hw)]
    def vbar(xc, y0, y1): return [(xc, y0 + hw), (xc + hw, y0 + hw + hw), (xc + hw, y1 - hw - hw), (xc, y1 - hw), (xc - hw, y1 - hw - hw), (xc - hw, y0 + hw + hw)]
    m = y + h / 2
    polys = {"a": hbar(y), "d": hbar(y + h), "g": hbar(m),
             "f": vbar(x, y, m), "b": vbar(x + w, y, m), "e": vbar(x, m, y + h), "c": vbar(x + w, m, y + h)}
    for s in SEG[ch]: d.polygon(polys[s], fill=col)

dw, dh, th, gap = S * 0.105, S * 0.22, S * 0.032, S * 0.075
total = 3 * dw + 2 * gap
x0, y0 = cx - total / 2, cy - dh / 2 + S * 0.01
for i, ch in enumerate("100"):
    digit(ch, x0 + i * (dw + gap), y0, dw, dh, th, (245, 247, 250))

# kurzer grüner Balken unter den Ziffern
bw, bh = S * 0.20, S * 0.022
d.rounded_rectangle([cx - bw / 2, y0 + dh + S * 0.07, cx + bw / 2, y0 + dh + S * 0.07 + bh], radius=bh / 2, fill=(74, 222, 128))

out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "Sources", "Assets.xcassets", "AppIcon.appiconset", "AppIcon.png")
os.makedirs(os.path.dirname(out), exist_ok=True)
img.resize((OUT, OUT), Image.LANCZOS).convert("RGB").save(out, optimize=False)
print(out)
