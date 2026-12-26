"""What the 素材 tab shows of one imported asset (ludens-engine #12, editor step 6a): text lines and points to draw.

The lines say what `ludens bake` and `ludens preview` print, read from the same bytes: a mesh's draw and collision
triangle counts and its bake report (the `.lmesh` header, editor/importers.mojo `lmesh_from`), a sound's rate, length and
peak (the `.lsound` header, or the MP3 / FLAC stream info), a simulation cache's summary (`sim_preview`, the code behind
`ludens preview`). The points are the mesh's collision vertices or the cache's frame-0 points, at most MAX_VIEW_DOTS of
them, for a top and a front view drawn as dots.

`AssetPage` is that page as the browser gets it (editor/web/asset.mjs): the lines, the points, and what its buttons can do
now. `tris_line`, `angle_line` and `defaults_line` are the commands behind them."""
from editor.assets import AssetEntry, STATUS_OK
from editor.importer_simcache import sim_preview
from editor.importers import check_capture, check_flac, check_mp3
from editor.json_out import json_bool, json_text
from editor.reasons import import_reason
from editor.shelf import AssetKind, Shelf, asset_kind
from std.memory import bitcast

comptime MAX_VIEW_DOTS = 1200
comptime DEFAULT_ANGLE = 5  # degrees, the importer's own `active_angle_deg`


def _u32(b: List[UInt8], o: Int) -> Int:
    if o + 4 > len(b):
        return 0
    return Int(b[o]) | (Int(b[o + 1]) << 8) | (Int(b[o + 2]) << 16) | (Int(b[o + 3]) << 24)


def _f32(b: List[UInt8], o: Int) -> Float64:
    return Float64(bitcast[DType.float32](UInt32(_u32(b, o))))


