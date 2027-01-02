"""Simulation-cache importers (ludens-engine #12, editor/importer_simcache.mojo) on files the real tools wrote.
Native only, no GPU. `pixi run -e wasm test-editor`.

- Alembic: Blender 5.3's exporter wrote tests/data/simcache/scene.abc (a transformed cube, a mesh deformed every frame, a
  moving icosphere, a poly curve, 40 particles) and monkey.abc; reference.txt is what Blender's own importer reads back.
  Every object, frame and vertex of the artifact (read with ludens-core's `abc_read`) is compared with it.
- OpenVDB: OpenVDB 13.1 wrote sphere.vdb (a level set), smoke.vdb (velocity, density, temperature) and half.vdb;
  vdb_reference.txt is OpenVDB's active voxel count and bounding box per grid.
- Point caches: a 256-point cloth run of ludens-core's `MeshCloth`, cached plain, bit-packed and lossless.
- Damage: every file empty, cut short at 120 lengths, and 150 copies with 1 to 8 random bytes changed; crafted archives
  (unfinished, a group that contains itself, 200 nested transforms, a group of 2^40 children) and caches (a keyframe
  of 2^31 points with a valid checksum, an error bound of NaN). Each ends in an error or an artifact, never a crash."""
from std.math import isfinite
from editor.importers import BuiltinImporters
from editor.importer_simcache import vdb_grids, sim_preview, xform_matrix
from geometry.abc_file import AbcKind, abc_read
from geometry.vdb_file import vdb_grid
from geometry.vec import Real, Vec3
from physics.cloth import MeshCloth, grid_mesh
from diag.bytes import fnv1a
from physics.sim_cache import PointCacheWriter, PointCacheReader

comptime DIR = "tests/data/simcache/"


struct Checks:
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


def load(name: String) raises -> List[UInt8]:
    with open(DIR + name, "r") as f:
        return f.read_bytes()


def text(name: String) raises -> String:
    with open(DIR + name, "r") as f:
        return f.read()


def imp(path: String, data: List[UInt8], settings: String = "") raises -> List[UInt8]:
    return BuiltinImporters.import_file(path, data, settings)


def fails(path: String, data: List[UInt8], settings: String = "") -> String:
    """The error text of an import, or empty when it imported."""
    try:
        _ = imp(path, data, settings)
        return String()
    except e:
        return String(e)


def survives(path: String, data: List[UInt8]) -> Int:
    """1 when the import gave an artifact, 0 when it raised (a crash ends the test)."""
    try:
        _ = imp(path, data)
        return 1
    except:
        return 0


struct Lcg:
    var s: UInt64

    def __init__(out self, seed: UInt64):
        self.s = seed

    def next(mut self) -> Int:
        self.s = self.s * 6364136223846793005 + 1442695040888963407
        return Int(self.s >> 33)


def damage(name: String, data: List[UInt8], seed: UInt64) -> SIMD[DType.int64, 2]:
    """Empty, 120 cuts and 150 copies with random bytes changed: (imports that gave an artifact, total)."""
    var ok = 0
    var total = 0
    ok += survives(name, List[UInt8]())
    total += 1
    for k in range(120):
        var n = (len(data) * k) // 120 + (k % 7)
        if n >= len(data):
            continue
        var cut = List[UInt8](capacity=n)
        for i in range(n):
            cut.append(data[i])
        ok += survives(name, cut)
        total += 1
    var rng = Lcg(seed)
    for _ in range(150):
        var bad = data.copy()
        var flips = 1 + rng.next() % 8
        for _ in range(flips):
            bad[rng.next() % len(bad)] = UInt8(rng.next() & 0xFF)
        ok += survives(name, bad)
        total += 1
    return SIMD[DType.int64, 2](Int64(ok), Int64(total))


def put64(mut b: List[UInt8], v: UInt64):
    for k in range(8):
        b.append(UInt8((v >> UInt64(8 * k)) & 0xFF))


