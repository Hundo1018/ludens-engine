"""The native entry of the editor core (`ludens-core`), the process `scripts/ludens.py` drives (ludens-engine #11).

    ludens-core demo   <out.scene>
    ludens-core hash   <scene>
    ludens-core list   <scene>
    ludens-core check  <scene>
    ludens-core run    <scene> <ticks> [-o <out>]
    ludens-core cmd    <scene> [-o <out>] -- <command> <args...>
    ludens-core script <scene> <file> [-o <out>]
    ludens-core gui-move <scene> <handle> <x> <y> <z> [-o <out>]
    ludens-core commands                  (the command names `cmd` and `script` accept, one per line)
    ludens-core registry                  (`<point> <name> <package>` for every registered command and graph type)
    ludens-core tables <schema> <table> [<schema> <table> ...]     validate data tables (#119); every error on stderr
    ludens-core gltf-expand <in.glb|in.fbx> <out.glb>              a Draco / meshopt compressed .glb (#312) or an .fbx (#153) as a plain .glb
    ludens-core tune   <schema> <table> <entry>.<field> <value> [...]   edit rows of a table in place, checked by the schema
    ludens-core import <out-dir> <root> <file> [...]   import asset files (paths relative to root) into out-dir (#12)
    ludens-core importers                 (the file extensions `import` accepts, one per line)
    ludens-core preview <file> [<out.png>] [<frame>]   a simulation cache (.ldpc, .vdb, .abc): summary and a picture (#12)
    ludens-core assets <scene>            (the scene's `asset.<name> = <path>` rows as `<name> <path>`)
    ludens-core session <scene> <file>    run a file of session lines below in one process; an error names its line
    ludens-core serve  <scene> [<port>]   hold the scene and answer session lines from a TCP peer (127.0.0.1; port 0 or
                                          none: the OS picks one, printed as `listening <port>`)

A session (ludens-engine #13, #14) keeps one world between lines: `tick <n>`, `hash`, `cmd <name> <args...>`,
`undo`, `redo`, `cvar <name> <value>`, `cvars`, `reload <scene file>`, `save <file>`, `log`, `quit`. `cvar` checks
the type and range at once and applies the change at the next tick boundary; `reload` swaps the scene at the current
tick and keeps the old world when the new file does not load. Every line gets one reply line; a failed line replies
`error: <message>` and changes nothing. `serve` answers the same lines over a TcpTransport (platform/transport_tcp.mojo,
messages framed by a u32 length), one peer at a time, so `ludens attach` drives a running core exactly as `session`
does locally.

A scene file is the flat text form of `embed.scene_io`, with this repo's rows for the event sheet, the curve and the
node graph (`editor/scene_text.mojo`). `check` also validates the graph against its registered type (#20) and fails
naming each bad node; `save` prints the same problems as warnings and still writes, so a graph can be built one
command at a time. Commands and scripts edit in place unless `-o` names
another file; nothing is written when a command fails. `gui-move` goes through the GUI entry of the command
layer and `cmd` through the CLI entry, so a test can compare the two across processes.

Exit code: 0 ok, 1 error (message on stderr)."""
from std.sys import argv, exit, stderr
from editor.importer_fbx import read_fbx
from editor.importer_gltf import read_glb, write_glb
from editor.command import Standard, StandardGraphs
from editor.checks import Severity, SceneIssue, error_count, scene_issues, table_views
from editor.graph import graph_from_text, graph_to_text
from game.eventsheet import Sheet
from game.dialogue_text import parse as parse_dialogue
from gameplay.flow import Flags
from game.table import Table, check_refs, schema_from_text, table_from_text, table_load
from game.tuning import Tuner
from editor.state import Editor
from editor.demo_scene import demo
from editor.asset_disk import load_source, load_table_files
from editor.tables import tables_from_text
from editor.journal import run_line
from editor.scene_file import scene_text_of
from editor.entry import cli_run_in, gui_move_body_in
from editor.scene_text import (
    DIALOGUE_PREFIX, GRAPH_PREFIX, curve_from_text, curve_to_rows, lines_to_rows, numbered_rows, rows_to_lines,
    scene_asset_rows, scene_asset_text, scene_rows_from_text, scene_rows_to_text, scene_sheet_from_text, scene_sheet_rows, sheet_to_rows,
)
from embed.scene_io import export_scene, import_scene, scene_from_fields, scene_to_fields
from embed.world import EmbedWorld, pack_body
from geometry.quat import Quat
from geometry.vec import Real, Vec3
from physics.capture import CaptureReader, verify
from editor.assets import AssetDb, AssetEntry, SourceFile, STATUS_OK
from editor.importers import AtlasImporter, BuiltinImporters, CaptureImporter, CharacterImporter, DataImporter, FbxImporter, FlacImporter, GlbImporter, GltfImporter, HdrImporter, Ktx2Importer, Mp3Importer, SoundImporter, TextureImporter, TilemapImporter, WavImporter, artifact_kind
from editor.importer_simcache import AbcImporter, PointCacheImporter, VdbImporter, sim_preview
from platform.png import encode_png
from editor.cvar import CVarKind, CVarSet
from editor.materials import materials_from_text
from editor.names import names_from_text
from editor.reload import reload_scene
from platform.transport import NET_CLOSED, poll_bytes, send_bytes
from platform.transport_tcp import TcpListener, TcpTransport
from std.ffi import external_call



