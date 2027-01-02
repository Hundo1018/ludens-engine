"""The module's side of player-made mods (docs/mods.md, issue #148). The mods run in the page (shell/web/mod_host.mjs), each
in its own checked instance; this module holds what the game and the mods hand each other, so that a run with mods still
saves, loads and replays.

After every frame the page asks (`poll`) how many fixed ticks ran and which events the game raised (`GameMode.mod_events`),
runs the mods for those ticks, and hands back

- command lines (`submit`): checked against `GameMode.mod_commands`, the only commands a mod may use, and run before the
  next frame's step. They are recorded for a bug report like a typed line, so the report replays without the mods;
- the mods' variables (`put`): opaque bytes this module keeps and writes beside the game's payload in every save
  (`save_bytes`). A load or a reset raises `epoch`, which tells the page to put its mods where the save had them.

It works in a release build, where the developer console (game/console.mojo) does not exist. Standard library and
game/console.mojo only."""
from game.console import CommandSpec, ConsoleLine, check_args, split_words

comptime MAX_MOD_LINES = 256  # command lines waiting for a frame; more are refused
comptime MAX_MOD_EVENTS = 1024  # events waiting for the page; more are dropped, the newest first
comptime MAX_MOD_STATE = 1 << 20  # bytes of variables a save takes
comptime _SAVE_FORMAT = 1


struct ModEvent(Copyable, Movable):
    """One thing that happened in the game, as a mod reads it: a kind the game numbers and whole numbers."""
    var kind: Int
    var values: List[Int64]

    def __init__(out self, kind: Int, var values: List[Int64]):
        self.kind = kind
        self.values = values^


struct ModHost(Movable):
    var active: Bool  # the page has mods
    var tick: Int  # fixed ticks the mods have been asked to run in this run
    var due: Int  # of those, not asked for yet
    var events: List[ModEvent]
    var queue: List[ConsoleLine]
    var state: List[UInt8]  # the mods' variables, as the page writes them
    var epoch: Int  # a load or a reset happened: the page takes `state` over
    var save_due: Bool  # the game asked for an autosave: written once the mods have run the frame's ticks
    var _time: Float64  # of a game without fixed ticks

    def __init__(out self):
        self.active = False
        self.tick = 0
        self.due = 0
        self.events = List[ModEvent]()
        self.queue = List[ConsoleLine]()
        self.state = List[UInt8]()
        self.epoch = 0
        self.save_due = False
        self._time = 0.0

    def ran(mut self, ticks: Int, var events: List[ModEvent]):
        """A frame ran `ticks` fixed ticks and raised `events`."""
        if not self.active:
            return
        self.due += ticks
        for e in events:
            if len(self.events) < MAX_MOD_EVENTS:
                self.events.append(e.copy())

    def ran_for(mut self, seconds: Float64, var events: List[ModEvent]):
        """A frame of a game without fixed ticks (`GameMode.tick_dt` 0): its time counts as ticks of 1/60 s."""
        self._time += seconds * 60.0
        var n = Int(self._time + 1e-9)
        self._time -= Float64(n)
        self.ran(n, events^)

    def poll(mut self) -> String:
        """What the page runs now, as JSON: {"epoch":N,"tick":the first tick,"due":N,"events":[[kind,"value",...],...]}.
        Values are text, since a JSON number in JavaScript loses an i64's low bits. Events wait for a tick to run."""
        var out = String('{"epoch":') + String(self.epoch) + ',"tick":' + String(self.tick) + ',"due":' + String(self.due) + ',"events":['
        if self.due > 0:
            for i in range(len(self.events)):
                out += ("," if i > 0 else "") + "[" + String(self.events[i].kind)
                for v in self.events[i].values:
                    out += ',"' + String(v) + '"'
                out += "]"
            self.events.clear()
            self.tick += self.due
            self.due = 0
        return out + "]}"

    def submit(mut self, specs: List[CommandSpec], text: String, frame: Int) raises:
        """Queue a mod's command line for the next frame. Raises with the reason for a command the game does not offer to
        mods, or arguments that do not fit it."""
        var words = split_words(text)
        if len(words) == 0:
            raise Error("mod command: the line is empty")
        if len(self.queue) >= MAX_MOD_LINES:
            raise Error("mod command: " + String(MAX_MOD_LINES) + " lines are waiting already")
        var name = words.pop(0)
        for s in specs:
            if s.name == name:
                check_args(s, words)
                self.queue.append(ConsoleLine(name, words^, frame, s.cheat))
                return
        raise Error("mod command: the game offers mods no `" + name + "`")

    def take(mut self) -> List[ConsoleLine]:
        var out = self.queue.copy()
        self.queue.clear()
        return out^

    def put(mut self, var state: List[UInt8]) raises:
        """The mods' variables after the ticks they ran."""
        if len(state) > MAX_MOD_STATE:
            raise Error("mods: " + String(len(state)) + " bytes of variables, a save takes at most " + String(MAX_MOD_STATE))
        self.state = state^

    def save_bytes(self) -> List[UInt8]:
        """What a save keeps of the mods: empty for a run that never had any, so its save file stays as it was."""
        var out = List[UInt8]()
        if not self.active and len(self.state) == 0:
            return out^
        out.append(UInt8(_SAVE_FORMAT))
        for i in range(8):
            out.append(UInt8((self.tick >> (8 * i)) & 255))
        out.extend(self.state.copy())
        return out^

    def _restart(mut self):
        self.tick = 0
        self.due = 0
        self.events.clear()
        self.queue.clear()
        self.state.clear()
        self.save_due = False
        self._time = 0.0
        self.epoch += 1

    def reset(mut self):
        """The game started over: so do the mods."""
        self._restart()

    def load_bytes(mut self, data: List[UInt8]) raises:
        """Take over `save_bytes` from a save that was loaded into the game; empty: the mods start over."""
        self._restart()
        if len(data) == 0:
            return
        if len(data) < 9 or Int(data[0]) != _SAVE_FORMAT:
            raise Error("mods: the save's mod variables are in a format this build does not read")
        for i in range(8):
            self.tick |= Int(data[1 + i]) << (8 * i)
        for i in range(9, len(data)):
            self.state.append(data[i])
