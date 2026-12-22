"""Display settings the player chooses (issue #215): window mode, render scale, vertical sync and a frame cap. Kept in the
profile as `display <key> <value>` rows after the access rows (app/profile.mojo), only for settings that differ from their
defaults, so a player who changed none has the profile file as before.

    window   windowed | fullscreen | borderless     default windowed
    scale    50 .. 100 (percent of the window's pixels the frame is drawn at)   default 100
    vsync    on | off                               default on
    fps      0 (no cap) | 30 | 60 | 120             default 0

What a platform can do is a set of DISPLAY_CAP_* bits the shell reports (`app_display_caps`). `set` refuses a value the
platform cannot apply with DEV_UNSUPPORTED and changes nothing; a value that is not one of the above is DEV_INVALID. The
default of every setting is accepted everywhere (it is what the platform does with no setting). The web shell
(shell/web/app.ts) reports fullscreen, scale and fps: a browser has no borderless window, and requestAnimationFrame is
always synchronised to the display, so `vsync off` is DEV_UNSUPPORTED there.

`FrameCap` decides which display refreshes draw a frame for a cap: `due(now_ms)` is True at most `fps` times a second,
on the refresh nearest each slot, so a 60 fps cap on a 144 Hz display draws 60 frames a second with gaps of 2 or 3
refreshes, and the cap never drifts. Standard library only."""
from platform.device import DEV_INVALID, DEV_OK, DEV_UNSUPPORTED


enum WindowMode(Equatable, ImplicitlyCopyable, Writable):
    """The window the player chose."""

    case windowed
    case fullscreen
    case borderless


comptime DISPLAY_CAP_FULLSCREEN = 1
comptime DISPLAY_CAP_BORDERLESS = 2
comptime DISPLAY_CAP_SCALE = 4
comptime DISPLAY_CAP_VSYNC_OFF = 8
comptime DISPLAY_CAP_FPS = 16
comptime DISPLAY_CAP_ALL = 31

comptime SCALE_MIN = 50
comptime SCALE_MAX = 100


def _window_name(m: WindowMode) -> String:
    if m == .fullscreen:
        return "fullscreen"
    if m == .borderless:
        return "borderless"
    return "windowed"


