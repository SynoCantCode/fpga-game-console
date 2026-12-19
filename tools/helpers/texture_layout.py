# AI generated
import numpy as np

RGB565, ARGB1555, ARGB4444 = 0, 1, 2
SHADOW = 3
REPEAT, CLAMP, MIRROR = 0, 1, 2


def pack(rgba, fmt):
    r, g, b, a = [np.asarray(c, dtype=np.int64) for c in rgba]
    if fmt == RGB565: return ((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3)
    if fmt == ARGB1555: return ((a >> 7) << 15) | ((r >> 3) << 10) | ((g >> 3) << 5) | (b >> 3)
    if fmt == SHADOW: return ((a >> 4) << 12) | ((r & 15) << 8)
    return ((a >> 4) << 12) | ((r >> 4) << 8) | ((g >> 4) << 4) | (b >> 4)


def widen(v, bits):
    v = np.asarray(v, dtype=np.int64)
    if bits == 1: return v * 255
    out = v << (8 - bits)
    have = bits
    while have < 8:
        out = out | (out >> have); have *= 2
    return out & 255


def unpack(t, fmt):
    t = np.asarray(t, dtype=np.int64)
    if fmt == RGB565: return widen(t >> 11, 5), widen((t >> 5) & 63, 6), widen(t & 31, 5), np.full_like(t, 255)
    if fmt == ARGB1555: return widen((t >> 10) & 31, 5), widen((t >> 5) & 31, 5), widen(t & 31, 5), widen(t >> 15, 1)
    if fmt == SHADOW: return (t >> 8) & 15, np.zeros_like(t), np.zeros_like(t), widen(t >> 12, 4)
    return widen((t >> 8) & 15, 4), widen((t >> 4) & 15, 4), widen(t & 15, 4), widen(t >> 12, 4)


def level_size(log2w, log2h, level):
    return max(1, (1 << log2w) >> level), max(1, (1 << log2h) >> level)


def levels_of(log2w, log2h):
    return max(log2w, log2h) + 1


def groups(log2w, log2h, level):
    w, h = level_size(log2w, log2h, level)
    return max(1, w // 32), max(1, h // 32)


def room(log2w, log2h):
    gx, gy = groups(log2w, log2h, 0)
    return 64 * gx * gy


def level_start(log2w, log2h, level):
    s2 = 2 * room(log2w, log2h)
    return s2 - (s2 >> level)


def burst_of(log2w, log2h, level, x, y):
    gx, _ = groups(log2w, log2h, level)
    bx, by = x >> 2, y >> 2
    burst = level_start(log2w, log2h, level) + 64 * ((by >> 3) * gx + (bx >> 3)) + 8 * (by & 7) + (bx & 7)
    return burst, 16 * ((y & 3) * 4 + (x & 3))


def bursts_total(log2w, log2h):
    last = levels_of(log2w, log2h) - 1
    return burst_of(log2w, log2h, last, 0, 0)[0] + 1


def mipmaps(rgba):
    out = [np.asarray(rgba, dtype=np.int64)]
    while out[-1].shape[0] > 1 or out[-1].shape[1] > 1:
        a = out[-1]
        if a.shape[0] > 1: a = (a[0::2] + a[1::2] + 1) >> 1
        if a.shape[1] > 1: a = (a[:, 0::2] + a[:, 1::2] + 1) >> 1
        out.append(a)
    return out


def build(rgba, fmt):
    h, w = rgba.shape[:2]
    log2w, log2h = w.bit_length() - 1, h.bit_length() - 1
    assert (1 << log2w) == w and (1 << log2h) == h and 3 <= log2w <= 10 and 3 <= log2h <= 10, "sizes: powers of two, 8 .. 1,024"
    memory = {}; texel_levels = []
    for level, picture in enumerate(mipmaps(rgba)):
        texels = pack([picture[..., k] for k in range(4)], fmt)
        texel_levels.append(texels)
        for y in range(texels.shape[0]):
            for x in range(texels.shape[1]):
                burst, bit = burst_of(log2w, log2h, level, x, y)
                memory[burst] = memory.get(burst, 0) | (int(texels[y, x]) << bit)
    return memory, texel_levels


def build_shadow(coverage, rank):
    coverage = np.asarray(coverage, dtype=np.int64); rank = np.asarray(rank, dtype=np.int64)
    h, w = coverage.shape
    log2w, log2h = w.bit_length() - 1, h.bit_length() - 1
    assert (1 << log2w) == w and (1 << log2h) == h and 3 <= log2w <= 10 and 3 <= log2h <= 10
    texels = (coverage << 12) | (rank << 8)
    memory = {}
    for y in range(h):
        for x in range(w):
            burst, bit = burst_of(log2w, log2h, 0, x, y)
            memory[burst] = memory.get(burst, 0) | (int(texels[y, x]) << bit)
    return memory, [texels]


def bursts_level0(log2w, log2h):
    return room(log2w, log2h)


def description(start, log2w, log2h, fmt, bilinear=1, edge_u=REPEAT, edge_v=REPEAT, texture_only=0, cutout=0, reflect=0):
    return (start | (log2w << 25) | (log2h << 29) | (fmt << 33) | (bilinear << 35) | (edge_u << 36) | (edge_v << 38)
            | (texture_only << 40) | (cutout << 41) | (reflect << 42))


def register_words(slot, start, log2w, log2h, fmt, bilinear=1, edge_u=REPEAT, edge_v=REPEAT, texture_only=0, cutout=0, reflect=0):
    return start * 32, (slot | (log2w << 8) | (log2h << 12) | (fmt << 16) | (bilinear << 18) | (edge_u << 19) | (edge_v << 21)
                   | (texture_only << 23) | (cutout << 24) | (reflect << 25))


def self_test():
    wrong = 0
    for log2w in range(3, 11):
        for log2h in range(3, 11):
            s = room(log2w, log2h); seen = set()
            for level in range(levels_of(log2w, log2h)):
                w, h = level_size(log2w, log2h, level)
                first, last = level_start(log2w, log2h, level), level_start(log2w, log2h, level) + (s >> level)
                xs, ys = np.meshgrid(np.arange(w), np.arange(h))
                gx, _ = groups(log2w, log2h, level)
                bx, by = xs >> 2, ys >> 2
                bursts = first + 64 * ((by >> 3) * gx + (bx >> 3)) + 8 * (by & 7) + (bx & 7)
                places = set((bursts * 16 + (ys & 3) * 4 + (xs & 3)).ravel().tolist())
                if len(places) != w * h or (places & seen) or bursts.min() < first or bursts.max() >= max(last, first + 1):
                    wrong += 1
                    print("  WRONG layout: %d x %d level %d" % (1 << log2w, 1 << log2h, level))
                seen |= places
    print("every size 8 .. 1,024 both ways (64 shapes, every level): layouts wrong: %d" % wrong)
    rng = np.random.default_rng(5); bad = 0; checked = 0
    for (w, h), fmt in (((64, 64), RGB565), ((256, 8), ARGB1555), ((8, 128), ARGB4444), ((32, 16), RGB565)):
        picture = rng.integers(0, 256, (h, w, 4))
        memory, levels = build(picture, fmt)
        log2w, log2h = w.bit_length() - 1, h.bit_length() - 1
        for level, texels in enumerate(levels):
            for y in range(texels.shape[0]):
                for x in range(texels.shape[1]):
                    burst, bit = burst_of(log2w, log2h, level, x, y)
                    checked += 1
                    if (memory[burst] >> bit) & 0xFFFF != int(texels[y, x]): bad += 1
        if max(memory) + 1 != bursts_total(log2w, log2h): bad += 1
    print("4 pictures packed and read back (%d texels): wrong: %d" % (checked, bad))
    by_hand = {(6, 6, 0, 5, 9): (17, 80),
               (6, 6, 1, 0, 0): (256, 0),
               (6, 6, 2, 5, 2): (385, 144),
               (6, 6, 6, 0, 0): (504, 0),
               (8, 8, 0, 100, 37): (713, 64),
               (8, 3, 0, 255, 7): (463, 240),
               (10, 10, 1, 511, 511): (65536 + 16383, 240)}
    hand_bad = sum(1 for k, v in by_hand.items() if burst_of(*k) != v)
    print("places worked out by hand (%d): wrong: %d" % (len(by_hand), hand_bad))
    fmt_bad = 0
    for fmt in (RGB565, ARGB1555, ARGB4444):
        t = np.arange(65536)
        if not np.array_equal(pack(unpack(t, fmt), fmt), t if fmt != RGB565 else t): fmt_bad += 1
    r, g, b, a = unpack(np.array([0xFFFF, 0x0000, 0x8410]), RGB565)
    if r.tolist() != [255, 0, 132] or g.tolist() != [255, 0, 130] or b.tolist() != [255, 0, 132]: fmt_bad += 1
    print("formats (all 65,536 texels of each unpacked and packed again; white, black, mid grey): wrong: %d" % fmt_bad)
    start, word = register_words(200, 0x123456, 10, 3, ARGB4444, 1, MIRROR, CLAMP, 1, 1)
    d = description(0x123456, 10, 3, ARGB4444, 1, MIRROR, CLAMP, 1, 1)
    from_words = (start >> 5) | ((word >> 8) << 25)
    desc_bad = int(from_words != d or (word & 255) != 200 or d >> 42 != 0 or start != 0x123456 * 32)
    print("description = TEXTURE_BASE + TEXTURE_SLOT's bits 8 and up: wrong: %d" % desc_bad)
    print("sizes: 64 x 64: %d bursts; 256 x 256: %d; 1,024 x 1,024: %d (%.1f MB)"
          % (bursts_total(6, 6), bursts_total(8, 8), bursts_total(10, 10), bursts_total(10, 10) * 32 / 1e6))
    ok = (wrong == 0 and bad == 0 and hand_bad == 0 and fmt_bad == 0 and desc_bad == 0)
    print("PASSED: every check is right" if ok else "FAILED")
    return ok


if __name__ == "__main__":
    import sys
    sys.exit(0 if self_test() else 1)
