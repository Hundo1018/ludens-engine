"""Local and cloud copies of one save slot (ludens-engine #204): the rule for when they differ. Standard library only.

A game that keeps a slot both on the device (`platform/save_store.mojo`) and in a `CloudSave` has two files in the same
format (`encode_save`: version, generation, checksum, payload). `compare_saves(local, cloud)` decodes both and says what
to do; it never merges and never picks one by itself when both are valid and different:

| result | when | what the game gets |
|---|---|---|
| `SYNC_SAME` | both valid with the same payload and version (generations may differ) | `local` |
| `SYNC_LOCAL_ONLY` | the cloud copy is missing or not valid | `local` (upload it) |
| `SYNC_CLOUD_ONLY` | the local copy is missing or not valid | `cloud` (keep it) |
| `SYNC_CONFLICT` | both valid, payload or version differ | both, with their generations; `newer` names the one with the higher generation (0 local, 1 cloud, -1 equal) |
| `SYNC_NONE` | neither is valid | nothing |

`SYNC_CONFLICT` is handed to the player the way `SAVE_BACKUP_OFFERED` is: show both (the slot metadata of
`platform/save_meta.mojo` gives time, play time and a summary for each) and let them choose. A generation counts the
writes on one device, so a higher one is not proof of the later game: two devices that both played from generation 5
reach 6 each. That is why the rule asks."""
from platform.save_store import DecodedFile, FILE_ABSENT, FILE_VALID, decode_save

comptime SYNC_NONE = 0
comptime SYNC_SAME = 1
comptime SYNC_LOCAL_ONLY = 2
comptime SYNC_CLOUD_ONLY = 3
comptime SYNC_CONFLICT = 4


struct SyncResult(Movable):
    var status: Int
    var local: DecodedFile  # state FILE_VALID when the local copy decoded
    var cloud: DecodedFile
    var newer: Int  # SYNC_CONFLICT: 0 local, 1 cloud, -1 the same generation

    def __init__(out self, status: Int, var local: DecodedFile, var cloud: DecodedFile, newer: Int):
        self.status = status
        self.local = local^
        self.cloud = cloud^
        self.newer = newer


def _same_payload(a: DecodedFile, b: DecodedFile) -> Bool:
    if a.version != b.version or len(a.payload) != len(b.payload):
        return False
    for i in range(len(a.payload)):
        if a.payload[i] != b.payload[i]:
            return False
    return True


def compare_saves(local: List[UInt8], cloud: List[UInt8]) -> SyncResult:
    """`local` and `cloud` are the two files' bytes; an empty list is a missing copy."""
    var l = decode_save(local) if len(local) > 0 else DecodedFile(FILE_ABSENT, "missing")
    var c = decode_save(cloud) if len(cloud) > 0 else DecodedFile(FILE_ABSENT, "missing")
    var lv = l.state == FILE_VALID
    var cv = c.state == FILE_VALID
    if not lv and not cv:
        return SyncResult(SYNC_NONE, l^, c^, -1)
    if lv and not cv:
        return SyncResult(SYNC_LOCAL_ONLY, l^, c^, 0)
    if cv and not lv:
        return SyncResult(SYNC_CLOUD_ONLY, l^, c^, 1)
    if _same_payload(l, c):
        return SyncResult(SYNC_SAME, l^, c^, -1)
    var newer = 0 if l.generation > c.generation else (1 if c.generation > l.generation else -1)
    return SyncResult(SYNC_CONFLICT, l^, c^, newer)