def size_text(n: Int) -> String:
    if n < 1024:
        return String(n) + " B"
    if n < 1024 * 1024:
        return String(Float64(n * 10 // 1024) / 10.0) + " KB"
    return String(Float64(n * 10 // (1024 * 1024)) / 10.0) + " MB"


struct AssetView(Movable):
    """The lines and dots of one asset, made once per artifact (the tab keeps it until the asset changes)."""
    var key: String  # path + artifact hash + settings: when it changes, the view is made again
    var lines: List[String]
    var dots: List[Float64]  # x, y, z per dot

    def __init__(out self):
        self.key = String()
        self.lines = List[String]()
        self.dots = List[Float64]()


def view_key(e: AssetEntry, settings: String) -> String:
    return e.path + "|" + e.artifact_hash + "|" + e.error + "|" + settings


def asset_view(e: AssetEntry, source: List[UInt8], settings: String) -> AssetView:
    """Lines and dots for `e`, whose source bytes are `source`. Never raises: a reader's error becomes a line."""
    var v = AssetView()
    v.key = view_key(e, settings)
    v.lines.append(asset_kind(e.path).label() + " · 來源 " + size_text(len(source)) + (" · 產物 " + size_text(len(e.artifact)) if e.status == STATUS_OK else String()))
    if e.status != STATUS_OK:
        v.lines.append("匯入失敗：" + import_reason(e.error))
        return v^
    var kind = asset_kind(e.path)
    ref a = e.artifact
    if kind == AssetKind.mesh:
        # LMSH, version, verts, tris, normals, collision verts, collision tris, welded, degenerate, duplicate, flipped, open, non-manifold
        var nv = _u32(a, 8)
        var nt = _u32(a, 12)
        var has_n = _u32(a, 16)
        var cv = _u32(a, 20)
        var ct = _u32(a, 24)
        v.lines.append("畫面 " + String(nt) + " 三角形 / " + String(nv) + " 頂點")
        v.lines.append("碰撞 " + String(ct) + " 三角形 / " + String(cv) + " 頂點")
        v.lines.append("焊接 " + String(_u32(a, 28)) + "、退化 " + String(_u32(a, 32)) + "、重複 " + String(_u32(a, 36)) + "、翻轉 " + String(_u32(a, 40)))
        v.lines.append("開放邊 " + String(_u32(a, 44)) + "、非流形邊 " + String(_u32(a, 48)))
        var at = 52 + 12 * nv * (2 if has_n != 0 else 1) + 12 * nt
        var step = max(1, cv // MAX_VIEW_DOTS)
        var i = 0
        while i < cv and at + 12 * i + 12 <= len(a):
            v.dots.append(_f32(a, at + 12 * i))
            v.dots.append(_f32(a, at + 12 * i + 4))
            v.dots.append(_f32(a, at + 12 * i + 8))
            i += step
    elif kind == AssetKind.sound:
        var p = e.path.lower()
        try:
            if p.endswith(".wav"):
                var n = _u32(a, 8)
                var head = String(unsafe_from_utf8=a[12 : 12 + n]) if 12 + n <= len(a) else String()
                v.lines.append(head)
            else:
                var info = check_mp3(a) if p.endswith(".mp3") else check_flac(a)
                var secs = Float64(info.frames) / Float64(max(info.rate, 1))
                v.lines.append(String(info.rate) + " Hz · " + String(info.channels) + " 聲道 · " + String(Float64(Int(secs * 100.0)) / 100.0) + " 秒 · 串流")
        except err:
            v.lines.append(String(err))
    elif kind == AssetKind.sim:
        try:
            if e.path.lower().endswith(".cap"):
                var ci = check_capture(a)
                v.lines.append("物理錄製 · " + String(ci.frames) + " 幀 · 關鍵幀間隔 " + String(ci.key_every))
            else:
                var pv = sim_preview(e.path, source, settings, 0)
                for l in pv.text.split("\n"):
                    if l.byte_length() > 0:
                        v.lines.append(String(l))
                var n = len(pv.pts) // 4
                var step = max(1, n // MAX_VIEW_DOTS)
                var i = 0
                while i < n:
                    v.dots.append(pv.pts[4 * i])
                    v.dots.append(pv.pts[4 * i + 1])
                    v.dots.append(pv.pts[4 * i + 2])
                    i += step
                var m = len(pv.segs) // 3
                var mstep = max(1, m // MAX_VIEW_DOTS)
                i = 0
                while i < m and len(v.dots) < 6 * MAX_VIEW_DOTS:
                    v.dots.append(pv.segs[3 * i])
                    v.dots.append(pv.segs[3 * i + 1])
                    v.dots.append(pv.segs[3 * i + 2])
                    i += mstep
        except err:
            v.lines.append("預覽：" + String(err))
    return v^


# ---- a mesh's two values

struct MeshValues(Movable):
    """What - and + change of an imported mesh, and what they have to know for it."""
    var settings: String  # its import settings, `key = value` lines
    var col: Int  # collision triangles it has now
    var tris: Int  # triangles it is drawn with
    var budget: Int  # `simplify_tris`: at most this many collision triangles; -1: no limit
    var angle: Int  # `active_angle_deg`: edges flatter than this do not catch what slides over them

    def __init__(out self, shelf: Shelf, path: String) raises:
        """Raises when `path` is not a mesh that was imported."""
        var ek = shelf.entry(path)
        var si = shelf.find(path)
        if ek < 0 or si < 0 or asset_kind(path) != AssetKind.mesh or shelf.db.entries[ek].status != STATUS_OK:
            raise Error("`" + path + "` is not an imported mesh")
        self.settings = shelf.sources[si].settings
        self.col = _u32(shelf.db.entries[ek].artifact, 24)
        self.tris = _u32(shelf.db.entries[ek].artifact, 12)
        self.budget = _setting(self.settings, "simplify_tris", -1)
        self.angle = _setting(self.settings, "active_angle_deg", DEFAULT_ANGLE)

    def line(self, path: String, budget: Int, angle: Int) -> String:
        """`asset_settings` with these two values. The other keys (weld_tol, simplify_error, set from a script) stay."""
        var out = "asset_settings " + path
        for l in self.settings.split("\n"):
            var eq = l.find("=").or_else(0)
            if eq <= 0:
                continue
            var key = String(l[byte=:eq].strip())
            if key != "simplify_tris" and key != "active_angle_deg":
                out += " " + key + "=" + String(l[byte = eq + 1 :].strip())
        if budget > 0:
            out += " simplify_tris=" + String(budget)
        if angle != DEFAULT_ANGLE:
            out += " active_angle_deg=" + String(angle)
        return out^


def _setting(settings: String, key: String, default: Int) -> Int:
    """A whole number from `key = value` lines (the ones the page itself writes), or `default`."""
    for l in settings.split("\n"):
        var eq = l.find("=").or_else(0)
        if eq > 0 and String(l[byte=:eq].strip()) == key:
            try:
                return Int(Float64(String(l[byte = eq + 1 :].strip())))
            except:
                return default
    return default


def tris_line(shelf: Shelf, path: String, way: Int) -> String:
    """The line that halves (`way` -1) or doubles (1) the collision triangles a mesh has; "" when it goes no further.
    Doubling past the triangles it is drawn with lifts the limit, and without a limit there is nothing to add."""
    try:
        var m = MeshValues(shelf, path)
        if way < 0:
            return m.line(path, max(4, m.col // 2), m.angle) if m.col > 4 else String()
        return m.line(path, -1 if m.col * 2 >= m.tris else m.col * 2, m.angle) if m.budget > 0 else String()
    except:
        return String()


def angle_line(shelf: Shelf, path: String, way: Int) -> String:
    """The line that moves the active-edge angle of a mesh by 5 degrees, held in 0 .. 180; "" at its end."""
    try:
        var m = MeshValues(shelf, path)
        if m.angle <= 0 if way < 0 else m.angle >= 180:
            return String()
        return m.line(path, m.budget, min(180, max(0, m.angle + 5 * way)))
    except:
        return String()


def defaults_line(shelf: Shelf, path: String) -> String:
    """The line that puts an asset's import settings back to the importer's own; "" when it has none."""
    var si = shelf.find(path)
    return "asset_settings " + path if si >= 0 and shelf.sources[si].settings.byte_length() > 0 else String()


# ---- the page

struct AssetPage(Movable):
    """The page of one asset. Its view is made once per artifact and settings, and so is the view's JSON: some 2,000 points."""
    var view: AssetView
    var view_json: String  # members of the page's object: `lines` and `dots`

    def __init__(out self):
        self.view = AssetView()
        self.view_json = String()

    def refresh(mut self, shelf: Shelf, path: String):
        """The view of `path` as it is now; call it before `json`. It keeps the last one while `path` is not loaded."""
        var ek = shelf.entry(path)
        var si = shelf.find(path)
        if ek < 0 or si < 0 or self.view.key == view_key(shelf.db.entries[ek], shelf.sources[si].settings):
            return
        self.view = asset_view(shelf.db.entries[ek], shelf.blobs[shelf.blob_index(shelf.sources[si].sha)].data, shelf.sources[si].settings)
        self.view_json = String('"lines":[')
        for i in range(len(self.view.lines)):
            self.view_json += ("," if i > 0 else "") + json_text(self.view.lines[i])
        self.view_json += '],"dots":' + dots_json(self.view.dots)

    def json(self, shelf: Shelf, path: String, playing: Bool) -> String:
        """Its file name, what its buttons can do (`remove`, `defaults`, and `less` and `more` of a mesh's two values: null
        where there is no such button), its settings, its lines and points. Only the first four while it is not loaded."""
        var loaded = shelf.entry(path) >= 0 and shelf.find(path) >= 0
        var out = '{"path":' + json_text(path) + ',"name":' + json_text(String(path[byte = path.rfind("/").value() + 1 if "/" in path else 0 :]))
        out += ',"loaded":' + json_bool(loaded) + ',"remove":' + json_bool(not playing)
        if not loaded:
            return out + "}"
        var tris = String("null")
        var angle = String("null")
        var mesh = False
        try:
            var m = MeshValues(shelf, path)
            mesh = True
            tris = _value(m.col, not playing and tris_line(shelf, path, -1) != "", not playing and tris_line(shelf, path, 1) != "")
            angle = _value(m.angle, not playing and angle_line(shelf, path, -1) != "", not playing and angle_line(shelf, path, 1) != "")
        except:
            pass  # not a mesh, or a failed one: it has no such values
        var said = String()
        for l in shelf.sources[shelf.find(path)].settings.split("\n"):
            if l.byte_length() > 0:
                said += ("；" if said.byte_length() > 0 else "") + l
        out += ',"tris":' + tris + ',"angle":' + angle + ',"settings":' + json_text(said)
        out += ',"defaults":' + (json_bool(not playing and defaults_line(shelf, path) != "") if mesh or said.byte_length() > 0 else String("null"))
        return out + "," + self.view_json + "}"


def _value(value: Int, less: Bool, more: Bool) -> String:
    return '{"value":' + String(value) + ',"less":' + json_bool(less) + ',"more":' + json_bool(more) + "}"


def dots_json(dots: List[Float64]) -> String:
    """`{"size":[w,h,d],"xyz":[...]}`: the box around the points, and each point as thousandths of the way along the box's
    sides. null without points; a point that is not a number is left out."""
    var lo = List[Float64](length=3, fill=1e300)
    var hi = List[Float64](length=3, fill=-1e300)
    var good = List[Int]()
    for i in range(len(dots) // 3):
        if not (abs(dots[3 * i]) < 1e30 and abs(dots[3 * i + 1]) < 1e30 and abs(dots[3 * i + 2]) < 1e30):
            continue
        good.append(i)
        for a in range(3):
            lo[a] = min(lo[a], dots[3 * i + a])
            hi[a] = max(hi[a], dots[3 * i + a])
    if len(good) == 0:
        return String("null")
    var out = '{"size":[' + String(hi[0] - lo[0]) + "," + String(hi[1] - lo[1]) + "," + String(hi[2] - lo[2]) + '],"xyz":['
    for g in range(len(good)):
        for a in range(3):
            var side = hi[a] - lo[a]
            out += ("," if g + a > 0 else "") + String(Int((dots[3 * good[g] + a] - lo[a]) / side * 1000.0 + 0.5) if side > 0 else 0)
    return out + "]}"
