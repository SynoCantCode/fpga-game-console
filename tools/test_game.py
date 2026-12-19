# AI generated
# run a game on the console without saving it, for quick tests
# usage: python test_game.py GAME.bin [FILE ...] [SECONDS]
# the files go into the folder first, the game is not saved
import sys
import os
import time

# pc_link is in helpers
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "helpers"))
import pc_link
import send_file

USAGE = "usage: python test_game.py GAME.bin [FILE ...] [SECONDS to watch] [--folder NAME]   default folder TESTRUN"


def main():
    args = sys.argv[1:]
    if not args or args[0] in ("-h", "--help"):
        print(USAGE)
        return 1
    folder = "TESTRUN"
    if "--folder" in args:
        at = args.index("--folder")
        folder = args[at + 1]
        del args[at:at + 2]
    game = open(args[0], "rb").read()
    watch = 20
    files = []
    for item in args[1:]:
        if item.isdigit():
            watch = int(item)
        else:
            files.append(item)
    with pc_link.open_port() as port:
        for path in files:
            if not send_file.send_one(port, folder, path):
                return 1
        if not pc_link.knock(port, pc_link.TEST_KNOCK):
            return 1
        port.write(pc_link.folder_bytes(folder))
        start = time.time()
        if not pc_link.send_data(port, game):
            return 1
        print("test_game: sent %d bytes in %.1f s" % (len(game), time.time() - start))
        pc_link.show_until(port, ["home: ready"], watch)
    return 0


if __name__ == "__main__":
    sys.exit(main())