def ogawa_header(mut b: List[UInt8], frozen: UInt8):
    for c in "Ogawa".as_bytes():
        b.append(c)
    b.append(frozen)
    b.append(0)
    b.append(1)
    put64(b, 16)


comptime DATA = UInt64(1) << 63


def xform_header(mut b: List[UInt8], name: String):
    """One child header block: a name and inline metadata naming the Xform schema."""
    var meta = "schema=AbcGeom_Xform_v3"
    var body = List[UInt8]()
    for k in range(4):
        body.append(UInt8((name.byte_length() >> (8 * k)) & 0xFF))
    for c in name.as_bytes():
        body.append(c)
    body.append(0xFF)
    for k in range(4):
        body.append(UInt8((meta.byte_length() >> (8 * k)) & 0xFF))
    for c in meta.as_bytes():
        body.append(c)
    put64(b, UInt64(len(body)))
    for c in body:
        b.append(c)


def self_loop() -> List[UInt8]:
    """An archive whose root object lists itself as its child."""
    var b = List[UInt8]()
    ogawa_header(b, 0xFF)
    # archive group at 16: six children, the root object at 72
    put64(b, 6)
    put64(b, DATA)
    put64(b, DATA)
    put64(b, 72)
    put64(b, DATA)
    put64(b, DATA)
    put64(b, DATA)
    # object group at 72: properties (empty), child = itself, headers
    put64(b, 3)
    put64(b, 0)
    put64(b, 72)
    put64(b, DATA | 104)
    xform_header(b, "loop")
    return b^


def deep(levels: Int) -> List[UInt8]:
    """`levels` transforms, each the only child of the one before."""
    var b = List[UInt8]()
    ogawa_header(b, 0xFF)
    put64(b, 6)
    put64(b, DATA)
    put64(b, DATA)
    put64(b, 72)
    put64(b, DATA)
    put64(b, DATA)
    put64(b, DATA)
    for i in range(levels):
        if i == levels - 1:  # the last object: properties and no children
            put64(b, 2)
            put64(b, 0)
            put64(b, DATA)
            break
        var here = len(b)
        var hdr = here + 32
        var hb = List[UInt8]()
        xform_header(hb, "x" + String(i))
        var child = hdr + len(hb)
        put64(b, 3)
        put64(b, 0)
        put64(b, UInt64(child))
        put64(b, DATA | UInt64(hdr))
        for c in hb:
            b.append(c)
    return b^


def wide() -> List[UInt8]:
    var b = List[UInt8]()
    ogawa_header(b, 0xFF)
    put64(b, UInt64(1) << 40)
    return b^


def sameish(a: Float64, b: Float64) -> Bool:
    return abs(a - b) <= 2e-5 * (1.0 + abs(b))