struct DisplaySettings(Copyable, Movable):
    var window: WindowMode
    var scale: Int  # percent
    var vsync: Bool
    var fps: Int  # 0 = no cap
    var caps: Int  # DISPLAY_CAP_* of the platform; set by the shell

    def __init__(out self):
        self.window = .windowed
        self.scale = 100
        self.vsync = True
        self.fps = 0
        self.caps = 0

    def set(mut self, key: String, value: String) -> Int:
        """Apply one setting from its text form. DEV_OK, DEV_INVALID (unknown key or value) or DEV_UNSUPPORTED (the
        platform cannot do it); nothing changes unless DEV_OK."""
        if key == "window":
            var found = Optional[WindowMode](None)
            for k in [WindowMode.windowed, WindowMode.fullscreen, WindowMode.borderless]:
                if value == _window_name(k):
                    found = k
            guard case .some(m) = found else:
                return DEV_INVALID
            if m == .fullscreen and (self.caps & DISPLAY_CAP_FULLSCREEN) == 0:
                return DEV_UNSUPPORTED
            if m == .borderless and (self.caps & DISPLAY_CAP_BORDERLESS) == 0:
                return DEV_UNSUPPORTED
            self.window = m
            return DEV_OK
        if key == "scale":
            guard case .some(v) = _whole(value) else:
                return DEV_INVALID
            if v < SCALE_MIN or v > SCALE_MAX:
                return DEV_INVALID
            if v != 100 and (self.caps & DISPLAY_CAP_SCALE) == 0:
                return DEV_UNSUPPORTED
            self.scale = v
            return DEV_OK
        if key == "vsync":
            if value != "on" and value != "off":
                return DEV_INVALID
            if value == "off" and (self.caps & DISPLAY_CAP_VSYNC_OFF) == 0:
                return DEV_UNSUPPORTED
            self.vsync = value == "on"
            return DEV_OK
        if key == "fps":
            guard case .some(v) = _whole(value) else:
                return DEV_INVALID
            if v != 0 and v != 30 and v != 60 and v != 120:
                return DEV_INVALID
            if v != 0 and (self.caps & DISPLAY_CAP_FPS) == 0:
                return DEV_UNSUPPORTED
            self.fps = v
            return DEV_OK
        return DEV_INVALID

    def set_line(mut self, line: String) -> Int:
        """`<key> <value>`, the form `app_display_set` takes."""
        var words = List[String]()
        for w in line.split():
            words.append(String(w))
        if len(words) != 2:
            return DEV_INVALID
        return self.set(words[0], words[1])

    def rows(self) -> String:
        """`display <key> <value>` for every setting that is not at its default, one per line."""
        var d = DisplaySettings()
        var out = String()
        if self.window != d.window:
            out += "display window " + _window_name(self.window) + "\n"
        if self.scale != d.scale:
            out += "display scale " + String(self.scale) + "\n"
        if self.vsync != d.vsync:
            out += "display vsync " + ("on" if self.vsync else "off") + "\n"
        if self.fps != d.fps:
            out += "display fps " + String(self.fps) + "\n"
        return out^

    def load_rows(mut self, text: String) -> List[String]:
        """Apply the `display` rows of a profile text; every other row is ignored. A row the platform cannot apply (a
        profile from another device) or cannot parse gives one message (`2: display vsync off: unsupported here`) and
        leaves that setting at its current value."""
        var problems = List[String]()
        var n = 0
        for raw in text.split("\n"):
            n += 1
            var line = String(raw)
            if not line.startswith("display "):
                continue
            var rc = self.set_line(String(line[byte = 8 :]))
            if rc == DEV_UNSUPPORTED:
                problems.append(String(n) + ": " + line + ": unsupported here")
            elif rc != DEV_OK:
                problems.append(String(n) + ": " + line + ": invalid")
        return problems^

    def scaled(self, size: Int) -> Int:
        """`size` pixels at the render scale, at least 1."""
        return max((size * self.scale + 50) // 100, 1)

    def json(self) -> String:
        return (
            String('{"window":"') + _window_name(self.window) + String('","scale":') + String(self.scale)
            + String(',"vsync":') + String("true" if self.vsync else "false") + String(',"fps":') + String(self.fps)
            + String(',"caps":') + String(self.caps) + String("}")
        )


def _whole(text: String) -> Optional[Int]:
    """A whole number of up to 4 digits; None for anything else."""
    var n = text.byte_length()
    if n == 0 or n > 4:
        return None
    var v = 0
    for b in text.as_bytes():
        var c = Int(b)
        if c < 48 or c > 57:
            return None
        v = v * 10 + (c - 48)
    return v


def display_rows(text: String) -> String:
    """The `display` rows of a profile text."""
    var out = String()
    for raw in text.split("\n"):
        var line = String(raw)
        if line.startswith("display "):
            out += line + "\n"
    return out^


struct FrameCap(Copyable, Movable):
    """Which display refreshes draw a frame under an fps cap. Slots are `1000 / fps` ms apart from the first frame; a
    refresh draws when it is the first one at or past half a refresh before the next slot, so the drawn rate is the cap
    on any display at least as fast, and the display's own rate on a slower one."""

    var next_ms: Float64  # the next slot; < 0 before the first frame
    var drawn: Int
    var skipped: Int

    def __init__(out self):
        self.next_ms = -1.0
        self.drawn = 0
        self.skipped = 0

    def due(mut self, now_ms: Float64, fps: Int, refresh_ms: Float64 = 0.0) -> Bool:
        """True if the refresh at `now_ms` should draw. `fps` 0 draws every refresh. `refresh_ms` is the display's
        refresh interval if known (the slot is taken up to half of it early, so jitter does not drop a frame); 0 means
        unknown, then 2 ms of slack."""
        if fps <= 0:
            self.next_ms = -1.0
            self.drawn += 1
            return True
        var period = 1000.0 / Float64(fps)
        var slack = refresh_ms * 0.5 if refresh_ms > 0.0 else 2.0
        if self.next_ms < 0.0 or now_ms - self.next_ms > period * 4.0 or self.next_ms - now_ms > period * 4.0:
            # the first frame, back after a long gap (a hidden tab), or a clock that went back: start the slots again from now
            self.next_ms = now_ms + period
            self.drawn += 1
            return True
        if now_ms + slack < self.next_ms:
            self.skipped += 1
            return False
        self.next_ms += period
        if self.next_ms < now_ms:
            self.next_ms = now_ms + period
        self.drawn += 1
        return True
