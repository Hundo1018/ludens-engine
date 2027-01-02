"""The open scene's imported assets (ludens-engine #12, editor step 6a): the sources, their import settings and their
artifacts, built by the same `editor.assets.AssetDb` and importers (`editor.importers.BuiltinImporters`) as
`ludens import` and `ludens bake`, so an asset imported in the editor gets the artifact bytes the command line gives.

A source is a path in the project (`assets/crate.glb`), the SHA-256 of its bytes and its settings text (the
`<path>.import` sidecar's `key = value` lines). The bytes are kept by SHA-256 in `blobs` and stay there after an undo, so
a redo or a replayed journal line (`asset_import <path> <sha256>`, editor/builtin_assets.mojo) needs no file again. In
the page the bytes come from the file picker; natively (`ludens-core script`, `cmd`, a session) editor/asset_disk.mojo
reads `root` + path before the line runs, checks the SHA-256 and keeps the `<path>.import` sidecar in `sidecars`.

Every change rebuilds: `AssetDb.build` imports only the sources whose bytes or settings changed and drops the ones that
are gone, and `last_log` keeps what it imported. An import that fails stays in the list as failed with its reason, as
`ludens import` records it in the manifest; it does not stop the other assets."""
from editor.importer_settings import parse_settings
from editor.scene_text import scene_asset_rows
from editor.assets import AssetDb, AssetEntry, SourceFile, STATUS_OK, sha256, source_key
from editor.importer_simcache import AbcImporter, PointCacheImporter, VdbImporter
from editor.importers import (
    AtlasImporter, CaptureImporter, CharacterImporter, DataImporter, FbxImporter, FlacImporter, GlbImporter, GltfImporter, HdrImporter, Ktx2Importer, Mp3Importer, SoundImporter, TextureImporter, TilemapImporter, WavImporter, artifact_kind,
)

comptime MAX_SHELF_SOURCES = 1024  # sources one scene can import
comptime MAX_SHELF_BYTES = 1024 * 1024 * 1024  # bytes of all kept sources together (blobs, undone ones included)
comptime MAX_ASSET_PATH = 200  # bytes of a source path



enum AssetKind(Equatable, ImplicitlyCopyable, Writable):
    """What an imported asset is, by its path."""

    case mesh
    case sound
    case sim
    case other

    def code(self) -> Int:
        """Its place in the asset list, and the number the editor's `state()` prints."""
        match self:
            case .mesh:
                return 0
            case .sound:
                return 1
            case .sim:
                return 2
            case .other:
                return 3

    def label(self) -> String:
        """Its heading in the asset list."""
        match self:
            case .mesh:
                return "網格"
            case .sound:
                return "音效"
            case .sim:
                return "模擬快取"
            case .other:
                return "其他"


def asset_kind(path: String) -> AssetKind:
    """Which list an asset belongs to: `mesh` (glTF, FBX), `sound` (WAV, MP3, FLAC), `sim` (simulation caches)."""
    var k = artifact_kind(path)
    if k == "lmesh":
        return AssetKind.mesh
    if k == "lsound" or k == "mp3" or k == "flac":
        return AssetKind.sound
    if k == "cap" or k == "ldpc" or k == "vdb" or k == "abc":
        return AssetKind.sim
    return AssetKind.other


def import_extensions() -> List[String]:
    """The extensions the editor imports, without the dot: the importers `ludens import` runs."""
    var out = List[String]()
    out.append(GlbImporter.extension())
    out.append(GltfImporter.extension())
    out.append(FbxImporter.extension())
    out.append(WavImporter.extension())
    out.append(Mp3Importer.extension())
    out.append(FlacImporter.extension())
    out.append(CaptureImporter.extension())
    out.append(PointCacheImporter.extension())
    out.append(VdbImporter.extension())
    out.append(AbcImporter.extension())
    out.append(TextureImporter.extension())
    out.append(Ktx2Importer.extension())
    out.append(AtlasImporter.extension())
    out.append(TilemapImporter.extension())
    out.append(CharacterImporter.extension())
    out.append(SoundImporter.extension())
    out.append(HdrImporter.extension())
    out.append(DataImporter.extension())
    return out^


