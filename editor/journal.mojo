"""Command lines and the journal (ludens-engine #10): the one way an interface changes the scene.

    var j = Journal()
    ed.request("move_body 3 0 2 0")          # an interface asks; it never edits the world itself
    j.run_requests[Standard](ed)            # the lines run through the registry, in order
    write_file("edit.script", j.script())   # `ludens script edit.script` gives the same world hash

`run_line` is the line `ludens script` runs (editor/core_main.mojo uses it too): a command name and its arguments split
on spaces (the text a command ends with keeps its own: `Command.text_from`), or `undo` / `redo`. So a session of the editor module and a script of the same lines go through the same
code, and the journal is that script. Lines that ran are journaled; a drag (a run of requests with one merge key) keeps
only its last line and its edits merge into one undo step; consecutive `tick` lines are summed. A refused line changes
nothing (the registry aborts its transaction) and is counted and reported in `ed.messages`, not journaled.

`draft_merge <sha256>` puts the scene that a merge gave (editor/draft.mojo) in the place of this one, as one undo step. That
text is too long for a line, so the editor keeps it by its hash (`Editor.shelf`) and the line names it. A journal played where
the text is not refuses at this line instead of going on without the merge.

`save` is the module's own line: it puts the scene's text (editor/scene_file.mojo) in `export` for the host to hand
to the shell as a file, and is not journaled (it changes nothing). While a loaded report plays (`ed.replaying`,
editor/report.mojo) nothing is journaled: the report is not part of the scene, and `stop` puts the scene back."""
from editor.ext import CommandSet
from editor.scene_apply import merge_scene_text
from editor.scene_file import scene_text_of
from editor.state import Editor

comptime MAX_MESSAGES = 64
comptime MAX_LINE_BYTES = 4096  # a longer line is refused before it is split (a pasted or corrupted journal)


def words(line: String) -> List[String]:
    var out = List[String]()
    var parts = List(line.split())
    for i in range(len(parts)):
        out.append(String(parts[i]))
    return out^


def _from_word(line: String, n: Int) -> String:
    """`line` from its word `n` (0 the first) to its end, as it was typed but for the spaces around it."""
    var s = line.as_bytes()
    var i = 0
    for k in range(n + 1):
        while i < len(s) and _is_space(s[i]):
            i += 1
        if k < n:
            while i < len(s) and not _is_space(s[i]):
                i += 1
    return String(String(line[byte=i:]).strip())


def _is_space(b: UInt8) -> Bool:
    return b == 32 or (b >= 9 and b <= 13)


def run_line[R: CommandSet](mut ed: Editor, line: String) raises:
    """Run one line: `undo`, `redo`, `draft_merge`, or a command of `R` with its arguments. Raises when the line is refused; the world
    and the history are then as they were. A blank line or a `#` comment does nothing."""
    if line.byte_length() > MAX_LINE_BYTES:
        raise Error("line is " + String(line.byte_length()) + " bytes (at most " + String(MAX_LINE_BYTES) + ")")
    var w = words(line)
    if len(w) == 0 or w[0].startswith("#"):
        return
    if w[0] == "undo" or w[0] == "redo":
        if len(w) != 1:
            raise Error(w[0] + ": takes no arguments")
        if ed.playing:
            raise Error(w[0] + " refused while playing; stop first")
        if not (ed.undo() if w[0] == "undo" else ed.redo()):
            raise Error("nothing to " + w[0])
        ed.prune_selection()
        return
    if w[0] == "draft_merge":
        if len(w) != 2:
            raise Error("expected <sha256>")
        if ed.playing:
            raise Error("draft_merge refused while playing; stop first")
        var at = ed.shelf.blob_index(w[1])
        if at < 0:
            raise Error("the merged scene is not loaded (merge the draft again)")
        merge_scene_text(ed, String(unsafe_from_utf8=ed.shelf.blobs[at].data))
        return
    var args = List[String]()
    var text = R.text_from(w[0])
    var plain = min(len(w), text) if text > 0 else len(w)
    for i in range(1, plain):
        args.append(w[i])
    if plain < len(w):
        args.append(_from_word(line, plain))
    R.run(ed, w[0], args)