def hex16(v: UInt64) -> String:
    var digits = String("0123456789abcdef")
    var out = String()
    for i in range(16):
        var shift = UInt64(60 - 4 * i)
        var d = Int((v >> shift) & 15)
        out += String(digits[byte=d : d + 1])
    return out^


def read_file(path: String) raises -> String:
    with open(path, "r") as f:
        return f.read()


def read_bytes(path: String) raises -> List[UInt8]:
    with open(path, "r") as f:
        return f.read_bytes()


def write_bytes(path: String, data: List[UInt8]) raises:
    with open(path, "w") as f:
        f.write_bytes(data)


def write_file(path: String, text: String) raises:
    with open(path, "w") as f:
        f.write(text)


def load(path: String) raises -> Editor:
    var text = String()
    try:
        text = read_file(path)
    except e:
        raise Error("cannot read `" + path + "`: " + String(e))
    try:
        var doc = scene_from_fields(scene_rows_from_text(text))
        var w = EmbedWorld(doc.dt, doc.gravity)
        import_scene(w, doc)
        var ed = Editor(w^)
        ed.sheet_text = scene_sheet_from_text(text)
        ed.dialogue_text = rows_to_lines(numbered_rows(text, DIALOGUE_PREFIX))
        ed.asset_text = scene_asset_text(text)
        ed.names_put(names_from_text(text, ed.world.bodies()))
        ed.materials = materials_from_text(text, ed.world.bodies())
        var dir = scene_dir(path)
        ed.shelf.root = dir if dir.byte_length() > 0 else String("./")  # `asset_import` reads sources from here
        ed.tables = tables_from_text(text)
        load_table_files(ed)  # the files the `table.` rows name, when their bytes still match
        ed.curve = curve_from_text(text)
        var graph_rows = numbered_rows(text, GRAPH_PREFIX)
        if len(graph_rows) > 0:
            try:
                ed.graph = graph_from_text(rows_to_lines(graph_rows))
            except e:
                raise Error("graph rows: " + String(e))
        if ed.sheet_text.byte_length() > 0:
            try:
                ed.sheet_sound()  # a scene with a broken sheet does not load
            except e:
                raise Error(sheet_error(String(e), text))
        if ed.dialogue_text.byte_length() > 0:
            try:  # a scene with a broken dialogue does not load either
                var flags = Flags()
                _ = parse_dialogue(ed.dialogue_text, "dlg", flags)
            except e:
                raise Error("dialogue rows: " + String(e))
        return ed^
    except e:
        raise Error(path + ": " + String(e))


def scene_sheet(ed: Editor) raises -> Sheet:
    """The scene's event sheet, ready to step: `@<i>` replaced by the handle of the scene's i-th body, `$<table>.<entry>.<field>` by the
    number in that cell."""
    return Sheet.parse(ed.sheet_ready())


