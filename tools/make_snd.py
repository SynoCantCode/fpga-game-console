# make_snd.py: a WAV or a made up sound to .MON mono or .STE stereo
# usage: python make_snd.py IN.WAV OUT.STE [--gain 0.8] [--mono]
#        python make_snd.py --tone 440 0.5 OUT.MON [--nofade]
#        python make_snd.py --click OUT.MON
#        python make_snd.py --stereo-tones 440 660 3 OUT.STE
import os
import struct
import sys
import wave

import numpy as np

RATE = 48000
TAG = b"RSND"
VERSION = 1
LOUDEST = 32767


# the samples of a WAV file as floats from minus 1 to 1, one column for each channel (frames by channels), and the rate it had
def read_wav_channels(path):
    with wave.open(path, "rb") as wav:
        channels = wav.getnchannels()
        width = wav.getsampwidth()
        rate = wav.getframerate()
        raw = wav.readframes(wav.getnframes())
    if width == 1:
        data = (np.frombuffer(raw, dtype=np.uint8).astype(np.float64) - 128.0) / 128.0
    elif width == 2:
        data = np.frombuffer(raw, dtype="<i2").astype(np.float64) / 32768.0
    elif width == 3:
        bytes3 = np.frombuffer(raw, dtype=np.uint8).reshape(-1, 3)
        whole = bytes3[:, 0].astype(np.int32) | (bytes3[:, 1].astype(np.int32) << 8) | (bytes3[:, 2].astype(np.int32) << 16)
        whole = np.where(whole >= 1 << 23, whole - (1 << 24), whole)
        data = whole.astype(np.float64) / 8388608.0
    elif width == 4:
        data = np.frombuffer(raw, dtype="<i4").astype(np.float64) / 2147483648.0
    else:
        raise SystemExit("make_snd: %d byte samples are not supported" % width)
    return data.reshape(-1, channels), rate


# the samples of a WAV file as one mono column, the channels added into one, and the rate it had
def read_wav(path):
    data, rate = read_wav_channels(path)
    return data.mean(axis=1), rate


# the samples made to 48000 a second by working out the sound between two neighbors
def to_48000(data, rate):
    if rate == RATE:
        return data
    count = int(round(len(data) * RATE / rate))
    spots = np.arange(count) * (rate / RATE)
    return np.interp(spots, np.arange(len(data)), data)


# a sine note with its first and last 5 ms faded so it does not click, unless it will loop
def tone(hertz, seconds, fading=True):
    count = int(RATE * seconds)
    steps = np.arange(count)
    note = np.sin(2.0 * np.pi * hertz * steps / RATE) * 0.8
    fade = min(count // 2, int(RATE * 0.005))
    if fade > 0 and fading:
        ramp = np.linspace(0.0, 1.0, fade)
        note[:fade] *= ramp
        note[count - fade:] *= ramp[::-1]
    return note


# 40 ms of noise that dies away fast
def click():
    count = int(RATE * 0.04)
    generator = np.random.RandomState(7)
    noise = generator.uniform(-1.0, 1.0, count)
    return noise * np.exp(-np.arange(count) / (RATE * 0.008)) * 0.8


# the file's bytes for samples as floats from minus 1 to 1: a mono file for a list of samples, a stereo file for a list of left and right pairs (frames by 2)
def snd_bytes(data):
    channels = 1 if data.ndim == 1 else data.shape[1]
    whole = np.clip(np.round(data * LOUDEST), -LOUDEST, LOUDEST).astype("<i2")
    # a stereo list goes out a left, a right, a left, a right
    body = whole.reshape(-1).tobytes()
    frames = len(whole)
    header = TAG + struct.pack("<7I", VERSION, len(body), frames, RATE, channels, 16, 0)
    return header + body


# the name with the ending that fits the sound: .MON for mono, .STE for stereo, whatever ending it came with
def named_for(path, data):
    channels = 1 if data.ndim == 1 else data.shape[1]
    ending = ".MON" if channels == 1 else ".STE"
    stem, old = os.path.splitext(path)
    if old.upper() != ending:
        if old:
            print("make_snd: the sound is %s so %s is written as %s" % ("mono" if channels == 1 else "stereo", path, stem + ending))
        return stem + ending
    return path


def write_snd(path, data):
    path = named_for(path, data)
    with open(path, "wb") as out:
        out.write(snd_bytes(data))
    frames = len(data)
    kind = "mono" if data.ndim == 1 else "stereo"
    print("make_snd: %s, %s, %d samples, %.2f seconds, peak %.2f" % (path, kind, frames, frames / RATE, float(np.max(np.abs(data))) if frames else 0.0))


def main():
    args = sys.argv[1:]
    fading = "--nofade" not in args
    args = [a for a in args if a != "--nofade"]
    if len(args) == 4 and args[0] == "--tone":
        write_snd(args[3], tone(float(args[1]), float(args[2]), fading))
        return 0
    if len(args) == 2 and args[0] == "--click":
        write_snd(args[1], click())
        return 0
    if len(args) == 5 and args[0] == "--stereo-tones":
        left = tone(float(args[1]), float(args[3]), fading)
        right = tone(float(args[2]), float(args[3]), fading)
        write_snd(args[4], np.stack([left, right], axis=1))
        return 0
    mono = "--mono" in args
    args = [a for a in args if a != "--mono"]
    gain = 1.0
    if "--gain" in args:
        at = args.index("--gain")
        gain = float(args[at + 1])
        del args[at:at + 2]
    if len(args) != 2:
        print(__doc__)
        return 1
    data, rate = read_wav_channels(args[0])
    if mono or data.shape[1] == 1:
        data = data.mean(axis=1)
        write_snd(args[1], to_48000(data, rate) * gain)
        return 0
    if data.shape[1] != 2:
        raise SystemExit("make_snd: %d channels are not supported, use --mono" % data.shape[1])
    both = np.stack([to_48000(data[:, 0], rate), to_48000(data[:, 1], rate)], axis=1)
    write_snd(args[1], both * gain)
    return 0


if __name__ == "__main__":
    sys.exit(main())
