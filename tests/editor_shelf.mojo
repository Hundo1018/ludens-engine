"""Imported assets in the editor (ludens-engine #12, editor step 6a): `asset_import`, `asset_settings`, `asset_remove`.

Checked here: sources imported through the commands get the artifact bytes `AssetDb` gives with the importers `ludens
import` runs (glTF meshes, a WAV, a VDB grid, an Alembic file); a damaged mesh stays in the list as failed with its
reason and stops nothing; new settings import only that asset again and match a direct build with the same settings
text; settings the importer refuses, a wrong path, a wrong SHA-256, bytes that were never loaded and an import while
playing are refused with the scene and the history unchanged; every step undoes and redoes to the same scene and
manifest; two files of one name get two names; a source read from disk must have the SHA-256 the line names; the
journal's lines rebuild the same manifest in a fresh editor; and the limits: 1024 sources, then refused, and a 48 MB
source. `pixi run -e wasm test-editor`."""
from editor.asset_disk import load_source
from editor.assets import AssetDb, SourceFile, STATUS_OK, sha256
from editor.command import Standard
from editor.demo_scene import demo
from editor.importer_simcache import AbcImporter, PointCacheImporter, VdbImporter
from editor.importers import (
    AtlasImporter, CaptureImporter, CharacterImporter, DataImporter, FbxImporter, FlacImporter, GlbImporter, GltfImporter, HdrImporter, Ktx2Importer, Mp3Importer, SoundImporter, TextureImporter, TilemapImporter, WavImporter,
)
from editor.journal import Journal, run_line
from editor.scene_file import scene_hash
from editor.scene_text import scene_asset_rows
from editor.shelf import AssetKind, MAX_SHELF_SOURCES, asset_kind
from editor.state import Editor
from std.time import perf_counter_ns


struct Check:
    var passed: Int
    var failed: Int

    def __init__(out self):
        self.passed = 0
        self.failed = 0

    def ok(mut self, cond: Bool, label: String):
        if cond:
            self.passed += 1
            print("  [PASS]", label)
        else:
            self.failed += 1
            print("  [FAIL]", label)


def read(path: String) raises -> List[UInt8]:
    with open(path, "r") as f:
        return f.read_bytes()


def put(mut out: List[UInt8], v: Int, n: Int):
    for k in range(n):
        out.append(UInt8((v >> (8 * k)) & 0xFF))


def wav(frames: Int, seed: Int) -> List[UInt8]:
    """A mono 16-bit 44100 Hz RIFF WAVE file of `frames` samples."""
    var out = List[UInt8]()
    for c in "RIFF".as_bytes():
        out.append(c)
    put(out, 36 + 2 * frames, 4)
    for c in "WAVEfmt ".as_bytes():
        out.append(c)
    put(out, 16, 4)
    put(out, 1, 2)
    put(out, 1, 2)
    put(out, 44100, 4)
    put(out, 88200, 4)
    put(out, 2, 2)
    put(out, 16, 2)
    for c in "data".as_bytes():
        out.append(c)
    put(out, 2 * frames, 4)
    var x = seed * 7919 + 1
    for _ in range(frames):
        x = (x * 1103515245 + 12345) % 2147483648
        put(out, (x >> 8) & 0xFFFF, 2)
    return out^


def line(mut ed: Editor, text: String) raises:
    run_line[Standard](ed, text)


def refused(mut ed: Editor, text: String) -> String:
    """The error of a line that should be refused; empty when it ran."""
    try:
        run_line[Standard](ed, text)
    except e:
        return String(e)
    return String()


def disk_line(mut ed: Editor, text: String) raises:
    """A line as `ludens-core script` runs it: the source from disk first (editor/asset_disk.mojo)."""
    var w = List[String]()
    for x in text.split(" "):
        w.append(String(x))
    load_source(ed, w)
    run_line[Standard](ed, text)


