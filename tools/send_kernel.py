# send_kernel.py: put a new kernel on the os card over the link
# usage: python tools/send_kernel.py [KERNEL.BIN]
# the old one is kept as a backup and the new one starts at the next restart
import os
import sys

# pc_link is in helpers
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "helpers"))
import pc_link

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT = os.path.join(HERE, "..", "language", "build", "kernel", "kernel.bin")
KERNEL_KNOCK = b"RVKN"


def main():
    path = sys.argv[1] if len(sys.argv) > 1 else DEFAULT
    data = open(path, "rb").read()
    print("send_kernel: %s, %d bytes" % (os.path.normpath(path), len(data)))
    with pc_link.open_port() as port:
        if not pc_link.knock(port, KERNEL_KNOCK):
            print("send_kernel: the console did not answer, is it at home (restart it if a game runs)?")
            return 1
        # a kernel upload looks like a file upload, the folder and the name are not used
        port.write(pc_link.folder_bytes("OS"))
        port.write(pc_link.file_bytes("KERNEL.BIN"))
        if not pc_link.send_data(port, data):
            return 1
        line = pc_link.show_until(port, ["new kernel installed", "NOT installed", "did NOT read back", "upload failed"], pc_link.seconds_for(len(data)) + 30)
        if line and "new kernel installed" in line:
            print("send_kernel: done, restart the console to start the new kernel")
            return 0
        print("send_kernel: the kernel was not installed, see the lines above")
        return 1


if __name__ == "__main__":
    sys.exit(main())