def sheet_error(msg: String, scene_text: String) raises -> String:
    """A sheet error says `line K` of the sheet; name the scene row that line came from."""
    guard case .some(at) = msg.find("line ") else:
        return "event sheet: " + msg
    var k = 0
    var i = at + 5
    var bytes = msg.as_bytes()
    while i < len(bytes) and bytes[i] >= 48 and bytes[i] <= 57:
        k = k * 10 + Int(bytes[i]) - 48
        i += 1
    var rows = scene_sheet_rows(scene_text)
    if k < 1 or k > len(rows):
        return "event sheet: " + msg
    return "event sheet, row `" + rows[k - 1].path + "`: " + msg


def scene_dir(path: String) -> String:
    var cut = -1
    var bytes = path.as_bytes()
    for i in range(len(bytes)):
        if bytes[i] == 47:
            cut = i
    return String(path[byte = : cut + 1]) if cut >= 0 else String()


def run_scene(mut ed: Editor, path: String, n: Int) raises -> String:
    """Run n ticks. A scene with an event sheet steps it before each physics tick, and a `scene <name>` action loads
    `<name>.scene` from the same directory in place of the current scene (its sheet starts fresh). Returns the path of
    the scene that is loaded at the end."""
    var here = path.copy()
    if ed.sheet_text.byte_length() == 0:
        run_ticks(ed, n)
        return here^
    var sheet = scene_sheet(ed)
    var changes = 0
    var sounds = 0
    for t in range(n):
        if ed.sheet_text.byte_length() > 0:
            sheet.step(ed.world)
        for _ in range(ed.world.ticks_due(ed.world.dt)):
            ed.world.physics_tick()
        sounds += len(sheet.take_sounds())
        var next = sheet.take_scene()
        if next.byte_length() > 0:
            here = scene_dir(here) + next + ".scene"
            ed = load(here)
            sheet = scene_sheet(ed) if ed.sheet_text.byte_length() > 0 else Sheet()
            changes += 1
            print("scene", next, "after tick", t)
    print("sheet scene-changes", changes, "sounds", sounds)
    return here^


def save(ed: Editor, path: String) raises:
    if len(ed.graph.nodes) > 0 or ed.graph.type_name.byte_length() > 0:
        for msg in StandardGraphs.problems(ed.graph):
            print("warning: graph:", msg, file=stderr)
    write_file(path, scene_text_of(ed))


def run_ticks(mut ed: Editor, n: Int) raises:
    for _ in range(n):
        for _ in range(ed.world.ticks_due(ed.world.dt)):
            ed.world.physics_tick()


def out_path(args: List[String], stop: Int, default: String) -> String:
    """The file after `-o` among args[:stop], else `default`."""
    for i in range(stop - 1):
        if args[i] == "-o":
            return args[i + 1]
    return default


def words(line: String) -> List[String]:
    var out = List[String]()
    var parts = line.split()
    for i in range(len(parts)):
        out.append(String(parts[i]))
    return out^


def report(ed: Editor):
    print("hash", hex16(ed.world.hash()), "bodies", len(ed.world.bodies()))


def real_arg(text: String, what: String) raises -> Float64:
    try:
        return Float64(text)
    except:
        raise Error(what + " must be a number, got `" + text + "`")


comptime ASSET_MANIFEST = "assets.manifest"