def check_asset_path(path: String, what: String) raises:
    """A source path: relative, `/`-separated, letters, digits, `_`, `-`, `.` and `/` only (a journal line splits at
    spaces), no `..`, no empty part, at most MAX_ASSET_PATH bytes, and an extension an importer takes."""
    var n = path.byte_length()
    if n == 0 or n > MAX_ASSET_PATH:
        raise Error(what + ": a path is 1 .. " + String(MAX_ASSET_PATH) + " bytes, got " + String(n))
    var b = path.as_bytes()
    for i in range(n):
        var c = b[i]
        var ok = (c >= 48 and c <= 57) or (c >= 65 and c <= 90) or (c >= 97 and c <= 122) or c == 95 or c == 45 or c == 46 or c == 47
        if not ok:
            raise Error(what + ": `" + path + "` has a character other than letters, digits, `_`, `-`, `.` and `/`")
    if b[0] == 47 or b[n - 1] == 47 or "//" in path or ".." in path:
        raise Error(what + ": `" + path + "` must be a relative path inside the project (no leading `/`, no `..`)")
    var dot = -1
    for i in range(n):
        if b[i] == 46:
            dot = i
    var ext = String(path[byte = dot + 1 :]).lower() if dot >= 0 else String()
    for e in import_extensions():
        if e == ext:
            return
    var known = String()
    for e in import_extensions():
        known += (" ." if known.byte_length() > 0 else ".") + e
    raise Error(what + ": no importer for `" + path + "` (importers: " + known + ")")


def check_sha(sha: String, what: String) raises:
    var ok = sha.byte_length() == 64
    if ok:
        for c in sha.as_bytes():
            if not ((c >= 48 and c <= 57) or (c >= 97 and c <= 102)):
                ok = False
    if not ok:
        raise Error(what + ": `" + sha + "` is not a SHA-256 (64 lower-case hex digits)")


def asset_name_of(path: String) -> String:
    """The scene name an imported source gets: its file name without the extension, letters, digits, `_` and `-` (any
    other byte becomes `_`)."""
    var b = path.as_bytes()
    var start = 0
    var stop = len(b)
    for i in range(len(b)):
        if b[i] == 47:
            start = i + 1
    for i in range(start, len(b)):
        if b[i] == 46:
            stop = i
    var out = String()
    for i in range(start, stop):
        var c = b[i]
        if (c >= 48 and c <= 57) or (c >= 65 and c <= 90) or (c >= 97 and c <= 122) or c == 95 or c == 45:
            out += chr(Int(c))
        else:
            out += "_"
    return out^ if out.byte_length() > 0 else String("asset")


@fieldwise_init
struct ShelfSource(Copyable, Movable):
    var path: String
    var sha: String  # SHA-256 of the bytes (the key of `Shelf.blobs`)
    var settings: String  # the import settings text, `key = value` lines; empty = the importer's defaults


@fieldwise_init
struct ShelfState(Copyable, Movable):
    """What an undo step restores: the scene's asset rows and the sources with their settings."""
    var asset_text: String
    var sources: List[ShelfSource]


@fieldwise_init
struct ShelfStep(Copyable, Movable):
    var before: ShelfState
    var after: ShelfState


@fieldwise_init
struct Blob(Copyable, Movable):
    var sha: String
    var data: List[UInt8]


@fieldwise_init
struct KnownKey(Copyable, Movable):
    var sha: String
    var settings: String
    var key: String


