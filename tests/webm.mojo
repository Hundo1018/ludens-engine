# tier: unit
"""The WebM reader (ludens-engine #142, game/webm.mojo) without a decoder.

- The fixtures (scripts/assets/gen_video_fixtures.py) give the packets ffprobe found: time, size, whether it stands alone. The
  same in pieces of 1, 7 and 1000 bytes and whole.
- Files made here: sizes left open, block groups, a sound track in between, unwanted elements larger than a piece, a packet of
  1.5 MB, half-microsecond ticks, and every way to be wrong that the reader names.
- A file cut at each of its bytes, and 4 000 files with random bytes changed, in random pieces: an error or packets, never a crash,
  and never more held than the file has.
`pixi run -e wasm test-webm`."""
from editor.json_lite import json_parse
from game.webm import VideoCodec, VideoPacket, WebmReader


struct Check:
    var passed: Int
    var failed: Int

    def __init__(out self):
        self.passed = 0
        self.failed = 0

    def ok(mut self, cond: Bool, label: String):
        if cond:
            self.passed += 1
        else:
            self.failed += 1
            print("  [FAIL]", label)


struct Rng:
    var s: UInt64

    def __init__(out self, seed: Int):
        self.s = UInt64(seed) * 0x9E3779B97F4A7C15 + 1

    def below(mut self, n: Int) -> Int:
        self.s ^= self.s << 13
        self.s ^= self.s >> 7
        self.s ^= self.s << 17
        return Int((self.s >> 11) % UInt64(n))


def read_file(path: String) raises -> List[UInt8]:
    with open(path, "r") as f:
        return f.read_bytes()


def read_in(data: List[UInt8], piece: Int, mut r: WebmReader) raises:
    var at = 0
    while at < len(data):
        var n = min(piece, len(data) - at)
        r.feed(Span(data)[at : at + n])
        at += n
    r.finish()


# ---- writing ---------------------------------------------------------------------------------------------------------


def el(id: Int, body: List[UInt8], open_size: Bool = False) -> List[UInt8]:
    """An element; its size takes 8 bytes, or is left open."""
    var out = List[UInt8]()
    var started = False
    for s in range(3, -1, -1):
        var b = UInt8((id >> (8 * s)) & 0xFF)
        if b or started:
            out.append(b)
            started = True
    if open_size:
        out.append(0xFF)
    else:
        out.append(0x01)
        for s in range(6, -1, -1):
            out.append(UInt8((len(body) >> (8 * s)) & 0xFF))
    out.extend(body.copy())
    return out^


def num(v: Int, n: Int = 4) -> List[UInt8]:
    var out = List[UInt8]()
    for s in range(n - 1, -1, -1):
        out.append(UInt8((v >> (8 * s)) & 0xFF))
    return out^


def text(s: String) -> List[UInt8]:
    return List[UInt8](s.as_bytes())


def cat(*parts: List[UInt8]) -> List[UInt8]:
    var out = List[UInt8]()
    for p in parts:
        out.extend(p.copy())
    return out^


def track(n: Int, type: Int, codec: String, w: Int = 64, h: Int = 32, var more: List[UInt8] = []) -> List[UInt8]:
    var video = el(0xE0, cat(el(0xB0, num(w, 2)), el(0xBA, num(h, 2))))
    return el(0xAE, cat(el(0xD7, num(n, 1)), el(0x83, num(type, 1)), el(0x86, text(codec)), video, more))


def block(id: Int, n: Int, rel: Int, first: Int, size: Int = 10, flags: Int = 0) -> List[UInt8]:
    var b: List[UInt8] = [UInt8(0x80 | n), UInt8((rel >> 8) & 0xFF), UInt8(rel & 0xFF), UInt8(flags)]
    if size > 0:
        b.append(UInt8(first))
        b.resize(4 + size, 0x55)
    return el(id, b)


def file(var inside: List[UInt8], var tracks: List[UInt8], var info: List[UInt8] = [], open_size: Bool = False) -> List[UInt8]:
    return cat(el(0x1A45DFA3, []), el(0x18538067, cat(el(0x1549A966, info), el(0x1654AE6B, tracks), inside), open_size))


