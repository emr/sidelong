#!/usr/bin/env python3
"""Puts docs/images/dashboard.png on the XENEON EDGE in desk.jpg and writes docs/images/workspace.jpg, the picture at
the top of the README. Run it after every new screenshot (the Screenshots workflow does). Needs: pip install pillow==13.0.0"""
import json
import pathlib

from PIL import Image, ImageChops

here = pathlib.Path(__file__).resolve().parent
images = here.parent.parent / "docs/images"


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
    """`shot` in perspective between `corners` (clockwise from the top left, as parts of the size), added to the
    dark glass like light from a screen, so reflections stay visible."""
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
    light = Image.new("RGB", desk.size)
    light.paste(big.resize(size, Image.Resampling.LANCZOS), (left, top))
    return ImageChops.screen(desk, light)


if __name__ == "__main__":
    corners = json.loads((here / "desk.json").read_text())["screen"]
    picture = place(Image.open(here / "desk.jpg").convert("RGB"), Image.open(images / "dashboard.png").convert("RGB"), corners)
    picture.save(images / "workspace.jpg", quality=90, optimize=True, progressive=True)
    print(f"docs/images/workspace.jpg, {picture.width}x{picture.height}")
