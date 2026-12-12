"""The editor GUI's frame (#10): lay the panels out, draw them, then run the command lines they asked for.

    var gui = EditorGui()
    var list = gui.frame[Standard, StandardPanels](ed, mx, my, down, KEY_NONE, width, height)

Panels never edit the world themselves (editor/builtin_panels.mojo): each change is a command line queued with
`ed.request`, run here through the command registry `R` after every panel has drawn, the same way `ludens script` runs
a file. `undo` and `redo` are the two lines that are not commands, as in a script. Every line that ran is appended to
`journal`; a drag (a run of requests with one merge key) keeps only its last line, and consecutive `tick` lines are
summed. `save` is the GUI's own line: it puts the scene's text (editor/scene_file.mojo) in `export` for the host to hand
to the shell as a file, and is not journaled (it changes nothing). So the journal is a script: replayed by `ludens script` on the scene the GUI opened, it gives the same world
hash, which is how the tests compare the GUI with the CLI. A refused line changes nothing and is reported in
`ed.messages` (the log panel)."""
from editor.ext import CommandSet, DOCK_BOTTOM, DOCK_CENTER, DOCK_LEFT, DOCK_RIGHT, DOCK_STRIP, DOCK_TOP, PanelSet
from editor.scene_file import scene_text_of
from editor.state import Editor
from ui.draw import DrawList
from ui.geom import Rect
from ui.immediate import Theme, Ui

comptime TOOLBAR_H: Float32 = 44.0
comptime LEFT_W: Float32 = 240.0
comptime RIGHT_W: Float32 = 300.0
comptime BOTTOM_H: Float32 = 96.0
comptime STRIP_H: Float32 = 36.0
comptime MAX_MESSAGES = 64


def dock_rect(dock: Int, w: Float32, h: Float32) -> Rect:
    """Where a panel docked at `dock` goes on a `w` x `h` canvas: the toolbar across the top, the tree on the left, the
    inspector on the right, the log along the bottom between them, the timeline above the log, the viewport in the
    middle."""
    var mid_h = h - TOOLBAR_H - BOTTOM_H - STRIP_H
    if dock == DOCK_TOP:
        return Rect(0, 0, w, TOOLBAR_H)
    if dock == DOCK_LEFT:
        return Rect(0, TOOLBAR_H, LEFT_W, h - TOOLBAR_H)
    if dock == DOCK_RIGHT:
        return Rect(w - RIGHT_W, TOOLBAR_H, RIGHT_W, h - TOOLBAR_H)
    if dock == DOCK_BOTTOM:
        return Rect(LEFT_W, h - BOTTOM_H, w - LEFT_W - RIGHT_W, BOTTOM_H)
    if dock == DOCK_STRIP:
        return Rect(LEFT_W, h - BOTTOM_H - STRIP_H, w - LEFT_W - RIGHT_W, STRIP_H)
    return Rect(LEFT_W, TOOLBAR_H, w - LEFT_W - RIGHT_W, mid_h)


def words(line: String) -> List[String]:
    var out = List[String]()
    var parts = line.split()
    for i in range(len(parts)):
        out.append(String(parts[i]))
    return out^


struct EditorGui(Movable):
    var ui: Ui
    var journal: List[String]  # the command lines that ran, a script for `ludens script`
    var journal_keys: List[Int]  # the drag each line belongs to (0 = none), parallel to `journal`
    var refused: Int  # lines refused so far
    var export: String  # the scene text the last `save` made, until the host takes it

    def __init__(out self):
        self.ui = Ui(Theme.dark())
        self.journal = List[String]()
        self.journal_keys = List[Int]()
        self.refused = 0
        self.export = String()

    def frame[R: CommandSet, Ps: PanelSet](
        mut self, mut ed: Editor, mx: Float32, my: Float32, down: Bool, key: Int, width: Float32, height: Float32,
        typed: List[Int] = List[Int](),
    ) raises -> DrawList:
        """Draw every panel of `Ps` for this frame's pointer, keys (`key`: a `ui.immediate` KEY_*) and typed code points,
        run what they asked for through `R`, and, while playing and not paused (`ed.gui` "paused", the timeline's),
        one tick. Returns the frame's draw list (panels over the viewport), in canvas pixels."""
        ed.gui.set("canvas.w", Float64(width))
        ed.gui.set("canvas.h", Float64(height))
        if not ed.playing:
            ed.gui.set_flag("paused", False)
        self.ui.begin_frame_typed(mx, my, down, key, typed)
        var docks = Ps.docks()
        var areas = List[Rect]()
        for d in docks:
            areas.append(dock_rect(d, width, height))
        Ps.draw_all(self.ui, areas, ed)
        self.ui.end_frame()
        self.run_requests[R](ed)
        if ed.playing and not ed.gui.flag("paused"):
            _ = self.run_line[R](ed, "tick 1")
        var out = DrawList()
        out.extend(self.ui.list)
        return out^

    def run_requests[R: CommandSet](mut self, mut ed: Editor) raises:
        """Run the lines the panels (or keys) queued this frame, in order, and empty the queue."""
        var lines = ed.requests^
        var keys = ed.request_keys^
        ed.requests = List[String]()
        ed.request_keys = List[Int]()
        for i in range(len(lines)):
            _ = self.run_line[R](ed, lines[i], keys[i])

    def run_line[R: CommandSet](mut self, mut ed: Editor, line: String, drag: Int = 0) raises -> Bool:
        """Run one command line (or `undo` / `redo`) and journal it. False when it was refused; the reason is logged."""
        var w = words(line)
        if len(w) == 0:
            return False
        if w[0] == "save":
            try:
                self.export = scene_text_of(ed)
                ed.messages.append("saved the scene (" + String(self.export.byte_length()) + " bytes)")
                return True
            except e:
                self.refused += 1
                ed.messages.append("save: " + String(e))
                return False
        ed.merge_key = drag
        try:
            if w[0] == "undo":
                if not ed.undo():
                    raise Error("nothing to undo")
                ed.prune_selection()
            elif w[0] == "redo":
                if not ed.redo():
                    raise Error("nothing to redo")
                ed.prune_selection()
            else:
                var args = List[String]()
                for i in range(1, len(w)):
                    args.append(w[i])
                R.run(ed, w[0], args)
        except e:
            ed.merge_key = 0
            self.refused += 1
            ed.messages.append(line + ": " + String(e))
            if len(ed.messages) > MAX_MESSAGES:
                _ = ed.messages.pop(0)
            return False
        ed.merge_key = 0
        self._journal(line, drag)
        return True

    def _journal(mut self, line: String, drag: Int):
        var n = len(self.journal)
        if n > 0 and drag != 0 and self.journal_keys[n - 1] == drag:
            self.journal[n - 1] = line  # a drag is one step: its last position is the line
            return
        if n > 0 and line.startswith("tick ") and self.journal[n - 1].startswith("tick "):
            try:
                var a = Int(String(self.journal[n - 1][byte=5:]))
                var b = Int(String(line[byte=5:]))
                self.journal[n - 1] = "tick " + String(a + b)
                return
            except:
                pass
        self.journal.append(line)
        self.journal_keys.append(drag)

    def script(self) -> String:
        """The journal as a `ludens script` file."""
        var out = String()
        for l in self.journal:
            out += l + "\n"
        return out^