struct Shelf(Movable):
    var sources: List[ShelfSource]  # sorted by path
    var blobs: List[Blob]  # every source's bytes by SHA-256, in the order they came
    var blob_bytes: Int
    var db: AssetDb  # the artifacts, one entry per source
    var root: String  # natively: the project directory sources are read from (ends with `/`); empty in a page
    var sidecars: List[ShelfSource]  # natively: `<path>.import` texts read with the sources (sha unused)
    var past: List[ShelfStep]  # undo steps (Editor.order holds StepKind.asset for each)
    var future: List[ShelfStep]
    var last_log: List[String]  # the paths the last build imported
    var keys: List[KnownKey]  # asset keys already computed, so a rebuild hashes only new bytes or settings
    var version: Int  # goes up with every rebuild: a reader compares it instead of the entries

    def __init__(out self):
        self.sources = List[ShelfSource]()
        self.blobs = List[Blob]()
        self.blob_bytes = 0
        self.db = AssetDb()
        self.root = String()
        self.sidecars = List[ShelfSource]()
        self.past = List[ShelfStep]()
        self.future = List[ShelfStep]()
        self.last_log = List[String]()
        self.keys = List[KnownKey]()
        self.version = 0

    def find(self, path: String) -> Int:
        for i in range(len(self.sources)):
            if self.sources[i].path == path:
                return i
        return -1

    def blob_index(self, sha: String) -> Int:
        for i in range(len(self.blobs)):
            if self.blobs[i].sha == sha:
                return i
        return -1

    def put_blob(mut self, var data: List[UInt8]) raises -> String:
        """Keep `data` (once per SHA-256) and return its SHA-256."""
        var sha = sha256(data)
        if self.blob_index(sha) >= 0:
            return sha^
        if self.blob_bytes + len(data) > MAX_SHELF_BYTES:
            raise Error("the imported sources would be " + String(self.blob_bytes + len(data)) + " bytes (at most " + String(MAX_SHELF_BYTES) + ")")
        self.blob_bytes += len(data)
        self.blobs.append(Blob(sha, data^))
        return sha^

    def sidecar(self, path: String) -> String:
        for s in self.sidecars:
            if s.path == path:
                return s.settings
        return String()

    def set_sidecar(mut self, path: String, settings: String):
        for i in range(len(self.sidecars)):
            if self.sidecars[i].path == path:
                self.sidecars[i].settings = settings
                return
        self.sidecars.append(ShelfSource(path, String(), settings))

    def entry(self, path: String) -> Int:
        """The index of `path`'s artifact entry in `db.entries`, -1 when it has none."""
        return self.db.find(path)

    def state(self, asset_text: String) -> ShelfState:
        return ShelfState(asset_text, self.sources.copy())

    def set_sources(mut self, var sources: List[ShelfSource]) raises:
        self.sources = sources^
        self.rebuild()

    def rebuild(mut self) raises:
        """Build every source with the importers `ludens import` runs; only what changed is imported again."""
        self.version += 1
        var srcs = List[SourceFile]()
        var keys = List[String]()
        for i in range(len(self.sources)):
            var s = self.sources[i].copy()
            var b = self.blob_index(s.sha)
            if b < 0:
                raise Error("assets: the bytes of `" + s.path + "` are not loaded")
            keys.append(self._key(b, s.settings))
            srcs.append(SourceFile(s.path, self.blobs[b].data.copy(), s.settings, List[String]()))
        self.last_log = self.db.build[
            GlbImporter, GltfImporter, FbxImporter, WavImporter, Mp3Importer, FlacImporter, CaptureImporter, PointCacheImporter, VdbImporter, AbcImporter, TextureImporter, Ktx2Importer, AtlasImporter, TilemapImporter, CharacterImporter, SoundImporter, HdrImporter, DataImporter
        ](srcs^, False, keys)

    def _key(mut self, b: Int, settings: String) -> String:
        for k in self.keys:
            if k.sha == self.blobs[b].sha and k.settings == settings:
                return k.key
        var key = source_key(self.blobs[b].data, settings)
        self.keys.append(KnownKey(self.blobs[b].sha, settings, key))
        return key^


# ---- helpers of the asset commands (editor/builtin_assets.mojo through Editor.asset_* in editor/state.mojo)

def asset_rows_without(text: String, path: String) raises -> String:
    var out = String()
    for r in scene_asset_rows(text):
        if r.text != path:
            out += r.path + " = " + r.text + "\n"
    return out^


def asset_free_name(text: String, path: String) raises -> String:
    """`asset.<name>` for `path`: its file name, with `-2`, `-3`, ... when another path has that name."""
    var base = asset_name_of(path)
    var rows = scene_asset_rows(text)
    var n = 1
    while True:
        var name = base if n == 1 else base + "-" + String(n)
        var taken = False
        for r in rows:
            if r.path == "asset." + name:
                taken = True
        if not taken:
            return name^
        n += 1


def asset_settings_text(args: List[String], what: String) raises -> String:
    """`key=value` words as settings lines; the importer checks the keys and values when it runs."""
    var out = String()
    for i in range(1, len(args)):
        var eq = args[i].find("=").or_else(0)
        if eq <= 0 or eq == args[i].byte_length() - 1:
            raise Error(what + ": `" + args[i] + "` is not key=value")
        out += String(args[i][byte=:eq]) + " = " + String(args[i][byte = eq + 1 :]) + "\n"
    _ = parse_settings(out)  # a key given twice is refused here
    return out^


def asset_settings_failure(shelf: Shelf, path: String) -> String:
    """The importer's reason when it refused `path`'s settings (an error that names a settings line), else empty."""
    var k = shelf.entry(path)
    if k < 0 or shelf.db.entries[k].status == STATUS_OK:
        return String()
    var err = shelf.db.entries[k].error
    return err if "settings line" in err else String()
