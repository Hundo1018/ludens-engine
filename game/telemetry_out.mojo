"""What a game hands the shell's telemetry each step (ludens-engine #147, docs/telemetry.md): gameplay events and crash
log lines, through `GameMode.telemetry` (game/mode.mojo).

`event(kind, key, values)` adds one event: a kind from platform/telemetry.mojo (EV_LEVEL_START .. EV_FEEDBACK) or the
game's own from EV_GAME_FIRST (256) up, a key (the level, item, setting, prompt) and up to 6 integers. The shell stamps
the tick and the session time, and queues it only when the player has opted in; otherwise it is counted and dropped.
`log(line)` adds a line to the crash report's last lines (at most 512 bytes each are kept). Neither may hold personal
data: events have no text at all, and a line is the game's own text.

Standard library and platform/telemetry.mojo."""
from platform.telemetry import EV_DEATH, EV_LEVEL_END, EV_LEVEL_START, EV_PURCHASE, EV_SETTING_CHANGED, TelEvent


struct TelemetryOut(Movable):
    var events: List[TelEvent]
    var lines: List[String]

    def __init__(out self):
        self.events = List[TelEvent]()
        self.lines = List[String]()

    def event(mut self, kind: Int, key: Int, values: List[Int] = List[Int]()):
        self.events.append(TelEvent(kind, 0, 0, key, values.copy()))

    def level_start(mut self, level: Int):
        self.event(EV_LEVEL_START, level)

    def level_end(mut self, level: Int, outcome: Int, seconds: Int):
        self.event(EV_LEVEL_END, level, [outcome, seconds])

    def death(mut self, level: Int, cause: Int, x: Int, y: Int, z: Int):
        self.event(EV_DEATH, level, [cause, x, y, z])

    def purchase(mut self, item: Int, price: Int, currency: Int):
        self.event(EV_PURCHASE, item, [price, currency])

    def setting_changed(mut self, setting: Int, old: Int, new: Int):
        self.event(EV_SETTING_CHANGED, setting, [old, new])

    def log(mut self, line: String):
        self.lines.append(line)
