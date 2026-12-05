"""Matte the approved persona call loops for the meet-your-assistant hero.

Each frame's flat cream surround (and the soft ground shadow joined to it) is
flood-filled from the frame edges and made transparent; the figure is kept.
Run from clients/flutter:  python3 -I tool/cutout_personas.py
Output: assets/personas/cutout/<id>-listening.webp (animated, with alpha).
"""
from collections import deque
from pathlib import Path

import numpy as np
from PIL import Image, ImageFilter

# Colour distance from the surround that still counts as background. Sprig's
# pale body sits close to the cream, so it gets a tighter threshold.
TOLERANCE = {'nova': 40, 'sprig': 18, 'mallow': 40, 'pip': 40}


def matte(frame: Image.Image, tol: float) -> Image.Image:
    rgb = np.asarray(frame.convert('RGB')).astype(int)
    h, w, _ = rgb.shape
    edges = np.concatenate([rgb[0], rgb[-1], rgb[:, 0], rgb[:, -1]])
    bg = np.median(edges, axis=0)
    dist = np.sqrt(((rgb - bg) ** 2).sum(-1))
    near = dist < tol
    mask = np.zeros((h, w), bool)
    queue = deque([(y, x) for y in (0, h - 1) for x in range(w)]
                  + [(y, x) for x in (0, w - 1) for y in range(h)])
    while queue:
        y, x = queue.popleft()
        if mask[y, x] or not near[y, x]:
            continue
        mask[y, x] = True
        for dy, dx in ((1, 0), (-1, 0), (0, 1), (0, -1)):
            ny, nx = y + dy, x + dx
            if 0 <= ny < h and 0 <= nx < w and not mask[ny, nx]:
                queue.append((ny, nx))
    alpha = np.asarray(Image.fromarray(np.where(mask, 0, 255).astype(np.uint8))
                       .filter(ImageFilter.GaussianBlur(1.2))).astype(float)
    edge = (alpha > 0) & (alpha < 255)
    alpha[edge] = np.minimum(alpha[edge], np.clip(dist[edge] / tol * 255, 0, 255))
    out = frame.convert('RGBA')
    out.putalpha(Image.fromarray(alpha.astype(np.uint8)))
    return out


def main() -> None:
    root = Path(__file__).resolve().parent.parent / 'assets' / 'personas'
    (root / 'cutout').mkdir(exist_ok=True)
    for pid, tol in TOLERANCE.items():
        src = Image.open(root / 'calls' / f'{pid}-listening.webp')
        frames, durations = [], []
        for i in range(src.n_frames):
            src.seek(i)
            frames.append(matte(src, tol))
            durations.append(src.info.get('duration', 40))
        dst = root / 'cutout' / f'{pid}-listening.webp'
        frames[0].save(dst, save_all=True, append_images=frames[1:],
                       duration=durations, loop=0, quality=64, method=6,
                       lossless=False)
        print(dst.name, len(frames), dst.stat().st_size)


if __name__ == '__main__':
    main()
