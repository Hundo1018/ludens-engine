"""The attributes, cubic curves and cameras of an Alembic import (ludens-engine #389, editor/importer_simcache.mojo) as a
game reads them (game/geometry_cache.mojo). Native only, no GPU. `pixi run -e wasm test-editor`.

- Blender 5.3 wrote tests/data/simcache/attributes.abc (make.py `attributes`); attributes.txt is what Blender's own importer
  reads back: normals, UVs and colours of every face corner, velocities, evaluated curve points, cameras, and where a point
  lands in each camera's picture. All of it is compared, every frame.
- What the importer gave before is still there: the archive in front of the new block is the one it wrote before, byte for
  byte, and `abc_read` reads it with the block behind it.
- Curves with a known shape: a clamped B-spline that is a Bezier curve, a quarter circle as a rational curve.
- Attributes that cannot be read (an index outside the values, a number that is not finite, a count that fits nothing) are
  dropped with their reason and the mesh still imports.
- Damage: 1500 changed copies of the Blender file through the importer, 4000 changed copies of the artifact through the
  reader, and the artifact cut at every length of its block."""
from std.math import isfinite, sqrt
from editor.importers import BuiltinImporters
from editor.importer_simcache import AbcImportInfo, Strand, abc_import, curve_samples, nurbs_samples, resample, sim_preview
from game.camera_view import View
from game.geometry_cache import GeoAttr, GeoScope, GeometryCache, read_geometry_cache
from geometry.abc_file import AbcArchive, AbcKind, abc_read
from geometry.vec import Real, Vec3, dot
from physics.sim_cache import fnv1a64

comptime DIR = "tests/data/simcache/"
# the artifacts of scene.abc and monkey.abc before #389 (at 2d78994)
comptime OLD_SCENE_BYTES = 29337
comptime OLD_SCENE_HASH = UInt64(12264878842924611785)
comptime OLD_MONKEY_BYTES = 16928
comptime OLD_MONKEY_HASH = UInt64(17068462673063785709)
comptime NOT_A_NUMBER = Float64.max * 2.0 - Float64.max * 2.0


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


def same(a: List[UInt8], b: List[UInt8], n: Int) -> Bool:
    for i in range(n):
        if a[i] != b[i]:
            return False
    return True


struct Lcg:
    var s: UInt64

    def __init__(out self, seed: UInt64):
        self.s = seed

    def next(mut self) -> Int:
        self.s = self.s * 6364136223846793005 + 1442695040888963407
        return Int(self.s >> 33)


def find_bytes(d: List[UInt8], what: List[UInt8], start: Int = 0) -> Int:
    for i in range(start, len(d) - len(what) + 1):
        var hit = True
        for k in range(len(what)):
            if d[i + k] != what[k]:
                hit = False
                break
        if hit:
            return i
    return -1


def corner_of(indices: List[Int], start: Int, count: Int, vertex: Int) -> Int:
    for k in range(count):
        if indices[start + k] == vertex:
            return start + k
    return -1


struct Worst(Movable):
    """The largest difference per kind of value, and how many were compared."""
    var value: Float64
    var count: Int
    var missing: String

    def __init__(out self):
        self.value = 0
        self.count = 0
        self.missing = String()

    def add(mut self, got: Float64, want: Float64):
        # not `max`: a NaN must not pass
        if not abs(got - want) <= self.value:
            self.value = abs(got - want)
        self.count += 1