struct Journal(Movable):
    var lines: List[String]  # the lines that ran, a script for `ludens script`
    var keys: List[Int]  # the drag each line belongs to (0 = none), parallel to `lines`
    var refused: Int  # lines refused so far
    var drag_steps: Int  # undo steps the last line run by `run_whole` made (0 or 1)
    var export: String  # the scene text the last `save` made, until the host takes it

    def __init__(out self):
        self.lines = List[String]()
        self.keys = List[Int]()
        self.refused = 0
        self.drag_steps = 0
        self.export = String()

    def run_requests[R: CommandSet](mut self, mut ed: Editor) raises:
        """Run the lines queued with `ed.request`, in order, and empty the queue."""
        var lines = ed.requests^
        var keys = ed.request_keys^
        ed.requests = List[String]()
        ed.request_keys = List[Int]()
        for i in range(len(lines)):
            _ = self.run[R](ed, lines[i], keys[i])

    def run[R: CommandSet](mut self, mut ed: Editor, line: String, drag: Int = 0) raises -> Bool:
        """Run one line and journal it. False when it was refused; the reason is in `ed.messages`."""
        var w = words(line)
        if len(w) == 0 or w[0].startswith("#"):
            return False
        if w[0] == "save":
            try:
                if len(w) != 1:
                    raise Error("takes no arguments")
                self.export = scene_text_of(ed)
                self._message(ed, "saved the scene (" + String(self.export.byte_length()) + " bytes)")
                return True
            except e:
                self.refused += 1
                self._message(ed, "save: " + String(e))
                return False
        ed.merge_key = drag
        var replaying = ed.replaying  # a loaded report is looked at, not edited: its lines (seek, select, stop) are not journaled
        var was_playing = ed.playing
        var steps = len(ed.order)
        try:
            run_line[R](ed, line)
        except e:
            ed.merge_key = 0
            self.refused += 1
            self._message(ed, line + ": " + String(e))
            return False
        ed.merge_key = 0
        if not replaying and not was_playing and not ed.playing and (drag != 0 or len(ed.order) != steps or w[0] == "undo" or w[0] == "redo"):
            ed.edits += 1  # the authored scene changed (a drag keeps one step, so its line counts on its own)
        if not replaying:
            self._journal(line, drag)
        return True

    def run_whole[R: CommandSet](mut self, mut ed: Editor, line: String, drag: Int) raises -> Bool:
        """The line of a drag that says all of it so far (`turn_selection y 35`, not 5 more): what the same drag did
        before is taken back first, so the scene is where this one line, the only one journaled, puts it from the start.
        A blank line: the drag is back where it began, and leaves neither a step nor a line."""
        var n = len(self.lines)
        if n > 0 and self.keys[n - 1] == drag:
            if self.drag_steps > 0:
                ed.drop_step()
            _ = self.lines.pop()
            _ = self.keys.pop()
            ed.edits += 1
        self.drag_steps = 0
        if len(words(line)) == 0:
            return True
        var steps = len(ed.order)
        var ran = self.run[R](ed, line, drag)
        self.drag_steps = len(ed.order) - steps
        return ran

    def _message(mut self, mut ed: Editor, text: String):
        ed.messages.append(text)
        if len(ed.messages) > MAX_MESSAGES:
            _ = ed.messages.pop(0)

    def _journal(mut self, line: String, drag: Int):
        var n = len(self.lines)
        if n > 0 and drag != 0 and self.keys[n - 1] == drag:
            self.lines[n - 1] = line  # a drag is one step: its last position is the line
            return
        if n > 0 and line.startswith("tick ") and self.lines[n - 1].startswith("tick ") and self.keys[n - 1] == 0:
            try:
                var a = Int(String(self.lines[n - 1][byte=5:]))
                var b = Int(String(line[byte=5:]))
                self.lines[n - 1] = "tick " + String(a + b)
                return
            except:
                pass
        self.lines.append(line)
        self.keys.append(drag)

    def script(self) -> String:
        """The journal as a `ludens script` file."""
        var out = String()
        for l in self.lines:
            out += l + "\n"
        return out^
