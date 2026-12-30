"""The editor's state: the world being edited and its undo history (ludens-engine #6, #10).

Undo and redo are the engine's transaction layer (`embed.undo.UndoLog`, ludens-core 17.43): a command opens a
transaction, tells the editor which bodies it is about to change, changes them, and commits; the log keeps each
body's record from before and after, so one mechanism covers every kind of edit. Commands do not touch the log
directly; they use `begin`, `touch`, `created` and `commit` here, and `Registry.run` aborts an open transaction when
a command fails, so a failed command leaves the world and the history as they were."""
from editor.curve import CurveStep, CurveOp  # CurveOp is re-exported for the built-ins (R4)

comptime SNAP_EVERY = 30  # play frames between snapshots: a `seek` runs at most this many frames
comptime MAX_SNAPS = 2048  # snapshots kept (34 min of play at 60 frames/s); a seek past the last runs on from it
from editor.graph import Graph, GraphHistory
from std.collections import Set
from editor.names import NameChange, NameTable, check_label  # check_label: for the built-ins (R4)
from editor.materials import MaterialDef, MaterialStep, MaterialTable, check_name, kind_name, kind_of, next_kind  # re-exported for the built-ins (R4)
from editor.scene_text import scene_asset_rows, sheet_missing_refs, sheet_renumber, sheet_with_handles
from editor.sheet_edit import delete_lines, delete_section, delete_state, insert_line, rename_machine, rename_section, rename_state, replace_line, sheet_join, sheet_lines  # re-exported for the built-ins (R4)
from game.table import FieldKind
from game.eventsheet import Sheet
from game.dialogue_text import parse as parse_dialogue
from editor.tables import EdTable, MAX_TABLE_VALUE, MAX_TABLES, TableStep, check_cell_key, check_table_path, entry_id_ok, same_tables, table_find, table_name_of
from editor.table_words import cell_tables, missing_cells, sheet_with_cells
from editor.table_edit import MAX_TABLE_ROWS, TableView, apply_overrides, check_cell_value, entry_rows, table_view
from gameplay.flow import Flags
from editor.shelf import (
    MAX_SHELF_SOURCES,
    Shelf,
    ShelfSource,
    ShelfState,
    ShelfStep,
    asset_free_name,
    asset_rows_without,
    asset_settings_failure,
    asset_settings_text,
    check_asset_path,
    check_sha,
)
from embed.scene_io import SceneBody, body_record, write_body_record
from embed.undo import UndoLog
from embed.world import EmbedWorld
from geometry.vec import Real, Vec3


comptime BODY_FIELDS = "x y z mass static friction restitution gravity_scale lin_damping ang_damping"


enum MarkKind(Equatable, ImplicitlyCopyable, Writable):
    """What went wrong at a marked frame of a play (`ReplayMark`)."""

    case overlap
    case non_finite

    def code(self) -> Int:
        """The number the editor's `state()` prints."""
        match self:
            case .overlap:
                return 0
            case .non_finite:
                return 1


enum StepKind(Equatable, ImplicitlyCopyable, Writable):
    """Which history an undo step belongs to (`Editor.order`, `Editor.redo_order`)."""

    case world  # an undo transaction on the world (UndoLog)
    case curve  # a curve edit (CurveStep)
    case graph  # a node-graph snapshot (GraphHistory)
    case asset  # an imported-asset change (editor.shelf.ShelfStep)
    case material  # a draw material change (editor.materials.MaterialStep)
    case names  # names and groups of bodies (a list of editor.names.NameChange)
    case sheet  # an event sheet edit (SheetStep: the text before and after)
    case dialogue  # a dialogue edit (SheetStep too: the text before and after)
    case table  # a data table change (editor.tables.TableStep: every table before and after)
    case scene  # another scene in the place of this one (`SceneState`): a draft merged in


def with_field(rec: SceneBody, field: String, v: Real, what: String) raises -> SceneBody:
    """`rec` with one field set (`BODY_FIELDS`); `what` names the command in the errors. The built-ins' `set_body`,
    `nudge_body` and `keep_tuned` use it, and so do the changes of a loaded report (`editor.report.replay_load`)."""
    var out = rec.copy()
    if field == "x":
        out.pos = Vec3(v, rec.pos[1], rec.pos[2], 0.0)
    elif field == "y":
        out.pos = Vec3(rec.pos[0], v, rec.pos[2], 0.0)
    elif field == "z":
        out.pos = Vec3(rec.pos[0], rec.pos[1], v, 0.0)
    elif field == "mass":
        if rec.is_static:
            raise Error(what + ": a static body has no mass (set static 0 first)")
        if not (v > 0):
            raise Error(what + ": mass must be > 0")
        out.mass = v
    elif field == "static":
        if v != 0 and v != 1:
            raise Error(what + ": static is 0 or 1")
        out.is_static = v == 1
        if out.is_static:
            out.mass = 0
            out.vel = Vec3(0.0, 0.0, 0.0, 0.0)
            out.omega = Vec3(0.0, 0.0, 0.0, 0.0)
        elif rec.is_static:
            out.mass = 1  # a static body made dynamic gets mass 1
    elif field == "gravity_scale":
        out.props.gravity_scale = v
    elif field == "friction" or field == "restitution" or field == "lin_damping" or field == "ang_damping":
        if v < 0:
            raise Error(what + ": " + field + " must be >= 0 (got " + String(v) + ")")
        if field == "friction":
            out.props.friction = v
        elif field == "restitution":
            if v > 1:
                raise Error(what + ": restitution must be <= 1 (got " + String(v) + ")")
            out.props.restitution = v
        elif field == "lin_damping":
            out.props.lin_damping = v
        else:
            out.props.ang_damping = v
    else:
        raise Error(what + ": no field `" + field + "` (fields: " + BODY_FIELDS + ")")
    return out^


@fieldwise_init
struct PlayTune(Copyable, Movable):
    """A field changed while playing (`set_body` / `nudge_body` on a running world): at play frame `frame`, body
    `handle` was written with `rec` (its whole record then, `field` = `value`). A seek runs it again at its frame."""
    var frame: Int
    var handle: Int64
    var field: String
    var value: Float64
    var rec: SceneBody
    var recompute: Bool  # from a loaded report: `rec` is built at its frame (`with_field` on the body's record then)


@fieldwise_init
struct ReplayMark(Copyable, Movable):
    """A frame of a replayed report where something went wrong (`editor/report.mojo`): two bodies overlapping deeper than
    the limit (`MarkKind.overlap`, `a` and `b` the bodies, `depth` metres), or a body the solver quarantined for a non-finite
    value (`MarkKind.non_finite`, `a` = the body left asleep at the origin, -1 when none is found). Only the first frame of a run of the same error is marked."""
    var frame: Int
    var kind: MarkKind
    var a: Int64
    var b: Int64
    var depth: Float64




@fieldwise_init
struct KeptValue(Copyable, Movable):
    """The last value play gave one field of one body, offered for keeping after `stop` (`keep_tuned`)."""
    var handle: Int64
    var field: String
    var value: Float64


@fieldwise_init
struct TableTune(Copyable, Movable):
    """A data table cell changed while playing (`table_set` on a running world, #119), between frame `frame` and the next. A
    seek takes it again at its frame. From a loaded report only `frame` and `sheet` are set."""
    var frame: Int
    var table: String
    var entry: String
    var field: String
    var text: String
    var was: String  # the cell before it
    var tables: List[EdTable]  # every table from here on
    var sheet: String  # the sheet being played from here on, handles and numbers filled in; empty: none runs


@fieldwise_init
struct KeptCell(Copyable, Movable):
    """The last value play gave one table cell, offered for keeping after `stop` (`keep_tuned`)."""
    var table: String
    var entry: String
    var field: String
    var text: String


struct SheetStep(Copyable, Movable):
    """One undo step of the event sheet: its text before and after. `linked`: the step renumbers `@<i>` words after the
    world step just before it removed or added bodies (#451); undo and redo take the two together."""
    var before: String
    var after: String
    var linked: Bool

    def __init__(out self, var before: String, var after: String, linked: Bool = False):
        self.before = before^
        self.after = after^
        self.linked = linked