def import_assets(args: List[String]) raises:
    """`import <out-dir> <root> <file>...`: the asset database (editor.assets) over the given sources with the built-in
    importers. out-dir holds `assets.manifest` (path, key, artifact hash per line) and one `<artifact hash>.<kind>` file
    per artifact; a source whose key is in the manifest and whose artifact file is there is not imported again. Prints
    one line per imported or failed asset; exit 1 when any import failed (the manifest is written either way)."""
    if len(args) < 3:
        raise Error("usage: import <out-dir> <root> <file> [<file> ...]")
    BuiltinImporters.check()
    var out_dir = args[1]
    var root = args[2]
    var db = AssetDb()
    var old_text = String()
    try:
        old_text = read_file(out_dir + "/" + ASSET_MANIFEST)
    except:
        pass
    for line in old_text.split("\n"):
        var w = words(String(line))
        if len(w) != 3 or w[2] == "FAILED":
            continue
        try:
            var art = read_bytes(out_dir + "/" + w[2] + "." + artifact_kind(w[0]))
            db.entries.append(AssetEntry(w[0], w[1], w[2], art^, STATUS_OK, String(), List[String](), String()))
        except:
            pass  # the artifact file is gone: import it again
    var sources = List[SourceFile]()
    for i in range(3, len(args)):
        var data = List[UInt8]()
        try:
            data = read_bytes(root + "/" + args[i])
        except e:
            raise Error("cannot read `" + root + "/" + args[i] + "`: " + String(e))
        var settings = String()  # `<source>.import` beside the source: its import settings (editor.importers)
        try:
            settings = read_file(root + "/" + args[i] + ".import")
        except:
            pass
        sources.append(SourceFile(args[i], data^, settings^, List[String]()))
    var log = db.build[
        GlbImporter, GltfImporter, FbxImporter, WavImporter, Mp3Importer, FlacImporter, CaptureImporter, PointCacheImporter, VdbImporter, AbcImporter, TextureImporter, Ktx2Importer, AtlasImporter, TilemapImporter, CharacterImporter, SoundImporter, HdrImporter, DataImporter
    ](sources^)
    var failed = 0
    for path in log:
        var k = db.find(path)
        ref e = db.entries[k]
        if e.status == STATUS_OK:
            var name = e.artifact_hash + "." + artifact_kind(e.path)
            write_bytes(out_dir + "/" + name, e.artifact)
            print("imported", e.path, "->", name, len(e.artifact), "bytes")
        else:
            print("failed", e.path + ":", e.error, file=stderr)
            failed += 1
    write_file(out_dir + "/" + ASSET_MANIFEST, db.manifest())
    print("import:", len(db.entries), "assets,", len(log) - failed, "imported,", len(db.entries) - len(log), "unchanged,", failed, "failed")
    if failed > 0:
        raise Error(String(failed) + " asset(s) failed to import")


