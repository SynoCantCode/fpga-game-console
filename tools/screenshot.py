# screenshot.py: PNG pictures from what os.screenshot sent over the serial line
# usage: python tools/screenshot.py LOG OUTFOLDER [NAME]
import os
import re
import sys

from PIL import Image

WIDE, HIGH = 1280, 720


# the color of a hex word as red, green and blue
def rgb(word):
    value = int(word, 16) & 0xFFFFFFFF
    return ((value >> 16) & 255, (value >> 8) & 255, value & 255)


# every buffer in the log as (buffer number, picture), a buffer cut short keeps the rows it has
def read_buffers(text):
    found = []
    picture = None
    which = 0
    for line in text.splitlines():
        line = line.strip()
        start = re.match(r"SHOT (\d+)$", line)
        if start:
            which = int(start.group(1))
            picture = Image.new("RGB", (WIDE, HIGH))
            continue
        if line == "SHOT END" and picture is not None:
            found.append((which, picture))
            picture = None
            continue
        if picture is not None and line.startswith("R "):
            words = line.split()
            row = int(words[1])
            x = 0
            for i in range(2, len(words) - 1, 2):
                run = int(words[i])
                color = rgb(words[i + 1])
                for k in range(run):
                    if x + k < WIDE:
                        picture.putpixel((x + k, row), color)
                x += run
    return found


def main():
    log, out = sys.argv[1], sys.argv[2]
    name = sys.argv[3] if len(sys.argv) > 3 else "shot"
    os.makedirs(out, exist_ok=True)
    found = read_buffers(open(log, errors="replace").read())
    for count, (which, picture) in enumerate(found):
        path = os.path.join(out, "%s_%d_%d.png" % (name, count, which))
        picture.save(path)
        print("screenshot: wrote " + path)
    if not found:
        print("screenshot: no buffers in " + log)


main()