def disk_refused(mut ed: Editor, text: String) -> String:
    try:
        disk_line(ed, text)
    except e:
        return String(e)
    return String()


def direct(names: List[String], datas: List[List[UInt8]], settings: List[String]) raises -> String:
    """The manifest `ludens import`'s database gives for these sources (editor/core_main.mojo import_assets)."""
    var db = AssetDb()
    var srcs = List[SourceFile]()
    for i in range(len(names)):
        srcs.append(SourceFile(names[i], datas[i].copy(), settings[i], List[String]()))
    _ = db.build[GlbImporter, GltfImporter, FbxImporter, WavImporter, Mp3Importer, FlacImporter, CaptureImporter, PointCacheImporter, VdbImporter, AbcImporter, TextureImporter, Ktx2Importer, AtlasImporter, TilemapImporter, CharacterImporter, SoundImporter, HdrImporter, DataImporter](srcs^)
    return db.manifest()


def lmesh_col_tris(art: List[UInt8]) -> Int:
    """The collision triangle count in a `.lmesh` header (editor/importers.mojo lmesh_from: the 6th u32)."""
    var o = 4 + 4 * 5
    return Int(art[o]) | (Int(art[o + 1]) << 8) | (Int(art[o + 2]) << 16) | (Int(art[o + 3]) << 24)