struct SceneState(Movable):
    """A whole authored scene with its own undo history, which names that scene's bodies. `Editor.scene_commit` puts one in the
    place of the editor's and keeps the old one for `undo`. What sources are imported (`Editor.shelf`) is not in it: only
    their undo steps are, and a scene comes back with the sources it was left with."""
    var world: EmbedWorld
    var log: UndoLog
    var curve: List[Vec3]
    var curve_past: List[CurveStep]
    var curve_future: List[CurveStep]
    var graph: Graph
    var graph_hist: GraphHistory
    var order: List[StepKind]
    var redo_order: List[StepKind]
    var sheet_text: String
    var dialogue_text: String
    var asset_text: String
    var asset_past: List[ShelfStep]
    var asset_future: List[ShelfStep]
    var names: NameTable
    var names_past: List[List[NameChange]]
    var names_future: List[List[NameChange]]
    var materials: MaterialTable
    var mat_past: List[MaterialStep]
    var mat_future: List[MaterialStep]
    var sheet_past: List[SheetStep]
    var sheet_future: List[SheetStep]
    var dialogue_past: List[SheetStep]
    var dialogue_future: List[SheetStep]
    var tables: List[EdTable]
    var table_past: List[TableStep]
    var table_future: List[TableStep]
    var base_text: String
    var lineage: List[UInt64]

    def __init__(out self, var world: EmbedWorld):
        self.world = world^
        self.log = UndoLog()
        self.curve = List[Vec3]()
        self.curve_past = List[CurveStep]()
        self.curve_future = List[CurveStep]()
        self.graph = Graph(String("graph"))
        self.graph_hist = GraphHistory()
        self.order = List[StepKind]()
        self.redo_order = List[StepKind]()
        self.sheet_text = String()
        self.dialogue_text = String()
        self.asset_text = String()
        self.asset_past = List[ShelfStep]()
        self.asset_future = List[ShelfStep]()
        self.names = NameTable()
        self.names_past = List[List[NameChange]]()
        self.names_future = List[List[NameChange]]()
        self.materials = MaterialTable()
        self.mat_past = List[MaterialStep]()
        self.mat_future = List[MaterialStep]()
        self.sheet_past = List[SheetStep]()
        self.sheet_future = List[SheetStep]()
        self.dialogue_past = List[SheetStep]()
        self.dialogue_future = List[SheetStep]()
        self.tables = List[EdTable]()
        self.table_past = List[TableStep]()
        self.table_future = List[TableStep]()
        self.base_text = String()
        self.lineage = List[UInt64]()


