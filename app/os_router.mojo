"""The one reader of `os_poll`. The host has a single result queue (shell/web/os_host.mjs): whoever calls `os_poll` takes the next
packet whoever asked for it, so two consumers that each poll drop each other's results. The router drains it and keeps a queue per
owner, chosen by what the packet is:

    kind 2 (file read) with id PROFILE_READ_ID  -> the input profile (app/profile.mojo)
    kind 2 (file read) with id 118 or 119       -> telemetry's consent record and crash slot (game/telemetry_host.mojo)
    kind 2 (file read) with any other id        -> the save seam (app/os_cloud_save.mojo)
    kind 1 (clipboard text)                     -> the clipboard consumer
    kinds 3 to 5 (directory list, open / save dialog) -> the dialog consumer (`take_dialog`)
    kind 6 (text input: commit, composition)    -> the text input consumer (`take_text`, app/os_text.mojo)
    kind 7 (a packed file, #154)                -> the asset consumer (`take_asset`, app/game_assets.mojo)
    kind 32 (device permission result, #135)    -> one queue per device (the packet's first payload byte)
    kinds 33 to 39 (other device results)       -> one queue per kind: the device seams (app/os_device.mojo)
    kinds 16 to 20 (sign in, achievements, saved games), 25 to 31 (store and ads), 40 to 43 (review, share,
    notifications, location)
                                                -> one queue per kind: the service seams (app/os_service.mojo)
    anything else                               -> dropped and counted in `foreign()`

An owner takes only its own queue (`take_profile`, `take_file`, `take_clipboard`, `take_dialog`, `take_text`, `take_device`,
`take_permission`; each pumps first), so a packet waits until
its owner asks. A packet larger than `cap` given to `OsRouter(cap)` (default 4 MiB) is dropped by the host and counted in
`oversized()`: the router reads into one buffer of its own, not the caller's.

An `OsRouter` is a handle: a copy shares the queues, so the app gives the same router to every consumer."""
from std.memory import Layout, alloc
from os import os_poll
from platform.device import Device, DEV_KIND_COUNT, DEV_KIND_FIRST, KIND_DEV_PERMISSION
from platform.packets import (
    KIND_ADS_SHOW,
    KIND_LOCATION,
    KIND_REVIEW,
    KIND_SAVE_READ,
    KIND_SIGN_IN,
    KIND_STORE_PRODUCTS,
    PACKET_HEADER,
    PacketQueue,
)

comptime PROFILE_READ_ID: Int32 = 117  # the request id the input profile read is made with (app/profile.mojo)
comptime TELEMETRY_READ_FIRST = 118  # game/telemetry_host.mojo CONSENT_READ_ID; CRASH_READ_ID is 119
comptime TELEMETRY_READ_LAST = 119
comptime ROUTER_CAP = 4 * 1024 * 1024
comptime _KIND_CLIPBOARD = 1
comptime _KIND_FILE = 2
comptime KIND_DIR = 3
comptime KIND_OPEN = 4
comptime KIND_SAVE_AS = 5
comptime KIND_TEXT = 6
comptime KIND_ASSET = 7
comptime _PER_PUMP = 256
comptime _SERVICE_KINDS = KIND_LOCATION + 1  # the service queues are indexed by kind; only service_kind() kinds are used


def service_kind(kind: Int) -> Bool:
    """A result of the os_svc_* services (app/os_service.mojo)."""
    return (kind >= KIND_SIGN_IN and kind <= KIND_SAVE_READ) or (kind >= KIND_STORE_PRODUCTS and kind <= KIND_ADS_SHOW) or (kind >= KIND_REVIEW and kind <= KIND_LOCATION)


struct _Inbox(Movable):
    var profile: PacketQueue
    var files: PacketQueue
    var telemetry: PacketQueue
    var clipboard: PacketQueue
    var dialogs: PacketQueue
    var text: PacketQueue
    var assets: PacketQueue
    var devices: List[PacketQueue]
    var permissions: List[PacketQueue]
    var services: List[PacketQueue]
    var rx: List[UInt8]
    var foreign: Int
    var oversized: Int

    def __init__(out self, cap: Int):
        self.profile = PacketQueue()
        self.files = PacketQueue()
        self.telemetry = PacketQueue()
        self.clipboard = PacketQueue()
        self.dialogs = PacketQueue()
        self.text = PacketQueue()
        self.assets = PacketQueue()
        self.devices = List[PacketQueue]()
        self.permissions = List[PacketQueue]()
        for _ in range(DEV_KIND_COUNT):
            self.devices.append(PacketQueue())
            self.permissions.append(PacketQueue())
        self.services = List[PacketQueue]()
        for _ in range(_SERVICE_KINDS):
            self.services.append(PacketQueue())
        self.rx = List[UInt8](length=cap, fill=0)
        self.foreign = 0
        self.oversized = 0


