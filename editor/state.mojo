"""The editor's state: the world being edited and its undo history (ludens-engine #6, #10).

Undo and redo are the engine's transaction layer (`embed.undo.UndoLog`, ludens-core 17.43): a command opens a
transaction, tells the editor which bodies it is about to change, changes them, and commits; the log keeps each
body's record from before and after, so one mechanism covers every kind of edit. Commands do not touch the log
directly; they use `begin`, `touch`, `created` and `commit` here, and `Registry.run` aborts an open transaction when
a command fails, so a failed command leaves the world and the history as they were."""
from editor.curve import CurveStep, CURVE_INSERT, CURVE_MOVE, CURVE_REMOVE  # the ops re-exported for the built-ins (R4)

# Editor.order / redo_order: which history the latest step belongs to
comptime STEP_WORLD = 0  # an undo transaction on the world (UndoLog)
comptime STEP_CURVE = 1  # a curve edit (CurveStep)
comptime STEP_GRAPH = 2  # a node-graph snapshot (GraphHistory)
comptime STEP_MATERIAL = 3  # a material table snapshot (#16)
comptime STEP_TILES = 4  # a tile map snapshot (#150)
comptime SNAP_EVERY = 30  # play frames between the timeline's snapshots: a seek runs at most this many frames
from editor.graph import Graph, GraphHistory
from editor.materials import MaterialDef, MaterialTable, check_name, kind_name, kind_of, next_kind  # re-exported for the built-ins (R4)
from editor.tiles import (  # re-exported for the built-ins (R4)
    PLAIN_TILES, TERRAIN_GRASS, TERRAIN_WATER, TILE_PX, TileDoc, default_rects, rects_from_words, rects_text,
)
from embed.undo import UndoLog
from embed.world import EmbedWorld
from geometry.trig import cos, sin
from geometry.vec import Real, Vec3
from procedural.camera_math import CameraPose, look_rotation
from std.collections import Dict


struct GuiStore(Copyable, Movable):
    """What the GUI keeps between frames for the panels (#10): a panel is stateless (`editor.ext.Panel.draw` takes
    `self` read-only), so its scroll position, the field being dragged and the orbit camera live here, by name."""
    var reals: Dict[String, Float64]
    var texts: Dict[String, String]  # text being typed into a field, by the field's key

    def __init__(out self):
        self.reals = Dict[String, Float64]()
        self.texts = Dict[String, String]()

    def text(self, key: String) -> String:
        var v = self.texts.get(key)
        return v.value() if v else String()

    def set_text(mut self, key: String, value: String):
        self.texts[key] = value

    def get(self, key: String, default: Float64 = 0.0) -> Float64:
        var v = self.reals.get(key)
        return v.value() if v else default

    def set(mut self, key: String, value: Float64):
        self.reals[key] = value

    def flag(self, key: String) -> Bool:
        return self.get(key) != 0.0

    def set_flag(mut self, key: String, on: Bool):
        self.set(key, 1.0 if on else 0.0)


