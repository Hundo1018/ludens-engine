"""The Haptics seam (docs/platform.md, "Device seams"): vibrate a phone, rumble a gamepad.

- `vibrate(ms)` and `vibrate_pattern(ptr, count)`: an on / off pattern, no strength. `count` u16 LE millisecond values at
  `ptr`, starting with "on". Web: `navigator.vibrate`. iOS Safari has none, so `capabilities()` lacks HAP_VIBRATE there.
- `vibrate_wave(ptr, count)`: a vibration made of steps with a strength each. `count` entries of WAVE_ENTRY (4) bytes at
  `ptr`: u16 LE milliseconds, u8 strength 0 to 255 (0 = off), u8 0. A device that can set the strength reports
  HAP_AMPLITUDE (Android with an amplitude-controlled motor: `VibrationEffect.createWaveform(timings, amplitudes)`);
  one that cannot plays `wave_to_pattern`: every step with a strength is "on", every 0 step "off" (the web).
- `rumble(pad, strong, weak, ms)`: two motors with a strength each, 0 to 255. Web: `Gamepad.vibrationActuator`.
- `cancel()` stops both.

Limits, the same on every backend: a duration is 1 to MAX_VIBRATE_MS, a pattern has 1 to MAX_PATTERN entries each 0 to
MAX_VIBRATE_MS, a wave has 1 to MAX_PATTERN steps each 0 to MAX_VIBRATE_MS with its fourth byte 0, a pad is 0 to 3,
a strength 0 to 255. Checked in this order: HAP_* capability missing -> DEV_UNSUPPORTED,
then bad arguments -> DEV_INVALID, otherwise DEV_OK. Nothing is queued, so there is no result packet (`poll` carries the
permission result only). A haptic call needs no permission on the web; the platform may still ignore it before the page has
had a tap (Chrome), which no backend can report.

MemoryHaptics records the calls, for tests. Standard library only."""
from platform.device import (
    Availability, Device, DEV_INVALID, DEV_NOT_GRANTED, DEV_OK, DEV_UNSUPPORTED, PermissionGate,
)
from platform.packets import PacketQueue

comptime HAP_VIBRATE = 1
comptime HAP_RUMBLE = 2
comptime HAP_AMPLITUDE = 4
comptime WAVE_ENTRY = 4
comptime MAX_VIBRATE_MS = 5000
comptime MAX_PATTERN = 32
comptime MAX_PADS = 4


trait Haptics(Movable):
    def availability(self) -> Availability:
        ...

    def capabilities(self) -> Int:
        ...

    def request_permission(mut self, id: Int) -> Int:
        ...

    def vibrate(mut self, ms: Int) -> Int:
        ...

    def vibrate_pattern(mut self, ptr: UInt64, count: Int) -> Int:
        ...

    def vibrate_wave(mut self, ptr: UInt64, count: Int) -> Int:
        ...

    def rumble(mut self, pad: Int, strong: Int, weak: Int, ms: Int) -> Int:
        ...

    def cancel(mut self) -> Int:
        ...

    def poll(mut self, buf: UInt64, cap: Int) -> Int:
        ...

    def dropped(self) -> Int:
        ...


def pattern_ok(ptr: UInt64, count: Int) -> Bool:
    if count < 1 or count > MAX_PATTERN:
        return False
    var p = Pointer[UInt8, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(ptr))
    for i in range(count):
        if (Int(p.unsafe_offset(2 * i)[]) | (Int(p.unsafe_offset(2 * i + 1)[]) << 8)) > MAX_VIBRATE_MS:
            return False
    return True


def wave_ok(ptr: UInt64, count: Int) -> Bool:
    if count < 1 or count > MAX_PATTERN:
        return False
    var p = Pointer[UInt8, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(ptr))
    for i in range(count):
        var e = WAVE_ENTRY * i
        if (Int(p.unsafe_offset(e)[]) | (Int(p.unsafe_offset(e + 1)[]) << 8)) > MAX_VIBRATE_MS or p.unsafe_offset(e + 3)[] != 0:
            return False
    return True


def wave_to_pattern(ptr: UInt64, count: Int) -> List[Int]:
    """The on / off milliseconds of a wave (checked by `wave_ok`) for a device without strength: steps with a strength
    are "on", 0 steps "off", neighbours in the same state joined. A pattern starts with "on", so a wave that starts off
    gives a first entry of 0; a last "off" entry is dropped (nothing follows it), and past MAX_PATTERN entries the rest
    is cut (only a wave of 32 steps that starts off and alternates gets there)."""
    var p = Pointer[UInt8, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(ptr))
    var out = List[Int]()
    var on = True
    out.append(0)
    for i in range(count):
        var e = WAVE_ENTRY * i
        var ms = Int(p.unsafe_offset(e)[]) | (Int(p.unsafe_offset(e + 1)[]) << 8)
        var step_on = p.unsafe_offset(e + 2)[] != 0
        if step_on != on:
            out.append(0)
            on = step_on
        out[len(out) - 1] += ms
    if not on and len(out) > 1:
        _ = out.pop()
    while len(out) > MAX_PATTERN:
        _ = out.pop()
    return out^