struct Session(Movable):
    """One world kept between session lines (`session`, `serve`). The tick loop is `run_scene`'s, with the sheet kept
    across lines, and queued cvars applied at the start of a tick."""

    var ed: Editor
    var path: String
    var sheet: Sheet
    var cvars: CVarSet
    var iters: Int
    var substeps: Int

    def __init__(out self, path: String) raises:
        self.ed = load(path)
        self.path = path
        self.sheet = scene_sheet(self.ed) if self.ed.sheet_text.byte_length() > 0 else Sheet()
        self.cvars = CVarSet()
        self.iters = 0
        self.substeps = 0
        self._settings(read_file(path))

    def _settings(mut self, text: String) raises:
        """The solver settings and gravity of the scene just loaded, so `cvars` reports them and `apply` keeps them."""
        var doc = scene_from_fields(scene_rows_from_text(text))
        self.iters = doc.iters
        self.substeps = doc.substeps
        self.cvars.vars[self.cvars.find("physics.iterations")].value = Float64(doc.iters)
        self.cvars.vars[self.cvars.find("physics.substeps")].value = Float64(doc.substeps)
        self.cvars.vars[self.cvars.find("physics.gravity_y")].value = Float64(doc.gravity[1])

    def tick(mut self, n: Int) raises:
        for _ in range(n):
            if self.cvars.pending() > 0:
                self.cvars.apply(self.ed.world, self.iters, self.substeps)
            if self.ed.sheet_text.byte_length() > 0:
                self.sheet.step(self.ed.world)
            for _ in range(self.ed.world.ticks_due(self.ed.world.dt)):
                self.ed.world.physics_tick()
            _ = self.sheet.take_sounds()
            var next = self.sheet.take_scene()
            if next.byte_length() > 0:
                self.path = scene_dir(self.path) + next + ".scene"
                self.ed = load(self.path)
                self.sheet = scene_sheet(self.ed) if self.ed.sheet_text.byte_length() > 0 else Sheet()
                self._settings(read_file(self.path))

    def status(self) -> String:
        return "hash " + hex16(self.ed.world.hash()) + " bodies " + String(len(self.ed.world.bodies())) + " tick " + String(self.ed.world.tick)

    def line(mut self, text: String) raises -> String:
        """Run one session line and return its reply; raises on a bad line (the world is left as it was)."""
        var w = words(text)
        if len(w) == 0:
            raise Error("empty line")
        var op = w[0]
        if op == "tick":
            if len(w) != 2:
                raise Error("usage: tick <n>")
            var n = Int(real_arg(w[1], "ticks"))
            if n < 0:
                raise Error("ticks must be >= 0")
            self.tick(n)
            return self.status()
        elif op == "hash":
            return self.status()
        elif op == "cmd":
            if len(w) < 2:
                raise Error("usage: cmd <name> <args...>")
            var argv_ = List[String]()
            for i in range(1, len(w)):
                argv_.append(w[i])
            load_source(self.ed, argv_)
            cli_run_in[Standard](self.ed, argv_)
            return self.status()
        elif op == "undo":
            if not self.ed.undo():
                raise Error("nothing to undo")
            return self.status()
        elif op == "redo":
            if not self.ed.redo():
                raise Error("nothing to redo")
            return self.status()
        elif op == "cvar":
            if len(w) != 3:
                raise Error("usage: cvar <name> <value>")
            self.cvars.set(w[1], w[2])
            return "queued " + w[1] + " " + w[2] + " for tick " + String(self.ed.world.tick)
        elif op == "cvars":
            var out = String()
            for i in range(len(self.cvars.vars)):
                if i > 0:
                    out += " "
                ref v = self.cvars.vars[i]
                out += v.name + "=" + (String(Int(v.value)) if v.kind == CVarKind.whole else String(v.value))
            return out^
        elif op == "reload":
            if len(w) != 2:
                raise Error("usage: reload <scene file>")
            var text = read_file(w[1])
            reload_scene(self.ed, text)
            self.ed.sheet_text = scene_sheet_from_text(text)
            self.ed.dialogue_text = rows_to_lines(numbered_rows(text, DIALOGUE_PREFIX))
            self.ed.asset_text = scene_asset_text(text)
            self.ed.names_put(names_from_text(text, self.ed.world.bodies()))
            self.ed.materials = materials_from_text(text, self.ed.world.bodies())
            self.ed.tables = tables_from_text(text)
            load_table_files(self.ed)
            self.sheet = scene_sheet(self.ed) if self.ed.sheet_text.byte_length() > 0 else Sheet()
            self.path = w[1]
            self._settings(text)
            return "reloaded " + self.status()
        elif op == "save":
            if len(w) != 2:
                raise Error("usage: save <file>")
            save(self.ed, w[1])
            return "saved " + w[1]
        elif op == "log":
            var out = String()
            for i in range(len(self.ed.messages)):
                if i > 0:
                    out += " | "
                out += self.ed.messages[i]
            return out^
        raise Error("unknown session line `" + op + "` (tick, hash, cmd, undo, redo, cvar, cvars, reload, save, log, quit)")


def reply_of(mut s: Session, text: String) -> String:
    try:
        return s.line(text)
    except e:
        s.ed.messages.append("error: " + String(e))
        return "error: " + String(e)


def text_of(buf: List[UInt8], n: Int) -> String:
    var out = List[UInt8](capacity=n)
    for i in range(n):
        out.append(buf[i])
    return String(unsafe_from_utf8=out)


def serve(mut s: Session, port: Int) raises:
    """Answer session lines from one TCP peer at a time until a peer sends `quit`."""
    var server = TcpListener.listen("127.0.0.1", port)
    print("listening", server.local_port(), flush=True)
    var buf = List[UInt8](length=65536, fill=0)
    while True:
        var peer = server.accept()
        if not peer:
            _ = external_call["usleep", Int32](UInt32(1000))
            continue
        var t = peer.take()
        while True:
            var n = poll_bytes(t, buf)
            if n == NET_CLOSED:
                break
            if n <= 0:
                _ = external_call["usleep", Int32](UInt32(500))
                continue
            var line = String(text_of(buf, n).strip())
            if line == "quit":
                _ = send_bytes(t, List[UInt8](String("bye").as_bytes()))
                t.close()
                return
            var reply = reply_of(s, line)
            _ = send_bytes(t, List[UInt8](reply.as_bytes()))


