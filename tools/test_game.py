# AI generated
# run a game on the console without saving it, for quick tests
# usage: python test_game.py GAME.bin [SECONDS]
import sys
import time
import pc_link

USAGE = "usage: python test_game.py GAME.bin [SECONDS to watch]"


def main():
    args = sys.argv[1:]
    if not args or args[0] in ("-h", "--help"):
        print(USAGE)
        return 1
    game = open(args[0], "rb").read()
    watch = int(args[1]) if len(args) > 1 else 20
    with pc_link.open_port() as port:
        if not pc_link.knock(port, pc_link.TEST_KNOCK):
            return 1
        start = time.time()
        if not pc_link.send_data(port, game):
            return 1
        print("test_game: sent %d bytes in %.1f s" % (len(game), time.time() - start))
        pc_link.show_until(port, ["home: ready"], watch)
    return 0


if __name__ == "__main__":
    sys.exit(main())
