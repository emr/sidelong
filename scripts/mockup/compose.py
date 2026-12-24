#!/usr/bin/env python3
"""Puts docs/images/dashboard.png on the XENEON EDGE in desk.jpg and writes docs/images/workspace.jpg, the picture at
the top of the README. Run it after every new screenshot (the Screenshots workflow does). Needs: pip install
numpy==2.5.5 pillow==13.0.0"""
import json
import pathlib

import numpy as np
from PIL import Image, ImageFilter

here = pathlib.Path(__file__).resolve().parent
images = here.parent.parent / "docs/images"

BRIGHTNESS = np.array([0.98, 0.94, 0.87], np.float32)   # the light of the room makes white a little warmer
SOFT = 0.45   # blur of the lens, in pixels of a picture 2000 wide
GLOW = [(9, 0.05), (45, 0.05)]   # light that spreads in the lens: radius in the same pixels, and how much of it
GRAIN = 1.6


def solve(a, b):
    """Gaussian elimination: x for a·x = b."""
    m = [row + [v] for row, v in zip(a, b)]
    for i in range(len(m)):
        p = max(range(i, len(m)), key=lambda r: abs(m[r][i]))
        m[i], m[p] = m[p], m[i]
        for r in range(len(m)):
            if r != i:
                f = m[r][i] / m[i][i]
                m[r] = [x - f * y for x, y in zip(m[r], m[i])]
    return [row[-1] / row[i] for i, row in enumerate(m)]


def place(desk, shot, corners):
    """`shot` in perspective between `corners` (clockwise from the top left, as parts of the size), as a camera would see
    it: its light is added to what the dark glass mirrors of the room, a little spills over the edges, and it has the
    softness and grain of the rest of the photo."""
    w, h = desk.size
    points = [(x * w, y * h) for x, y in corners]
    left, top = (int(min(p[i] for p in points)) - 2 for i in (0, 1))
    right, bottom = (int(max(p[i] for p in points)) + 3 for i in (0, 1))
    scale = 3   # drawn larger and then reduced, for smooth edges and text
    target = [((x - left) * scale, (y - top) * scale) for x, y in points]
    source = [(0, 0), (shot.width, 0), shot.size, (0, shot.height)]
    rows, values = [], []
    for (x, y), (u, v) in zip(target, source):
        rows += [[x, y, 1, 0, 0, 0, -u * x, -u * y], [0, 0, 0, x, y, 1, -v * x, -v * y]]
        values += [u, v]
    size = (right - left, bottom - top)
    big = shot.transform((size[0] * scale, size[1] * scale), Image.Transform.PERSPECTIVE, solve(rows, values),
                         Image.Resampling.BICUBIC)
    flat = Image.new("RGB", desk.size)
    flat.paste(big.resize(size, Image.Resampling.LANCZOS), (left, top))

    def linear(image):
        return (np.asarray(image, dtype=np.float32) / 255) ** 2.2
    light = linear(flat.filter(ImageFilter.GaussianBlur(SOFT * w / 2000))) * BRIGHTNESS
    small = flat.resize((w // 4, h // 4), Image.Resampling.BOX)
    for radius, part in GLOW:
        spill = small.filter(ImageFilter.GaussianBlur(radius * w / 8000)).resize(desk.size, Image.Resampling.BICUBIC)
        light += linear(spill) * BRIGHTNESS * part
    seen = 255 * np.clip(linear(desk) + light, 0, 1) ** (1 / 2.2)
    lit = np.zeros((h, w, 1), np.float32)
    lit[top:bottom, left:right] = np.asarray(flat.crop((left, top, right, bottom)).convert("L"))[..., None] > 0
    seen += lit * np.random.default_rng(5).normal(0, GRAIN, (h, w, 1))
    return Image.fromarray(np.rint(seen).clip(0, 255).astype(np.uint8))


if __name__ == "__main__":
    corners = json.loads((here / "desk.json").read_text())["screen"]
    picture = place(Image.open(here / "desk.jpg").convert("RGB"), Image.open(images / "dashboard.png").convert("RGB"), corners)
    picture.save(images / "workspace.jpg", quality=90, optimize=True, progressive=True)
    print(f"docs/images/workspace.jpg, {picture.width}x{picture.height}")
