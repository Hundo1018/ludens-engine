"""A queue of short notices (ludens-engine #213): priority, a lifetime each, at most `max_visible` on screen, at most
`capacity` waiting; when full the oldest notice of the lowest priority is dropped and counted. State only; `draw` makes a
plain column of boxes for a game that has no look of its own.

    var toasts = ToastQueue(3, 16)
    toasts.push("Saved", 0, 2000)
    toasts.push("Achievement: First jump", 1, 4000)
    toasts.step(dt_ms)                                   # every frame
    toasts.draw(dl, Rect(w - 260, 16, 240, 0), theme)    # or read toasts.visible()

Visible order: higher priority first, then older first. A notice's lifetime counts only while it is visible, so one that
waits behind others is still shown for its whole duration. Standard library and `ui` only.
"""
from ui.draw import Color, DrawList
from ui.geom import Rect
from ui.immediate import Theme


@fieldwise_init
struct Toast(Copyable, Movable):
    var text: String
    var priority: Int
    var duration_ms: Float32
    var shown_ms: Float32  # time on screen so far
    var serial: Int  # push order


struct ToastQueue(Movable):
    var items: List[Toast]
    var max_visible: Int
    var capacity: Int
    var dropped: Int  # notices dropped because the queue was full
    var next_serial: Int

    def __init__(out self, max_visible: Int = 3, capacity: Int = 16):
        self.items = List[Toast]()
        self.max_visible = max_visible if max_visible > 0 else 1
        self.capacity = capacity if capacity >= self.max_visible else self.max_visible
        self.dropped = 0
        self.next_serial = 0

    def _before(self, a: Toast, b: Toast) -> Bool:
        """Display order: priority, then push order."""
        return a.priority > b.priority or (a.priority == b.priority and a.serial < b.serial)

    def _order(self) -> List[Int]:
        var idx = List[Int]()
        for i in range(len(self.items)):
            var at = len(idx)
            for k in range(len(idx)):
                if self._before(self.items[i], self.items[idx[k]]):
                    at = k
                    break
            idx.insert(at, i)
        return idx^

    def push(mut self, text: String, priority: Int = 0, duration_ms: Float32 = 3000):
        """Queue a notice. When `capacity` are queued, the oldest of the lowest priority (this one included) is dropped."""
        self.items.append(Toast(text, priority, duration_ms, 0, self.next_serial))
        self.next_serial += 1
        if len(self.items) > self.capacity:
            var worst = 0
            for i in range(1, len(self.items)):
                ref a = self.items[i]
                ref w = self.items[worst]
                if a.priority < w.priority or (a.priority == w.priority and a.serial < w.serial):
                    worst = i
            _ = self.items.pop(worst)
            self.dropped += 1

    def visible(self) -> List[Toast]:
        var idx = self._order()
        var out = List[Toast]()
        for k in range(min(self.max_visible, len(idx))):
            out.append(self.items[idx[k]].copy())
        return out^

    def step(mut self, dt_ms: Float32):
        """Age the visible notices; remove the ones whose time is up (the next waiting ones take their place)."""
        var idx = self._order()
        for k in range(min(self.max_visible, len(idx))):
            self.items[idx[k]].shown_ms += dt_ms
        var keep = List[Toast]()
        for i in range(len(self.items)):
            if self.items[i].shown_ms < self.items[i].duration_ms:
                keep.append(self.items[i].copy())
        self.items = keep^

    def count(self) -> Int:
        return len(self.items)

    def draw(self, mut dl: DrawList, at: Rect, theme: Theme, row_h: Float32 = 32, gap: Float32 = 6):
        """The visible notices as boxes `at.w` wide from (at.x, at.y) downwards."""
        var v = self.visible()
        for k in range(len(v)):
            var r = Rect(at.x, at.y + Float32(k) * (row_h + gap), at.w, row_h)
            dl.fill(r, theme.fill)
            dl.stroke(r, theme.accent if v[k].priority > 0 else theme.border, 1)
            dl.text(Rect(r.x + 8, r.y, r.w - 16, r.h), v[k].text, theme.text, theme.font_size)