comptime KEY = 0x80  # the first byte of a VP9 picture that stands alone
comptime NEXT = 0x84


def refused(mut c: Check, data: List[UInt8], why: String):
    for piece in [1, 1 << 30]:
        var r = WebmReader()
        var said = String()
        try:
            read_in(data, piece, r)
        except e:
            said = String(e)
        c.ok(why in said, "refused with `" + why + "`, said `" + said + "`")


def main() raises:
    var c = Check()
    var want = json_parse(read_file("tests/data/video/video.json"))
    for name in ["count.webm", "count8.webm"]:
        var data = read_file("tests/data/video/" + name)
        var list = want.get(want.get(0, name), "packets")
        for piece in [1, 7, 1000, 1 << 30]:
            var r = WebmReader()
            read_in(data, piece, r)
            var same = len(r.packets) == want.length(list)
            for i in range(min(len(r.packets), want.length(list))):
                var row = want.at(list, i)
                ref p = r.packets[i]
                same = same and p.time_us == Int(want.nodes[want.at(row, 0)].num) and len(p.bytes) == Int(want.nodes[want.at(row, 1)].num)
                same = same and p.key == (want.nodes[want.at(row, 2)].num == 1)
            c.ok(same, String(name) + " in pieces of " + String(piece) + ": " + String(len(r.packets)) + " packets as ffprobe")
            c.ok(r.width == 160 and r.height == 90 and r.bt709 and not r.full_range, String(name) + ": 160 x 90, BT.709, limited")
            c.ok(r.codec == (VideoCodec.vp9 if name == "count.webm" else VideoCodec.vp8), String(name) + ": codec")
            c.ok(abs(r.length_us - 4_000_000) <= 1000, String(name) + ": 4 s to the file's millisecond, got " + String(r.length_us))
            c.ok(r.held_bytes() == 0, String(name) + ": nothing held at the end")

    # sizes left open, a group, sound between, a large unwanted element, ticks of 0.5 us
    var tracks = cat(track(1, 2, "A_OPUS"), track(2, 1, "V_VP9"), track(3, 1, "V_VP8", 9, 9))
    var junk = List[UInt8](length=300_000, fill=0xA3)
    var first = cat(
        el(0xE7, num(100)), block(0xA3, 1, 0, 1, 5000), block(0xA3, 2, -100, KEY), el(0xA0, cat(block(0xA1, 2, 20, NEXT), el(0xFB, num(1, 1)))), el(0xEC, junk)
    )
    var second = cat(el(0xE7, num(1000)), block(0xA3, 3, 0, 0), block(0xA3, 2, 0, NEXT, 1_500_000), block(0xA3, 2, 5, KEY))
    var info = cat(el(0x2AD7B1, num(500)), el(0x4489, cat([UInt8(0x44), 0xFA, 0, 0])))  # 2000 ticks
    for left_open in [False, True]:
        var data = file(cat(el(0x1F43B675, first, left_open), el(0x1F43B675, second, left_open)), tracks.copy(), info.copy(), left_open)
        for piece in [13, 65536, 1 << 30]:
            var r = WebmReader()
            read_in(data, piece, r)
            var got = String()
            for p in r.packets:
                got += String(p.time_us) + ("k" if p.key else "-") + String(len(p.bytes)) + " "
            c.ok(got == "0k10 60-10 500-1500000 502k10 ", "a file made by hand, got " + got)
            c.ok(r.width == 64 and r.height == 32 and not r.bt709 and r.length_us == 1000, "the first video track, BT.601 when small, 1000 us")
            r = WebmReader()
            var most = 0
            var at = 0
            while at < len(data):
                r.feed(Span(data)[at : min(at + 65536, len(data))])
                at += 65536
                r.packets.clear()
                most = max(most, r.held_bytes())
            c.ok(most < 1_500_100, "holds no more than one packet, held " + String(most))

    var one = track(1, 1, "V_VP9")
    var key = block(0xA3, 1, 0, KEY)
    var t0 = el(0xE7, num(0))

    def cluster(var inside: List[UInt8]) -> List[UInt8]:
        return el(0x1F43B675, cat(el(0xE7, num(0)), inside))

    refused(c, [], "no video")
    refused(c, text("RIFF....WAVEfmt "), "not a WebM file")
    refused(c, List[UInt8](length=100, fill=0), "no element starts")
    refused(c, file(cluster(key.copy()), track(1, 2, "A_OPUS")), "a picture before the tracks")
    refused(c, file(cluster([]), track(1, 2, "A_OPUS")), "no video")
    refused(c, file(cluster([]), one.copy()), "no picture")
    refused(c, file(cluster(key.copy()), track(1, 1, "V_AV1")), "V_AV1")
    refused(c, file(cluster(key.copy()), track(1, 1, "V_VP9", 4097, 16)), "4097 x 16")
    refused(c, file(cluster(key.copy()), track(1, 1, "V_VP9", 0, 16)), "0 x 16")
    refused(c, file(cluster(key.copy()), track(1, 1, "V_VP9", 16, 16, el(0x6D80, []))), "packed a second time")
    refused(c, file(cluster(block(0xA3, 1, 0, NEXT)), one.copy()), "first picture needs one")
    refused(c, file(cluster(block(0xA3, 1, 0, 0xA0)), one.copy()), "profile 0")
    refused(c, file(cluster(block(0xA3, 1, 0, 0x10)), one.copy()), "not a VP9 picture")
    refused(c, file(cluster(block(0xA3, 1, 0, KEY, 0)), one.copy()), "empty picture")
    refused(c, file(cluster(block(0xA3, 1, 0, KEY, 10, 2)), one.copy()), "several pictures")
    refused(c, file(cluster(cat(block(0xA3, 1, 9, KEY), key)), one.copy()), "out of order")
    refused(c, file(cluster(block(0xA3, 1, -1, KEY)), one.copy()), "impossible time")
    refused(c, file(el(0x1F43B675, key.copy()), one.copy()), "before its cluster's time")
    refused(c, file(cluster(el(0xA3, [0x81])), one.copy()), "broken picture")
    refused(c, file(cluster(key.copy()), one.copy(), el(0x2AD7B1, num(0))), "a tick of 0 ns")
    refused(c, file(cluster(key.copy()), one.copy(), el(0x4489, num(0, 3))), "a fraction of 3 bytes")
    refused(c, cat(file(cluster(key.copy()), one.copy()), [0xA3, 0x08, 0xFF, 0xFF, 0xFF, 0xFF, 0x81]), "can be read")
    refused(c, cat(file(cluster(key.copy()), one.copy()), [0xEC, 0xFF]), "without a size")
    refused(c, file(cluster(key.copy()), el(0xAE, [0xD7, 0x88, 1])), "broken track")
    _ = t0

    var small = file(cat(cluster(cat(key, block(0xA3, 1, 33, NEXT))), cluster(block(0xA3, 1, 66, NEXT, 200))), one.copy())
    var silent = 0
    for n in range(len(small)):
        var r = WebmReader()
        try:
            read_in(List[UInt8](Span(small)[:n]), 11, r)
            silent += 1  # a cut between two elements cannot be seen: the sizes of the enclosing ones are not kept
        except:
            pass
    c.ok(silent <= 6, "a cut file is reported, except between elements: " + String(silent) + " of " + String(len(small)))

    var rng = Rng(142)
    var real = read_file("tests/data/video/count.webm")
    var packets = 0
    var errors = 0
    var held = 0
    for _ in range(4000):
        var data = small.copy() if rng.below(4) else real.copy()
        for _ in range(1 + rng.below(6)):
            data[rng.below(len(data))] = UInt8(rng.below(256))
        var r = WebmReader()
        try:
            read_in(data, 1 + rng.below(3000), r)
        except:
            errors += 1
        packets += len(r.packets)
        for p in r.packets:
            held = max(held, len(p.bytes))
    c.ok(packets > 4000 and errors > 400 and held <= len(real), "4000 damaged files: " + String(errors) + " refused, " + String(packets) + " packets")
    print("webm:", c.passed, "/", c.passed + c.failed, "checks;", errors, "of 4000 damaged files refused")
    if c.failed:
        raise Error("webm failed")
