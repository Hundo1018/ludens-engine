"""Save slot metadata (platform/save_meta.mojo, platform/save_store.mojo, issue #214): a save without metadata lists as
empty, listing ten slots reads only the metadata files (bytes counted), the save file's bytes do not depend on the
metadata or the thumbnail, the thumbnail round-trips and a stale one is refused, a cut metadata write falls back to the
other copy, and `make_thumbnail` crops and averages a padded BGRA frame. `pixi run -e wasm test-transport`."""
from platform.cloud_save import CloudSave, MemoryCloudSave
from platform.packets import PACKET_HEADER, STATUS_OK
from platform.save_meta import META_HEADER, SlotMeta, THUMB_H, THUMB_W, decode_meta, encode_meta, make_thumbnail
from platform.save_store import SaveStatus, SavePart, SaveEvent, SaveStore


struct Check:
    var passed: Int
    var failed: Int

    def __init__(out self):
        self.passed = 0
        self.failed = 0

    def check(mut self, ok: Bool, label: String):
        if ok:
            self.passed += 1
        else:
            self.failed += 1
        print("  [" + ("PASS" if ok else "FAIL") + "] " + label)


struct CutCloudSave(CloudSave):
    """MemoryCloudSave that keeps only `cut` bytes of the next write whose file name ends in `cut_suffix`."""

    var inner: MemoryCloudSave
    var cut: Int
    var cut_suffix: String

    def __init__(out self):
        self.inner = MemoryCloudSave()
        self.cut = -1
        self.cut_suffix = String()

    def write_request(mut self, id: Int, slot: String, ptr: UInt64, length: Int) -> Int:
        var n = length
        if self.cut >= 0 and slot.endswith(self.cut_suffix):
            n = min(self.cut, length)
            self.cut = -1
        return self.inner.write_request(id, slot, ptr, n)

    def read_request(mut self, id: Int, slot: String) -> Int:
        return self.inner.read_request(id, slot)

    def poll(mut self, buf: UInt64, cap: Int) -> Int:
        return self.inner.poll(buf, cap)

    def dropped(self) -> Int:
        return self.inner.dropped()


def read_file(mut store: SaveStore[CutCloudSave], path: String) -> List[UInt8]:
    var buf = List[UInt8](length=PACKET_HEADER + 4096, fill=0)
    _ = store.cloud.read_request(900000, path)
    var n = store.cloud.poll(UInt64(Int(buf.unsafe_ptr())), len(buf))
    var out = List[UInt8]()
    if n > PACKET_HEADER and Int(buf[5]) == STATUS_OK:
        for i in range(PACKET_HEADER, n):
            out.append(buf[i])
    return out^


def one(var events: List[SaveEvent]) -> SaveEvent:
    if len(events) != 1:
        var e = SaveEvent(-1, True, String(""), .refused)
        e.message = String("no event: ") + String(len(events))
        return e^
    return events[0].copy()


def same(a: List[UInt8], b: List[UInt8]) -> Bool:
    if len(a) != len(b):
        return False
    for i in range(len(a)):
        if a[i] != b[i]:
            return False
    return True


def pixels(w: Int, h: Int, seed: Int) -> List[UInt8]:
    var out = List[UInt8](length=w * h * 4, fill=0)
    for i in range(w * h * 4):
        out[i] = UInt8((i * 7 + seed * 31) & 0xFF)
    return out^


def payload(n: Int) -> List[UInt8]:
    var out = List[UInt8]()
    for i in range(n):
        out.append(UInt8(i & 0xFF))
    return out^


