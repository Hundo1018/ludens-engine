"""Open and save dialogs for a game (ludens-engine #10, step 5c of the editor plan): the user picks one file, the game gets its
bytes; or the game hands over bytes and the user picks where they go. A game never sees a path.

A game returns its requests from `GameMode.file_requests` (each with an id it chooses); the host shows the system dialog
(shell/web/os_host.mjs `browserDialogs`, the Android Storage Access Framework, `w2c_host.c` where a shell gives one) and
calls `GameMode.file_result` with the answer in a later frame. A browser allows a picker only shortly after a user gesture,
so a game asks in the frame of the tap that wants it.

    FILE_OPEN: `accept` lists suffixes (".ludensbug,.txt": a dot and 1-16 letters or digits each; a host refuses any
               other, so no "-"), or "" for any. Result: FILE_OK with `name` and `bytes`, FILE_CANCELLED, or FILE_ERROR
               (the host refused, or the file is larger than the host takes: 64 MiB on the web).
    FILE_SAVE: `name` is the suggested file name, `bytes` what to write. Result: FILE_OK with the name it was saved as
               (a download reports FILE_OK at once), FILE_CANCELLED or FILE_ERROR.

Standard library only."""

comptime FILE_OPEN = 4  # the packet kinds of os_host.mjs: KIND_OPEN
comptime FILE_SAVE = 5  # KIND_SAVE_AS
comptime FILE_OK = 0
comptime FILE_ERROR = 2
comptime FILE_CANCELLED = 3
comptime FILE_REFUSED = -1  # the host has no dialog (node, a headless shell) or refused the request: no dialog opened


struct FileRequest(Copyable, Movable):
    var kind: Int  # FILE_OPEN / FILE_SAVE
    var id: Int  # the game's; the result carries it back
    var accept: String  # FILE_OPEN: ".a,.b" or ""
    var name: String  # FILE_SAVE: the suggested name
    var bytes: List[UInt8]  # FILE_SAVE: what to write

    def __init__(out self, kind: Int, id: Int, accept: String, name: String, var bytes: List[UInt8]):
        self.kind = kind
        self.id = id
        self.accept = accept
        self.name = name
        self.bytes = bytes^

    @staticmethod
    def open(id: Int, accept: String) -> Self:
        return Self(FILE_OPEN, id, accept, String(), List[UInt8]())

    @staticmethod
    def save(id: Int, name: String, var bytes: List[UInt8]) -> Self:
        return Self(FILE_SAVE, id, String(), name, bytes^)


struct FileResult(Copyable, Movable):
    var kind: Int  # FILE_OPEN / FILE_SAVE
    var id: Int
    var status: Int  # FILE_OK / FILE_ERROR / FILE_CANCELLED / FILE_REFUSED
    var name: String  # the picked file's name, or the name it was saved as
    var bytes: List[UInt8]  # FILE_OPEN with FILE_OK: the file

    def __init__(out self, kind: Int, id: Int, status: Int, name: String, var bytes: List[UInt8]):
        self.kind = kind
        self.id = id
        self.status = status
        self.name = name
        self.bytes = bytes^


def parse_dialog_packet(data: List[UInt8]) -> FileResult:
    """A kind 4 or 5 packet of os_host.mjs ([kind u8][id u32 LE][status u8][payload]) as a `FileResult`. A packet too short,
    or an open result whose name runs past its end, is FILE_ERROR."""
    if len(data) < 6:
        return FileResult(0, 0, FILE_ERROR, String(), List[UInt8]())
    var kind = Int(data[0])
    var id = Int(data[1]) | (Int(data[2]) << 8) | (Int(data[3]) << 16) | (Int(data[4]) << 24)
    var status = Int(data[5])
    if status != FILE_OK:
        return FileResult(kind, id, status, String(), List[UInt8]())
    if kind == FILE_SAVE:
        var name = List[UInt8]()
        for i in range(6, len(data)):
            name.append(data[i])
        return FileResult(kind, id, FILE_OK, String(unsafe_from_utf8=name), List[UInt8]())
    if len(data) < 8:
        return FileResult(kind, id, FILE_ERROR, String(), List[UInt8]())
    var n = Int(data[6]) | (Int(data[7]) << 8)
    if 8 + n > len(data):
        return FileResult(kind, id, FILE_ERROR, String(), List[UInt8]())
    var name = List[UInt8]()
    for i in range(8, 8 + n):
        name.append(data[i])
    var bytes = List[UInt8](capacity=len(data) - 8 - n)
    for i in range(8 + n, len(data)):
        bytes.append(data[i])
    return FileResult(kind, id, FILE_OK, String(unsafe_from_utf8=name), bytes^)
