"""Derive the call-screen Star Beast clips from approved PNG sequences.

Usage: python3 -I scripts/derive-pet-clips.py <idle-seq-dir> <star-seq-dir> <out-dir>

Each sequence directory holds a transparent 480x480, 30 fps PNG sequence: the
idle loop shown while a call connects, and the chest star lighting up, played
once when the call connects. Each becomes an animated WebP at 15 fps and
360x360 with a light green despill on semi-transparent edge pixels, written as
connecting.webp and connected.webp. The output is deterministic for the same
inputs and Pillow version.

The derived files are character media: record each output's SHA-256 in
docs/ASSET_PUBLICATION.md before committing a changed version.
"""

import os
import sys

from PIL import Image

SIZE = 360
STEP = 2  # 30 fps source -> 15 fps
FRAME_MS = 1000 * STEP // 30


def despill(frame: Image.Image) -> Image.Image:
    """Pull green back to the stronger of red/blue on soft edge pixels."""
    px = frame.load()
    w, h = frame.size
    for y in range(h):
        for x in range(w):
            r, g, b, a = px[x, y]
            if 0 < a < 255 and g > max(r, b):
                px[x, y] = (r, max(r, b), b, a)
    return frame


def derive(source: str, target: str) -> None:
    names = sorted(n for n in os.listdir(source) if n.endswith(".png"))
    frames = [
        despill(
            Image.open(os.path.join(source, name))
            .convert("RGBA")
            .resize((SIZE, SIZE), Image.Resampling.LANCZOS)
        )
        for name in names[::STEP]
    ]
    if not frames:
        sys.exit(f"{source}: no PNG frames found")
    frames[0].save(
        target,
        save_all=True,
        append_images=frames[1:],
        duration=FRAME_MS,
        loop=0,
        quality=82,
        alpha_quality=90,
        method=6,
        exact=False,
    )
    print(f"{target}: {len(frames)} frames, {os.path.getsize(target)} bytes")


def main() -> None:
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    idle, star, out = sys.argv[1:4]
    os.makedirs(out, exist_ok=True)
    derive(idle, os.path.join(out, "connecting.webp"))
    derive(star, os.path.join(out, "connected.webp"))


if __name__ == "__main__":
    main()
