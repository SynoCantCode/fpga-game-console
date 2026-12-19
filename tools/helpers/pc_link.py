# AI generated
# the PC side of the link to the console, used by test_game send_file run_game delete_file
# the console only listens at home, when no game runs
import struct
import time
import serial

TEST_KNOCK = b"RVGM"
FILE_KNOCK = b"RVFL"
RUN_KNOCK = b"RVRN"
DELETE_KNOCK = b"RVDL"
READY = b"UPLOAD READY"
GO_FAST = b"GO FAST"
PORT = "COM11"
BAUD = 115200
# the data goes at this speed, both sides switch for it and back after
FAST_BAUD = 2000000


# open the port to the console
def open_port(name=PORT):
    return serial.Serial(name, BAUD, timeout=0.2)


# knock until the kernel says ready
def knock(port, knock_bytes, seconds=6):
    seen = b""
    give_up = time.time() + seconds
    next_knock = 0
    while time.time() < give_up:
        if time.time() >= next_knock:
            port.write(knock_bytes)
            next_knock = time.time() + 1.2
        seen += port.read(port.in_waiting or 1)
        if READY in seen:
            return True
        seen = seen[-200:]
    print("no answer, is the console at home with no game running")
    return False


# a name as its length then its letters
def name_bytes(text, most):
    name = text.upper().encode("ascii")
    if not 1 <= len(name) <= most:
        raise SystemExit("the name %s must be 1 to %d letters" % (text, most))
    return bytes([len(name)]) + name


# the folder name, 8 letters at most
def folder_bytes(text):
    return name_bytes(text, 8)


# the file's path inside the game's folder, 40 letters at most, like ROCK.TRR or MODELS/LEVEL1/ROCK.TRR
# the console makes any subfolder that is not there yet
def file_bytes(text):
    return name_bytes(text.replace("\\", "/"), 40)


# length, then at the fast speed the data and the sum of its bytes
def send_data(port, data):
    port.write(struct.pack("<I", len(data)))
    port.flush()
    if not wait_for(port, GO_FAST, 3):
        print("the console did not say GO FAST")
        return False
    port.baudrate = FAST_BAUD
    for i in range(0, len(data), 4096):
        port.write(data[i:i + 4096])
    port.write(struct.pack("<I", sum(data) & 0xFFFFFFFF))
    port.flush()
    # the last bytes leave the debugger chip before the speed changes back
    time.sleep(0.1)
    port.baudrate = BAUD
    return True


# read until the words come or time runs out
def wait_for(port, words, seconds):
    seen = b""
    end = time.time() + seconds
    while time.time() < end:
        seen += port.read(port.in_waiting or 1)
        if words in seen:
            return True
    return False


# print what the console says until a line has one of the words or time runs out
def show_until(port, words, seconds):
    end = time.time() + seconds
    while time.time() < end:
        line = port.readline().decode("ascii", "replace").rstrip()
        if not line or line.startswith("gpu:"):
            continue
        print(line)
        if any(word in line for word in words):
            return line
    return None


# how long a transfer may take at about 190 KB a second, with room to spare
def seconds_for(size):
    return 10 + size / 50000