struct Editor(Movable):
    var world: EmbedWorld
    var log: UndoLog
    var playing: Bool
    var play_blob: List[UInt8]  # the world as it was when play started
    var play_frame: Int  # play frames (`tick` units) since play started: where a seek or the next tick starts
    var play_len: Int  # the furthest play frame reached
    var play_snaps: List[List[UInt8]]  # the world at play frames 0, SNAP_EVERY, 2 SNAP_EVERY, ... (taken as they pass)
    var play_sheet: Sheet  # the event sheet while playing (step 12b): stepped before the physics of each frame, as `ludens run` does
    var play_sheet_on: Bool  # the scene's sheet parsed when play began (an empty or broken sheet plays the world alone)
    var play_sheet_text: String  # what was parsed: the sheet with bodies as handles (a bug report carries it)
    var play_sheet_snaps: List[Sheet]  # the sheet at the frames of play_snaps, so a seek gets its variables and states back
    var play_tunes: List[PlayTune]  # fields changed while playing, in frame order
    var play_cells: List[TableTune]  # table cells changed while playing, in frame order
    var play_tables: List[EdTable]  # the tables as they were when play started
    var play_handled: String  # the sheet being played with handles filled in and the table cells still words
    var breaks: List[String]  # breakpoints (step 12c): the text of each `event` header or `go` line play stops after
    var watches: List[String]  # watched sheet variables, shown with their values while playing
    var play_break_lines: List[Int]  # the sheet lines (from 0) of `breaks` in the sheet being played
    var break_hits: Int  # how many times play stopped on a breakpoint (the page freezes when it goes up)
    var break_line: Int  # the line of the latest stop (from 0), -1 = none since play began
    var break_frame: Int  # the play frame of the latest stop
    var kept: List[KeptValue]  # after `stop`: the last value play gave each changed field (`keep_tuned` applies them)
    var kept_cells: List[KeptCell]  # and each table cell it changed
    var replaying: Bool  # playing a loaded report (editor/report.mojo): its lines are not journaled, `stop` offers nothing
    var marks: List[ReplayMark]  # the report's error frames, in frame order
    var report_frames: Int  # the frames the report covers
    var report_same: Int  # 1: running the report gave its hash; 0: it did not; -1: no report
    var selection: List[Int64]  # selected body handles, in selection order
    var messages: List[String]  # errors and notices for the log panel, oldest first
    var curve: List[Vec3]  # the curve being edited (#19)
    var curve_past: List[CurveStep]
    var curve_future: List[CurveStep]
    var graph: Graph  # the node graph being edited (#20)
    var graph_hist: GraphHistory
    var order: List[StepKind]  # kind of each undo step, oldest first
    var redo_order: List[StepKind]
    var steps_at_begin: Int
    var bodies_at_begin: List[Int64]  # body handles in slot order when the outermost transaction began (#451)
    var sheet_text: String  # the scene's event sheet as authored (bodies as `@<i>`); empty = none
    var dialogue_text: String  # the scene's dialogue in the text format of game/dialogue_text.mojo; empty = none
    var asset_text: String  # the scene's `asset.<name> = <path>` rows as authored (editor.scene_text); empty = none
    var shelf: Shelf  # the imported sources and their artifacts (editor/shelf.mojo, step 6a)
    var names: NameTable  # the names and groups of the bodies (editor/names.mojo)
    var names_past: List[List[NameChange]]
    var names_future: List[List[NameChange]]
    var names_seen: Int  # goes up whenever `names` may have changed: the lists look at it, not at 10,000 names a frame
    var materials: MaterialTable  # the scene's draw materials and which body uses which (editor/materials.mojo, step 6b)
    var mat_past: List[MaterialStep]
    var mat_future: List[MaterialStep]
    var sheet_past: List[SheetStep]
    var sheet_future: List[SheetStep]
    var dialogue_past: List[SheetStep]
    var dialogue_future: List[SheetStep]
    var tables: List[EdTable]  # the data tables the scene edits (step 14a, editor/tables.mojo)
    var table_past: List[TableStep]
    var table_future: List[TableStep]
    var scene_past: List[SceneState]  # the scenes before each StepKind.scene, each with its own history
    var scene_future: List[SceneState]
    var requests: List[String]  # command lines the interface asked for; editor.journal.Journal runs them (#10)
    var request_keys: List[Int]  # the drag each request belongs to (0 = none), parallel to `requests`
    var merge_key: Int  # != 0 while a drag's line runs: `begin` merges the drag's transactions into one undo step
    var edits: Int  # counts the lines that changed the authored scene (editor/journal.mojo); the autosave looks at it
    var undos: Int  # undos and redos so far: a finger that drags something lets go of it when one comes
    var base_text: String  # the scene as last shared with a draft (exported, or merged in): the start of the next merge
    var lineage: List[UInt64]  # hashes of the scenes this one descends from, shared or loaded, newest last (editor/draft.mojo)

    def __init__(out self, var world: EmbedWorld):
        self.world = world^
        self.log = UndoLog()
        self.playing = False
        self.play_blob = List[UInt8]()
        self.play_frame = 0
        self.play_len = 0
        self.play_snaps = List[List[UInt8]]()
        self.play_tunes = List[PlayTune]()
        self.play_cells = List[TableTune]()
        self.play_tables = List[EdTable]()
        self.play_handled = String()
        self.breaks = List[String]()
        self.watches = List[String]()
        self.play_break_lines = List[Int]()
        self.break_hits = 0
        self.break_line = -1
        self.break_frame = 0
        self.kept = List[KeptValue]()
        self.kept_cells = List[KeptCell]()
        self.play_sheet = Sheet()
        self.play_sheet_on = False
        self.play_sheet_text = String()
        self.play_sheet_snaps = List[Sheet]()
        self.replaying = False
        self.marks = List[ReplayMark]()
        self.report_frames = 0
        self.report_same = -1
        self.selection = List[Int64]()
        self.messages = List[String]()
        self.curve = List[Vec3]()
        self.curve_past = List[CurveStep]()
        self.curve_future = List[CurveStep]()
        self.graph = Graph(String("graph"))
        self.graph_hist = GraphHistory()
        self.order = List[StepKind]()
        self.redo_order = List[StepKind]()
        self.steps_at_begin = 0
        self.bodies_at_begin = List[Int64]()
        self.sheet_text = String()
        self.dialogue_text = String()
        self.asset_text = String()
        self.shelf = Shelf()
        self.names = NameTable()
        self.names_past = List[List[NameChange]]()
        self.names_future = List[List[NameChange]]()
        self.names_seen = 0
        self.materials = MaterialTable()
        self.mat_past = List[MaterialStep]()
        self.mat_future = List[MaterialStep]()
        self.sheet_past = List[SheetStep]()
        self.sheet_future = List[SheetStep]()
        self.dialogue_past = List[SheetStep]()
        self.dialogue_future = List[SheetStep]()
        self.tables = List[EdTable]()
        self.table_past = List[TableStep]()
        self.table_future = List[TableStep]()
        self.scene_past = List[SceneState]()
        self.scene_future = List[SceneState]()
        self.requests = List[String]()
        self.request_keys = List[Int]()
        self.merge_key = 0
        self.edits = 0
        self.undos = 0
        self.base_text = String()
        self.lineage = List[UInt64]()

    def __init__(out self, *, deinit move: Self):
        self.world = move.world^
        self.log = move.log^
        self.playing = move.playing
        self.play_blob = move.play_blob^
        self.play_frame = move.play_frame
        self.play_len = move.play_len
        self.play_snaps = move.play_snaps^
        self.play_sheet = move.play_sheet^
        self.play_sheet_on = move.play_sheet_on
        self.play_sheet_text = move.play_sheet_text^
        self.play_sheet_snaps = move.play_sheet_snaps^
        self.play_tunes = move.play_tunes^
        self.play_cells = move.play_cells^
        self.play_tables = move.play_tables^
        self.play_handled = move.play_handled^
        self.breaks = move.breaks^
        self.watches = move.watches^
        self.play_break_lines = move.play_break_lines^
        self.break_hits = move.break_hits
        self.break_line = move.break_line
        self.break_frame = move.break_frame
        self.kept = move.kept^
        self.kept_cells = move.kept_cells^
        self.replaying = move.replaying
        self.marks = move.marks^
        self.report_frames = move.report_frames
        self.report_same = move.report_same
        self.selection = move.selection^
        self.messages = move.messages^
        self.curve = move.curve^
        self.curve_past = move.curve_past^
        self.curve_future = move.curve_future^
        self.graph = move.graph^
        self.graph_hist = move.graph_hist^
        self.order = move.order^
        self.redo_order = move.redo_order^
        self.steps_at_begin = move.steps_at_begin
        self.bodies_at_begin = move.bodies_at_begin^
        self.sheet_text = move.sheet_text^
        self.dialogue_text = move.dialogue_text^
        self.asset_text = move.asset_text^
        self.shelf = move.shelf^
        self.names = move.names^
        self.names_past = move.names_past^
        self.names_future = move.names_future^
        self.names_seen = move.names_seen
        self.materials = move.materials^
        self.mat_past = move.mat_past^
        self.mat_future = move.mat_future^
        self.sheet_past = move.sheet_past^
        self.sheet_future = move.sheet_future^
        self.dialogue_past = move.dialogue_past^
        self.dialogue_future = move.dialogue_future^
        self.tables = move.tables^
        self.table_past = move.table_past^
        self.table_future = move.table_future^
        self.scene_past = move.scene_past^
        self.scene_future = move.scene_future^
        self.requests = move.requests^
        self.request_keys = move.request_keys^
        self.merge_key = move.merge_key
        self.edits = move.edits
        self.undos = move.undos
        self.base_text = move.base_text^
        self.lineage = move.lineage^

    # ---- play in editor: run the world, then put it back exactly as it was

    def play_begin(mut self) raises:
        """Keep a snapshot and let the world run. Edits are refused while playing (they would be lost on stop)."""
        if self.playing:
            raise Error("play: already playing")
        if self.log.depth > 0:
            raise Error("play: a transaction is open")
        self.play_blob = self.world.save()
        self.playing = True
        self.play_frame = 0
        self.play_len = 0
        self.play_snaps = List[List[UInt8]]()
        self.play_tunes = List[PlayTune]()
        self.play_cells = List[TableTune]()
        self.play_tables = self.tables.copy()
        self.play_handled = String()
        self.forget_kept()
        self.play_sheet = Sheet()
        self.play_sheet_on = False
        self.play_sheet_text = String()
        self.play_sheet_snaps = List[Sheet]()
        if self.sheet_text.byte_length() > 0:
            try:
                # a word naming a deleted body (`@-1`) names no body: its conditions do not hold, its actions do nothing
                self.play_handled = sheet_with_handles(self.sheet_text, self.world.bodies(), True)
                var text = sheet_with_cells(self.play_handled, self.cell_views(self.play_handled))
                self.play_sheet = Sheet.parse(text)
                self.play_sheet_text = text^
                self.play_sheet_on = True
            except:
                pass  # the 問題 page lists why; the world still plays
        self.break_line = -1
        self._resolve_breaks()

    def forget_kept(mut self):
        """捨棄: what the last play changed is not offered any more."""
        self.kept = List[KeptValue]()
        self.kept_cells = List[KeptCell]()

    def cell_views(self, sheet: String) -> List[TableView]:
        """The open tables whose cells the sheet's words name (editor/table_words.mojo); one that cannot be read is left out."""
        var out = List[TableView]()
        for name in cell_tables(sheet):
            var t = table_find(self.tables, name)
            if t >= 0:
                try:
                    out.append(self.table_view_of(t))
                except:
                    pass  # its files are not loaded
        return out^

    def sheet_ready(self) raises -> String:
        """The scene's sheet as `Sheet.parse` takes it: bodies as handles, table cells as numbers. An error names the line, or
        the table whose files are not loaded (missing, or changed since the scene was saved)."""
        var text = sheet_with_handles(self.sheet_text, self.world.bodies())
        for name in cell_tables(text):
            var t = table_find(self.tables, name)
            if t >= 0 and (self.shelf.blob_index(self.tables[t].table_sha) < 0 or self.shelf.blob_index(self.tables[t].schema_sha) < 0):
                raise Error("table `" + name + "`: `" + self.tables[t].table_path + "` or `" + self.tables[t].schema_path + "` is missing or not the file the scene was saved with; `table_open` takes the new one")
        return sheet_with_cells(text, self.cell_views(text))

    def sheet_sound(self) raises:
        """Raises when the scene's sheet cannot be parsed whatever its tables hold. What a cell holds is not looked at: a scene
        must load when a table file changed on disk, so that it can be repaired."""
        _ = Sheet.parse(sheet_with_cells(sheet_with_handles(self.sheet_text, self.world.bodies()), List[TableView](), True))

    def _resolve_breaks(mut self):
        """The lines of `breaks` in the sheet being played: the editor's sheet (its line numbers are the played text's), or
        a loaded report's sheet, whose lines are matched as they are written there."""
        self.play_break_lines = List[Int]()
        if not self.play_sheet_on or len(self.breaks) == 0:
            return
        var lines = sheet_lines(self.play_sheet_text if self.replaying else self.sheet_text)
        for i in range(len(lines)):
            for b in self.breaks:
                if lines[i] == b:
                    self.play_break_lines.append(i)
                    break

    def sheet_break(mut self, line: Int) raises:
        """Set or clear a breakpoint on sheet line `line` (from 0): an `event` header (play stops after a tick where its
        conditions held) or a `go` line (after a tick that took it). Allowed while playing; not an undo step and not in
        the scene file. A breakpoint is the line's text, so an edit of the line drops it."""
        var lines = sheet_lines(self.sheet_text)
        if line < 0 or line >= len(lines):
            raise Error("sheet_break: line " + String(line) + " is outside 0.." + String(len(lines) - 1))
        var t = lines[line]
        if not t.startswith("event ") and not t.startswith("go "):
            raise Error("sheet_break: line " + String(line) + " is not an `event` or `go` line")
        var kept = List[String]()
        var was = False
        for b in self.breaks:
            if b == t:
                was = True
            else:
                kept.append(b.copy())
        if not was:
            kept.append(t.copy())
        self.breaks = kept^
        self._resolve_breaks()

    def sheet_watch(mut self, name: String) raises:
        """Watch or stop watching sheet variable `name`: its value is shown while playing. Not an undo step."""
        if name.byte_length() == 0 or " " in name or "#" in name or name.startswith("@"):
            raise Error("sheet_watch: `" + name + "` is not a variable name")
        var kept = List[String]()
        var was = False
        for w in self.watches:
            if w == name:
                was = True
            else:
                kept.append(w.copy())
        if not was:
            kept.append(name.copy())
        self.watches = kept^

    def _play_frame(mut self) raises:
        """One play frame (one `tick`): 1/60 s through the world's fixed-step accumulator. The world at every
        SNAP_EVERY-th frame is kept, taken before the frame runs, so a seek starts from the same bytes."""
        if self.play_frame % SNAP_EVERY == 0 and len(self.play_snaps) == self.play_frame // SNAP_EVERY and len(self.play_snaps) < MAX_SNAPS:
            self.play_snaps.append(self.world.save())
            self.play_sheet_snaps.append(self.play_sheet.copy())
        if self.play_sheet_on:
            self.play_sheet.step(self.world)
            _ = self.play_sheet.take_sounds()  # the editor plays no cues and changes no scene: dropped, not left to pile up
            _ = self.play_sheet.take_scene()
        for _ in range(self.world.ticks_due(1.0 / 60.0)):
            self.world.physics_tick()
        self.play_frame += 1
        if self.play_frame > self.play_len:
            self.play_len = self.play_frame
        for t in self.play_tunes:  # a seek runs the frames again: the changes made at this frame too
            if t.frame == self.play_frame:
                if t.recompute:
                    write_body_record(self.world, t.handle, with_field(body_record(self.world, t.handle), t.field, Real(t.value), "report"))
                else:
                    write_body_record(self.world, t.handle, t.rec)
        var sheet = String()
        for t in self.play_cells:
            if t.frame == self.play_frame:
                sheet = t.sheet.copy()
        if sheet.byte_length() > 0:
            self.play_sheet.take_numbers(Sheet.parse(sheet))

    def _play_branch(mut self):
        """A change at this play frame: what was run past it (frames, snapshots, later changes) is dropped, as an edit drops
        a redo chain."""
        var f = self.play_frame
        var tunes = List[PlayTune]()
        for t in self.play_tunes:
            if t.frame <= f:
                tunes.append(t.copy())
        self.play_tunes = tunes^
        var cells = List[TableTune]()
        for t in self.play_cells:
            if t.frame <= f:
                cells.append(t.copy())
        self.play_cells = cells^
        var snaps = (f + SNAP_EVERY - 1) // SNAP_EVERY  # snapshots at frames < f stay: they were taken before this
        while len(self.play_snaps) > snaps:
            _ = self.play_snaps.pop()
        while len(self.play_sheet_snaps) > snaps:
            _ = self.play_sheet_snaps.pop()
        self.play_len = f

    def play_tune(mut self, h: Int64, field: String, value: Float64, rec: SceneBody) raises:
        """Write `rec` (same shape and mass) to the running body `h` at the current play frame and keep it, so a seek
        through this frame runs it again. The play after this frame is a new one (`_play_branch`)."""
        if not self.playing:
            raise Error("play_tune: not playing")
        write_body_record(self.world, h, rec)
        self._play_branch()
        self.play_tunes.append(PlayTune(self.play_frame, h, field, value, rec.copy(), False))

    def _play_cell(mut self, var after: List[EdTable], table: String, entry: String, field: String, text: String, was: String) raises:
        """`table_set` while playing: the tables are `after` from the next frame on, and so are the numbers the running sheet
        takes from them. Refused, with nothing changed, when the sheet does not take the number (0 for `tick_mod`)."""
        var sheet = String()
        if not self.play_sheet_on and self.play_frame == 0 and self.play_handled.byte_length() > 0:
            # a number no line takes kept the sheet from starting: it starts now if this was it
            var was_tables = self.tables.copy()
            self.tables = after.copy()
            try:
                sheet = sheet_with_cells(self.play_handled, self.cell_views(self.play_handled))
                self.play_sheet = Sheet.parse(sheet)
                self.play_sheet_on = True
                self._resolve_breaks()
            except:
                sheet = String()  # something else is wrong too
            self.tables = was_tables^
        elif self.play_sheet_on:
            var before = self.tables.copy()
            self.tables = after.copy()
            try:
                sheet = sheet_with_cells(self.play_handled, self.cell_views(self.play_handled))
                self.play_sheet.take_numbers(Sheet.parse(sheet))
            except e:
                self.tables = before^
                raise Error("table_set: " + String(e))
        self.tables = after^
        self._play_branch()
        if self.play_frame == 0:
            self.play_sheet_text = sheet.copy()  # the play starts with it: a report has no change to run
        var n = len(self.play_cells)
        if n > 0:  # a press on ＋ again and again while paused is one change
            ref last = self.play_cells[n - 1]
            if last.frame == self.play_frame and last.table == table and last.entry == entry and last.field == field:
                last.text = text
                last.tables = self.tables.copy()
                last.sheet = sheet^
                return
        self.play_cells.append(TableTune(self.play_frame, table, entry, field, text, was, self.tables.copy(), sheet^))

    def play_ticks(mut self, n: Int) raises:
        if not self.playing:
            raise Error("play: not playing")
        for _ in range(n):
            self._play_frame()
            if self.play_sheet_on:
                for b in self.play_break_lines:
                    if self.play_sheet.hit(b + 1):
                        self.break_line = b
                        self.break_frame = self.play_frame
                        self.break_hits += 1
                        return  # the frames after it wait for the next `tick`

    def play_seek(mut self, frame: Int) raises:
        """Put the world at play frame `frame` (0 .. play_len): load the nearest snapshot at or before it and run the
        frames after it, the same frames that ran to get there, so the world is bit for bit the one play passed
        through. Nothing is edited while playing, so every frame up to play_len can be reached again."""
        if not self.playing:
            raise Error("seek: not playing")
        if frame < 0 or frame > self.play_len:
            raise Error("seek: frame " + String(frame) + " is outside 0.." + String(self.play_len))
        var k = min(frame // SNAP_EVERY, len(self.play_snaps) - 1)
        if k < 0:
            return  # nothing has run since play started: the world is at frame 0
        self.world.load(self.play_snaps[k])
        if k < len(self.play_sheet_snaps):
            self.play_sheet = self.play_sheet_snaps[k].copy()
        self.play_frame = k * SNAP_EVERY
        while self.play_frame < frame:
            self._play_frame()
        if not self.replaying and len(self.play_cells) > 0:  # the tables as they were at that frame
            var at = -1
            for i in range(len(self.play_cells)):
                if self.play_cells[i].frame <= frame:
                    at = i
            self.tables = self.play_cells[at].tables.copy() if at >= 0 else self.play_tables.copy()

    def play_stop(mut self) raises:
        """Restore the snapshot taken by `play_begin`; the world hash is the one it had before play. A replayed report
        offers nothing to keep: its changes are the report's, not this scene's."""
        if not self.playing:
            raise Error("play: not playing")
        self.forget_kept()
        for t in self.play_tunes:
            if self.replaying:
                break  # the values the world has now: changes up to this frame, the last of each field
            if t.frame > self.play_frame:
                continue
            var at = -1
            for j in range(len(self.kept)):
                if self.kept[j].handle == t.handle and self.kept[j].field == t.field:
                    at = j
            if at >= 0:
                self.kept[at].value = t.value
            else:
                self.kept.append(KeptValue(t.handle, t.field, t.value))
        if not self.replaying and len(self.play_cells) > 0:
            self._keep_cells()
            self.tables = self.play_tables.copy()
        self.play_cells = List[TableTune]()
        self.play_tables = List[EdTable]()
        self.play_handled = String()
        self.world.load(self.play_blob)
        self.play_blob = List[UInt8]()
        self.playing = False
        self.play_frame = 0
        self.play_len = 0
        self.play_snaps = List[List[UInt8]]()
        self.play_tunes = List[PlayTune]()
        self.play_sheet = Sheet()
        self.play_sheet_on = False
        self.play_sheet_text = String()
        self.play_sheet_snaps = List[Sheet]()
        self.play_break_lines = List[Int]()
        self.break_line = -1
        self.replaying = False
        self.marks = List[ReplayMark]()
        self.report_frames = 0
        self.report_same = -1

    def _keep_cells(mut self):
        """The cells play changed up to this frame, the last value of each; one that is back where it began is left out."""
        var first = List[String]()  # what each had when play started
        var out = List[KeptCell]()
        for t in self.play_cells:
            if t.frame > self.play_frame:
                break
            var at = -1
            for j in range(len(out)):
                if out[j].table == t.table and out[j].entry == t.entry and out[j].field == t.field:
                    at = j
            if at >= 0:
                out[at].text = t.text
            else:
                out.append(KeptCell(t.table, t.entry, t.field, t.text))
                first.append(t.was)
        for j in range(len(out)):
            if out[j].text != first[j] and not self._same_number(out[j], first[j]):
                self.kept_cells.append(out[j].copy())

    def _same_number(self, c: KeptCell, first: String) -> Bool:
        """`0.30` and `0.3` in a number field."""
        try:
            var v = self.table_view_of(table_find(self.tables, c.table))
            guard case .some(f) = v.schema.find(c.field) else:
                return False
            var kind = v.schema.fields[f].kind
            return (kind == FieldKind.integer or kind == FieldKind.real) and atof(c.text) == atof(first)
        except:
            return False

    def tables_kept(self) raises -> List[EdTable]:
        """The tables with every cell of `kept_cells` set. Raises when one cannot be (its entry was deleted since)."""
        var after = self.tables.copy()
        for c in self.kept_cells:
            _ = self._cell_set(after, c.table, c.entry, c.field, c.text)
        return after^

    def keep_tables(mut self, var after: List[EdTable], linked: Bool) raises:
        """`keep_tuned`'s table cells; `linked`: one undo step with the bodies it just changed."""
        if not same_tables(after, self.tables):
            self._table_commit(after^, "keep_tuned", linked)

    # ---- the interface (#10) asks for command lines; it does not run them

    def request(mut self, line: String, drag: Int = 0):
        """Queue a command line (`move_body 3 0 1 0`, `select 2`, `undo`); `editor.journal.Journal.run_requests` runs it
        through the registry exactly as `ludens script` runs the same line. `drag` != 0 names a continuous drag: its
        edits merge into one undo step and the journal keeps only its last line."""
        self.requests.append(line)
        self.request_keys.append(drag)

    # ---- selection

    def select(mut self, h: Int64, additive: Bool = False) raises:
        """Select body `h` (alone, or added to the selection)."""
        if not self.world.is_alive(h):
            raise Error("select: the handle is not a live body")
        if not additive:
            self.selection = List[Int64]()
        for s in self.selection:
            if s == h:
                return
        self.selection.append(h)

    def clear_selection(mut self):
        self.selection = List[Int64]()

    def bodies_of(self, args: List[String], start: Int, what: String) raises -> List[Int64]:
        """The bodies named by `args[start:]`: handles, or the word `selection` for the editor's selection (journaled by
        `select` / `select_many`, so a replay has the same one; a box selection of 10000 bodies does not fit one line)."""
        var out = List[Int64]()
        for k in range(start, len(args)):
            if args[k] == "selection":
                for h in self.selection:
                    if self.world.is_alive(h):
                        out.append(h)
                continue
            var h: Int64
            try:
                h = Int64(Int(args[k]))
            except:
                raise Error(what + ": `" + args[k] + "` is not a handle")
            if not self.world.is_alive(h):
                raise Error(what + ": " + args[k] + " is not a live body")
            out.append(h)
        return out^

    def add_to_selection(mut self, hs: List[Int64]):
        """Select these too, in this order, each once."""
        var have = Set[Int64]()  # one lookup per handle: a box selection can name 10000
        for h in self.selection:
            have.add(h)
        for h in hs:
            if h not in have:
                have.add(h)
                self.selection.append(h)

    def prune_selection(mut self):
        """Drop handles whose bodies are gone (after a delete or an undo of an add)."""
        var kept = List[Int64]()
        for s in self.selection:
            if self.world.is_alive(s):
                kept.append(s)
        self.selection = kept^

    def is_selected(self, h: Int64) -> Bool:
        for s in self.selection:
            if s == h:
                return True
        return False

    def begin(mut self, name: String, merge_key: Int = 0) raises:
        if self.playing:
            raise Error("edit refused while playing; stop first")
        if self.log.depth == 0:
            self.steps_at_begin = self.log.steps()
            self.bodies_at_begin = self.world.bodies()
        self.log.begin(self.world, name, merge_key if merge_key != 0 else self.merge_key)

    def touch(mut self, h: Int64) raises:
        """Call before changing body `h` inside a transaction."""
        self.log.touch(self.world, h)

    def touch_joint(mut self, slot: Int) raises:
        """Call before changing or removing joint `slot` inside a transaction."""
        self.log.touch_joint(self.world, slot)

    def created(mut self, h: Int64) raises:
        """Call right after adding body `h` inside a transaction."""
        self.log.created(self.world, h)

    def created_joint(mut self, slot: Int) raises:
        """Call right after adding the joint in slot `slot` inside a transaction."""
        self.log.created_joint(self.world, slot)

    def commit(mut self) raises:
        self.log.commit(self.world)
        if self.log.depth == 0 and self.log.steps() > self.steps_at_begin:
            self._new_step(StepKind.world)  # a merged or empty transaction leaves the count as it was and adds no step
            # bodies are numbered in slot order: a removed body, or a new one in a freed slot, moves the `@<i>` of the
            # bodies after it, so the sheet is rewritten in a step undone and redone with this one (#451)
            var after = sheet_renumber(self.sheet_text, self.bodies_at_begin, self.world.bodies())
            if after != self.sheet_text:
                self.sheet_past.append(SheetStep(self.sheet_text.copy(), after.copy(), True))
                self.sheet_text = after^
                self._new_step(StepKind.sheet)

    def abort(mut self) raises:
        """Give up the whole open transaction: `UndoLog.abort` ends only the innermost level."""
        while self.log.depth > 0:
            self.log.abort(self.world)

    def scene_commit(mut self, var scene: SceneState) raises:
        """Put `scene` in the place of this one, as one undo step: undo brings this scene back with its history (its base and
        lineage too, so a draft merged in, undone and merged again is compared with the same start)."""
        if self.playing:
            raise Error("scene: stop playing first")
        if self.log.depth > 0:
            raise Error("scene: a transaction is open")
        self._swap_scene(scene)
        scene.redo_order = List[StepKind]()  # a new step ends the redo chain
        self.scene_past.append(scene^)
        self._new_step(StepKind.scene)

    def _swap_scene(mut self, mut other: SceneState) raises:
        var same = self.world.bodies() == other.world.bodies()
        swap(self.world, other.world)
        swap(self.log, other.log)
        swap(self.curve, other.curve)
        swap(self.curve_past, other.curve_past)
        swap(self.curve_future, other.curve_future)
        swap(self.graph, other.graph)
        swap(self.graph_hist, other.graph_hist)
        swap(self.order, other.order)
        swap(self.redo_order, other.redo_order)
        swap(self.sheet_text, other.sheet_text)
        swap(self.dialogue_text, other.dialogue_text)
        swap(self.asset_text, other.asset_text)
        swap(self.shelf.past, other.asset_past)
        swap(self.shelf.future, other.asset_future)
        swap(self.names, other.names)
        swap(self.names_past, other.names_past)
        swap(self.names_future, other.names_future)
        self.names_seen += 1
        swap(self.materials, other.materials)
        swap(self.mat_past, other.mat_past)
        swap(self.mat_future, other.mat_future)
        swap(self.sheet_past, other.sheet_past)
        swap(self.sheet_future, other.sheet_future)
        swap(self.dialogue_past, other.dialogue_past)
        swap(self.dialogue_future, other.dialogue_future)
        swap(self.tables, other.tables)
        swap(self.table_past, other.table_past)
        swap(self.table_future, other.table_future)
        swap(self.base_text, other.base_text)
        swap(self.lineage, other.lineage)
        self.forget_kept()  # they name bodies and tables of the other scene
        if not same:
            self.selection = List[Int64]()  # so does the selection: a handle may be another body's here

    def _new_step(mut self, kind: StepKind):
        self.order.append(kind)
        self.scene_future = List[SceneState]()
        self.redo_order = List[StepKind]()
        self.curve_future = List[CurveStep]()
        self.shelf.future = List[ShelfStep]()
        self.names_future = List[List[NameChange]]()
        self.mat_future = List[MaterialStep]()
        if kind != StepKind.sheet:
            self.sheet_future = List[SheetStep]()
        if kind != StepKind.dialogue:
            self.dialogue_future = List[SheetStep]()
        if kind != StepKind.table:
            self.table_future = List[TableStep]()
        if kind != StepKind.graph:
            self.graph_hist.future = List[String]()
            self.graph_hist.last_key = String()  # a drag does not merge across an unrelated step

    def reset_history(mut self):
        """Forget every undo and redo step (a reload replaced the world; the steps name bodies of the old one)."""
        self.log = UndoLog()
        self.curve_past = List[CurveStep]()
        self.curve_future = List[CurveStep]()
        self.graph_hist = GraphHistory()
        self.shelf.past = List[ShelfStep]()
        self.shelf.future = List[ShelfStep]()
        self.mat_past = List[MaterialStep]()
        self.mat_future = List[MaterialStep]()
        self.sheet_past = List[SheetStep]()
        self.sheet_future = List[SheetStep]()
        self.dialogue_past = List[SheetStep]()
        self.dialogue_future = List[SheetStep]()
        self.tables = List[EdTable]()
        self.table_past = List[TableStep]()
        self.table_future = List[TableStep]()
        self.order = List[StepKind]()
        self.redo_order = List[StepKind]()
        self.scene_past = List[SceneState]()
        self.scene_future = List[SceneState]()

    # ---- imported assets (step 6a): a change is a ShelfStep in the same history as the world's

    def asset_apply(mut self, st: ShelfState) raises:
        """Make the asset rows and sources `st` and rebuild (only what changed is imported again)."""
        self.asset_text = st.asset_text
        self.shelf.set_sources(st.sources.copy())

    def asset_commit(mut self, before: ShelfState) raises:
        """Record the change from `before` to the current rows and sources as one undo step."""
        self.shelf.past.append(ShelfStep(before.copy(), self.shelf.state(self.asset_text)))
        self._new_step(StepKind.asset)

    def asset_import(mut self, args: List[String]) raises:
        """asset_import <path> <sha256>: import the source with these bytes (new bytes for a path already imported
        replace the old ones, its settings stay). A failed import stays in the list with its reason, as in `ludens
        import`; the line is refused only when the path, the SHA-256 or the bytes are wrong."""
        if len(args) != 2:
            raise Error("asset_import: usage: asset_import <path> <sha256>")
        if self.playing:
            raise Error("asset_import refused while playing; stop first")
        var path = args[0]
        check_asset_path(path, "asset_import")
        check_sha(args[1], "asset_import")
        if self.shelf.blob_index(args[1]) < 0:
            raise Error("asset_import: the bytes of " + args[1] + " are not loaded (pick the file again)")
        var before = self.shelf.state(self.asset_text)
        var sources = self.shelf.sources.copy()
        var at = self.shelf.find(path)
        if at >= 0:
            if sources[at].sha == args[1]:
                raise Error("asset_import: `" + path + "` already has these bytes")
            sources[at].sha = args[1]
        else:
            if len(sources) >= MAX_SHELF_SOURCES:
                raise Error("asset_import: a scene imports at most " + String(MAX_SHELF_SOURCES) + " sources")
            var settings = self.shelf.sidecar(path)  # natively the `<path>.import` sidecar comes with it, as in `ludens import`
            var j = len(sources)
            while j > 0 and sources[j - 1].path > path:
                j -= 1
            sources.insert(j, ShelfSource(path, args[1], settings))
        var text = self.asset_text
        var named = False
        for r in scene_asset_rows(text):
            if r.text == path:
                named = True
        if not named:
            # a new string, not `text += ...`: growing this copy of self.asset_text in place asked tcmalloc for 24 GiB once
            # the text passed 580 bytes (seen on Mojo 1.2.0, tests/editor_shelf.mojo)
            text = text + "asset." + asset_free_name(text, path) + " = " + path + "\n"
        try:
            self.asset_apply(ShelfState(text, sources^))
        except e:
            self.asset_apply(before)
            raise Error("asset_import: " + String(e))
        self.asset_commit(before)

    def asset_settings(mut self, args: List[String]) raises:
        """asset_settings <path> [<key>=<value>...]: replace the source's import settings and import it again (`ludens
        bake`). Settings the importer refuses (an unknown key, a value out of range) refuse the line and change nothing."""
        if len(args) < 1:
            raise Error("asset_settings: usage: asset_settings <path> [<key>=<value>...]")
        if self.playing:
            raise Error("asset_settings refused while playing; stop first")
        var at = self.shelf.find(args[0])
        if at < 0:
            raise Error("asset_settings: `" + args[0] + "` is not imported")
        var text = asset_settings_text(args, "asset_settings")
        if self.shelf.sources[at].settings == text:
            raise Error("asset_settings: `" + args[0] + "` already has these settings")
        var before = self.shelf.state(self.asset_text)
        var sources = self.shelf.sources.copy()
        sources[at].settings = text
        self.asset_apply(ShelfState(self.asset_text, sources^))
        var bad = asset_settings_failure(self.shelf, args[0])
        if bad.byte_length() > 0:
            self.asset_apply(before)
            raise Error("asset_settings: " + args[0] + ": " + bad)
        self.asset_commit(before)

    def asset_remove(mut self, args: List[String]) raises:
        """asset_remove <path>: remove the source and every `asset.<name>` row naming it (undo brings both back)."""
        if len(args) != 1:
            raise Error("asset_remove: usage: asset_remove <path>")
        if self.playing:
            raise Error("asset_remove refused while playing; stop first")
        var at = self.shelf.find(args[0])
        var named = False
        for r in scene_asset_rows(self.asset_text):
            if r.text == args[0]:
                named = True
        if at < 0 and not named:
            raise Error("asset_remove: `" + args[0] + "` is not an asset of this scene")
        var before = self.shelf.state(self.asset_text)
        var sources = self.shelf.sources.copy()
        if at >= 0:
            _ = sources.pop(at)
        self.asset_apply(ShelfState(asset_rows_without(self.asset_text, args[0]), sources^))
        self.asset_commit(before)

    # ---- names and groups (editor/names.mojo)

    def names_commit(mut self, var changes: List[NameChange], what: String) raises:
        """Give the bodies these names and groups, as one undo step. Refused while playing, and when nothing changes."""
        if self.playing:
            raise Error(what + " refused while playing; stop first")
        var some = False
        for c in changes:
            some = some or c.before != c.after
        if not some:
            raise Error(what + ": nothing changes")
        self.names.apply(changes, True)
        self.names_seen += 1
        self.names_past.append(changes^)
        self._new_step(StepKind.names)

    def names_put(mut self, var names: NameTable):
        """The names of a scene that was loaded."""
        self.names = names^
        self.names_seen += 1

    def copied(mut self, src: Int64, dst: Int64):
        """Body `dst` is a copy of `src`: it looks like it, and has its name and group."""
        self.materials.copy_use(src, dst)
        self.names.copy_use(src, dst)
        self.names_seen += 1

    # ---- draw materials (step 6b): a command edits a copy of the table and hands it here

    def material_commit(mut self, var edited: MaterialTable, what: String) raises:
        """Make `edited` the material table, as one undo step. Refused while playing, and when nothing changes."""
        if self.playing:
            raise Error(what + " refused while playing; stop first")
        if edited == self.materials:
            raise Error(what + ": nothing changes")
        var before = self.materials.copy()
        self.materials = edited^
        self.mat_past.append(MaterialStep(before^, self.materials.copy()))
        self._new_step(StepKind.material)

    # ---- the event sheet (#24): a command rewrites the sheet's lines and hands the text here

    def sheet_commit(mut self, var edited: String, what: String) raises:
        """Make `edited` the scene's event sheet, as one undo step. Refused while playing, when nothing changes, and when the sheet's
        own parser (with `@<i>` bodies replaced by handles) rejects it: its message names the line and the event."""
        if self.playing:
            raise Error(what + " refused while playing; stop first")
        var before = sheet_join(sheet_lines(self.sheet_text))
        if edited == before:
            raise Error(what + ": nothing changes")
        if edited.byte_length() > 0:
            # a body deleted after a line was written leaves `@<i>` naming nothing (editor/checks.mojo lists it): an edit
            # may keep such words, so they can be fixed one line at a time, but may not add one
            var bodies = len(self.world.bodies())
            var lenient = sheet_missing_refs(edited, bodies) <= sheet_missing_refs(before, bodies)
            var views = self.cell_views(edited)  # the same holds for a table's cell
            var cells_ok = missing_cells(edited, views) <= missing_cells(before, self.cell_views(before))
            var handled = sheet_with_handles(edited, self.world.bodies(), lenient)
            try:
                _ = Sheet.parse(sheet_with_cells(handled, views, cells_ok))
            except e:
                # a cell's number that its line does not take (0 for `tick_mod`) was there before this edit: the 問題 page
                # lists it, and the other lines stay editable
                if not cells_ok or not self._cells_refused(before):
                    raise Error(what + ": " + String(e))
                try:
                    _ = Sheet.parse(sheet_with_cells(handled, List[TableView](), True))
                except e2:
                    raise Error(what + ": " + String(e2))
        self.sheet_past.append(SheetStep(before.copy(), edited.copy()))
        self.sheet_text = edited^
        self._new_step(StepKind.sheet)

    def _cells_refused(self, sheet: String) -> Bool:
        """Whether a line of `sheet` does not take the number its table cell holds, and nothing else is wrong."""
        try:
            var handled = sheet_with_handles(sheet, self.world.bodies(), True)
            _ = Sheet.parse(sheet_with_cells(handled, List[TableView](), True))
            try:
                _ = Sheet.parse(sheet_with_cells(handled, self.cell_views(handled), True))
            except:
                return True
        except:
            pass
        return False

    # ---- data tables (step 14a, T35): which files, and the edited cells as overrides; the files are not rewritten

    def table_texts(self, i: Int) raises -> Tuple[String, String]:
        """The schema's and the table's text of table i, from the shelf (by SHA-256). Raises when the bytes are not loaded."""
        ref t = self.tables[i]
        var a = self.shelf.blob_index(t.schema_sha)
        var b = self.shelf.blob_index(t.table_sha)
        if a < 0 or b < 0:
            raise Error(t.name + ": the files are not loaded (open " + t.table_path + " and " + t.schema_path + " again)")
        return (String(unsafe_from_utf8=self.shelf.blobs[a].data), String(unsafe_from_utf8=self.shelf.blobs[b].data))

    def table_view_of(self, i: Int) raises -> TableView:
        var txt = self.table_texts(i)
        return table_view(self.tables[i].name, txt[0], txt[1], self.tables[i].gone, self.tables[i].keys, self.tables[i].values)

    def table_file(self, i: Int) raises -> String:
        """The `.table` of table i with its edits written in: what 匯出 saves."""
        ref t = self.tables[i]
        return apply_overrides(self.table_texts(i)[1], t.name, t.gone, t.keys, t.values)

    def _table_commit(mut self, var after: List[EdTable], what: String, linked: Bool = False) raises:
        if same_tables(after, self.tables):
            raise Error(what + ": nothing changes")
        self.table_past.append(TableStep(self.tables.copy(), after.copy(), linked))
        self.tables = after^
        self._new_step(StepKind.table)

    def table_open(mut self, args: List[String]) raises:
        """table_open <schema path> <sha256> <table path> <sha256>: edit this table (its bytes already in the shelf). The
        schema must parse; the table may have errors (the page shows them). Opening a table of a name already open
        replaces its files and keeps its edits."""
        if len(args) != 4:
            raise Error("table_open: usage: table_open <schema path> <sha256> <table path> <sha256>")
        if self.playing:
            raise Error("table_open refused while playing; stop first")
        check_table_path(args[0], ".schema", "table_open")
        check_table_path(args[2], ".table", "table_open")
        check_sha(args[1], "table_open")
        check_sha(args[3], "table_open")
        var name = table_name_of(args[2])
        if table_name_of(args[0]) != name:
            raise Error("table_open: `" + args[0] + "` and `" + args[2] + "` are not the same table")
        if self.shelf.blob_index(args[1]) < 0 or self.shelf.blob_index(args[3]) < 0:
            raise Error("table_open: the bytes are not loaded (pick the files again)")
        var after = self.tables.copy()
        var t = table_find(after, name)
        var nt = EdTable(name, args[0], args[1], args[2], args[3])
        if t >= 0:
            nt.keys = after[t].keys.copy()
            nt.values = after[t].values.copy()
            nt.gone = after[t].gone.copy()
            after[t] = nt^
        else:
            if len(after) >= MAX_TABLES:
                raise Error("table_open: a scene edits at most " + String(MAX_TABLES) + " tables")
            after.append(nt^)
            t = len(after) - 1
        var keep = self.tables.copy()
        self.tables = after.copy()
        try:
            var v = self.table_view_of(t)
            if v.fields() == 0 or v.schema.table != name:
                raise Error("`" + args[0] + "` declares no fields of table `" + name + "`" + (" (" + v.loose[0] + ")" if len(v.loose) > 0 else String()))
        except e:
            self.tables = keep^
            raise Error("table_open: " + String(e))
        self.tables = keep^
        self._table_commit(after^, "table_open")

    def table_set(mut self, args: List[String]) raises:
        """table_set <table> <entry> <field> <text...>: one cell. Refused when the value is not legal for the field (kind,
        range, word) or nothing changes; a value equal to the file's row drops the edit. An entry added here has no file
        value to go back to: all its cells are edits. While playing (#119) it takes effect between two frames, is no undo
        step, and `stop` puts the tables back and offers it with the changed bodies (`keep_tuned`)."""
        if len(args) < 4:
            raise Error("table_set: usage: table_set <table> <entry> <field> <value>")
        if self.replaying:
            raise Error("table_set refused while playing a report; stop first")
        var text = args[3]
        for i in range(4, len(args)):
            text += " " + args[i]
        var after = self.tables.copy()
        var was = self._cell_set(after, args[0], args[1], args[2], text)
        if not self.playing:
            self._table_commit(after^, "table_set")
            return
        if same_tables(after, self.tables):
            raise Error("table_set: nothing changes")
        self._play_cell(after^, args[0], args[1], args[2], text, was)

    def _cell_set(self, mut after: List[EdTable], table: String, entry: String, field: String, text: String) raises -> String:
        """Set one cell of `after`, the tables with edits still to be committed. Gives the text it had."""
        var t = table_find(after, table)
        if t < 0:
            raise Error("table_set: no table `" + table + "` is open")
        check_cell_key(entry, field, "table_set")
        if text.byte_length() > MAX_TABLE_VALUE:
            raise Error("table_set: a value is at most " + String(MAX_TABLE_VALUE) + " bytes")
        var txt = self.table_texts(t)
        var added = after[t].added(entry)
        var base = table_view(table, txt[0], txt[1], after[t].gone, after[t].keys.copy() if added else List[String](), after[t].values.copy() if added else List[String]())
        try:
            check_cell_value(base, entry, field, text)
        except e:
            raise Error("table_set " + table + "." + entry + "." + field + ": " + String(e))
        var key = entry + "." + field
        var k = after[t].find(key)
        var was = base.cell(base.entry(entry).value(), base.schema.find(field).value())  # check_cell_value found both
        var before = after[t].values[k] if k >= 0 else was.text
        if text == was.text and was.error.byte_length() == 0:
            if k >= 0 and not added:
                _ = after[t].keys.pop(k)
                _ = after[t].values.pop(k)
        elif k >= 0:
            after[t].values[k] = text
        else:
            after[t].keys.append(key)
            after[t].values.append(text)
        return before^

    def _table_named(self, name: String, what: String) raises -> Int:
        if self.playing:
            raise Error(what + " refused while playing; stop first")
        var t = table_find(self.tables, name)
        if t < 0:
            raise Error(what + ": no table `" + name + "` is open")
        return t

    def table_add(mut self, args: List[String]) raises:
        """table_add <table> <new entry> [<entry>]: a new entry at the end of the table: empty (the schema's defaults; `ludens
        check` names what a required field lacks) or with the rows another entry has now. It does not follow that one later."""
        if len(args) != 2 and len(args) != 3:
            raise Error("table_add: usage: table_add <table> <new entry> [<entry>]")
        var t = self._table_named(args[0], "table_add")
        if args[1] == "schema":
            raise Error("table_add: `schema` is reserved: it is not an entry id")
        if not entry_id_ok(args[1]):
            raise Error("table_add: `" + args[1] + "` is not an entry id: at most 64 letters, digits, _ and -")
        var text = self.table_file(t)
        if len(entry_rows(text, args[0], args[1])) > 0:
            raise Error("table_add: table `" + args[0] + "` already has an entry `" + args[1] + "`")
        var rows = List[Tuple[String, String]]()
        if len(args) == 3:
            rows = entry_rows(text, args[0], args[2])
            if len(rows) == 0:
                raise Error("table_add: table `" + args[0] + "` has no entry `" + args[2] + "`")
        if text.count("\n") + 2 + len(rows) > MAX_TABLE_ROWS:
            raise Error("table_add: a table has at most " + String(MAX_TABLE_ROWS) + " lines")
        var after = self.tables.copy()
        after[t].keys.append(args[1])
        after[t].values.append("+")
        for r in rows:
            if r[0].byte_length() > 0:
                after[t].keys.append(args[1] + r[0])
                after[t].values.append(r[1])
        self._table_commit(after^, "table_add")

    def table_remove(mut self, args: List[String]) raises:
        """table_remove <table> <entry>: delete an entry. What refers to it stays as it is; `ludens check` names it."""
        if len(args) != 2:
            raise Error("table_remove: usage: table_remove <table> <entry>")
        var t = self._table_named(args[0], "table_remove")
        if len(entry_rows(self.table_file(t), args[0], args[1])) == 0:
            raise Error("table_remove: table `" + args[0] + "` has no entry `" + args[1] + "`")
        var after = self.tables.copy()
        after[t].forget(args[1])
        if len(entry_rows(self.table_texts(t)[1], args[0], args[1])) > 0 and args[1] not in after[t].gone:
            after[t].gone.append(args[1])
        self._table_commit(after^, "table_remove")

    def table_close(mut self, args: List[String]) raises:
        """table_close <table>: stop editing it; its edits go too (an undo brings them back)."""
        if len(args) != 1:
            raise Error("table_close: usage: table_close <table>")
        if self.playing:
            raise Error("table_close refused while playing; stop first")
        var t = table_find(self.tables, args[0])
        if t < 0:
            raise Error("table_close: no table `" + args[0] + "` is open")
        var after = self.tables.copy()
        _ = after.pop(t)
        self._table_commit(after^, "table_close")

    # ---- the dialogue (#161, #10): the same line commands as the sheet, checked by the dialogue's own parser

    def dialogue_commit(mut self, var edited: String, what: String) raises:
        """Make `edited` the scene's dialogue, as one undo step. Refused while playing, when nothing changes, and when
        game/dialogue_text.mojo `parse` rejects it (a section twice, a choice with no line above it, a `->` to no section):
        its message names the line."""
        if self.playing:
            raise Error(what + " refused while playing; stop first")
        var before = sheet_join(sheet_lines(self.dialogue_text))
        if edited == before:
            raise Error(what + ": nothing changes")
        if edited.byte_length() > 0:
            try:
                var flags = Flags()
                _ = parse_dialogue(edited, "dlg", flags)
            except e:
                raise Error(what + ": " + String(e))
        self.dialogue_past.append(SheetStep(before.copy(), edited.copy()))
        self.dialogue_text = edited^
        self._new_step(StepKind.dialogue)

    # ---- the curve (#19): every edit is one step in the same history as the world's

    def curve_edit(mut self, op: CurveOp, idx: Int, point: Vec3, key: Int = 0) raises:
        """Insert a point at `idx`, move point `idx` to `point`, or remove point `idx`."""
        if self.playing:
            raise Error("edit refused while playing; stop first")
        var n = len(self.curve)
        if op == CurveOp.insert:
            if idx < 0 or idx > n:
                raise Error("curve: insert index " + String(idx) + " is outside 0.." + String(n))
            self.curve.insert(idx, point)
            self.curve_past.append(CurveStep(CurveOp.insert, idx, Vec3(0, 0, 0, 0), point, key))
        elif op == CurveOp.move:
            if idx < 0 or idx >= n:
                raise Error("curve: point " + String(idx) + " does not exist (" + String(n) + " points)")
            var before = self.curve[idx]
            if before == point:
                return
            self.curve[idx] = point
            var merge = (
                key != 0 and len(self.order) > 0 and self.order[len(self.order) - 1] == StepKind.curve and len(self.curve_past) > 0
                and self.curve_past[len(self.curve_past) - 1].op == CurveOp.move and self.curve_past[len(self.curve_past) - 1].idx == idx
                and self.curve_past[len(self.curve_past) - 1].key == key and len(self.redo_order) == 0
            )
            if merge:
                self.curve_past[len(self.curve_past) - 1].after = point
                if self.curve_past[len(self.curve_past) - 1].before == point:  # dragged back to where it started
                    _ = self.curve_past.pop()
                    _ = self.order.pop()
                return
            self.curve_past.append(CurveStep(CurveOp.move, idx, before, point, key))
        else:
            if idx < 0 or idx >= n:
                raise Error("curve: point " + String(idx) + " does not exist (" + String(n) + " points)")
            var before = self.curve[idx]
            _ = self.curve.pop(idx)
            self.curve_past.append(CurveStep(CurveOp.remove, idx, before, Vec3(0, 0, 0, 0), key))
        self._new_step(StepKind.curve)

    # ---- the node graph (#20): snapshot steps in the same history; an edit is made on a copy first, so a failing
    # command leaves the graph and the history as they were

    def graph_commit(mut self, var edited: Graph, merge_key: String = String()) raises:
        var before = len(self.graph_hist.past)
        self.graph_hist.record(self.graph, merge_key)
        self.graph = edited^
        if len(self.graph_hist.past) > before:  # a merged drag adds no step
            self.order.append(StepKind.graph)
            self.redo_order = List[StepKind]()
            self.scene_future = List[SceneState]()
            self.curve_future = List[CurveStep]()
            self.shelf.future = List[ShelfStep]()
            self.mat_future = List[MaterialStep]()
            self.sheet_future = List[SheetStep]()
            self.dialogue_future = List[SheetStep]()
            self.table_future = List[TableStep]()

    def _curve_apply(mut self, st: CurveStep, forward: Bool) raises:
        if st.op == CurveOp.move:
            self.curve[st.idx] = st.after if forward else st.before
        elif (st.op == CurveOp.insert) == forward:
            self.curve.insert(st.idx, st.after if st.op == CurveOp.insert else st.before)
        else:
            _ = self.curve.pop(st.idx)

    def undo(mut self) raises -> Bool:
        """Undo the latest step of either history. False when there is nothing to undo."""
        if len(self.order) == 0:
            return False
        self.undos += 1
        var kind = self.order[len(self.order) - 1]
        if kind == StepKind.scene:  # each scene has its own history: this one's steps stay in it for the redo
            var was = self.scene_past.pop()
            self._swap_scene(was)
            self.scene_future.append(was^)
            self.redo_order.append(kind)
            return True
        if kind == StepKind.world:
            if not self.log.undo(self.world):
                return False
        elif kind == StepKind.graph:
            if not self.graph_hist.undo(self.graph):
                return False
        elif kind == StepKind.asset:
            var st = self.shelf.past.pop()
            self.asset_apply(st.before)
            self.shelf.future.append(st^)
        elif kind == StepKind.material:
            var st = self.mat_past.pop()
            swap(self.materials, st.after)  # as it is now, with the copies made since (`copy_use`): a redo gives that back
            self.materials = st.before.copy()
            self.mat_future.append(st^)
        elif kind == StepKind.names:
            var st = self.names_past.pop()
            self.names.apply(st, False)
            self.names_seen += 1
            self.names_future.append(st^)
        elif kind == StepKind.sheet:
            var st = self.sheet_past.pop()
            self.sheet_text = st.before.copy()
            self.sheet_future.append(st^)
        elif kind == StepKind.dialogue:
            var st = self.dialogue_past.pop()
            self.dialogue_text = st.before.copy()
            self.dialogue_future.append(st^)
        elif kind == StepKind.table:
            var st = self.table_past.pop()
            self.tables = st.before.copy()
            self.table_future.append(st^)
        else:
            var st = self.curve_past.pop()
            self._curve_apply(st, False)
            self.curve_future.append(st^)
        _ = self.order.pop()
        self.redo_order.append(kind)
        if kind == StepKind.sheet and self.sheet_future[len(self.sheet_future) - 1].linked:
            _ = self.undo()  # the world step that moved the bodies
        elif kind == StepKind.table and self.table_future[len(self.table_future) - 1].linked:
            _ = self.undo()  # the bodies `keep_tuned` changed with it
        return True

    def drop_step(mut self) raises:
        """Take the latest step back for good: a drag puts another in its place (`Journal.run_whole`). Not an undo: there
        is nothing to redo, and `undos` does not count it."""
        if self.undo():
            self.undos -= 1
            self.redo_order = List[StepKind]()

    def redo(mut self) raises -> Bool:
        if len(self.redo_order) == 0:
            return False
        self.undos += 1
        var kind = self.redo_order[len(self.redo_order) - 1]
        if kind == StepKind.scene:
            _ = self.redo_order.pop()
            var next = self.scene_future.pop()
            self._swap_scene(next)
            self.scene_past.append(next^)
            return True
        if kind == StepKind.world:
            if not self.log.redo(self.world):
                return False
        elif kind == StepKind.graph:
            if not self.graph_hist.redo(self.graph):
                return False
        elif kind == StepKind.asset:
            var st = self.shelf.future.pop()
            self.asset_apply(st.after)
            self.shelf.past.append(st^)
        elif kind == StepKind.material:
            var st = self.mat_future.pop()
            swap(self.materials, st.before)
            self.materials = st.after.copy()
            self.mat_past.append(st^)
        elif kind == StepKind.names:
            var st = self.names_future.pop()
            self.names.apply(st, True)
            self.names_seen += 1
            self.names_past.append(st^)
        elif kind == StepKind.sheet:
            var st = self.sheet_future.pop()
            self.sheet_text = st.after.copy()
            self.sheet_past.append(st^)
        elif kind == StepKind.dialogue:
            var st = self.dialogue_future.pop()
            self.dialogue_text = st.after.copy()
            self.dialogue_past.append(st^)
        elif kind == StepKind.table:
            var st = self.table_future.pop()
            self.tables = st.after.copy()
            self.table_past.append(st^)
        else:
            var st = self.curve_future.pop()
            self._curve_apply(st, True)
            self.curve_past.append(st^)
        _ = self.redo_order.pop()
        self.order.append(kind)
        if (
            kind == StepKind.world and len(self.redo_order) > 0 and self.redo_order[len(self.redo_order) - 1] == StepKind.sheet
            and self.sheet_future[len(self.sheet_future) - 1].linked
        ):
            _ = self.redo()  # its renumbered sheet
        elif (
            kind == StepKind.world and len(self.redo_order) > 0 and self.redo_order[len(self.redo_order) - 1] == StepKind.table
            and self.table_future[len(self.table_future) - 1].linked
        ):
            _ = self.redo()  # the table cells kept with it
        return True

    def can_undo(self) -> Bool:
        return len(self.order) > 0

    def can_redo(self) -> Bool:
        return len(self.redo_order) > 0

    def undo_name(self) -> String:
        if len(self.order) == 0:
            return String()
        var k = self.order[len(self.order) - 1]
        if k == StepKind.world:
            return self.log.undo_name()
        if k == StepKind.asset:
            return String("asset")
        if k == StepKind.material:
            return String("material")
        if k == StepKind.sheet:
            if self.sheet_past[len(self.sheet_past) - 1].linked:
                return self.log.undo_name()  # the delete or add it belongs to
            return String("sheet")
        if k == StepKind.dialogue:
            return String("dialogue")
        if k == StepKind.table:
            if self.table_past[len(self.table_past) - 1].linked:
                return self.log.undo_name()
            return String("table")
        if k == StepKind.scene:
            return String("merge")
        return String("graph") if k == StepKind.graph else String("curve")
