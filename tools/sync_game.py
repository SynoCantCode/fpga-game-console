# sync_game.py: build a game and send what changed in its card folder
# usage: python tools/sync_game.py NAME [--list] [--all] [--run] [--no-build]
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "helpers"))
ROOT = os.path.normpath(os.path.join(HERE, ".."))
LANGUAGE = os.path.join(ROOT, "language")
GAMES = os.path.join(ROOT, "programs", "games")

# the longest path the kernel takes
MOST_PATH_LETTERS = 40
# one piece of a card path
CARD_PIECE = re.compile(r"[A-Z0-9_\-]{1,8}(\.[A-Z0-9_\-]{1,3})?")

USAGE = "usage: python tools/sync_game.py NAME [--list] [--all] [--run] [--no-build]"


# the game's folders
def game_folders(name):
    game = os.path.join(GAMES, name)
    card = os.path.join(game, "card")
    if not os.path.isdir(card):
        raise SystemExit("sync_game: no %s, make it with  python tools/new_game.py %s" % (os.path.relpath(card, ROOT), name))
    return game, card


# compile src/main.riv into card/GAME.BIN
def build(game, card):
    source = os.path.join(game, "src", "main.riv")
    if not os.path.isfile(source):
        raise SystemExit("sync_game: no src/main.riv to build")
    print("sync_game: building src/main.riv")
    result = subprocess.run(["bash", "run.sh", source.replace("\\", "/"), "-game"], cwd=LANGUAGE,
                            capture_output=True, text=True)
    built = os.path.join(LANGUAGE, "build", "game", "main.bin")
    if result.returncode != 0 or not os.path.isfile(built):
        print(result.stdout[-2000:] + result.stderr[-2000:])
        raise SystemExit("sync_game: the build failed")
    shutil.copyfile(built, os.path.join(card, "GAME.BIN"))
    print("sync_game: card/GAME.BIN is %d bytes" % os.path.getsize(built))


# what is wrong with a card path or None
def card_path_problem(path):
    if len(path) > MOST_PATH_LETTERS:
        return "longer than %d letters" % MOST_PATH_LETTERS
    for piece in path.split("/"):
        if not CARD_PIECE.fullmatch(piece.upper()):
            return "%s is not a card name (8 letters, a dot, 3 letters)" % piece
    return None


# every file in card as a path
def card_files(card):
    files = []
    for folder, _, names in os.walk(card):
        for name in names:
            if name.startswith("."):
                continue
            full = os.path.join(folder, name)
            files.append(os.path.relpath(full, card).replace("\\", "/"))
    return sorted(files)


# a fingerprint of a file
def fingerprint(path):
    return hashlib.md5(open(path, "rb").read()).hexdigest()


# what the last sync sent
def read_record(game):
    path = os.path.join(game, ".synced")
    if not os.path.isfile(path):
        return {}
    return json.load(open(path))


def write_record(game, record):
    with open(os.path.join(game, ".synced"), "w", newline="\n") as f:
        json.dump(record, f, indent=1, sort_keys=True)


# the files that changed or are new
def files_to_send(card, record, send_all):
    chosen = []
    for path in card_files(card):
        problem = card_path_problem(path)
        if problem:
            print("sync_game: skipped %s: %s" % (path, problem))
            continue
        if send_all or record.get(path) != fingerprint(os.path.join(card, path)):
            chosen.append(path)
    return chosen


# send the files and note each one that got there
def send(name, game, card, record, paths):
    import pc_link
    import send_file
    with pc_link.open_port() as port:
        for path in paths:
            local = os.path.join(card, path)
            if not send_file.send_one(port, name, local, path.upper()):
                return False
            record[path] = fingerprint(local)
            write_record(game, record)
    return True


# start the game on the console
def run(name):
    import pc_link
    with pc_link.open_port() as port:
        if not pc_link.knock(port, pc_link.RUN_KNOCK):
            return False
        port.write(pc_link.folder_bytes(name))
        port.flush()
        pc_link.show_until(port, ["home: ready"], 20)
    return True


def main():
    args = sys.argv[1:]
    if not args or args[0] in ("-h", "--help"):
        print(USAGE)
        return 1
    name = args[0].upper()
    game, card = game_folders(name)
    if "--no-build" not in args:
        build(game, card)
    record = {} if "--all" in args else read_record(game)
    paths = files_to_send(card, record, "--all" in args)
    if not paths:
        print("sync_game: the console already has every file")
    else:
        print("sync_game: %d file(s) to send: %s" % (len(paths), ", ".join(paths)))
    if "--list" in args:
        return 0
    if paths and not send(name, game, card, record, paths):
        print("sync_game: stopped, run it again to send the rest")
        return 1
    if "--run" in args and not run(name):
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
