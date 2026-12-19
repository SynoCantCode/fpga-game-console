# make_mlp.py: pack the detail level files of a model into one .MLP
# usage: python make_mlp.py OUT.MLP LEVEL0.MDL LEVEL1.MDL [LEVEL2.MDL] [--borders 8,20] [--margin 1.0]
import struct
import sys

TAGS = (b"RMDL", b"RTRR")


# the whole file as it is, checked and cut to the size its header says
def whole(data):
    if len(data) < 32 or data[:4] not in TAGS:
        raise SystemExit("make_mlp: not a .MDL or .TRR file")
    size = 32 + struct.unpack("<I", data[8:12])[0]
    if len(data) < size:
        raise SystemExit("make_mlp: a file is cut short")
    return data[:size]


# the pack as bytes from the level files' bytes, best level first
def pack(files, borders=None, margin=None):
    if not 1 <= len(files) <= 3:
        raise SystemExit("make_mlp: a pack holds 1 to 3 files")
    borders = borders or []
    body = b"\x00" * 32
    for data in files:
        entry = whole(data)
        body += entry + b"\x00" * (-len(entry) % 64)
    near = round(borders[0] * 100) if len(borders) > 0 else 0
    far = round(borders[1] * 100) if len(borders) > 1 else 0
    margin_hundredths = round(margin * 100) if margin is not None else 0
    header = b"RMLP" + struct.pack("<7I", 1, len(body), len(files), margin_hundredths, near, far, 0)
    return header + body


def main():
    words = sys.argv[1:]
    borders = None
    margin = None
    if "--borders" in words:
        at = words.index("--borders")
        borders = [float(text) for text in words[at + 1].split(",")]
        del words[at:at + 2]
    if "--margin" in words:
        at = words.index("--margin")
        margin = float(words[at + 1])
        del words[at:at + 2]
    if len(words) < 2:
        raise SystemExit("usage: python make_mlp.py OUT.MLP LEVEL0.MDL LEVEL1.MDL [LEVEL2.MDL] [--borders 8,20] [--margin 1.0]")
    files = [open(path, "rb").read() for path in words[1:]]
    data = pack(files, borders, margin)
    with open(words[0], "wb") as f:
        f.write(data)
    print("make_mlp: %d files, %d bytes" % (len(files), len(data)))


if __name__ == "__main__":
    main()
