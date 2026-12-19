# AI generated
# delete files from GAMES/FOLDER on the console's game card, or the empty folder itself
# usage: python delete_file.py FOLDER [FILE ...]
import os
import sys

# pc_link is in helpers
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "helpers"))
import pc_link

USAGE = "usage: python delete_file.py FOLDER [FILE ...]   no files = delete the folder, it has to be empty"


# one delete, an empty name means the folder, true if the console did it
def delete_one(port, folder, name):
    if not pc_link.knock(port, pc_link.DELETE_KNOCK):
        return False
    port.write(pc_link.folder_bytes(folder))
    port.write(pc_link.file_bytes(name) if name else bytes([0]))
    port.flush()
    line = pc_link.show_until(port, ["deleted", "delete failed", "upload failed"], 10)
    pc_link.show_until(port, ["home: ready"], 5)
    return bool(line) and "kernel: deleted" in line


def main():
    args = sys.argv[1:]
    if not args or args[0] in ("-h", "--help"):
        print(USAGE)
        return 1
    folder = args[0]
    names = args[1:] or [""]
    with pc_link.open_port() as port:
        for name in names:
            if not delete_one(port, folder, name):
                return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
