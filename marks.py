#!/usr/bin/python3
"""Mark the frames where a player may start showing more of a video's temporal layers.

  python3 marks.py <video.mov>     edits the file in place; the picture data is not touched

macOS plays only the two lowest layers of a wallpaper. When you unlock, it slows the video to a stop, adds the
higher layers one by one, then cross-fades between frames. It can only start adding them at a second-layer frame
marked "temporal sub-layer access". At 240 fps the encoder leaves that mark off, so the slowdown ends in a stutter.
"""
import struct, sys
P = ("moov", "trak", "mdia", "minf", "stbl")

def boxes(d, a=0, b=None):
    b = len(d) if b is None else b
    while a + 8 <= b:
        n, t = struct.unpack(">I4s", d[a:a+8])
        if n < 8 or a + n > b: sys.exit("Can't read this file's index.")
        yield t.decode("latin1"), d[a:a+n]; a += n
def child(d, *path):
    for p in path: d = next((x for t, x in boxes(d, 8) if t == p), None) if d else None
    return d
def rebuild(d, new):  # copy a box tree, swapping the video track's sample table
    t, out = d[4:8].decode("latin1"), b""
    if t == "stbl": return new
    if t not in P: return d
    for c, x in boxes(d, 8): out += x if c == "trak" and child(x, "mdia", "hdlr")[16:20] != b"vide" else rebuild(x, new)
    return struct.pack(">I", len(out) + 8) + d[4:8] + out

if len(sys.argv) != 2: sys.exit(__doc__)
with open(sys.argv[1], "r+b") as f:
    f.seek(0, 2); end = f.tell(); a = 0; at = None
    while a < end:  # find the index
        f.seek(a); h = f.read(16); n, t = struct.unpack(">I4s", h[:8])
        if n == 1: n = struct.unpack(">Q", h[8:])[0]
        if n == 0: sys.exit("Can't add to this file: its last box is open-ended.")
        if t == b"moov": at, size = a, n
        a += n
    if at is None: sys.exit("Not a finished movie file.")
    f.seek(at); moov = f.read(size)
    st = next(child(x, "mdia", "minf", "stbl") for t, x in boxes(moov, 8) if t == "trak" and child(x, "mdia", "hdlr")[16:20] == b"vide")
    z = child(st, "stsz"); fixed, count = struct.unpack(">II", z[12:20])
    sizes = [fixed] * count if fixed else struct.unpack(f">{count}I", z[20:20+4*count])
    c = child(st, "stco"); wide = c is None; c = c or child(st, "co64"); k = struct.unpack(">I", c[12:16])[0]
    chunks = struct.unpack(f">{k}{'Q' if wide else 'I'}", c[16:16+k*(8 if wide else 4)])
    s = child(st, "stsc"); runs = [struct.unpack(">III", s[16+12*i:28+12*i]) for i in range(struct.unpack(">I", s[12:16])[0])]
    kind, layer, i, r = [], [], 0, 0
    for ch, o in enumerate(chunks, 1):  # read each frame's type and layer from its first picture unit
        while r + 1 < len(runs) and runs[r+1][0] <= ch: r += 1
        for _ in range(runs[r][1]):
            q = o; nal = 99
            while q < o + sizes[i]:
                f.seek(q); n, x, y = struct.unpack(">IBB", f.read(6)); nal = x >> 1 & 63
                if nal < 32: break
                q += 4 + n
            if nal >= 32: sys.exit("This isn't an HEVC video with layers.")
            kind.append(nal); layer.append((y & 7) - 1); o += sizes[i]; i += 1
    if max(layer) < 2: sys.exit("This video has no higher layers to add. Run it through finish first.")
    mark = [x in (2, 3) for x in kind]; added = 0
    for i in range(count):  # safe only if every higher-layer frame that follows leans on nothing skipped
        if layer[i] == 1 and not mark[i]:
            j = i + 1
            while j < count and layer[j] > 1 and mark[j]: j += 1
            if j > i + 1 and (j == count or layer[j] <= 1): mark[i] = True; added += 1
    rle = []
    for m in mark:
        if rle and rle[-1][1] == m: rle[-1][0] += 1
        else: rle.append([1, m])
    table = b"sbgp\0\0\0\0tsas" + struct.pack(">I", len(rle)) + b"".join(struct.pack(">II", n, m) for n, m in rle)
    is_marks = lambda t, x: t in ("sbgp", "csgm", "csgp") and x[12:16] == b"tsas"
    keep = [x for t, x in boxes(st, 8) if not is_marks(t, x)]; body = b"".join(keep) + struct.pack(">I", len(table) + 4) + table
    if not added or table in (x[4:] for t, x in boxes(st, 8)): print("already marked"); sys.exit()
    if not any(t == "sgpd" and x[12:16] == b"tsas" for t, x in boxes(st, 8)): sys.exit("This video has no layer-access marks to extend.")
    new = rebuild(moov, struct.pack(">I", len(body) + 8) + b"stbl" + body)
    f.seek(end); f.write(new); f.flush(); f.seek(at + 4); f.write(b"free")  # new index at the end, old one retired
print(f"marked {added} of {layer.count(1)} second-layer frames")
