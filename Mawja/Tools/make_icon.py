#!/usr/bin/env python3
"""Draws the app icon: a voice waveform whose bars form a breaking wave. Needs numpy and Pillow."""
import math, pathlib
import numpy as np
from PIL import Image, ImageDraw, ImageFilter

S, K = 1024, 2
N = S * K
yy, xx = np.mgrid[0:N, 0:N] / N
c0, c1 = np.array([0x1E, 0x20, 0x2A]), np.array([0x0A, 0x0A, 0x0D])
t = np.clip(np.hypot(xx - 0.35, yy - 0.2), 0, 1)[..., None]
image = Image.fromarray((c0 * (1 - t) + c1 * t).astype(np.uint8), "RGB")

mask = Image.new("L", (N, N), 0)
d = ImageDraw.Draw(mask)
bars, width = 9, 0.052
for i in range(bars):
    u = i / (bars - 1)
    x = 0.17 + 0.66 * u
    height = 0.1 + 0.52 * math.exp(-((u - 0.62) / 0.27) ** 2) + 0.1 * math.exp(-((u - 0.12) / 0.12) ** 2)
    centre = 0.56 + 0.075 * math.sin((u * 1.15 + 0.08) * 2 * math.pi)
    d.rounded_rectangle([(x - width / 2) * N, (centre - height / 2) * N, (x + width / 2) * N, (centre + height / 2) * N], radius=width / 2 * N, fill=255)

a, b = np.array([0x00, 0xE5, 0xCC]), np.array([0x4B, 0x8D, 0xFF])
g = np.clip((xx * 0.75 + yy * 0.45 - 0.2) / 0.75, 0, 1)[..., None]
colour = Image.fromarray((a * (1 - g) + b * g).astype(np.uint8), "RGB")
glow = mask.filter(ImageFilter.GaussianBlur(N * 0.035)).point(lambda v: int(v * 0.45))
image = Image.composite(colour, image, glow)
image = Image.composite(colour, image, mask)
out = pathlib.Path(__file__).resolve().parent.parent / "App/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
image.resize((S, S), Image.LANCZOS).save(out, optimize=True)
