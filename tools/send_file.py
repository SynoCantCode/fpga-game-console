# AI generated
# put files on the console's game card in GAMES/FOLDER, one after another
# usage: python send_file.py FOLDER FILE [FILE ...]
import os
import sys
import time
import pc_link

USAGE = "usage: python send_file.py FOLDER FILE [FILE ...]   like  send_file.py MYGAME GAME.BIN ROCK.TRR"


# one file into the folder, true if the console wrote it
def send_one(port, folder, path):
    data = open(path, "rb").read()
    name = os.path.basename(path)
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
    with pc_link.open_port() as port:
        for path in args[1:]:
            if not send_one(port, folder, path):
                return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