def main() raises:
    var c = Check()
    var store = SaveStore[CutCloudSave](CutCloudSave())

    # 1. A save written without metadata (as every build before #214 did): listing finds none, loading is unchanged
    _ = store.begin_load("old", 1)
    _ = store.poll()
    _ = store.save("old", 1, payload(40))
    _ = store.poll()
    _ = store.begin_load_meta("old")
    var e = one(store.poll())
    c.check(e.what == SavePart.meta and e.status == SaveStatus.not_found and not e.meta.present and e.meta.summary.byte_length() == 0, "a save without metadata lists as SaveStatus.not_found with an empty meta")
    _ = store.begin_load("old", 1)
    e = one(store.poll())
    c.check(e.status == SaveStatus.ok and len(e.payload) == 40, "and it still loads")

    # 2. The save file is the same bytes with and without metadata and thumbnail
    var plain = SaveStore[CutCloudSave](CutCloudSave())
    _ = plain.begin_load("s", 1)
    _ = plain.poll()
    _ = plain.save("s", 1, payload(200))
    _ = plain.poll()
    var rich = SaveStore[CutCloudSave](CutCloudSave())
    _ = rich.begin_load("s", 1)
    _ = rich.poll()
    var m = SlotMeta(1765180800000, 3723000, String("Chapter 2 - The mill"))
    var px = pixels(THUMB_W, THUMB_H, 1)
    _ = rich.save_with_meta("s", 1, payload(200), m, px, THUMB_W, THUMB_H)
    e = one(rich.poll())
    c.check(e.status == SaveStatus.ok and e.generation == 1, "save_with_meta: one event, generation 1")
    var a0 = read_file(plain, "run/s.0")
    var b0 = read_file(rich, "run/s.0")
    c.check(len(a0) > 0 and same(a0, b0), "save file bytes are identical with metadata and a thumbnail (" + String(len(a0)) + " bytes)")
    var meta_file = read_file(rich, "run/s.m0")
    print("  metadata file", len(meta_file), "bytes; summary", m.summary.byte_length(), "bytes; header", META_HEADER)
    c.check(len(meta_file) == META_HEADER + m.summary.byte_length() + 8, "metadata file is header + summary + checksum")

    # 3. Metadata round trip and thumbnail
    _ = rich.begin_load_meta("s")
    e = one(rich.poll())
    c.check(e.status == SaveStatus.ok and e.meta.present and e.meta.generation == 1, "begin_load_meta: SaveStatus.ok, generation 1")
    c.check(e.meta.saved_at_ms == 1765180800000 and e.meta.play_ms == 3723000 and e.meta.summary == "Chapter 2 - The mill", "time, play time and summary round-trip")
    c.check(e.meta.thumb_w == THUMB_W and e.meta.thumb_h == THUMB_H and e.meta.thumb_hash != 0, "the metadata names a 320x180 thumbnail")
    var listed = e.meta.copy()
    _ = rich.begin_load_thumbnail("s", listed)
    e = one(rich.poll())
    c.check(e.what == SavePart.thumb and e.status == SaveStatus.ok and same(e.payload, px), "begin_load_thumbnail returns the same 230400 RGBA bytes")
    var stale = listed.copy()
    stale.thumb_hash ^= 1
    _ = rich.begin_load_thumbnail("s", stale)
    e = one(rich.poll())
    c.check(e.status == SaveStatus.not_found and len(e.payload) == 0 and e.message.byte_length() > 0, "a thumbnail from another write is refused")

    # 4. A second save goes to the other file number; listing takes the newer metadata
    var m2 = SlotMeta(1765180900000, 3800000, String("Chapter 3"))
    _ = rich.save_with_meta("s", 1, payload(200), m2, pixels(THUMB_W, THUMB_H, 2), THUMB_W, THUMB_H)
    _ = rich.poll()
    _ = rich.begin_load_meta("s")
    e = one(rich.poll())
    c.check(e.meta.generation == 2 and e.meta.summary == "Chapter 3", "second save: listing shows generation 2")
    _ = rich.begin_load_thumbnail("s", e.meta)
    e = one(rich.poll())
    c.check(e.status == SaveStatus.ok and same(e.payload, pixels(THUMB_W, THUMB_H, 2)), "and its thumbnail")

    # 5. A metadata write cut short: the other copy is listed
    rich.cloud.cut = 20
    rich.cloud.cut_suffix = String(".m0")
    _ = rich.save_with_meta("s", 1, payload(200), SlotMeta(1765181000000, 3900000, String("Chapter 4")))
    _ = rich.poll()
    _ = rich.begin_load_meta("s")
    e = one(rich.poll())
    c.check(e.status == SaveStatus.ok and e.meta.generation == 2 and e.meta.summary == "Chapter 3", "cut metadata write: the older copy (generation 2) is listed")
    _ = rich.begin_load("s", 1)
    e = one(rich.poll())
    c.check(e.status == SaveStatus.ok and e.generation == 3, "the save itself is generation 3")
    var cut_meta = decode_meta(read_file(rich, "run/s.m0"))
    c.check(not cut_meta.present, "the cut file decodes as no metadata")

    # 6. Listing ten slots reads only the metadata files
    var ten = SaveStore[CutCloudSave](CutCloudSave())
    var save_bytes = 0
    for i in range(10):
        var name = String("slot") + String(i)
        _ = ten.begin_load(name, 1)
        _ = ten.poll()
        _ = ten.save_with_meta(name, 1, payload(4000), SlotMeta(1765180800000 + i, i * 1000, String("Slot ") + String(i)), pixels(THUMB_W, THUMB_H, i), THUMB_W, THUMB_H)
        _ = ten.poll()
        save_bytes += len(read_file(ten, "run/" + name + ".0"))
    var before = ten.bytes_read
    for i in range(10):
        _ = ten.begin_load_meta(String("slot") + String(i))
    var events = ten.poll()
    var listed_ok = len(events) == 10
    for i in range(len(events)):
        listed_ok = listed_ok and events[i].status == SaveStatus.ok and events[i].meta.summary == String("Slot ") + String(i)
    var read = ten.bytes_read - before
    print("  listing 10 slots read", read, "bytes; their saves are", save_bytes, "bytes; thumbnails", 10 * (THUMB_W * THUMB_H * 4 + 16), "bytes")
    c.check(listed_ok, "ten metadata events, in order, with their summaries")
    c.check(read == 10 * (META_HEADER + 6 + 8), "listing read exactly 10 metadata files (" + String(read) + " bytes)")

    # 7. make_thumbnail: a 640x480 BGRA frame with padded rows, cropped to 16:9 (rows 60-419) and averaged 2x2
    var fw = 640
    var fh = 480
    var pitch = 2816  # 640 * 4 rounded up past 256, as a padded readback
    var frame = List[UInt8](length=pitch * fh, fill=0)
    for y in range(fh):
        for x in range(fw):
            var o = y * pitch + x * 4
            frame[o] = 200  # B
            frame[o + 1] = UInt8(100 if y >= 60 and y < 420 else 0)  # G: 0 outside the 16:9 band
            frame[o + 2] = UInt8(x & 1) * 50  # R alternates 0 / 50: a 2x2 average gives 25
            frame[o + 3] = 0
    var t = make_thumbnail(UInt64(Int(frame.unsafe_ptr())), fw, fh, pitch, True, THUMB_W, THUMB_H)
    _ = frame[0]
    c.check(len(t) == THUMB_W * THUMB_H * 4, "thumbnail is 320x180 RGBA")
    var band_ok = True
    for i in range(THUMB_W * THUMB_H):
        band_ok = band_ok and t[i * 4] == 25 and t[i * 4 + 1] == 100 and t[i * 4 + 2] == 200 and t[i * 4 + 3] == 255
    c.check(band_ok, "BGRA swapped to RGBA, 2x2 average (R 25), only the 16:9 band (G 100 everywhere), alpha 255")

    # 8. Summary cut at 1024 bytes on a character boundary
    var long = String()
    for _ in range(400):
        long += "日本"  # 3 bytes each
    var mm = SlotMeta(1, 2, long)
    var back = decode_meta(encode_meta(mm))
    c.check(back.present and back.summary.byte_length() == 1023, "a 2400-byte summary is kept as 1023 bytes (341 whole characters)")

    print("save_meta:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error("save_meta failed")
