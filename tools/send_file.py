# AI generated
# put files on the console's game card in GAMES/FOLDER, one after another
# usage: python send_file.py FOLDER FILE [FILE ...] [--into SUBFOLDER]
#   --into puts the files in a subfolder of the game's folder, like --into MODELS/LEVEL1
import os
import sys
import time

# pc_link is in helpers
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "helpers"))
import pc_link

USAGE = "usage: python send_file.py FOLDER FILE [FILE ...] [--into SUBFOLDER]   like  send_file.py MYGAME ROCK.MDL --into MODELS"


# one file into the folder, true if the console wrote it
# card_path is where it goes inside the game's folder, the file's own name when left out
def send_one(port, folder, path, card_path=None):
    data = open(path, "rb").read()
    name = card_path or os.path.basename(path)
    if not pc_link.knock(port, pc_link.FILE_KNOCK):
        return False
    port.write(pc_link.folder_bytes(folder))
    port.write(pc_link.file_bytes(name))
    start = time.time()
    if not pc_link.send_data(port, data):
        return False
    line = pc_link.show_until(port, ["file written", "upload failed"], pc_link.seconds_for(len(data)))
    if line and "file written" in line:
        print("send_file: %s, %d bytes in %.1f s" % (name.upper(), len(data), time.time() - start))
        pc_link.show_until(port, ["home: ready"], 5)
        return True
    print("send_file: %s was not written" % name)
    return False


def main():
    args = sys.argv[1:]
    if len(args) < 2 or args[0] in ("-h", "--help"):
        print(USAGE)
        return 1
    folder = args[0]
    files = args[1:]
    into = ""
    if "--into" in files:
        at = files.index("--into")
        into = files[at + 1].strip("/\\") + "/"
        files = files[:at] + files[at + 2:]
    with pc_link.open_port() as port:
        for path in files:
            if not send_one(port, folder, path, into + os.path.basename(path)):
                return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