struct Editor(Movable):
    var world: EmbedWorld
    var log: UndoLog
    var playing: Bool
    var play_blob: List[UInt8]  # the world as it was when play started
    var play_frame: Int  # play frames (`tick` units) since play started: where the timeline is
    var play_len: Int  # the furthest play frame reached: the timeline's length
    var play_snaps: List[List[UInt8]]  # the world at play frames 0, SNAP_EVERY, 2 SNAP_EVERY, ... (taken as they pass)
    var selection: List[Int64]  # selected body handles, in selection order
    var messages: List[String]  # errors and notices for the log panel, oldest first
    var curve: List[Vec3]  # the curve being edited (#19)
    var curve_past: List[CurveStep]
    var curve_future: List[CurveStep]
    var graph: Graph  # the node graph being edited (#20)
    var graph_hist: GraphHistory
    var order: List[Int]  # kind of each undo step, oldest first: 0 = world (UndoLog), 1 = curve, 2 = graph
    var redo_order: List[Int]
    var steps_at_begin: Int
    var sheet_text: String  # the scene's event sheet as authored (bodies as `@<i>`); empty = none
    var asset_text: String  # the scene's `asset.<name> = <path>` rows as authored (editor.scene_text); empty = none
    var gui: GuiStore  # panel state between frames (#10)
    var requests: List[String]  # command lines a panel asked for this frame; the GUI runs them through the registry
    var request_keys: List[Int]  # the drag each request belongs to (0 = none), parallel to `requests`
    var merge_key: Int  # != 0 while a drag is going on: `begin` merges the drag's transactions into one undo step
    var materials: MaterialTable  # the scene's materials and which body uses which (#16)
    var mat_past: List[MaterialTable]  # the table before each material step, oldest first
    var mat_future: List[MaterialTable]
    var mat_keys: List[Int]  # the drag key of each step in mat_past (0 = none): a drag is one step
    var tiles: TileDoc  # the scene's tile map (#150)
    var tile_past: List[TileDoc]  # the map before each tile step, oldest first
    var tile_future: List[TileDoc]
    var tile_keys: List[Int]  # the drag key of each step in tile_past: a painted stroke is one step

    def __init__(out self, var world: EmbedWorld):
        self.world = world^
        self.log = UndoLog()
        self.playing = False
        self.play_blob = List[UInt8]()
        self.play_frame = 0
        self.play_len = 0
        self.play_snaps = List[List[UInt8]]()
        self.selection = List[Int64]()
        self.messages = List[String]()
        self.curve = List[Vec3]()
        self.curve_past = List[CurveStep]()
        self.curve_future = List[CurveStep]()
        self.graph = Graph(String("graph"))
        self.graph_hist = GraphHistory()
        self.order = List[Int]()
        self.redo_order = List[Int]()
        self.steps_at_begin = 0
        self.sheet_text = String()
        self.asset_text = String()
        self.gui = GuiStore()
        self.requests = List[String]()
        self.request_keys = List[Int]()
        self.merge_key = 0
        self.materials = MaterialTable()
        self.mat_past = List[MaterialTable]()
        self.mat_future = List[MaterialTable]()
        self.mat_keys = List[Int]()
        self.tiles = TileDoc()
        self.tile_past = List[TileDoc]()
        self.tile_future = List[TileDoc]()
        self.tile_keys = List[Int]()

    def __init__(out self, *, deinit move: Self):
        self.world = move.world^
        self.log = move.log^
        self.playing = move.playing
        self.play_blob = move.play_blob^
        self.play_frame = move.play_frame
        self.play_len = move.play_len
        self.play_snaps = move.play_snaps^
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
        self.sheet_text = move.sheet_text^
        self.asset_text = move.asset_text^
        self.gui = move.gui^
        self.requests = move.requests^
        self.request_keys = move.request_keys^
        self.merge_key = move.merge_key
        self.materials = move.materials^
        self.mat_past = move.mat_past^
        self.mat_future = move.mat_future^
        self.mat_keys = move.mat_keys^
        self.tiles = move.tiles^
        self.tile_past = move.tile_past^
        self.tile_future = move.tile_future^
        self.tile_keys = move.tile_keys^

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

    def _play_frame(mut self) raises:
        """One play frame (one `tick`): a frame of 1/60 s through the world's fixed-step accumulator. The timeline keeps
        the world at every SNAP_EVERY-th frame, taken before the frame runs, so a seek starts from the same bytes."""
        if self.play_frame % SNAP_EVERY == 0 and len(self.play_snaps) == self.play_frame // SNAP_EVERY:
            self.play_snaps.append(self.world.save())
        for _ in range(self.world.ticks_due(1.0 / 60.0)):
            self.world.physics_tick()
        self.play_frame += 1
        if self.play_frame > self.play_len:
            self.play_len = self.play_frame

    def play_ticks(mut self, n: Int) raises:
        if not self.playing:
            raise Error("play: not playing")
        for _ in range(n):
            self._play_frame()

    def play_seek(mut self, frame: Int) raises:
        """Put the world at play frame `frame` (0 .. play_len, ludens-core 17.39 `seek`): load the nearest snapshot at or
        before it and run the frames after it, the same frames that ran to get there, so the world is bit for bit the
        one play passed through. Nothing is edited while playing, so every frame up to play_len is reachable again."""
        if not self.playing:
            raise Error("seek: not playing")
        if frame < 0 or frame > self.play_len:
            raise Error("seek: frame " + String(frame) + " is outside 0.." + String(self.play_len))
        var k = min(frame // SNAP_EVERY, len(self.play_snaps) - 1)
        if k < 0:
            return  # nothing has run since play started: the world is at frame 0
        self.world.load(self.play_snaps[k])
        self.play_frame = k * SNAP_EVERY
        while self.play_frame < frame:
            self._play_frame()

    def play_stop(mut self) raises:
        """Restore the snapshot taken by `play_begin`; the world hash is the one it had before play."""
        if not self.playing:
            raise Error("play: not playing")
        self.world.load(self.play_blob)
        self.play_blob = List[UInt8]()
        self.playing = False
        self.play_frame = 0
        self.play_len = 0
        self.play_snaps = List[List[UInt8]]()

    # ---- the GUI (#10): panels ask for commands, they do not run them

    def request(mut self, line: String, drag: Int = 0):
        """Queue a command line (`move_body 3 0 1 0`, `select 2`, `undo`); the GUI runs it through the registry after the
        panels have drawn, exactly as `ludens script` would run the same line. `drag` != 0 names a continuous drag: its
        edits merge into one undo step and the GUI keeps only its last line in the journal."""
        self.requests.append(line)
        self.request_keys.append(drag)

    def orbit_camera(self, aspect: Real) -> CameraPose:
        """The viewport's camera: it orbits (`cam.tx`, `cam.ty`, `cam.tz`) at `cam.dist` metres, `cam.yaw` and `cam.pitch` radians."""
        var yaw = Real(self.gui.get("cam.yaw", 0.6))
        var pitch = Real(self.gui.get("cam.pitch", 0.35))
        var dist = Real(self.gui.get("cam.dist", 22.0))
        var target = Vec3(Real(self.gui.get("cam.tx", 0.0)), Real(self.gui.get("cam.ty", 3.0)), Real(self.gui.get("cam.tz", 0.0)), 0.0)
        var back = Vec3(sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch), 0.0)
        var eye = target + back * dist
        return CameraPose(eye, look_rotation(target - eye, Vec3(0.0, 1.0, 0.0, 0.0)), 0.9, aspect, 0.1, 400.0)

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
        self.log.begin(name, merge_key if merge_key != 0 else self.merge_key)

    def touch(mut self, h: Int64) raises:
        """Call before changing body `h` inside a transaction."""
        self.log.touch(self.world, h)

    def touch_joint(mut self, slot: Int) raises:
        """Call before changing or removing joint `slot` inside a transaction."""
        self.log.touch_joint(self.world, slot)

    def created(mut self, h: Int64) raises:
        """Call right after adding body `h` inside a transaction."""
        self.log.created(self.world, h)

    def commit(mut self) raises:
        self.log.commit(self.world)
        if self.log.depth == 0 and self.log.steps() > self.steps_at_begin:
            self._new_step(STEP_WORLD)  # a merged or empty transaction leaves the count as it was and adds no step

    def abort(mut self) raises:
        if self.log.depth > 0:
            self.log.abort(self.world)

    def _new_step(mut self, kind: Int):
        self.order.append(kind)
        self.redo_order = List[Int]()
        self.curve_future = List[CurveStep]()
        self.mat_future = List[MaterialTable]()
        self.tile_future = List[TileDoc]()
        if kind != STEP_GRAPH:
            self.graph_hist.future = List[String]()
            self.graph_hist.last_key = String()  # a drag does not merge across an unrelated step

    def reset_history(mut self):
        """Forget every undo and redo step (a reload replaced the world; the steps name bodies of the old one)."""
        self.log = UndoLog()
        self.curve_past = List[CurveStep]()
        self.curve_future = List[CurveStep]()
        self.graph_hist = GraphHistory()
        self.mat_past = List[MaterialTable]()
        self.mat_future = List[MaterialTable]()
        self.mat_keys = List[Int]()
        self.tile_past = List[TileDoc]()
        self.tile_future = List[TileDoc]()
        self.tile_keys = List[Int]()
        self.order = List[Int]()
        self.redo_order = List[Int]()

    # ---- the curve (#19): every edit is one step in the same history as the world's

    def curve_edit(mut self, op: Int, idx: Int, point: Vec3, key: Int = 0) raises:
        """Insert (CURVE_INSERT) a point at `idx`, move (CURVE_MOVE) point `idx` to `point`, or remove (CURVE_REMOVE) point `idx`."""
        if self.playing:
            raise Error("edit refused while playing; stop first")
        var n = len(self.curve)
        if op == CURVE_INSERT:
            if idx < 0 or idx > n:
                raise Error("curve: insert index " + String(idx) + " is outside 0.." + String(n))
            self.curve.insert(idx, point)
            self.curve_past.append(CurveStep(CURVE_INSERT, idx, Vec3(0, 0, 0, 0), point, key))
        elif op == CURVE_MOVE:
            if idx < 0 or idx >= n:
                raise Error("curve: point " + String(idx) + " does not exist (" + String(n) + " points)")
            var before = self.curve[idx]
            if before == point:
                return
            self.curve[idx] = point
            var merge = (
                key != 0 and len(self.order) > 0 and self.order[len(self.order) - 1] == STEP_CURVE and len(self.curve_past) > 0
                and self.curve_past[len(self.curve_past) - 1].op == CURVE_MOVE and self.curve_past[len(self.curve_past) - 1].idx == idx
                and self.curve_past[len(self.curve_past) - 1].key == key and len(self.redo_order) == 0
            )
            if merge:
                self.curve_past[len(self.curve_past) - 1].after = point
                if self.curve_past[len(self.curve_past) - 1].before == point:  # dragged back to where it started
                    _ = self.curve_past.pop()
                    _ = self.order.pop()
                return
            self.curve_past.append(CurveStep(CURVE_MOVE, idx, before, point, key))
        else:
            if idx < 0 or idx >= n:
                raise Error("curve: point " + String(idx) + " does not exist (" + String(n) + " points)")
            var before = self.curve[idx]
            _ = self.curve.pop(idx)
            self.curve_past.append(CurveStep(CURVE_REMOVE, idx, before, Vec3(0, 0, 0, 0), key))
        self._new_step(STEP_CURVE)

    # ---- the node graph (#20): snapshot steps in the same history; an edit is made on a copy first, so a failing
    # command leaves the graph and the history as they were

    def graph_commit(mut self, var edited: Graph, merge_key: String = String()) raises:
        var before = len(self.graph_hist.past)
        self.graph_hist.record(self.graph, merge_key)
        self.graph = edited^
        if len(self.graph_hist.past) > before:  # a merged drag adds no step
            self.order.append(STEP_GRAPH)
            self.redo_order = List[Int]()
            self.curve_future = List[CurveStep]()
            self.mat_future = List[MaterialTable]()
            self.tile_future = List[TileDoc]()

    # ---- materials (#16): snapshot steps in the same history; a command edits a copy and hands it here

    def material_commit(mut self, var edited: MaterialTable) raises:
        """Make `edited` the material table, as one undo step. Inside a drag (`merge_key` != 0) the steps of that drag
        merge into one; a drag back to where it started leaves no step. An unchanged table adds no step."""
        if self.playing:
            raise Error("edit refused while playing; stop first")
        if edited == self.materials:
            return
        var n = len(self.mat_past)
        var merge = (
            self.merge_key != 0 and len(self.order) > 0 and self.order[len(self.order) - 1] == STEP_MATERIAL and n > 0
            and self.mat_keys[n - 1] == self.merge_key and len(self.redo_order) == 0
        )
        if merge:
            if self.mat_past[n - 1] == edited:  # dragged back to where it started
                self.materials = self.mat_past.pop()
                _ = self.mat_keys.pop()
                _ = self.order.pop()
                return
            self.materials = edited^
            return
        self.mat_past.append(self.materials.copy())
        self.mat_keys.append(self.merge_key)
        self.materials = edited^
        self._new_step(STEP_MATERIAL)

    # ---- tiles (#150): snapshot steps like the materials'; a stroke of the brush (one merge key) is one step

    def tiles_commit(mut self, var edited: TileDoc) raises:
        """Make `edited` the tile map, as one undo step; inside a drag the drag's steps merge into one."""
        if self.playing:
            raise Error("edit refused while playing; stop first")
        if edited == self.tiles:
            return
        var n = len(self.tile_past)
        var merge = (
            self.merge_key != 0 and len(self.order) > 0 and self.order[len(self.order) - 1] == STEP_TILES and n > 0
            and self.tile_keys[n - 1] == self.merge_key and len(self.redo_order) == 0
        )
        if merge:
            if self.tile_past[n - 1] == edited:
                self.tiles = self.tile_past.pop()
                _ = self.tile_keys.pop()
                _ = self.order.pop()
                return
            self.tiles = edited^
            return
        self.tile_past.append(self.tiles.copy())
        self.tile_keys.append(self.merge_key)
        self.tiles = edited^
        self._new_step(STEP_TILES)

    def _curve_apply(mut self, st: CurveStep, forward: Bool) raises:
        if st.op == CURVE_MOVE:
            self.curve[st.idx] = st.after if forward else st.before
        elif (st.op == CURVE_INSERT) == forward:
            self.curve.insert(st.idx, st.after if st.op == CURVE_INSERT else st.before)
        else:
            _ = self.curve.pop(st.idx)

    def undo(mut self) raises -> Bool:
        """Undo the latest step of either history. False when there is nothing to undo."""
        if len(self.order) == 0:
            return False
        var kind = self.order[len(self.order) - 1]
        if kind == STEP_WORLD:
            if not self.log.undo(self.world):
                return False
        elif kind == STEP_GRAPH:
            if not self.graph_hist.undo(self.graph):
                return False
        elif kind == STEP_MATERIAL:
            self.mat_future.append(self.materials.copy())
            self.materials = self.mat_past.pop()
            _ = self.mat_keys.pop()
        elif kind == STEP_TILES:
            self.tile_future.append(self.tiles.copy())
            self.tiles = self.tile_past.pop()
            _ = self.tile_keys.pop()
        else:
            var st = self.curve_past.pop()
            self._curve_apply(st, False)
            self.curve_future.append(st^)
        _ = self.order.pop()
        self.redo_order.append(kind)
        return True

    def redo(mut self) raises -> Bool:
        if len(self.redo_order) == 0:
            return False
        var kind = self.redo_order[len(self.redo_order) - 1]
        if kind == STEP_WORLD:
            if not self.log.redo(self.world):
                return False
        elif kind == STEP_GRAPH:
            if not self.graph_hist.redo(self.graph):
                return False
        elif kind == STEP_MATERIAL:
            self.mat_past.append(self.materials.copy())
            self.mat_keys.append(0)
            self.materials = self.mat_future.pop()
        elif kind == STEP_TILES:
            self.tile_past.append(self.tiles.copy())
            self.tile_keys.append(0)
            self.tiles = self.tile_future.pop()
        else:
            var st = self.curve_future.pop()
            self._curve_apply(st, True)
            self.curve_past.append(st^)
        _ = self.redo_order.pop()
        self.order.append(kind)
        return True

    def can_undo(self) -> Bool:
        return len(self.order) > 0

    def can_redo(self) -> Bool:
        return len(self.redo_order) > 0

    def undo_name(self) -> String:
        if len(self.order) == 0:
            return String()
        var k = self.order[len(self.order) - 1]
        if k == 0:
            return self.log.undo_name()
        if k == STEP_MATERIAL:
            return String("material")
        if k == STEP_TILES:
            return String("tiles")
        return String("graph") if k == 2 else String("curve")
