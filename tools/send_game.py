# AI generated
import struct
import sys
import time
import serial

KNOCK = b"RVGM"
INSTALL_KNOCK = b"RVIN"
READY = b"UPLOAD READY"


# knock until the kernel says ready
def wait_for_ready(port, seconds, knock):
    seen = b""
    give_up = time.time() + seconds
    next_knock = 0
    while time.time() < give_up:
        if time.time() >= next_knock:
            port.write(knock)
            next_knock = time.time() + 1.2
        seen += port.read(port.in_waiting or 1)
        if READY in seen:
            return True
        seen = seen[-200:]
    return False


# send length then game then checksum
def send(port, game):
    port.write(struct.pack("<I", len(game)))
    for i in range(0, len(game), 1024):
        port.write(game[i:i + 1024])
    port.write(struct.pack("<I", sum(game) & 0xFFFFFFFF))
    port.flush()


# print what the board says
def show_output(port, seconds):
    end = time.time() + seconds
    while time.time() < end:
        line = port.readline()
        if line:
            print(line.decode("ascii", "replace").rstrip())


# folder name 1 to 8 letters
def folder_name(text):
    name = text.upper()
    if not 1 <= len(name) <= 8:
        raise SystemExit("send_game: the folder name must be 1 to 8 letters")
    return name


USAGE = "usage: python send_game.py GAME.bin [--install NAME] [PORT] [SECONDS]"


def main():
    args = sys.argv[1:]
    if not args or args[0] in ("-h", "--help"):
        print(USAGE)
        return 1
    folder = None
    if "--install" in args:
        at = args.index("--install")
        folder = folder_name(args[at + 1])
        del args[at:at + 2]
    path = args[0]
    name = args[1] if len(args) > 1 else "COM11"
    watch = int(args[2]) if len(args) > 2 else 20
    game = open(path, "rb").read()
    knock = INSTALL_KNOCK if folder else KNOCK
    with serial.Serial(name, 115200, timeout=0.2) as port:
        print("send_game: knocking...")
        if not wait_for_ready(port, 6, knock):
            print("send_game: no answer (is the kernel with the upload on the board?)")
            return 1
        start = time.time()
        if folder:
            print("send_game: installing into GAMES/%s" % folder)
            port.write(bytes([len(folder)]) + folder.encode("ascii"))
        print("send_game: sending %d bytes" % len(game))
        send(port, game)
        print("send_game: sent in %.1f s" % (time.time() - start))
        show_output(port, watch)
    return 0


if __name__ == "__main__":
    sys.exit(main())
