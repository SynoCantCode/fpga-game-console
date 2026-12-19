# make_mat.py: writes a bare .MAT file: 32 bytes, all header
# usage: python make_mat.py OUT.MAT SHINE REFLECT      (each 0 to 3)
# word 0 RMAT, word 1 version 1, word 2 data bytes 0, word 3 shine, word 4 reflect, words 5 to 7 spare
import struct
import sys


def main():
    if len(sys.argv) != 4:
        print("usage: python make_mat.py OUT.MAT SHINE REFLECT")
        return 1
    path = sys.argv[1]
    shine = int(sys.argv[2])
    reflect = int(sys.argv[3])
    if not (0 <= shine <= 3 and 0 <= reflect <= 3):
        print("shine and reflect are each 0 to 3")
        return 1
    with open(path, "wb") as f:
        f.write(b"RMAT" + struct.pack("<7I", 1, 0, shine, reflect, 0, 0, 0))
    print("made %s: shine %d, reflect %d, 32 bytes" % (path, shine, reflect))
    return 0


if __name__ == "__main__":
    sys.exit(main())