def pack_wave(steps: List[Int]) -> List[UInt8]:
    """[ms, strength, ms, strength, ...] as the bytes `vibrate_wave` takes (values are not checked here)."""
    var out = List[UInt8](length=WAVE_ENTRY * (len(steps) // 2), fill=0)
    for i in range(len(steps) // 2):
        var ms = steps[2 * i]
        out[WAVE_ENTRY * i] = UInt8(ms & 255)
        out[WAVE_ENTRY * i + 1] = UInt8((ms >> 8) & 255)
        out[WAVE_ENTRY * i + 2] = UInt8(steps[2 * i + 1] & 255)
    return out^


struct MemoryHaptics(Haptics):
    var gate: PermissionGate
    var caps: Int
    var pattern: List[Int]
    """The last vibration, as the on / off milliseconds the platform would have been given."""
    var wave: List[Int]
    """The last wave as [ms, strength, ...], when the backend has HAP_AMPLITUDE; empty otherwise."""
    var vibrations: Int
    var rumbles: Int
    var last_rumble: List[Int]
    """[pad, strong, weak, ms] of the last rumble."""
    var cancels: Int
    var _q: PacketQueue

    def __init__(out self, caps: Int = HAP_VIBRATE | HAP_RUMBLE, state: Availability = Availability.granted):
        self.gate = PermissionGate(Device.haptics, state if caps != 0 else Availability.unsupported)
        self.caps = caps
        self.pattern = List[Int]()
        self.wave = List[Int]()
        self.vibrations = 0
        self.rumbles = 0
        self.last_rumble = List[Int]()
        self.cancels = 0
        self._q = PacketQueue()

    def availability(self) -> Availability:
        return self.gate.state

    def capabilities(self) -> Int:
        return self.caps

    def request_permission(mut self, id: Int) -> Int:
        return self.gate.request(id, self._q)

    def vibrate(mut self, ms: Int) -> Int:
        if self.caps & HAP_VIBRATE == 0:
            return DEV_UNSUPPORTED
        if ms < 1 or ms > MAX_VIBRATE_MS:
            return DEV_INVALID
        self.pattern = List[Int]()
        self.pattern.append(ms)
        self.vibrations += 1
        return DEV_OK

    def vibrate_pattern(mut self, ptr: UInt64, count: Int) -> Int:
        if self.caps & HAP_VIBRATE == 0:
            return DEV_UNSUPPORTED
        if not pattern_ok(ptr, count):
            return DEV_INVALID
        var p = Pointer[UInt8, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(ptr))
        self.pattern = List[Int]()
        for i in range(count):
            self.pattern.append(Int(p.unsafe_offset(2 * i)[]) | (Int(p.unsafe_offset(2 * i + 1)[]) << 8))
        self.vibrations += 1
        return DEV_OK

    def vibrate_wave(mut self, ptr: UInt64, count: Int) -> Int:
        if self.caps & HAP_VIBRATE == 0:
            return DEV_UNSUPPORTED
        if not wave_ok(ptr, count):
            return DEV_INVALID
        self.pattern = wave_to_pattern(ptr, count)
        self.wave = List[Int]()
        if self.caps & HAP_AMPLITUDE != 0:
            var p = Pointer[UInt8, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(ptr))
            for i in range(count):
                self.wave.append(Int(p.unsafe_offset(WAVE_ENTRY * i)[]) | (Int(p.unsafe_offset(WAVE_ENTRY * i + 1)[]) << 8))
                self.wave.append(Int(p.unsafe_offset(WAVE_ENTRY * i + 2)[]))
        self.vibrations += 1
        return DEV_OK

    def rumble(mut self, pad: Int, strong: Int, weak: Int, ms: Int) -> Int:
        if self.caps & HAP_RUMBLE == 0:
            return DEV_UNSUPPORTED
        if pad < 0 or pad >= MAX_PADS or strong < 0 or strong > 255 or weak < 0 or weak > 255 or ms < 1 or ms > MAX_VIBRATE_MS:
            return DEV_INVALID
        self.last_rumble = List[Int]()
        self.last_rumble.append(pad)
        self.last_rumble.append(strong)
        self.last_rumble.append(weak)
        self.last_rumble.append(ms)
        self.rumbles += 1
        return DEV_OK

    def cancel(mut self) -> Int:
        if self.caps == 0:
            return DEV_UNSUPPORTED
        self.pattern = List[Int]()
        self.wave = List[Int]()
        self.cancels += 1
        return DEV_OK

    def poll(mut self, buf: UInt64, cap: Int) -> Int:
        return self._q.poll(buf, cap)

    def dropped(self) -> Int:
        return self._q.dropped()