def main() raises:
    var c = Checks()
    var source = load("attributes.abc")
    var info = AbcImportInfo()
    var art = abc_import(source, info)
    c.ok(art == BuiltinImporters.import_file("fx/attributes.abc", source, ""), "two imports give the same bytes (" + String(len(art)) + ")")
    var cache = read_geometry_cache(art)
    c.ok(cache.fps == 24.0 and abs(cache.start - 1.0 / 24.0) < 1e-12 and cache.frames() == 4, "4 frames at 24 fps from " + String(cache.start) + " s")

    # ---- against Blender ----------------------------------------------------------------------------------------
    var normals = Worst()
    var uvs = Worst()
    var colours = Worst()
    var velocities = Worst()
    var curves = Worst()
    var cam_place = Worst()
    var cam_lens = Worst()
    var spot = Worst()
    var text: String
    with open(DIR + "attributes.txt", "r") as f:
        text = f.read()
    for line in text.split("\n"):
        var w = line.split(" ")
        if len(w) < 5:
            continue
        var kind = String(w[0])
        var name = String(w[1])
        var f = Int(String(w[2]))
        var n = Int(String(w[3]))
        var v = List[Float64](capacity=len(w) - 4)
        for k in range(4, len(w)):
            v.append(Float64(String(w[k])))
        if kind == "camera":
            for ref cam in cache.cameras:
                if cam.name != name:
                    continue
                var at = cam.at(Float64(f))
                var aspect = Real(1600.0 / 900.0)
                var view = View(cam.pose(Float64(f), aspect), aspect)
                for k in range(3):
                    cam_place.add(Float64(at.position[k]), v[k])
                    cam_place.add(Float64(view.fwd[k]), v[3 + k])
                    cam_place.add(Float64(view.up[k]), v[6 + k])
                var lens: List[Float32] = [at.focal_length, at.film_width, at.film_height, at.film_offset_x, at.film_offset_y, at.focus_distance, at.f_stop, at.near, at.far]
                for k in range(9):
                    cam_lens.add(Float64(lens[k]) / (1.0 + abs(v[9 + k])), v[9 + k] / (1.0 + abs(v[9 + k])))
                var p = view.project(Vec3(Real(v[18]), Real(v[19]), Real(v[20]), 0))
                spot.add(Float64(0.5 + 0.5 * p.x / p.w), v[21])
                spot.add(Float64(0.5 + 0.5 * p.y / p.w), v[22])
            continue
        var mine = name
        if name == "Emitter":
            mine = "particles"
        elif name == "Emitter.001":
            mine = "Plane"
        var oi = cache.find(mine)
        if oi < 0:
            curves.missing += " no " + mine
            continue
        ref o = cache.objects[oi]
        var fr = min(f, o.frames() - 1)
        if kind == "curve":
            # a closed curve ends on its first point here, and Blender leaves that point out
            var have = len(o.shape.pos[fr]) // 3
            var loops = mine == "Loop" or mine.startswith("NurbLoop")
            if have != n + (1 if loops else 0):
                curves.missing += " " + mine + " " + String(have) + " points, not " + String(n)
                continue
            for k in range(3 * n):
                if f == 0 and abs(Float64(o.shape.pos[fr][k]) - v[k]) > 1e-4:
                    curves.missing += " " + mine + "[" + String(k // 3) + "]"
                    break
            for k in range(3 * n):
                curves.add(Float64(o.shape.pos[fr][k]), v[k])
            if loops:
                for k in range(3):
                    curves.add(Float64(o.shape.pos[fr][3 * n + k]), v[k])
            continue
        if kind == "velocities":
            if not o.velocities.present():
                velocities.missing += " " + mine
                continue
            for q in range(n):
                var got = o.velocities.at(f, q)
                for k in range(3):
                    velocities.add(Float64(got[k]), v[3 * q + k])
            continue
        # face corners: (face, vertex, numbers)
        var width = 3 if kind == "normals" else (2 if kind == "uvs" else 4)
        var starts = List[Int]()
        var at = 0
        for cnt in o.shape.counts[fr]:
            starts.append(at)
            at += cnt
        if at != n:
            normals.missing += " " + mine + " corners"
            continue
        if kind == "normals" and not o.normals.present():
            # Blender writes no normals for a mesh that is smooth everywhere
            if mine != "Mirror":
                normals.missing += " " + mine
            continue
        for q in range(n):
            var face = Int(v[(2 + width) * q])
            var vertex = Int(v[(2 + width) * q + 1])
            var corner = corner_of(o.shape.indices[fr], starts[face], o.shape.counts[fr][face], vertex)
            if corner < 0:
                normals.missing += " " + mine + " face " + String(face)
                break
            var got: List[Float32]
            if kind == "normals":
                got = o.normals.at(f, vertex, corner)
            elif kind == "uvs":
                got = o.uvs.at(f, vertex, corner)
                got[1] = 1.0 - got[1]
            else:
                got = o.colours.at(f, vertex, corner)
            for k in range(width):
                var want = v[(2 + width) * q + 2 + k]
                if kind == "normals":
                    normals.add(Float64(got[k]), want)
                elif kind == "uvs":
                    uvs.add(Float64(got[k]), want)
                else:
                    colours.add(Float64(got[k]), want)
    c.ok(normals.missing == "" and normals.count > 1500 and normals.value < 1e-4, "normals: " + String(normals.count) + " numbers, largest difference " + String(normals.value) + normals.missing)
    c.ok(uvs.count > 3000 and uvs.value < 1e-6, "UVs: " + String(uvs.count) + " numbers, largest difference " + String(uvs.value))
    c.ok(colours.count > 4000 and colours.value < 5e-3, "colours: " + String(colours.count) + " numbers, largest difference " + String(colours.value) + " (Blender stores them in 8 bits)")
    c.ok(velocities.missing == "" and velocities.count > 100 and velocities.value < 1e-5, "velocities: " + String(velocities.count) + " numbers, largest difference " + String(velocities.value) + velocities.missing)
    c.ok(curves.missing == "" and curves.count > 4000 and curves.value < 1e-5, "curves: " + String(curves.count) + " numbers of 9 curves, largest difference " + String(curves.value) + curves.missing)
    c.ok(cam_place.count == 72 and cam_place.value < 2e-6 * 13, "cameras: place and direction, largest difference " + String(cam_place.value))
    c.ok(cam_lens.count == 72 and cam_lens.value < 1e-6, "cameras: lens, film, focus and clip, largest relative difference " + String(cam_lens.value))
    c.ok(spot.count == 16 and spot.value < 1e-5, "cameras: a point lands where Blender puts it, largest difference " + String(spot.value) + " of the picture")

    # ---- what was there before ----------------------------------------------------------------------------------
    for ref o in cache.objects:
        if o.shape.name == "Drum":
            c.ok(o.normals.scope == .corner and len(o.normals.samples) == 4 and len(o.uvs.samples) == 1, "a deformed mesh has normals for every frame and its UVs once")
        if o.shape.name == "Mirror":
            c.ok(o.colours.scope == .vertex and not o.normals.present(), "colours per vertex stay per vertex; a file without normals gives none")
    c.ok(len(abc_read(art)) == len(cache.objects), "abc_read reads the artifact with the block behind it")
    var scene = BuiltinImporters.import_file("fx/scene.abc", load("scene.abc"), "")
    var monkey = BuiltinImporters.import_file("fx/monkey.abc", load("monkey.abc"), "")
    c.ok(len(scene) > OLD_SCENE_BYTES and fnv1a64(scene, OLD_SCENE_BYTES) == OLD_SCENE_HASH and len(monkey) > OLD_MONKEY_BYTES and fnv1a64(monkey, OLD_MONKEY_BYTES) == OLD_MONKEY_HASH,
         "the archive in front is the one the importer wrote before #389, byte for byte")
    var plain = AbcArchive(30, 2)
    var tri = plain.add_mesh("tri")
    plain.mesh_frame(tri, [0, 0, 0, 1, 0, 0, 0, 1, 0], [3], [0, 1, 2])
    var bare = plain.bytes()
    c.ok(abc_import(bare, info) == bare, "a file with nothing new to keep gives the plain archive")
    var old = read_geometry_cache(bare)
    c.ok(old.fps == 30.0 and old.start == 2.0 and not old.objects[0].uvs.present() and len(old.cameras) == 0, "the reader takes a plain archive: 30 fps from 2 s, no attributes")
    var none = read_geometry_cache(AbcArchive().bytes())
    c.ok(none.frames() == 0 and none.frame_at(5.0) == 0, "an archive of nothing has no frames")

    var lone = read_geometry_cache(BuiltinImporters.import_file("fx/camera.abc", load("camera.abc"), ""))
    c.ok(len(lone.objects) == 0 and len(lone.cameras) == 1 and lone.frames() == 3 and abs(lone.cameras[0].at(2).position[0] - 3) < 1e-6 and abs(lone.cameras[0].at(0).position[1] - 2) < 1e-6,
         "a file with only a camera imports: 3 frames, at x = 3 in the last")

    # ---- time ---------------------------------------------------------------------------------------------------
    c.ok(cache.frame_at(-5.0) == 0 and cache.frame_at(1.0 / 24.0) == 0 and cache.frame_at(2.6 / 24.0) == 2 and cache.frame_at(1e30) == 3 and cache.frame_at(NOT_A_NUMBER) == 0,
         "frame_at clamps to the clip, and a time that is not a number is frame 0")
    for ref cam in cache.cameras:
        if cam.name == "Shot":
            var half = cam.at(0.5)
            var mid = 0.5 * (cam.frames[0].focal_length + cam.frames[1].focal_length)
            var q = half.rotation
            c.ok(abs(half.focal_length - mid) < 1e-4 and abs(q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w - 1) < 1e-5, "a camera between two frames blends them, its rotation of length 1")
            c.ok(cam.at(-3).numbers() == cam.frames[0].numbers() and cam.at(99).numbers() == cam.frames[3].numbers() and cam.at(NOT_A_NUMBER).numbers() == cam.frames[0].numbers(), "a camera stands still outside the clip")
            var turned = cam.copy()
            turned.frames[1].rotation.x = -turned.frames[1].rotation.x
            turned.frames[1].rotation.y = -turned.frames[1].rotation.y
            turned.frames[1].rotation.z = -turned.frames[1].rotation.z
            turned.frames[1].rotation.w = -turned.frames[1].rotation.w
            var other = View(turned.pose(0.5, 1), 1)
            c.ok(dot(other.fwd, View(cam.pose(0.5, 1), 1).fwd) > 0.99999, "the blend takes the shorter way round")

    # ---- curves with a known shape ------------------------------------------------------------------------------
    var pts: List[Float32] = [0, 0, 0, 1, 2, 0, 3, 2, 1, 4, 0, 5]
    var clamped = Strand()
    nurbs_samples(clamped, 0, 4, 4, False, List[Float32](), [0, 0, 0, 0, 1, 1, 1, 1], 0, 16)
    var got = resample(clamped, pts, 3)
    var far = 0.0
    for i in range(17):
        var t = Float64(i) / 16.0
        var u = 1.0 - t
        for k in range(3):
            var want = u * u * u * Float64(pts[k]) + 3 * t * u * u * Float64(pts[3 + k]) + 3 * t * t * u * Float64(pts[6 + k]) + t * t * t * Float64(pts[9 + k])
            far = max(far, abs(Float64(got[3 * i + k]) - want))
    c.ok(len(got) == 51 and far < 1e-6, "knots 0 0 0 0 1 1 1 1 make a B-spline the Bezier curve of its points (" + String(far) + ")")
    var arc = Strand()
    nurbs_samples(arc, 0, 3, 3, False, [1.0, Float32(sqrt(0.5)), 1.0], [0, 0, 0, 1, 1, 1], 0, 32)
    var round = resample(arc, [1, 0, 0, 1, 1, 0, 0, 1, 0], 3)
    far = 0.0
    for i in range(33):
        far = max(far, abs(Float64(sqrt(round[3 * i] * round[3 * i] + round[3 * i + 1] * round[3 * i + 1])) - 1.0))
    c.ok(far < 1e-6, "weights 1, 0.707, 1 make a quarter circle (" + String(far) + " off its radius)")
    var short = Strand()
    nurbs_samples(short, 0, 3, 4, False, List[Float32](), List[Float32](), 0, 8)
    c.ok(resample(short, pts, 3) == List[Float32](pts[0:9]), "a curve of fewer vertices than its order is its control points")
    c.ok("go down" in bad_knots([0, 1, 2, 3, 2, 5, 6, 7]) and "all the same" in bad_knots([1, 1, 1, 1, 1, 1, 1, 1]), "knots that go down or are all the same are an error")
    var few = read_geometry_cache(BuiltinImporters.import_file("fx/attributes.abc", source, "curve_samples = 1"))
    var many = read_geometry_cache(BuiltinImporters.import_file("fx/attributes.abc", source, "curve_samples = 64"))
    c.ok(len(few.objects[few.find("Bez")].shape.pos[0]) == 9 and len(many.objects[many.find("Bez")].shape.pos[0]) == 3 * 129, "curve_samples 1 and 64 give 3 and 129 points of a 2-segment curve")
    c.ok("unknown key `samples`" in setting_error("samples = 4") and "outside" in setting_error("curve_samples = 0") and "outside" in setting_error("curve_samples = 65")
         and "whole" in setting_error("curve_samples = 2.5") and curve_samples("") == 8, "curve_samples is a whole number from 1 to 64")

    # ---- attributes that cannot be read -------------------------------------------------------------------------
    # the indices of the cube's UVs (Flat) start 0 1 2 3 4 5 1 0 6 7 5 4, the drum's too: change the first 32-bit index
    var idx = List[UInt8]()
    for v in [0, 1, 2, 3, 4, 5, 1, 0, 6, 7]:
        idx.append(UInt8(v))
        for _ in range(3):
            idx.append(0)
    var bad = source.copy()
    var hits = 0
    var place = find_bytes(bad, idx)
    while place >= 0:
        bad[place + 3] = 0x7F
        hits += 1
        place = find_bytes(bad, idx, place + 4)
    var why = AbcImportInfo()
    var left = read_geometry_cache(abc_import(bad, why))
    c.ok(hits > 0 and not left.objects[left.find("Flat")].uvs.present() and left.objects[left.find("Flat")].normals.present() and "uv has an index outside its values" in String("; ").join(why.dropped),
         "an index outside the values drops the UVs, says so, and the mesh stays (" + String(hits) + " blocks changed)")
    # the velocities of the mesh Blob, in the file's axes: 0 0 -1, 1 -1 -1, 2 -2 -1, ...: the second one's first number
    var vel: List[UInt8] = [0, 0, 0x80, 0x3F, 0, 0, 0x80, 0xBF, 0, 0, 0x80, 0xBF, 0, 0, 0, 0x40, 0, 0, 0, 0xC0, 0, 0, 0x80, 0xBF]
    bad = source.copy()
    place = find_bytes(bad, vel)
    if place >= 0:
        bad[place + 2] = 0xC0
        bad[place + 3] = 0x7F
    why = AbcImportInfo()
    left = read_geometry_cache(abc_import(bad, why))
    c.ok(place >= 0 and not left.objects[left.find("Blob")].velocities.present() and ".velocities has a number that is not finite" in String("; ").join(why.dropped), "a number that is not finite drops the velocities, says so, and the mesh stays")

    # ---- preview ------------------------------------------------------------------------------------------------
    var pv = sim_preview("fx/attributes.abc", source, "", 2).text
    c.ok("Shot: camera, 4 frames" in pv and "lens 72.037 mm" in pv and "normals per face corner (every frame)" in pv, "preview: names the attributes and the cameras")
    c.ok("not kept of Drum: " in pv and "Lightmap" in pv and "Pref" in pv and "width" in pv and "AbcGeom_FaceSet_v1" in pv, "preview: lists the second UV set, rest positions, widths and face sets as not kept")

    # ---- damage -------------------------------------------------------------------------------------------------
    var rng = Lcg(389)
    var through = 0
    for _ in range(1500):
        var copy = source.copy()
        for _ in range(1 + rng.next() % 6):
            copy[rng.next() % len(copy)] = UInt8(rng.next() & 0xFF)
        try:
            var dmg = AbcImportInfo()
            var made = abc_import(copy, dmg)
            through += 1
            _ = read_geometry_cache(made)  # what the importer writes, the reader takes
        except e:
            if "geometry cache" in String(e):
                c.ok(False, "an import the reader refuses: " + String(e))
    c.ok(through > 100, "damage: 1500 changed files, " + String(through) + " still imported and read, the rest raised")
    var block = len(art) - 16
    var start = 0
    for k in range(8):
        start |= Int(art[block + k]) << (8 * k)
    through = 0
    for _ in range(4000):
        var copy = art.copy()
        for _ in range(1 + rng.next() % 4):
            copy[start + rng.next() % (len(copy) - start)] = UInt8(rng.next() & 0xFF)
        through += 1 if reads(copy) else 0
    c.ok(through > 0, "damage: 4000 artifacts with a changed block, " + String(through) + " still read, the rest raised")
    var cut = 0
    for n in range(0, len(art), 7):
        cut += 1 if reads(List[UInt8](art[0:n])) else 0
    c.ok(not reads(List[UInt8]()) and cut == 0, "damage: the artifact cut at " + String(len(art) // 7) + " lengths is an error each time (" + String(cut) + " read)")

    print("geometry-cache:", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("geometry-cache: " + String(c.failed) + " checks failed")


def reads(d: List[UInt8]) -> Bool:
    try:
        var g = read_geometry_cache(d)
        for ref o in g.objects:
            if o.uvs.present() and o.frames() > 0 and len(o.shape.indices[0]) > 0:
                _ = o.uvs.at(99, 0, len(o.shape.indices[0]) - 1)
        for ref cam in g.cameras:
            _ = cam.pose(1.5, 1.0)
        return True
    except:
        return False


def bad_knots(k: List[Float32]) -> String:
    try:
        var s = Strand()
        nurbs_samples(s, 0, 4, 4, False, List[Float32](), k, 0, 8)
        return String()
    except e:
        return String(e)


def setting_error(text: String) -> String:
    try:
        _ = curve_samples(text)
        return String()
    except e:
        return String(e)