def main() raises:
    var c = Checks()

    # ---- Alembic against Blender's own importer ----------------------------------------------------------------
    var scene = load("scene.abc")
    var art = imp("fx/scene.abc", scene)
    c.ok(art == imp("fx/scene.abc", scene), "alembic: two imports of scene.abc give the same bytes (" + String(len(art)) + ")")
    var objs = abc_read(art)
    var names = List[String]()
    for ref o in objs:
        names.append(o.name)
    c.ok(len(objs) == 6, "alembic: scene.abc gives 6 objects (" + String(len(objs)) + ")")
    var monkey_art = imp("fx/monkey.abc", load("monkey.abc"))
    var monkey = abc_read(monkey_art)
    var lines = List(text("reference.txt").split("\n"))
    var compared = 0
    var verts = 0
    var worst = 0.0
    var mismatch = String()
    for raw in lines:
        var w = List(String(raw).split(" "))
        if len(w) < 6:
            continue
        var file = String(w[0])
        var kind = String(w[1])
        var bname = String(w[2])
        var fr = Int(String(w[3]))
        var nv = Int(String(w[4]))
        var nf = Int(String(w[5]))
        var mine = bname
        if bname == "Emitter" and kind == "pointcloud":
            mine = "particles"
        elif bname == "Emitter.001":
            mine = "Plane"
        var found = -1
        var src = 0 if file == "scene.abc" else 1
        var n_objs = len(objs) if src == 0 else len(monkey)
        for i in range(n_objs):
            var oname = objs[i].name if src == 0 else monkey[i].name
            if oname == mine:
                found = i
        if found < 0:
            mismatch += " no " + file + ":" + mine
            continue
        var o = objs[found].copy() if src == 0 else monkey[found].copy()
        var f = min(fr, len(o.pos) - 1)
        var want_kind = AbcKind.mesh if kind == "mesh" else (AbcKind.points if kind == "pointcloud" else AbcKind.curves)
        if o.kind != want_kind or len(o.pos[f]) != 3 * nv:
            mismatch += " " + mine + "@" + String(fr) + " kind/count"
            continue
        if kind == "mesh" and len(o.counts[f]) != nf:
            mismatch += " " + mine + "@" + String(fr) + " faces " + String(len(o.counts[f])) + "!=" + String(nf)
        if kind == "curves" and len(o.counts[f]) != nf:
            mismatch += " " + mine + "@" + String(fr) + " curves"
        for k in range(3 * nv):
            var want = Float64(String(w[6 + k]))
            var got = Float64(o.pos[f][k])
            worst = max(worst, abs(got - want))
            if not sameish(got, want):
                mismatch += " " + mine + "@" + String(fr) + "[" + String(k) + "] " + String(got) + "!=" + String(want)
                break
        compared += 1
        verts += nv
    print("  alembic: compared", compared, "object frames,", verts, "vertices, largest difference", worst)
    c.ok(compared == 6 * 12 + 1 and mismatch.byte_length() == 0, "alembic: every object frame matches Blender's importer within 2e-5 relative" + mismatch)
    var ball = -1
    var flag = -1
    for i in range(len(objs)):
        if objs[i].name == "Ball":
            ball = i
        if objs[i].name == "Flag":
            flag = i
    c.ok(ball >= 0 and len(objs[ball].pos) == 12, "alembic: a mesh that only moves (transform keys) gets one frame per transform sample")
    c.ok(flag >= 0 and objs[flag].pos[0] != objs[flag].pos[5], "alembic: a mesh deformed by a modifier changes per frame")
    var parts = -1
    for i in range(len(objs)):
        if objs[i].name == "particles":
            parts = i
    c.ok(parts >= 0 and len(objs[parts].pos[0]) == 3 and len(objs[parts].pos[11]) == 120 and len(objs[parts].indices[11]) == 40,
         "alembic: particles keep their changing count (1 -> 40) and ids")

    # transform ops other than a matrix (Blender writes matrices only)
    var rz = xform_matrix([0x60], [90.0])
    c.ok(abs(rz[0]) < 1e-12 and abs(rz[1] - 1.0) < 1e-12, "alembic: rotate Z 90 degrees takes +X to +Y (row vectors)")
    var trs = xform_matrix([0x10, 0x20, 0x00], [1.0, 2.0, 3.0, 0.0, 1.0, 0.0, 90.0, 2.0, 2.0, 2.0])
    # translate, rotate Y 90, scale 2, applied last op first: (1, 0, 0) -> (2, 0, 0) -> (0, 0, -2) -> (1, 2, 1)
    var x = trs[0] + trs[12]
    var y = trs[1] + trs[13]
    var z = trs[2] + trs[14]
    c.ok(abs(x - 1) < 1e-12 and abs(y - 2) < 1e-12 and abs(z - 1) < 1e-12, "alembic: translate * rotate Y * scale applies the scale first (" + String(x) + ", " + String(y) + ", " + String(z) + ")")
    c.ok("channels" in fails_xform([0x10], [1.0, 2.0]), "alembic: ops that need more channels than .vals has are an error")

    # ---- OpenVDB against OpenVDB ----------------------------------------------------------------------------
    var sphere = load("sphere.vdb")
    var sph_art = imp("fx/sphere.vdb", sphere)
    c.ok(sph_art == sphere, "vdb: a one-grid file imports byte for byte (" + String(len(sphere)) + " bytes)")
    var smoke = load("smoke.vdb")
    var vf = vdb_grids(smoke)
    c.ok(len(vf.grids) == 3 and vf.grids[0].name == "velocity" and vf.grids[0].gtype == "Tree_vec3s_5_4_3", "vdb: smoke.vdb lists velocity (a vector grid) first, then density and temperature")
    var den = vdb_grid(imp("fx/smoke.vdb", smoke))
    var tem = vdb_grid(imp("fx/smoke.vdb", smoke, "grid = temperature"))
    var refs = List(text("vdb_reference.txt").split("\n"))
    var vref = 0
    for r in refs:
        var w = List(String(r).split(" "))
        if len(w) < 9:
            continue
        var count = Int(String(w[2]))
        var gname = String(w[1])
        var g: Int
        if gname == "sphere":
            g = vdb_grid(sph_art).volume.active_voxels()
        elif gname == "density":
            g = den.volume.active_voxels()
        elif gname == "temperature":
            g = tem.volume.active_voxels()
        else:
            continue
        c.ok(g == count, "vdb: " + gname + " has OpenVDB's " + String(count) + " active voxels (" + String(g) + ")")
        vref += 1
    c.ok(vref == 3, "vdb: three grids compared with OpenVDB's counts")
    c.ok(den.name == "density" and tem.name == "temperature" and abs(Float64(tem.volume.get(0, 0, 0)) - 300.0) < 1e-4,
         "vdb: the default pick is density (the first float grid); grid = temperature picks temperature (value at origin 300)")
    c.ok("Tree_vec3s" in fails("fx/smoke.vdb", smoke, "grid = velocity"), "vdb: grid = velocity is refused as a vector grid")
    c.ok("no grid `smog`" in fails("fx/smoke.vdb", smoke, "grid = smog"), "vdb: a grid name the file lacks is named with the list")
    c.ok("settings line 1" in fails("fx/smoke.vdb", smoke, "grids = density"), "vdb: an unknown key names its line")
    c.ok("HalfFloat" in fails("fx/half.vdb", load("half.vdb")), "vdb: a half-float grid is refused by type")

    # ---- point caches from a cloth run --------------------------------------------------------------------------
    var m = grid_mesh(15, 15, 1, 1, Vec3(-0.5, 1, -0.5, 0))
    var cloth = MeshCloth(m[0], m[1], 0.2, 0, 1e-3)
    cloth.pin(0)
    cloth.pin(15)
    var plain = PointCacheWriter(1e-3, 16)
    var packed = PointCacheWriter(1e-3, 16, True)
    var lossless = PointCacheWriter(0)
    for _ in range(120):
        cloth.advance(1.0 / 60.0, Vec3(0, -9.8, 0, 0))
        plain.add_frame(cloth.x)
        packed.add_frame(cloth.x)
        lossless.add_frame(cloth.x)
    var caches = [plain.bytes(), packed.bytes(), lossless.bytes()]
    var cnames = ["plain", "packed", "lossless"]
    for i in range(3):
        c.ok(imp("fx/cloth.ldpc", caches[i]) == caches[i], "ldpc: the " + cnames[i] + " cloth cache (" + String(len(caches[i])) + " bytes, 120 frames) imports byte for byte")
    # a keyframe that says 2^31 points, with a valid checksum
    var huge = caches[0].copy()
    var at = 24 + 8 * 120 + Int(PointCacheReader(caches[0].copy()).offsets[0])
    huge[at + 1] = 0
    huge[at + 2] = 0
    huge[at + 3] = 0
    huge[at + 4] = 0x80
    var end = len(huge) - 8
    var h = fnv1a(Span(huge)[:end])
    for k in range(8):
        huge[end + k] = UInt8((h >> UInt64(8 * k)) & 0xFF)
    c.ok("more than its" in fails("fx/huge.ldpc", huge), "ldpc: a keyframe of 2^31 points with a valid checksum is refused before decoding")
    var nan = caches[0].copy()
    for k in range(8):
        nan[16 + k] = 0xFF
    var h2 = fnv1a(Span(nan)[: len(nan) - 8])
    for k in range(8):
        nan[len(nan) - 8 + k] = UInt8((h2 >> UInt64(8 * k)) & 0xFF)
    c.ok("error bound" in fails("fx/nan.ldpc", nan), "ldpc: an error bound of NaN is refused")

    # ---- crafted archives ---------------------------------------------------------------------------------------
    var unfinished = scene.copy()
    unfinished[5] = 0
    c.ok("not finished" in fails("fx/u.abc", unfinished), "alembic: an unfinished archive (frozen byte 0) is refused")
    c.ok("reached twice" in fails("fx/loop.abc", self_loop()), "alembic: an object that contains itself is refused")
    c.ok("deeper than" in fails("fx/deep.abc", deep(200)), "alembic: 200 nested transforms stop at depth 64")
    c.ok("more children" in fails("fx/wide.abc", wide()), "alembic: a group of 2^40 children is refused")
    c.ok("no mesh" in fails("fx/d.abc", deep(5)), "alembic: an archive of transforms only has nothing to import")

    # ---- damage: no crash ---------------------------------------------------------------------------------------
    var targets = ["scene.abc", "monkey.abc", "sphere.vdb", "smoke.vdb"]
    for i in range(len(targets)):
        var r = damage("fx/" + targets[i], load(targets[i]), UInt64(1000 + i))
        print("  damaged", targets[i], ":", r[0], "of", r[1], "still imported, the rest raised")
        c.ok(r[1] > 250, "damage: " + targets[i] + " empty, cut and changed " + String(r[1]) + " times without a crash")
    for i in range(3):
        var r = damage("fx/cloth.ldpc", caches[i], UInt64(2000 + i))
        print("  damaged", cnames[i], "cache:", r[0], "of", r[1], "still imported")
        c.ok(r[0] <= 1, "damage: every changed " + cnames[i] + " cache fails its checksum (" + String(r[0]) + " imported)")

    # ---- preview ------------------------------------------------------------------------------------------------
    var pv = sim_preview("fx/scene.abc", scene, "", 3)
    c.ok("Ball: mesh, 12 frames" in pv.text and "particles: points" in pv.text and len(pv.segs) > 0 and len(pv.pts) == 4 * 25,
         "preview: scene.abc frame 3 lists the objects and draws its 25 particles")
    var pv2 = sim_preview("fx/smoke.vdb", smoke, "", 0)
    c.ok("grid velocity" in pv2.text and "kept density" in pv2.text and len(pv2.pts) == 4 * 1072, "preview: smoke.vdb lists its grids and draws 1072 voxels")
    var pv3 = sim_preview("fx/cloth.ldpc", caches[1], "", 119)
    c.ok("120 frames" in pv3.text and len(pv3.pts) == 4 * 256, "preview: the packed cache's last frame draws 256 points")
    var nonz = 0
    for i in range(len(pv.rgba) // 4):
        if pv.rgba[4 * i] > 60:
            nonz += 1
    c.ok(pv.width == 536 and pv.height == 272 and nonz > 500, "preview: a 536 x 272 picture with " + String(nonz) + " drawn pixels")

    print("sim-cache-import:", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("sim-cache-import: " + String(c.failed) + " checks failed")


def fails_xform(ops: List[Int], vals: List[Float64]) -> String:
    try:
        _ = xform_matrix(ops, vals)
        return String()
    except e:
        return String(e)