struct OsRouter(Copyable, ImplicitlyCopyable, Movable):
    var _p: Pointer[_Inbox, MutUnsafeUntrackedOrigin]

    def __init__(out self, cap: Int = ROUTER_CAP):
        var p = alloc(Layout[_Inbox](length=1)).unsafe_leak()
        p.unsafe_write(_Inbox(cap))
        self._p = Pointer[_Inbox, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(p))

    def pump(self):
        """Move what the host has queued (at most 256 packets) into the owners' queues."""
        for _ in range(_PER_PUMP):
            var n = Int(os_poll(UInt64(Int(self._p[].rx.unsafe_ptr())), UInt64(len(self._p[].rx))))
            if n == 0:
                return
            if n < 0:
                self._p[].oversized += 1
                continue
            if n < PACKET_HEADER:
                self._p[].foreign += 1
                continue
            var kind = Int(self._p[].rx[0])
            var id = Int(self._p[].rx[1]) | (Int(self._p[].rx[2]) << 8) | (Int(self._p[].rx[3]) << 16) | (Int(self._p[].rx[4]) << 24)
            var bytes = List[UInt8](capacity=Int(n))
            bytes.extend(Span(self._p[].rx)[:n])
            if kind == _KIND_FILE and id == Int(PROFILE_READ_ID):
                _ = self._p[].profile.push(bytes^)
            elif kind == _KIND_FILE and id >= TELEMETRY_READ_FIRST and id <= TELEMETRY_READ_LAST:
                _ = self._p[].telemetry.push(bytes^)
            elif kind == _KIND_FILE:
                _ = self._p[].files.push(bytes^)
            elif kind == _KIND_CLIPBOARD:
                _ = self._p[].clipboard.push(bytes^)
            elif kind >= KIND_DIR and kind <= KIND_SAVE_AS:
                _ = self._p[].dialogs.push(bytes^)
            elif kind == KIND_TEXT:
                _ = self._p[].text.push(bytes^)
            elif kind == KIND_ASSET:
                _ = self._p[].assets.push(bytes^)
            elif kind == KIND_DEV_PERMISSION and n > PACKET_HEADER and Int(self._p[].rx[PACKET_HEADER]) < DEV_KIND_COUNT:
                _ = self._p[].permissions[Int(self._p[].rx[PACKET_HEADER])].push(bytes^)
            elif kind > KIND_DEV_PERMISSION and kind < DEV_KIND_FIRST + DEV_KIND_COUNT:
                _ = self._p[].devices[kind - DEV_KIND_FIRST].push(bytes^)
            elif service_kind(kind):
                _ = self._p[].services[kind].push(bytes^)
            else:
                self._p[].foreign += 1

    def take_profile(self, buf: UInt64, cap: Int) -> Int:
        """The next profile packet (PacketQueue.poll: length, 0 none, -1 dropped for being larger than cap)."""
        self.pump()
        return self._p[].profile.poll(buf, cap)

    def take_file(self, buf: UInt64, cap: Int) -> Int:
        self.pump()
        return self._p[].files.poll(buf, cap)

    def take_telemetry(self, buf: UInt64, cap: Int) -> Int:
        """The next file packet of telemetry's reads (ids 118 and 119). Same return values as `take_file`."""
        self.pump()
        return self._p[].telemetry.poll(buf, cap)

    def take_clipboard(self, buf: UInt64, cap: Int) -> Int:
        self.pump()
        return self._p[].clipboard.poll(buf, cap)

    def take_dialog(self, buf: UInt64, cap: Int) -> Int:
        """The next directory list or open / save dialog result (kinds 3 to 5)."""
        self.pump()
        return self._p[].dialogs.poll(buf, cap)

    def take_text(self, buf: UInt64, cap: Int) -> Int:
        """The next text input event (kind 6)."""
        self.pump()
        return self._p[].text.poll(buf, cap)

    def take_asset(self) -> List[UInt8]:
        """The next packed file's packet (kind 7), empty when none waits."""
        self.pump()
        return self._p[].assets.take()

    def take_device(self, kind: Int, buf: UInt64, cap: Int) -> Int:
        """The next result of a device seam, by packet kind (KIND_DEV_*). Same return values as `take_file`."""
        if kind <= KIND_DEV_PERMISSION or kind >= DEV_KIND_FIRST + DEV_KIND_COUNT:
            return 0
        self.pump()
        return self._p[].devices[kind - DEV_KIND_FIRST].poll(buf, cap)

    def take_permission(self, device: Device, buf: UInt64, cap: Int) -> Int:
        """The next KIND_DEV_PERMISSION result for `device`. Same return values as `take_file`."""
        self.pump()
        return self._p[].permissions[device.code()].poll(buf, cap)

    def take_service(self, kind: Int, buf: UInt64, cap: Int) -> Int:
        """The next service result of packet kind `kind` (`service_kind`). Same return values as `take_file`."""
        if not service_kind(kind):
            return 0
        self.pump()
        return self._p[].services[kind].poll(buf, cap)

    def service_dropped(self) -> Int:
        var n = 0
        for i in range(_SERVICE_KINDS):
            n += self._p[].services[i].dropped()
        return n

    def device_dropped(self) -> Int:
        """Device results dropped for being larger than the caller's `cap`, over every device queue."""
        var n = 0
        for i in range(DEV_KIND_COUNT):
            n += self._p[].devices[i].dropped() + self._p[].permissions[i].dropped()
        return n

    def foreign(self) -> Int:
        return self._p[].foreign

    def oversized(self) -> Int:
        return self._p[].oversized
