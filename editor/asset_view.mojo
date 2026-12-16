"""What the 素材 tab shows of one imported asset (ludens-engine #12, editor step 6a): text lines and points to draw.

The lines say what `ludens bake` and `ludens preview` print, read from the same bytes: a mesh's draw and collision
triangle counts and its bake report (the `.lmesh` header, editor/importers.mojo `lmesh_from`), a sound's rate, length and
peak (the `.lsound` header, or the MP3 / FLAC stream info), a simulation cache's summary (`sim_preview`, the code behind
`ludens preview`). The points are the mesh's collision vertices or the cache's frame-0 points, at most MAX_VIEW_DOTS of
them, for a top and a front view drawn as dots (the HUD has no images made at run time)."""
from editor.assets import AssetEntry, STATUS_OK
from editor.importer_simcache import sim_preview
from editor.importers import check_capture, check_flac, check_mp3
from editor.shelf import KIND_MESH, KIND_SIM, KIND_SOUND, asset_kind, asset_kind_label
from std.memory import bitcast

comptime MAX_VIEW_DOTS = 1200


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
    v.lines.append(asset_kind_label(e.path) + " · 來源 " + size_text(len(source)) + (" · 產物 " + size_text(len(e.artifact)) if e.status == STATUS_OK else String()))
    if e.status != STATUS_OK:
        v.lines.append("匯入失敗：" + e.error)
        return v^
    var kind = asset_kind(e.path)
    ref a = e.artifact
    if kind == KIND_MESH:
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
    elif kind == KIND_SOUND:
        var p = e.path.lower()
        try:
            if p.endswith(".wav"):
                var n = _u32(a, 8)
                var head = String(unsafe_from_utf8=a[12 : 12 + n]) if 12 + n <= len(a) else String()
                v.lines.append(head)
            else:
                var info = check_mp3(a) if p.endswith(".mp3") else check_flac(a)
                var secs = Float64(info.frames) / Float64(max(info.rate, 1))
                v.lines.append(String(info.rate) + " Hz · " + String(info.channels) + " 聲道 · " + String(Float64(Int(secs * 100.0)) / 100.0) + " 秒 · 原檔照存，播放時串流")
        except err:
            v.lines.append(String(err))
    elif kind == KIND_SIM:
        try:
            if e.path.lower().endswith(".cap"):
                var ci = check_capture(a)
                v.lines.append("物理錄製：" + String(ci.frames) + " 幀，每 " + String(ci.key_every) + " 幀一個關鍵幀")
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
