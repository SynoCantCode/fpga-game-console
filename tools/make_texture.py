# AI generated
import argparse
import os
import struct
import sys
import numpy as np
from PIL import Image

# texture_layout.py: next to this file, or in the gpu tests
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "hardware", "gpu", "test", "texture"))
sys.path.insert(0, HERE)
# the scripts only other scripts call are in helpers
sys.path.insert(0, os.path.join(HERE, "helpers"))
import texture_layout as L

VERSION = 1
FORMATS = {"565": L.RGB565, "1555": L.ARGB1555, "4444": L.ARGB4444}
BITS = {L.RGB565: (5, 6, 5, 0), L.ARGB1555: (5, 5, 5, 1), L.ARGB4444: (4, 4, 4, 4)}     # bits kept: r, g, b, a
PATTERN = np.array([[0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]])     # the 4 x 4 order (0 .. 15)


def power_of_two(n):
    return 8 <= n <= 1024 and (n & (n - 1)) == 0


def pick_format(rgba):
    alpha = rgba[..., 3]
    if (alpha == 255).all(): return L.RGB565
    if ((alpha == 0) | (alpha == 255)).all(): return L.ARGB1555
    return L.ARGB4444


# mix colors in a 4x4 pattern to hide bands
def dither(level, fmt):
    h, w = level.shape[:2]
    spread = PATTERN[np.arange(h)[:, None] % 4, np.arange(w)[None, :] % 4]             # 0 .. 15
    out = level.copy()
    for channel, bits in enumerate(BITS[fmt]):
        if bits in (0, 1): continue                                                    # (the cutout bit stays sharp)
        top = (1 << bits) - 1                                                          # the highest kept step
        step = np.minimum(top, (level[..., channel] * top * 16 + spread * 255 + 127) // (255 * 16))
        out[..., channel] = L.widen(step, bits)
    return out


# 32 byte header: tag version bytes log2w log2h format spare spare
def header(data_bytes, log2w, log2h, fmt, smooth):
    return b"RTEX" + struct.pack("<7I", VERSION, data_bytes, log2w, log2h, fmt, smooth, 0)


# build the file bytes and the preview
def make(rgba, fmt, use_dither, smooth):
    h, w = rgba.shape[:2]
    log2w, log2h = w.bit_length() - 1, h.bit_length() - 1
    memory = {}; shown = None
    for level, picture in enumerate(L.mipmaps(rgba)):
        if use_dither: picture = dither(picture, fmt)
        texels = L.pack([picture[..., k] for k in range(4)], fmt)
        if level == 0: shown = np.stack(L.unpack(texels, fmt), axis=-1).astype(np.uint8)
        for y in range(texels.shape[0]):
            for x in range(texels.shape[1]):
                burst, bit = L.burst_of(log2w, log2h, level, x, y)
                memory[burst] = memory.get(burst, 0) | (int(texels[y, x]) << bit)
    total = L.bursts_total(log2w, log2h)
    data = bytearray(total * 32)
    for burst, value in memory.items():
        data[burst * 32:burst * 32 + 32] = value.to_bytes(32, "little")
    return header(len(data), log2w, log2h, fmt, smooth) + bytes(data), shown


def main():
    parser = argparse.ArgumentParser(description="A picture -> a texture file for the console's GPU")
    parser.add_argument("picture"); parser.add_argument("texture")
    parser.add_argument("--format", choices=sorted(FORMATS), help="565, 1555 or 4444 (default: from the picture's alpha)")
    parser.add_argument("--size", help="WxH: shrink or stretch to this first (powers of two, 8 .. 1024)")
    parser.add_argument("--dither", action="store_true", help="hide the bands in slow gradients")
    parser.add_argument("--blocky", action="store_true", help="sharp pixels up close instead of smooth")
    parser.add_argument("--preview", help="write level 0 as the GPU will show it")
    args = parser.parse_args()

    picture = Image.open(args.picture).convert("RGBA")
    if args.size:
        w, h = (int(n) for n in args.size.lower().split("x"))
        picture = picture.resize((w, h), Image.LANCZOS)
    w, h = picture.size
    if not (power_of_two(w) and power_of_two(h)):
        sys.exit("%s is %d x %d: the width and height must each be a power of two from 8 to 1,024 "
                 "(use --size, for example --size %dx%d)" % (args.picture, w, h,
                 min(1024, max(8, 1 << round(np.log2(w)))), min(1024, max(8, 1 << round(np.log2(h))))))
    rgba = np.asarray(picture, dtype=np.int64)
    fmt = FORMATS[args.format] if args.format else pick_format(rgba)
    data, shown = make(rgba, fmt, args.dither, 0 if args.blocky else 1)
    with open(args.texture, "wb") as f: f.write(data)
    if args.preview: Image.fromarray(shown, "RGBA").save(args.preview)
    name = {v: k for k, v in FORMATS.items()}[fmt]
    log2w, log2h = w.bit_length() - 1, h.bit_length() - 1
    print("%s: %d x %d, format %s, %d levels, %d bytes with the header%s%s"
          % (args.texture, w, h, name, L.levels_of(log2w, log2h), len(data), ", dithered" if args.dither else "",
             ", blocky" if args.blocky else ", smooth"))


if __name__ == "__main__":
    main()
