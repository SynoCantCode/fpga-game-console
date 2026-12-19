# make a font file for the console from a ttf font
# usage: python make_font.py FONT.ttf NAME.FNT [--size 1024] [--weight Bold] [--preview out.png]
import argparse
import struct

import numpy as np
from PIL import Image, ImageDraw, ImageFont

import make_texture

FIRST = 32
LETTERS = 96
COLUMNS = 12
ROWS = 8
HEADER = 128


def load(path, pixels, weight):
    font = ImageFont.truetype(path, pixels)
    if weight:
        font.set_variation_by_name(weight)
    return font


# the biggest font that fits every letter inside one box
def fit_font(path, weight, box_w, box_h, pad):
    pixels = box_h
    while pixels > 4:
        font = load(path, pixels, weight)
        up, down = font.getmetrics()
        widest = max(font.getlength(chr(c)) for c in range(FIRST, FIRST + LETTERS - 1))
        if up + down <= box_h - 2 * pad and widest <= box_w - 2 * pad:
            return font
        pixels -= 1
    raise SystemExit("the font does not fit, try a bigger --size")


def main():
    parser = argparse.ArgumentParser(description="A ttf font -> a .FNT for the console")
    parser.add_argument("font")
    parser.add_argument("out")
    parser.add_argument("--size", type=int, default=1024, choices=[256, 512, 1024])
    parser.add_argument("--weight", help="like Bold for fonts that have several")
    parser.add_argument("--preview", help="write the letter picture as a png")
    args = parser.parse_args()

    box_w, box_h = args.size // COLUMNS, args.size // ROWS
    pad = max(2, box_h // 16)
    font = fit_font(args.font, args.weight, box_w, box_h, pad)

    mask = Image.new("L", (args.size, args.size), 0)
    widths = []
    for k in range(LETTERS):
        letter = chr(FIRST + k) if FIRST + k < 127 else " "
        widths.append(int(round(font.getlength(letter))))
        box = Image.new("L", (box_w, box_h), 0)
        ImageDraw.Draw(box).text((pad, pad), letter, font=font, fill=255)
        mask.paste(box, ((k % COLUMNS) * box_w, (k // COLUMNS) * box_h))

    # white everywhere so the small copies do not get dark edges
    rgba = np.full((args.size, args.size, 4), 255, dtype=np.int64)
    rgba[..., 3] = np.asarray(mask)
    texture, _ = make_texture.make(rgba, make_texture.FORMATS["4444"], False, 1)

    up, down = font.getmetrics()
    header = b"RFNT" + struct.pack("<III", 1, up + down, pad) + bytes(widths)
    header += bytes(HEADER - len(header))
    with open(args.out, "wb") as f:
        f.write(header + texture)
    if args.preview:
        Image.fromarray(np.asarray(mask)).save(args.preview)
    print("%s: letters %d tall in a %d picture, %d bytes" % (args.out, up + down, args.size, HEADER + len(texture)))


if __name__ == "__main__":
    main()
