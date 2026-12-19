# AI generated
# start a game that is on the console's game card, GAMES/FOLDER/GAME.BIN
# usage: python run_game.py FOLDER [SECONDS]
import os
import sys

# pc_link is in helpers
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "helpers"))
import pc_link

USAGE = "usage: python run_game.py FOLDER [SECONDS to watch]"


def main():
    args = sys.argv[1:]
    if not args or args[0] in ("-h", "--help"):
        print(USAGE)
        return 1
    watch = int(args[1]) if len(args) > 1 else 20
    with pc_link.open_port() as port:
        if not pc_link.knock(port, pc_link.RUN_KNOCK):
            return 1
        port.write(pc_link.folder_bytes(args[0]))
        port.flush()
        pc_link.show_until(port, ["home: ready"], watch)
    return 0


if __name__ == "__main__":
    sys.exit(main())
