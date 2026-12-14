#!/usr/bin/env python3
"""Generate AppIcon 1024x1024: Apple Music-style pink/red gradient + white double eighth note."""
import math, os
from PIL import Image, ImageDraw

OUT = os.path.join(os.path.dirname(__file__), "..", "Sources", "Assets.xcassets", "AppIcon.appiconset")
os.makedirs(OUT, exist_ok=True)
S = 1024

def lerp(a, b, t): return tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(3))

C1 = (0xFF, 0x2D, 0x55)  # #FF2D55
C2 = (0xFA, 0x23, 0x3B)  # #FA233B
C3 = (0xFF, 0x37, 0x5F)  # #FF375F

img = Image.new("RGB", (S, S))
px = img.load()
for y in range(S):
    t = y / S
    col = lerp(C1, C2, t) if t < 0.5 else lerp(C2, C3, (t - 0.5) * 2)
    for x in range(S):
        px[x, y] = col

d = ImageDraw.Draw(img, "RGBA")
W = (255, 255, 255, 255)

def note(cx, cy, stem_h, head_rx, head_ry, tilt):
    # head: ellipse rotated slightly
    box = [cx - head_rx, cy - head_ry, cx + head_rx, cy + head_ry]
    d.ellipse(box, fill=W)
    # stem: vertical bar on right side of head
    sx = cx + head_rx * 0.82
    d.rectangle([sx - head_rx * 0.20, cy - stem_h, sx + head_rx * 0.20, cy + head_ry * 0.4], fill=W)
    return (sx, cy - stem_h)

# double eighth note: two heads joined by a beam
h1 = (S * 0.36, S * 0.66); h2 = (S * 0.64, S * 0.60)
stem = S * 0.27
r = S * 0.085; ry = r * 0.72
top1 = note(h1[0], h1[1], stem, r, ry, 0)
top2 = note(h2[0], h2[1], stem, r, ry, 0)
# beam connecting stem tops (slightly slanted, Apple Music style)
d.polygon([(top1[0] - r * 0.25, top1[1]), (top2[0] + r * 0.25, top2[1] + r * 0.55),
           (top2[0] + r * 0.25, top2[1] + r * 1.15), (top1[0] - r * 0.25, top1[1] + r * 0.60)], fill=W)

path = os.path.join(OUT, "AppIcon-1024.png")
img.save(path, "PNG")
print("icon:", path, img.size)

import json
contents = {
    "images": [
        {"filename": "AppIcon-1024.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"},
        {"appearances": [{"appearance": "luminosity", "value": "dark"}], "filename": "AppIcon-1024-dark.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"},
        {"appearances": [{"appearance": "luminosity", "value": "tinted"}], "filename": "AppIcon-1024-tinted.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"},
    ],
    "info": {"author": "xcode", "version": 1},
}
# dark = same artwork (generator); tinted = grayscale version
img.save(os.path.join(OUT, "AppIcon-1024-dark.png"), "PNG")
img.convert("L").convert("RGB").save(os.path.join(OUT, "AppIcon-1024-tinted.png"), "PNG")
json.dump(contents, open(os.path.join(OUT, "Contents.json"), "w"), indent=2)
print("Contents.json written")
