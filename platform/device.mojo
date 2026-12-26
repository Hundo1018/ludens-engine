"""Shared parts of the device seams (docs/platform.md, "Device seams"): which device, what state its permission is in,
the result packet kinds, the return codes, and `PermissionGate`, the permission state the in-memory backends use.

A device request returns at once. When it finishes (a permission prompt answered, a camera opened, fullscreen entered) the
result is a packet in the layout `os_poll` uses, `[kind u8][id u32 LE][status u8][payload]` (platform/packets.mojo); the
game takes it with the seam's `poll(buf, cap)`. Reads of a device that is already open (the latest motion sample, a camera
frame, microphone samples, pointer movement) are plain calls that copy into a buffer the game owns.

Standard library only."""
from platform.packets import PacketQueue, REQ_INVALID, STATUS_ERROR, STATUS_OK, packet


enum Device(Equatable, ImplicitlyCopyable, Writable):
    """The devices, numbered as the host counts them (shell/web/device_host.mjs)."""

    case haptics
    case motion
    case screen
    case pointer_lock
    case camera
    case microphone

    def code(self) -> Int:
        match self:
            case .haptics:
                return 1
            case .motion:
                return 2
            case .screen:
                return 3
            case .pointer_lock:
                return 4
            case .camera:
                return 5
            case .microphone:
                return 6


enum Availability(Equatable, ImplicitlyCopyable, Writable):
    """Whether a device or a service can be used."""

    case unsupported  # no such device or API here (no camera, iOS Safari's `navigator.vibrate`, an insecure page)
    case prompt  # usable after a request: the user has not been asked yet, or the platform asks on first use
    case granted
    case denied

    def code(self) -> Int:
        """The number the host and the packets use."""
        match self:
            case .unsupported:
                return 0
            case .prompt:
                return 1
            case .granted:
                return 2
            case .denied:
                return 3

    @staticmethod
    def from_code(code: Int) -> Optional[Availability]:
        if code == 0:
            return Availability.unsupported
        if code == 1:
            return Availability.prompt
        if code == 2:
            return Availability.granted
        if code == 3:
            return Availability.denied
        return None

    @staticmethod
    def from_host(code: Int) -> Availability:
        """What a host import answered; a number no state has means the device cannot be used."""
        return Availability.from_code(code).or_else(Availability.unsupported)


comptime DEV_OK = 0
comptime DEV_INVALID = REQ_INVALID
"""An argument is out of range (-3, the value REQ_INVALID has)."""
comptime DEV_UNSUPPORTED = -5
comptime DEV_NOT_GRANTED = -6
"""The permission was denied, or is not asked for yet and the call does not ask."""
comptime DEV_BUSY = -7
"""The device is already open."""

comptime KIND_DEV_PERMISSION = 32
"""Result of `request_permission`. Payload: [device u8][availability u8]. Status STATUS_OK when granted, else STATUS_ERROR."""
comptime KIND_DEV_SCREEN = 33
"""Result of a screen request. Payload: [op u8][state flags u8]. STATUS_ERROR when the platform refused."""
comptime KIND_DEV_POINTER = 34
"""Result of a pointer lock request, or the lock ending (id 0). Payload: [locked u8]."""
comptime KIND_DEV_CAMERA = 35
"""Result of a camera open. STATUS_OK: payload [width u32 LE][height u32 LE]. STATUS_ERROR: payload [availability u8]."""
comptime KIND_DEV_MIC = 36
"""Result of a microphone open. STATUS_OK: payload [sample rate u32 LE]. STATUS_ERROR: payload [availability u8]."""
comptime DEV_KIND_FIRST = 32
comptime DEV_KIND_COUNT = 8


def u32_bytes(v: Int) -> List[UInt8]:
    var out = List[UInt8](length=4, fill=0)
    for i in range(4):
        out[i] = UInt8((v >> (8 * i)) & 0xFF)
    return out^


def write_f32(addr: UInt64, index: Int, v: Float32):
    """Write one f32 at `addr + 4 * index` (little endian, the host's layout)."""
    var p = Pointer[Float32, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(addr))
    p.unsafe_offset(index)[] = v


def read_f32(addr: UInt64, index: Int) -> Float32:
    var p = Pointer[Float32, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(addr))
    return p.unsafe_offset(index)[]


struct PermissionGate(Movable):
    """The permission state of one in-memory device. `answer` is what the user will say when asked (`True`: allow). A
    device that is Availability.unsupported stays so. `resolve()` is the prompt: Availability.prompt becomes GRANTED or DENIED, and a
    decision that was already made stays."""
    var device: Device
    var state: Availability
    var answer: Bool
    var asked: Int

    def __init__(out self, device: Device, state: Availability = Availability.prompt, answer: Bool = True):
        self.device = device
        self.state = state
        self.answer = answer
        self.asked = 0

    def resolve(mut self) -> Bool:
        """True when the device may be used now. Shows the prompt once if the state is Availability.prompt."""
        if self.state == Availability.prompt:
            self.asked += 1
            self.state = Availability.granted if self.answer else Availability.denied
        return self.state == Availability.granted

    def request(mut self, id: Int, mut q: PacketQueue) -> Int:
        """Queue a KIND_DEV_PERMISSION result for `request_permission(id)`."""
        var ok = self.resolve()
        var payload = List[UInt8]()
        payload.append(UInt8(self.device.code()))
        payload.append(UInt8(self.state.code()))
        return q.push(packet(KIND_DEV_PERMISSION, id, STATUS_OK if ok else STATUS_ERROR, payload))