def run_command(args: List[String]) raises:
    var sub = args[0]
    if sub == "demo":
        if len(args) != 2:
            raise Error("usage: demo <out.scene>")
        var ed = demo()
        save(ed, args[1])
        report(ed)
    elif sub == "hash" or sub == "check":
        if len(args) != 2:
            raise Error("usage: " + sub + " <scene>")
        var ed = load(args[1])
        if sub == "check":
            # the editor's 問題 page lists the same (editor/checks.mojo): graph, event sheet, dialogue, tables, assets
            var all = scene_issues(ed, table_views(ed))
            var issues = List[SceneIssue]()
            for s in all:
                if s.go.page() != "asset":  # `ludens check` checks the asset files on disk itself (scripts/asset_pack.py)
                    issues.append(s.copy())
            for s in issues:
                print(args[1] + ": " + ("error: " if s.severity == Severity.error else "warning: ") + s.text + (" (" + s.why + ")" if s.why.byte_length() > 0 else String()), file=stderr)
            var errs = error_count(issues)
            if errs > 0:
                raise Error(String(errs) + " problem(s) in the scene")
        report(ed)
    elif sub == "list":
        if len(args) != 2:
            raise Error("usage: list <scene>")
        var ed = load(args[1])
        var hs = ed.world.bodies()
        for i in range(len(hs)):
            var st = ed.world.state(hs[i])
            print(i, hs[i], Float64(st.pos[0]), Float64(st.pos[1]), Float64(st.pos[2]))
    elif sub == "run":
        if len(args) < 3:
            raise Error("usage: run <scene> <ticks> [-o <out>]")
        var ed = load(args[1])
        var n = Int(real_arg(args[2], "ticks"))
        if n < 0:
            raise Error("ticks must be >= 0")
        _ = run_scene(ed, args[1], n)
        report(ed)
        var o = out_path(args, len(args), String())
        if o.byte_length() > 0:
            save(ed, o)
    elif sub == "trace":
        if len(args) != 4:
            raise Error("usage: trace <scene> <ticks> <out.json>")
        var ed = load(args[1])
        var n = Int(real_arg(args[2], "ticks"))
        if n < 0:
            raise Error("ticks must be >= 0")
        run_ticks(ed, n)
        report(ed)
        write_file(args[3], ed.world.scene.trace.to_chrome_json())
    elif sub == "overlay":
        if len(args) != 4:
            raise Error("usage: overlay <scene> <ticks> <out.json>")
        var ed = load(args[1])
        var n = Int(real_arg(args[2], "ticks"))
        if n < 0:
            raise Error("ticks must be >= 0")
        # the physics overlay: one arrow per contact point per step, read and aged once per frame
        var total = 0
        var last = String("[")
        for _ in range(n):
            for _ in range(ed.world.ticks_due(ed.world.dt)):
                ed.world.physics_tick()
            total += ed.world.scene.draw.count()
            var items = String("[")
            var first = True
            for ref c in ed.world.scene.draw.commands:
                if not first:
                    items += ","
                first = False
                items += (
                    "{\"kind\":" + String(c.kind)
                    + ",\"p0\":[" + String(Float64(c.p0[0])) + "," + String(Float64(c.p0[1])) + "," + String(Float64(c.p0[2])) + "]"
                    + ",\"p1\":[" + String(Float64(c.p1[0])) + "," + String(Float64(c.p1[1])) + "," + String(Float64(c.p1[2])) + "]"
                    + ",\"color\":[" + String(Float64(c.color[0])) + "," + String(Float64(c.color[1])) + "," + String(Float64(c.color[2])) + "," + String(Float64(c.color[3])) + "]}"
                )
            last = items + "]"
            ed.world.scene.draw.tick()
        report(ed)
        print("overlay commands:", total)
        write_file(args[3], last)
    elif sub == "sheet":
        # validate an event sheet file: every error names the line and the event (ludens check)
        if len(args) != 2:
            raise Error("usage: sheet <file>")
        var sh = Sheet.parse(read_file(args[1]))
        print("sheet ok:", len(sh.events), "events")
    elif sub == "gltf-expand":
        # a compressed .glb (#312) or an .fbx (#153) as a plain .glb, for scripts/assets/convert_glb.py and validate.py
        if len(args) != 3:
            raise Error("usage: gltf-expand <in.glb|in.fbx> <out.glb>")
        var source = read_bytes(args[1])
        write_bytes(args[2], write_glb(read_fbx(source) if args[1].lower().endswith(".fbx") else read_glb(source)))
    elif sub == "tables":
        # data tables (#119): every error names the file, the line and the column
        if len(args) < 3 or len(args) % 2 != 1:
            raise Error("usage: tables <schema> <table> [<schema> <table> ...]")
        var errors = List[String]()
        var tables = List[Table]()
        for i in range(1, len(args), 2):
            var sch = schema_from_text(read_file(args[i]), args[i], errors)
            var path_parts = args[i + 1].split("/")
            var stem = String(String(path_parts[len(path_parts) - 1]).split(".")[0])
            if sch.table != stem and sch.table.byte_length() > 0:
                errors.append(args[i] + ": the schema is for table `" + sch.table + "`, but it sits beside `" + args[i + 1] + "` (the file name is the table name)")
            tables.append(table_from_text(sch^, read_file(args[i + 1]), args[i + 1], errors))
        check_refs(tables, errors)
        if len(errors) > 0:
            for e in errors:
                print(e, file=stderr)
            raise Error(String(len(errors)) + " error(s) in " + String(len(tables)) + " table(s)")
        var entries = 0
        for t in tables:
            entries += len(t.entries)
        print("tables ok:", len(tables), "tables,", entries, "entries")
    elif sub == "tune":
        if len(args) < 5 or len(args) % 2 != 1:
            raise Error("usage: tune <schema> <table> <entry>.<field> <value> [<entry>.<field> <value> ...]")
        var text = read_file(args[2])
        var tuner = Tuner(table_load(read_file(args[1]), args[1], text, args[2]), text)
        for i in range(3, len(args), 2):
            var dot = args[i].find(".").or_else(0)
            if dot < 1:
                raise Error("`" + args[i] + "` is not <entry>.<field>")
            tuner.set(String(args[i][byte=:dot]), String(args[i][byte = dot + 1 :]), args[i + 1])
        var n = tuner.apply()
        write_file(args[2], tuner.export_text())
        print("tuned", n, "value(s) in", args[2])
    elif sub == "capture":
        if len(args) != 4:
            raise Error("usage: capture <scene> <ticks> <out.cap>")
        var ed = load(args[1])
        var n = Int(real_arg(args[2], "ticks"))
        if n < 1:
            raise Error("ticks must be >= 1")
        ed.world.capture_begin(30)
        run_ticks(ed, n)
        ed.world.capture_end()
        write_bytes(args[3], ed.world.capture.to_bytes())
        print("captured", ed.world.capture.frame_count(), "frames")
        report(ed)
    elif sub == "replay":
        if len(args) != 3:
            raise Error("usage: replay <scene> <capture>")
        var ed = load(args[1])
        var rd = CaptureReader(read_bytes(args[2]))
        var first_bad = verify(rd, 0, rd.frame_count(), Real(ed.world.dt), ed.world.gravity, ed.world.cfg)
        if first_bad >= 0:
            print("mismatch at frame", first_bad, "of", rd.frame_count())
            exit(1)
        print("verified", rd.frame_count(), "frames")
    elif sub == "import":
        import_assets(args)
    elif sub == "assets":
        # the scene's asset rows, `<name> <path>` per line (ludens pack, ludens check)
        if len(args) != 2:
            raise Error("usage: assets <scene>")
        for r in scene_asset_rows(read_file(args[1])):
            print(String(r.path[byte = 6 :]), r.text)
    elif sub == "preview":
        # a simulation cache's summary and a picture of one frame (editor.importer_simcache.sim_preview)
        if len(args) < 2 or len(args) > 4:
            raise Error("usage: preview <file> [<out.png>] [<frame>]")
        var settings = String()
        try:
            settings = read_file(args[1] + ".import")
        except:
            pass
        var frame = 0
        if len(args) == 4:
            frame = Int(real_arg(args[3], "frame"))
        var pv = sim_preview(args[1], read_bytes(args[1]), settings, frame)
        print(pv.text, end="")
        if len(args) >= 3:
            write_bytes(args[2], encode_png(pv.rgba, pv.width, pv.height, 4 * pv.width))
            print("wrote", args[2], String(pv.width) + "x" + String(pv.height))
    elif sub == "importers":
        BuiltinImporters.check()
        for e in BuiltinImporters.extensions():
            print(e)
    elif sub == "commands":
        Standard.check()
        for n in Standard.names():
            print(n)
    elif sub == "registry":
        Standard.check()
        StandardGraphs.check()
        var names = Standard.names()
        var sources = Standard.sources()
        for i in range(len(names)):
            print("command", names[i], sources[i])
        var gnames = StandardGraphs.names()
        var gsources = StandardGraphs.sources()
        for i in range(len(gnames)):
            print("graph_type", gnames[i], gsources[i])
    elif sub == "cmd":
        var dash = -1
        for i in range(len(args)):
            if args[i] == "--":
                dash = i
        if len(args) < 3 or dash < 2 or dash + 1 >= len(args):
            raise Error("usage: cmd <scene> [-o <out>] -- <command> <args...>")
        var ed = load(args[1])
        var argv_ = List[String]()
        for i in range(dash + 1, len(args)):
            argv_.append(args[i])
        load_source(ed, argv_)
        cli_run_in[Standard](ed, argv_)
        report(ed)
        save(ed, out_path(args, dash, args[1]))
    elif sub == "script":
        if len(args) < 3:
            raise Error("usage: script <scene> <file> [-o <out>]")
        var ed = load(args[1])
        var lines = read_file(args[2]).split("\n")
        for i in range(len(lines)):
            var line = String(lines[i].strip())
            if line.byte_length() == 0 or line.startswith("#"):
                continue
            try:
                var w = words(line)
                load_source(ed, w)  # `asset_import`: the source from disk (editor/asset_disk.mojo)
                run_line[Standard](ed, line)  # the line the editor module's journal holds (editor/journal.mojo)
            except e:
                raise Error(args[2] + ":" + String(i + 1) + ": " + String(e))
        report(ed)
        save(ed, out_path(args, len(args), args[1]))
    elif sub == "session":
        if len(args) != 3:
            raise Error("usage: session <scene> <file>")
        var s = Session(args[1])
        var lines = read_file(args[2]).split("\n")
        for i in range(len(lines)):
            var line = String(lines[i].strip())
            if line.byte_length() == 0 or line.startswith("#"):
                continue
            if line == "quit":
                break
            try:
                print(s.line(line))
            except e:
                raise Error(args[2] + ":" + String(i + 1) + ": " + String(e))
    elif sub == "serve":
        if len(args) < 2 or len(args) > 3:
            raise Error("usage: serve <scene> [<port>]")
        var s = Session(args[1])
        var port = Int(real_arg(args[2], "port")) if len(args) == 3 else 0
        if port < 0 or port > 65535:
            raise Error("port must be 0..65535")
        serve(s, port)
    elif sub == "gui-move":
        if len(args) < 6:
            raise Error("usage: gui-move <scene> <handle> <x> <y> <z> [-o <out>]")
        var ed = load(args[1])
        var h = Int64(Int(real_arg(args[2], "handle")))
        var p = Vec3(Real(real_arg(args[3], "x")), Real(real_arg(args[4], "y")), Real(real_arg(args[5], "z")), 0.0)
        gui_move_body_in[Standard](ed, h, p)
        report(ed)
        save(ed, out_path(args, len(args), args[1]))
    else:
        raise Error("unknown subcommand `" + sub + "` (demo, hash, list, check, run, trace, overlay, sheet, tables, tune, capture, replay, commands, registry, cmd, script, session, serve, gui-move, import, importers, assets)")


def main():
    var a = argv()
    var args = List[String]()
    for i in range(1, len(a)):
        args.append(String(a[i]))
    if len(args) == 0:
        print("ludens-core: expected a subcommand (demo, hash, list, check, run, trace, overlay, sheet, tables, tune, capture, replay, commands, registry, cmd, script, session, serve, gui-move, import, importers, assets)")
        exit(1)
    try:
        run_command(args)
    except e:
        print("ludens-core:", String(e), file=stderr)
        exit(1)
