# new_game.py: make the folders of a new game
# usage: python tools/new_game.py NAME ["Title"]
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
GAMES = os.path.join(HERE, "..", "programs", "games")
TOP_FOLDERS = ["MODELS", "TEXTURES", "SOUNDS", "SCENES", "FONTS"]

STARTER = """// {name}: a new game
include os
include print

fn int main()
    print.print("{name}: hello")
    print.nl()
    return 0
endfn
"""


# true for a folder name the card can hold
def good_folder_name(name):
    return re.fullmatch(r"[A-Z0-9_]{1,8}", name) is not None


# make a folder if it is not there
def make(path):
    os.makedirs(path, exist_ok=True)


# write a file if it is not there
def write_new(path, text):
    if os.path.exists(path):
        print("new_game: kept %s, it is already there" % os.path.relpath(path, GAMES))
        return
    with open(path, "w", newline="\n") as f:
        f.write(text)


def main():
    args = sys.argv[1:]
    if not args or args[0] in ("-h", "--help"):
        print("usage: python tools/new_game.py NAME [\"Title\"]   like  new_game.py RACER \"Super Racer\"")
        return 1
    name = args[0].upper()
    if not good_folder_name(name):
        print("new_game: %s must be 1 to 8 letters or digits" % args[0])
        return 1
    title = args[1] if len(args) > 1 else name.title()
    game = os.path.join(GAMES, name)
    make(os.path.join(game, "src"))
    make(os.path.join(game, "art"))
    for folder in TOP_FOLDERS:
        make(os.path.join(game, "card", folder))
        # so git keeps the folder
        write_new(os.path.join(game, "card", folder, ".keep"), "")
    write_new(os.path.join(game, "src", "main.riv"), STARTER.format(name=name))
    write_new(os.path.join(game, "card", "INFO.TXT"), "name=%s;\n" % title)
    print("new_game: made programs/games/%s" % name)
    print("  code:   src/main.riv")
    print("  files:  card/ (MODELS, TEXTURES, SOUNDS, SCENES, FONTS, INFO.TXT)")
    print("  send:   python tools/sync_game.py %s" % name)
    return 0


if __name__ == "__main__":
    sys.exit(main())