def main() raises:
    var c = Check()
    var files = List[String]()
    files.append("assets/starter/src/block_1m.glb")
    files.append("assets/starter/src/humanoid.glb")
    files.append("tests/data/simcache/sphere.vdb")
    files.append("tests/data/simcache/monkey.abc")
    var names = List[String]()
    var datas = List[List[UInt8]]()
    var sets = List[String]()
    for f in files:
        names.append("assets/" + String(f.split("/")[len(f.split("/")) - 1]))
        datas.append(read(f))
        sets.append(String())
    names.append("assets/beep.wav")
    datas.append(wav(4410, 1))
    sets.append(String())

    # ---- page mode: the bytes come from the picker (put_blob), the line names them by SHA-256
    print("-- import through the commands = ludens import's database")
    var ed = demo()
    var h0 = scene_hash(ed)
    var lines = List[String]()
    var hashes = List[UInt64]()
    var manifests = List[String]()
    hashes.append(h0)
    manifests.append(ed.shelf.db.manifest())
    var t0 = perf_counter_ns()
    for i in range(len(names)):
        var sha = ed.shelf.put_blob(datas[i].copy())
        var l = "asset_import " + names[i] + " " + sha
        line(ed, l)
        lines.append(l)
        hashes.append(scene_hash(ed))
        manifests.append(ed.shelf.db.manifest())
    var import_ms = Float64(perf_counter_ns() - t0) / 1e6
    # the directory order sorts by path: same as the editor's sources
    var order = List[Int]()
    for i in range(len(names)):
        var j = len(order)
        order.append(i)
        while j > 0 and names[order[j - 1]] > names[i]:
            order[j] = order[j - 1]
            j -= 1
        order[j] = i
    var sn = List[String]()
    var sd = List[List[UInt8]]()
    var ss = List[String]()
    for i in order:
        sn.append(names[i])
        sd.append(datas[i].copy())
        ss.append(sets[i])
    var want = direct(sn, sd, ss)
    c.ok(ed.shelf.db.manifest() == want, "5 sources: the manifest (path, key, artifact SHA-256) equals AssetDb with the ludens import importers")
    var all_ok = True
    var failed_text = String()
    for e in ed.shelf.db.entries:
        all_ok = all_ok and e.status == STATUS_OK
        if e.status != STATUS_OK:
            failed_text += " " + e.path + ": " + e.error
    c.ok(all_ok, "all 5 imported (" + String(import_ms) + " ms for the five lines)" + failed_text)
    var rows = scene_asset_rows(ed.asset_text)
    var row_names = String()
    for r in rows:
        row_names += r.path + "=" + r.text + " "
    c.ok(len(rows) == 5 and "asset.humanoid=assets/humanoid.glb" in row_names and "asset.beep=assets/beep.wav" in row_names, "one asset row per source, named by file name (" + row_names + ")")
    c.ok(asset_kind("assets/a.glb") == AssetKind.mesh and asset_kind("a.wav") == AssetKind.sound and asset_kind("a.flac") == AssetKind.sound
         and asset_kind("x.vdb") == AssetKind.sim and asset_kind("x.ldpc") == AssetKind.sim, "kinds: mesh, sound, simulation cache")

    # ---- a damaged mesh stays in the list, failed, with the importer's reason
    print("-- a damaged source")
    var junk = List[UInt8]()
    for i in range(100):
        junk.append(UInt8(i))
    var jsha = ed.shelf.put_blob(junk^)
    var jl = "asset_import assets/broken.glb " + jsha
    line(ed, jl)
    lines.append(jl)
    hashes.append(scene_hash(ed))
    manifests.append(ed.shelf.db.manifest())
    var jk = ed.shelf.entry("assets/broken.glb")
    c.ok(jk >= 0 and ed.shelf.db.entries[jk].status != STATUS_OK and ed.shelf.db.entries[jk].error.byte_length() > 0,
         "broken.glb is in the list as failed: " + (ed.shelf.db.entries[jk].error if jk >= 0 else String("?")))
    c.ok(len(ed.shelf.last_log) == 1 and ed.shelf.last_log[0] == "assets/broken.glb", "only broken.glb was imported by that line")

    # ---- settings: import that asset again, same bytes as a direct build with the same settings text
    print("-- settings (ludens bake)")
    var hk = ed.shelf.entry("assets/humanoid.glb")
    var col_before = lmesh_col_tris(ed.shelf.db.entries[hk].artifact)
    var sl = String("asset_settings assets/humanoid.glb simplify_tris=100 active_angle_deg=10")
    line(ed, sl)
    lines.append(sl)
    hashes.append(scene_hash(ed))
    manifests.append(ed.shelf.db.manifest())
    hk = ed.shelf.entry("assets/humanoid.glb")
    var col_after = lmesh_col_tris(ed.shelf.db.entries[hk].artifact)
    c.ok(col_after <= 100 and col_after < col_before, "simplify_tris=100: collision triangles " + String(col_before) + " -> " + String(col_after))
    c.ok(len(ed.shelf.last_log) == 1 and ed.shelf.last_log[0] == "assets/humanoid.glb", "only humanoid.glb was imported again")
    var one = List[String]()
    one.append("assets/humanoid.glb")
    var od = List[List[UInt8]]()
    od.append(read("assets/starter/src/humanoid.glb"))
    var os = List[String]()
    os.append("simplify_tris = 100\nactive_angle_deg = 10\n")
    var want_h = direct(one, od, os)
    c.ok(ed.shelf.db.entries[hk].artifact_hash in want_h, "the artifact equals a direct build with that .import text")

    # ---- refused lines change nothing
    print("-- refused lines")
    var h_now = scene_hash(ed)
    var m_now = ed.shelf.db.manifest()
    var steps = len(ed.order)
    var bad = List[String]()
    bad.append("asset_settings assets/humanoid.glb simplify_tris=0")
    bad.append("asset_settings assets/humanoid.glb weld=1")
    bad.append("asset_settings assets/humanoid.glb simplify_tris=10 simplify_tris=20")
    bad.append("asset_settings assets/humanoid.glb nonsense")
    bad.append("asset_settings assets/sphere.vdb grid=nothing_called_this")
    bad.append("asset_settings assets/humanoid.glb simplify_tris=100 active_angle_deg=10")
    bad.append("asset_settings assets/nothere.glb")
    bad.append("asset_import ../up.glb " + jsha)
    bad.append("asset_import /abs.glb " + jsha)
    bad.append("asset_import assets/a.txt " + jsha)
    bad.append("asset_import assets/a$b.glb " + jsha)
    bad.append("asset_import assets/a.glb 1234")
    bad.append("asset_import assets/a.glb " + sha256(wav(10, 99)))
    bad.append("asset_import assets/broken.glb " + jsha)
    bad.append("asset_import assets/a.glb")
    bad.append("asset_remove assets/nothere.glb")
    for b in bad:
        var err = refused(ed, b)
        c.ok(err.byte_length() > 0 and scene_hash(ed) == h_now and ed.shelf.db.manifest() == m_now and len(ed.order) == steps,
             "refused, nothing changed: `" + b + "` -> " + err)
    line(ed, "play")
    var perr = refused(ed, "asset_remove assets/beep.wav")
    line(ed, "stop")
    c.ok("while playing" in perr and ed.shelf.db.manifest() == m_now, "asset_remove while playing is refused: " + perr)

    # ---- remove, two files of one name
    print("-- remove and names")
    var rl = String("asset_remove assets/beep.wav")
    line(ed, rl)
    lines.append(rl)
    hashes.append(scene_hash(ed))
    manifests.append(ed.shelf.db.manifest())
    c.ok(ed.shelf.find("assets/beep.wav") < 0 and "beep" not in ed.asset_text, "asset_remove drops the source and its row")
    var w2 = ed.shelf.put_blob(wav(2000, 2))
    var w3 = ed.shelf.put_blob(wav(3000, 3))
    var n1 = "asset_import sfx/a/hit.wav " + w2
    var n2 = "asset_import sfx/b/hit.wav " + w3
    line(ed, n1)
    lines.append(n1)
    hashes.append(scene_hash(ed))
    manifests.append(ed.shelf.db.manifest())
    line(ed, n2)
    lines.append(n2)
    hashes.append(scene_hash(ed))
    manifests.append(ed.shelf.db.manifest())
    c.ok("asset.hit = sfx/a/hit.wav" in ed.asset_text and "asset.hit-2 = sfx/b/hit.wav" in ed.asset_text, "two hit.wav get hit and hit-2")
    var n3 = "asset_import sfx/a/hit.wav " + w3
    line(ed, n3)
    lines.append(n3)
    hashes.append(scene_hash(ed))
    manifests.append(ed.shelf.db.manifest())
    c.ok("asset.hit-3" not in ed.asset_text and len(ed.shelf.last_log) == 1, "new bytes for a path replace the old ones (no new row, one import)")

    # ---- every step undoes and redoes to the same scene and manifest
    print("-- undo and redo")
    var n = len(lines)
    var undo_ok = True
    for i in range(n):
        line(ed, "undo")
        var at = n - 1 - i
        undo_ok = undo_ok and scene_hash(ed) == hashes[at] and ed.shelf.db.manifest() == manifests[at]
    c.ok(undo_ok and scene_hash(ed) == h0 and len(ed.shelf.db.entries) == 0, String(n) + " undos: each back to the scene and manifest before its line")
    var redo_ok = True
    for i in range(n):
        line(ed, "redo")
        redo_ok = redo_ok and scene_hash(ed) == hashes[i + 1] and ed.shelf.db.manifest() == manifests[i + 1]
    c.ok(redo_ok, String(n) + " redos: each forward to the scene and manifest after its line")
    line(ed, "undo")
    line(ed, "add_box 0 5 0 0.5 0.5 0.5 1")
    c.ok("nothing to redo" in refused(ed, "redo"), "an edit after an undo drops the asset redo")

    # ---- the journal's lines in a fresh editor, the bytes read from disk by path (ludens-core script)
    print("-- replay from disk")
    var nat = demo()
    nat.shelf.root = "./"
    var sha_block = sha256(read("assets/starter/src/block_1m.glb"))
    disk_line(nat, "asset_import assets/starter/src/block_1m.glb " + sha_block)
    var e1 = nat.shelf.entry("assets/starter/src/block_1m.glb")
    var page = demo()
    _ = page.shelf.put_blob(read("assets/starter/src/block_1m.glb"))
    line(page, "asset_import assets/starter/src/block_1m.glb " + sha_block)
    c.ok(e1 >= 0 and nat.shelf.db.manifest() == page.shelf.db.manifest(), "read from disk = picked in a page: " + nat.shelf.db.manifest())
    var werr = disk_refused(nat, "asset_import assets/starter/src/door.glb " + sha_block)
    c.ok("has SHA-256" in werr, "a file on disk with other bytes than the line names is refused: " + werr)
    var nerr = disk_refused(nat, "asset_import assets/starter/src/no_such.glb " + sha_block)
    c.ok("cannot read" in nerr, "a missing file is refused: " + nerr)
    var perr2 = refused(page, "asset_import assets/x.glb " + sha256(wav(5, 5)))
    c.ok("not loaded" in perr2, "in a page, bytes never picked are refused: " + perr2)

    var fresh = demo()
    for i in range(len(datas)):
        _ = fresh.shelf.put_blob(datas[i].copy())
    _ = fresh.shelf.put_blob(wav(2000, 2))
    _ = fresh.shelf.put_blob(wav(3000, 3))
    var junk2 = List[UInt8]()
    for i in range(100):
        junk2.append(UInt8(i))
    _ = fresh.shelf.put_blob(junk2^)
    for l in lines:
        line(fresh, l)
    c.ok(fresh.shelf.db.manifest() == manifests[n] and scene_hash(fresh) == hashes[n], "the " + String(n) + " journal lines rebuild the same manifest and scene in a fresh editor")

    # ---- limits
    print("-- limits")
    var big = demo()
    var t1 = perf_counter_ns()
    for i in range(MAX_SHELF_SOURCES):
        var s = big.shelf.put_blob(wav(8, 1000 + i))
        line(big, "asset_import s/" + String(i) + ".wav " + s)
    var many_ms = Float64(perf_counter_ns() - t1) / 1e6
    var over = refused(big, "asset_import s/x.wav " + big.shelf.put_blob(wav(8, 5000)))
    c.ok(len(big.shelf.db.entries) == MAX_SHELF_SOURCES and "at most" in over, String(MAX_SHELF_SOURCES) + " sources (" + String(many_ms) + " ms in all), the next refused: " + over)
    var t2 = perf_counter_ns()
    line(big, "undo")
    var undo_ms = Float64(perf_counter_ns() - t2) / 1e6
    c.ok(len(big.shelf.db.entries) == MAX_SHELF_SOURCES - 1, "undo with 1024 sources: " + String(undo_ms) + " ms")
    var huge = List[UInt8](length=48 * 1024 * 1024, fill=7)
    var t3 = perf_counter_ns()
    var hs = big.shelf.put_blob(huge^)
    var sha_ms = Float64(perf_counter_ns() - t3) / 1e6
    var t4 = perf_counter_ns()
    line(big, "asset_import s/huge.abc " + hs)
    var huge_ms = Float64(perf_counter_ns() - t4) / 1e6
    var hk2 = big.shelf.entry("s/huge.abc")
    c.ok(hk2 >= 0 and big.shelf.db.entries[hk2].status != STATUS_OK, "a 48 MB source that is not Alembic fails with a reason (SHA-256 " + String(sha_ms) + " ms, import line " + String(huge_ms) + " ms): " + big.shelf.db.entries[hk2].error)

    var t5 = perf_counter_ns()
    line(big, "asset_remove s/0.wav")
    var after_ms = Float64(perf_counter_ns() - t5) / 1e6
    c.ok(after_ms < sha_ms, "the next edit does not hash the 48 MB again: " + String(after_ms) + " ms (hashing it took " + String(sha_ms) + " ms)")

    print("editor_shelf:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error(String(c.failed) + " failed")
