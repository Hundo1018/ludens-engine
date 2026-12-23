"""Short in-game feedback prompts for playtests (ludens-engine #156): when to ask, and the answer as a telemetry event.

A prompt is a question key (localized by the game), a number of options (for example 5 for a 1-to-5 rating) and when it
may appear: after an event the game reports (`on_event`, for example the end of a level) and at most every `cooldown`
ticks, at most `per_session` times. `due(tick)` returns the prompt to show now or None; `answer(id, option, tick, ms, tel)`
records `EV_FEEDBACK` (key = the prompt's id, value = the option, -1 = dismissed) through platform/telemetry.mojo, so
the answer is numbers only and is sent only if the player opted in. `disabled` turns prompts off (a release build, or
the player's choice). The same events at the same ticks give the same prompts.

Standard library and platform/telemetry.mojo."""
from platform.telemetry import Recorded, Telemetry


struct _Prompt(Copyable, Movable):
    var key: String
    var options: Int
    var after_event: Int
    var cooldown: Int
    var per_session: Int
    var asked: Int
    var last: Int
    var armed: Bool

    def __init__(out self, key: String, options: Int, after_event: Int, cooldown: Int, per_session: Int):
        self.key = key
        self.options = options
        self.after_event = after_event
        self.cooldown = cooldown
        self.per_session = per_session
        self.asked = 0
        self.last = -1
        self.armed = False


struct FeedbackPrompts(Movable):
    var prompts: List[_Prompt]
    var disabled: Bool
    var open: Int  # the prompt on screen, -1 = none
    var answers: Int

    def __init__(out self):
        self.prompts = List[_Prompt]()
        self.disabled = False
        self.open = -1
        self.answers = 0

    def add(mut self, key: String, options: Int, after_event: Int, cooldown: Int = 18000, per_session: Int = 1) raises -> Int:
        if options < 2:
            raise Error("FeedbackPrompts.add " + key + ": at least 2 options")
        self.prompts.append(_Prompt(key, options, after_event, cooldown, per_session))
        return len(self.prompts) - 1

    def on_event(mut self, kind: Int):
        """The game reports an event (its own numbering); prompts waiting for it become ready."""
        for i in range(len(self.prompts)):
            if self.prompts[i].after_event == kind:
                self.prompts[i].armed = True

    def due(mut self, tick: Int) -> Optional[Int]:
        """The prompt to show now, or None; the lowest id when several are ready. It stays open until `answer`."""
        if self.disabled or self.open >= 0:
            return None
        for i in range(len(self.prompts)):
            ref p = self.prompts[i]
            if not p.armed or p.asked >= p.per_session:
                continue
            if p.last >= 0 and tick - p.last < p.cooldown:
                p.armed = False
                continue
            p.armed = False
            p.asked += 1
            p.last = tick
            self.open = i
            return i
        return None

    def key(self, id: Int) -> String:
        return self.prompts[id].key

    def options(self, id: Int) -> Int:
        return self.prompts[id].options

    def answer(mut self, id: Int, option: Int, tick: Int, time_ms: Int, mut tel: Telemetry) raises -> Recorded:
        """Close prompt `id` with `option` (0 .. options - 1, or -1 = dismissed) and record it; returns what telemetry did with it."""
        if id != self.open:
            raise Error("FeedbackPrompts.answer: prompt " + String(id) + " is not open")
        if option < -1 or option >= self.prompts[id].options:
            raise Error("FeedbackPrompts.answer: option " + String(option) + " out of range")
        self.open = -1
        self.answers += 1
        return tel.feedback(tick, time_ms, id, option)
