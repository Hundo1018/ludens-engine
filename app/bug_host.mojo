"""The host side of bug reports (ludens-engine #156, docs/playtest.md): records the game while it runs, makes the report file when
the tester presses the key, and keeps the game still at the frame of a loaded report.

Off until `record` (`app_bug_record`; the web page asks for it with `?report`): nothing is copied then. The shell calls, in
order, `freeze` at the key press, so the report ends there whatever the tester does next, `hold`, and `finish` with the note,
which may take a while. The host reads the next drawn frame back as the screenshot (`AppOf._capture`; the game is held, so it
is the frozen one). Loading replaces the game, so `AppOf.load_report` does it (app/main.mojo).

Standard library, game/bug_report.mojo, game/console.mojo and platform/png.mojo."""
from game.bug_report import BugRecorder, BugReport
from game.console import ConsoleLine
from game.game_input import GameInput
from game.loop import FrameLoop
from game.mode import GameMode
from platform.png import encode_png

comptime LOG_LINES = 64  # the last log lines a report carries


struct BugHost(Movable):
    var rec: Optional[BugRecorder]
    var frozen: Optional[BugReport]
    var bytes: List[UInt8]  # what the shell reads next: the screenshot, the finished file
    var shot: List[UInt8]  # the frozen frame as a PNG
    var shot_want: Bool
    var shot_capturing: Bool
    var held: Bool  # the game stands still: the tester writes the note, or a report was loaded
    var build_id: String
    var seed: UInt64  # the game's last reset
    var scene: String
    var has_reset: Bool
    var _commands: List[ConsoleLine]  # run since the last recorded frame
    var _log: List[String]

    def __init__(out self):
        self.rec = None
        self.frozen = None
        self.bytes = List[UInt8]()
        self.shot = List[UInt8]()
        self.shot_want = False
        self.shot_capturing = False
        self.held = False
        self.build_id = "unknown"
        self.seed = 0
        self.scene = String()
        self.has_reset = False
        self._commands = List[ConsoleLine]()
        self._log = List[String]()

    def record(mut self, window: Int, snapshot_every: Int, frame: Int) raises:
        """Start recording at game frame `frame`; `window` frames are kept (0: the whole session)."""
        var r = BugRecorder(window, snapshot_every)
        r.restart(self.seed, self.scene, self.has_reset)
        r.frame = frame
        self.rec = r^
        self._commands.clear()

    def restarted(mut self, seed: UInt64, scene: String):
        """The game was reset."""
        self.seed = seed
        self.scene = scene
        self.has_reset = True
        self.held = False
        self._commands.clear()
        if self.rec:
            self.rec.value().restart(seed, scene)

    def jumped(mut self):
        """A save was loaded into the game."""
        if self.rec:
            self.rec.value().jumped()

    def ran(mut self, line: ConsoleLine):
        if self.rec:
            self._commands.append(line.copy())

    def logged(mut self, lines: List[String]):
        if not self.rec:
            return
        for l in lines:
            self._log.append(l)
        while len(self._log) > LOG_LINES:
            _ = self._log.pop(0)

    def before_frame[M: GameMode](mut self, game: M, loop: FrameLoop, input: GameInput, frame_dt: Float64) raises:
        if self.rec:
            self.rec.value().before_frame(game, loop, input, frame_dt, self._commands)
            self._commands.clear()

    def freeze[M: GameMode](mut self, game: M, settings: String) raises:
        """Take the report as of this frame."""
        if not self.rec:
            raise Error("bug report: recording is off")
        var log = String()
        for l in self._log:
            log += l + "\n"
        self.frozen = self.rec.value().report(game, self.build_id, List[UInt8](), List[UInt8](settings.as_bytes()), log, String(), self._commands)
        self.shot.clear()
        self.shot_want = True

    def shot_from(mut self, ptr: UInt64, w: Int, h: Int, pitch: Int, bgra: Bool) raises:
        """The frame read back at `ptr`, rows of `pitch` bytes, four a pixel."""
        var p = Pointer[UInt8, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(ptr))
        var rows = List[UInt8](capacity=w * h * 4)
        var r = 2 if bgra else 0
        for y in range(h):
            for x in range(w):
                var o = y * pitch + 4 * x
                rows.append(p.unsafe_offset(o + r)[])
                rows.append(p.unsafe_offset(o + 1)[])
                rows.append(p.unsafe_offset(o + 2 - r)[])
                rows.append(255)
        self.shot = encode_png(rows, w, h, 4 * w)
        self.shot_capturing = False

    def finish(mut self, var screenshot: List[UInt8], note: String) raises -> Int:
        """Add the note and the screenshot (the host's own when `screenshot` is empty) and write the file; returns its
        length."""
        if not self.frozen:
            raise Error("bug report: nothing was frozen")
        var r = self.frozen.take()
        self.frozen = None
        r.screenshot = screenshot^ if len(screenshot) > 0 else self.shot.copy()
        self.shot.clear()
        self.shot_want = False
        r.note = note
        self.bytes = r.encode()
        return len(self.bytes)
