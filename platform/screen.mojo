"""The Screen seam: fullscreen, orientation lock, wake lock (docs/platform.md, "Device seams").

`request(id, op)` queues one operation and returns REQ_QUEUED; its result is a KIND_DEV_SCREEN packet, STATUS_OK or
STATUS_ERROR, with payload [op u8][state flags u8]. `state()` is the flags now:
SCREEN_F_FULLSCREEN, SCREEN_F_WAKE (screen kept on), SCREEN_F_ORIENT (orientation locked).

    ScreenOp.fullscreen_enter() / fullscreen_exit()   Fullscreen API. The browser accepts it only inside a user gesture.
    ScreenOp.orient_lock(Orientation)                 Screen Orientation API. Browsers accept it only while fullscreen.
    ScreenOp.orient_unlock()
    ScreenOp.wake_on() / wake_off()                   Wake Lock API. The browser drops the lock when the page is hidden.

Leaving fullscreen releases an orientation lock. An op the platform does not offer (its SCREEN_CAP_* bit is missing from
`capabilities()`) returns DEV_UNSUPPORTED at once and queues nothing. Numbers from outside Mojo go through `ScreenOp.from_code`.

MemoryScreen follows those rules, with `grant_activation()` standing in for a tap. Standard library only."""
from platform.device import Availability, DEV_UNSUPPORTED, KIND_DEV_SCREEN
from platform.packets import PacketQueue, REQ_QUEUED, STATUS_ERROR, STATUS_OK, packet

comptime SCREEN_F_FULLSCREEN = 1
comptime SCREEN_F_WAKE = 2
comptime SCREEN_F_ORIENT = 4

comptime SCREEN_CAP_FULLSCREEN = 1
comptime SCREEN_CAP_WAKE = 2
comptime SCREEN_CAP_ORIENT = 4


enum Orientation(Equatable, ImplicitlyCopyable, Writable):
    case portrait
    case landscape
    case any

    def code(self) -> Int:
        match self:
            case .portrait:
                return 1
            case .landscape:
                return 2
            case .any:
                return 3

    @staticmethod
    def from_code(code: Int) -> Optional[Orientation]:
        if code == 1:
            return Orientation.portrait
        if code == 2:
            return Orientation.landscape
        if code == 3:
            return Orientation.any
        return None


union ScreenOp(ImplicitlyCopyable):
    """One screen request. Only the orientation lock has an argument, so a lock without one cannot be written."""

    case fullscreen_enter()
    case fullscreen_exit()
    case orient_lock(Orientation)
    case orient_unlock()
    case wake_on()
    case wake_off()

    def code(self) -> Int:
        """The operation's number at the host import and in the result packet."""
        match self:
            case .fullscreen_enter():
                return 1
            case .fullscreen_exit():
                return 2
            case .orient_lock(_):
                return 3
            case .orient_unlock():
                return 4
            case .wake_on():
                return 5
            case .wake_off():
                return 6

    def arg(self) -> Int:
        """The host import's third argument: the orientation's number, 0 for the operations without one."""
        if case .orient_lock(o) = self:
            return o.code()
        return 0

    def cap(self) -> Int:
        """The SCREEN_CAP_* bit it needs."""
        match self:
            case .fullscreen_enter() | .fullscreen_exit():
                return SCREEN_CAP_FULLSCREEN
            case .orient_lock(_) | .orient_unlock():
                return SCREEN_CAP_ORIENT
            case .wake_on() | .wake_off():
                return SCREEN_CAP_WAKE

    @staticmethod
    def from_code(code: Int, arg: Int) -> Optional[ScreenOp]:
        """The operation two numbers from outside Mojo name; None for an unknown one or a lock with no such orientation."""
        if code == 1:
            return ScreenOp.fullscreen_enter()
        if code == 2:
            return ScreenOp.fullscreen_exit()
        if code == 3:
            guard case .some(o) = Orientation.from_code(arg) else:
                return None
            return ScreenOp.orient_lock(o)
        if code == 4:
            return ScreenOp.orient_unlock()
        if code == 5:
            return ScreenOp.wake_on()
        if code == 6:
            return ScreenOp.wake_off()
        return None


trait Screen(Movable):
    def availability(self) -> Availability:
        ...

    def capabilities(self) -> Int:
        ...

    def request(mut self, id: Int, op: ScreenOp) -> Int:
        ...

    def state(self) -> Int:
        ...

    def poll(mut self, buf: UInt64, cap: Int) -> Int:
        ...

    def dropped(self) -> Int:
        ...


struct MemoryScreen(Screen):
    var caps: Int
    var orientation: Optional[Orientation]
    """The orientation of the current lock, None when unlocked."""
    var _flags: Int
    var _activation: Bool
    var _q: PacketQueue

    def __init__(out self, caps: Int = SCREEN_CAP_FULLSCREEN | SCREEN_CAP_WAKE | SCREEN_CAP_ORIENT):
        self.caps = caps
        self.orientation = None
        self._flags = 0
        self._activation = False
        self._q = PacketQueue()

    def grant_activation(mut self):
        """A tap: the next fullscreen entry is allowed (one use, like a browser's transient activation)."""
        self._activation = True

    def availability(self) -> Availability:
        return Availability.granted if self.caps != 0 else Availability.unsupported

    def capabilities(self) -> Int:
        return self.caps

    def state(self) -> Int:
        return self._flags

    def request(mut self, id: Int, op: ScreenOp) -> Int:
        if self.caps & op.cap() == 0:
            return DEV_UNSUPPORTED
        var ok = True
        match op:
            case .fullscreen_enter():
                ok = self._activation
                self._activation = False
                if ok:
                    self._flags |= SCREEN_F_FULLSCREEN
            case .fullscreen_exit():
                self._flags &= ~(SCREEN_F_FULLSCREEN | SCREEN_F_ORIENT)
                self.orientation = None
            case .orient_lock(o):
                ok = (self._flags & SCREEN_F_FULLSCREEN) != 0
                if ok:
                    self._flags |= SCREEN_F_ORIENT
                    self.orientation = o
            case .orient_unlock():
                self._flags &= ~SCREEN_F_ORIENT
                self.orientation = None
            case .wake_on():
                self._flags |= SCREEN_F_WAKE
            case .wake_off():
                self._flags &= ~SCREEN_F_WAKE
        var payload = List[UInt8]()
        payload.append(UInt8(op.code()))
        payload.append(UInt8(self._flags))
        _ = self._q.push(packet(KIND_DEV_SCREEN, id, STATUS_OK if ok else STATUS_ERROR, payload))
        return REQ_QUEUED

    def poll(mut self, buf: UInt64, cap: Int) -> Int:
        return self._q.poll(buf, cap)

    def dropped(self) -> Int:
        return self._q.dropped()
