"""The host side of `GameMode.file_requests` / `file_result` (game/files.mojo): shows the open and save dialogs the game asks
for through `os_file_open_dialog` / `os_file_save_dialog` and gives it the answers the router (app/os_router.mojo) holds
(kinds 4 and 5, `take_dialog`).

Every host uses the same path: the web page's pickers (shell/web/os_host.mjs `browserDialogs`), the Android Storage Access
Framework (shell/native/w2c_android_os.c), none in node or the Linux probe (a request is then answered FILE_REFUSED at once).
Nothing is read from the router before the game's first request, and the read buffer (the router's largest packet, 4 MiB)
is made then."""
from os import os_file_open_dialog, os_file_save_dialog
from os_router import OsRouter, ROUTER_CAP
from game.files import FILE_OPEN, FILE_REFUSED, FILE_SAVE, FileRequest, FileResult, parse_dialog_packet


struct GameFileHost(Movable):
    var _router: OsRouter
    var _buf: List[UInt8]  # empty until the first request
    var _now: List[FileResult]  # refusals, answered in the next `collect`
    var dropped: Int  # answers larger than the buffer (the router drops them first)

    def __init__(out self, router: OsRouter):
        self._router = router
        self._buf = List[UInt8]()
        self._now = List[FileResult]()
        self.dropped = 0

    def send_all(mut self, reqs: List[FileRequest]):
        for r in reqs:
            if len(self._buf) == 0:
                self._buf = List[UInt8](length=ROUTER_CAP, fill=0)
            var rc: Int32 = -1
            if r.kind == FILE_OPEN:
                rc = os_file_open_dialog(Int32(r.id), UInt64(Int(r.accept.unsafe_ptr())), UInt64(r.accept.byte_length()))
            elif r.kind == FILE_SAVE:
                rc = os_file_save_dialog(
                    Int32(r.id), UInt64(Int(r.name.unsafe_ptr())), UInt64(r.name.byte_length()),
                    UInt64(Int(r.bytes.unsafe_ptr())), UInt64(len(r.bytes)),
                )
            if rc != 0:
                self._now.append(FileResult(r.kind, r.id, FILE_REFUSED, String(), List[UInt8]()))

    def collect(mut self) -> List[FileResult]:
        """Refusals first, then the dialogs' answers in the order they came."""
        var out = self._now^
        self._now = List[FileResult]()
        if len(self._buf) == 0:
            return out^
        var buf = UInt64(Int(self._buf.unsafe_ptr()))
        while True:
            var n = self._router.take_dialog(buf, len(self._buf))
            if n == 0:
                break
            if n < 0:
                self.dropped += 1
                continue
            var data = List[UInt8](capacity=n)
            for i in range(n):
                data.append(self._buf[i])
            var r = parse_dialog_packet(data)
            if r.kind == FILE_OPEN or r.kind == FILE_SAVE:  # a directory list (kind 3) is not the game's
                out.append(r^)
        return out^
