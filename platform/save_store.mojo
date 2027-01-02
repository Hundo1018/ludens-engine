"""Save games over the CloudSave seam (docs/save-games.md, issue #122): slots, an autosave slot, a profile kept apart from
the run saves, a version per save with a stepwise migration chain, a checksum, and a write that never leaves a slot
without a loadable file.

File format (all integers little-endian), HEADER_BYTES = 30 bytes and then the payload:

    magic u32 "LSVE" | format u16 | version u32 | generation u64 | payload_length u32 | checksum u64 | payload

`format` is this container's layout (1 or SAVE_FORMAT = 2). Every format version keeps the magic, `format`, payload length and
checksum at these offsets, with the same checksum coverage, so an older build can verify a newer file before it reads `format`. `version` is the game's own payload version, 1 or more.
`format` 2 is written only for a save that carries host data beside the game's payload (`extra`: the mods' variables,
game/mod_host.mojo): the bytes after the header are then extra_length u32 | extra | payload, and payload_length counts them all.
`generation` counts the writes to the slot. `checksum` is FNV-1a 64 over the first 22 header bytes and the payload.

A slot is two files, `<key>.0` and `<key>.1`. os_file_* has write and read but no rename, so a write goes to the file that
does NOT hold the newest generation and the older generation stays untouched until the next write: if the write is cut
off, the other file is still complete. A load reads both files and takes the valid one with the higher generation.

Rules a load follows:
  - version greater than the build's: refused (SaveStatus.newer, with a message). `format` is read only after the checksum passes. The slot is not marked writable, so this build
    cannot overwrite a newer build's save. The same for a `format` greater than SAVE_FORMAT.
  - version smaller than the build's: SaveStatus.needs_migration. `migrate_payload` applies one registered step per version.
  - bad magic, a length that is not header + payload_length (truncated or extended) or a checksum mismatch: the file is
    corrupt. If the other file is valid the result is SaveStatus.backup_offered: the payload is the other file's, the message
    says what was wrong, and the caller decides whether to use it. If no file is valid it is SaveStatus.corrupt.
  - neither file exists: SaveStatus.not_found.

A slot must be loaded (`begin_load`) before it is saved, so the store knows which file is free.

`save_with_meta` / `autosave_with_meta` also write the slot's metadata and thumbnail (platform/save_meta.mojo: time, play
time, summary, pixels) into files of their own; `begin_load_meta` reads only the metadata, for a load screen, and
`begin_load_thumbnail` the pixels. The save file's bytes are the same with or without them. Standard library only."""
from platform.cloud_save import CloudSave
from platform.save_meta import FNV_BASIS, SlotMeta, decode_meta, decode_thumb, encode_meta, encode_thumb, fnv1a64, get_uint, put_uint, thumb_hash
from platform.packets import KIND_SAVE_READ, KIND_SAVE_WRITE, PACKET_HEADER, REQ_QUEUED, STATUS_NOT_FOUND, STATUS_OK, text_bytes

comptime SAVE_MAGIC = 0x4556534C  # "LSVE" read as bytes 4C 53 56 45
comptime SAVE_FORMAT: Int = 2
comptime HEADER_BYTES: Int = 30
comptime CHECKED_HEADER: Int = 22


enum SaveStatus(Equatable, ImplicitlyCopyable, Writable):
    """How a load or a save ended."""

    case ok
    case not_found
    case newer
    case corrupt
    case backup_offered
    case needs_migration
    case write_failed
    case refused  # a save request that was not made: the slot was not loaded first, or the name or size is invalid (the message says which)


comptime AUTOSAVE_SLOT = "auto"
comptime MAX_SLOT_NAME: Int = 32
comptime DEFAULT_MAX_PAYLOAD: Int = 4 * 1024 * 1024


# what a SaveEvent answers

enum SavePart(Equatable, ImplicitlyCopyable, Writable):
    """What a `SaveEvent` answers."""

    case slot  # the save itself (begin_load, save, autosave, save_with_meta)
    case meta  # begin_load_meta: `meta` is set, `payload` is empty
    case thumb  # begin_load_thumbnail: `payload` is the RGBA rows, `meta` gives their size

    def code(self) -> Int:
        """The number inside a request id."""
        match self:
            case .slot:
                return 0
            case .meta:
                return 1
            case .thumb:
                return 2


# A request id is op * 8 + k; k picks the file: 0 / 1 the save files, 2 / 3 the metadata, 4 / 5 the thumbnail
comptime _IDS_PER_OP: Int = 8


def encode_save(version: Int, generation: Int, payload: List[UInt8], extra: List[UInt8] = List[UInt8]()) -> List[UInt8]:
    var body = List[UInt8]()
    if len(extra) > 0:
        put_uint(body, UInt64(len(extra)), 4)
        body.extend(extra.copy())
    body.extend(payload.copy())
    var out = List[UInt8](capacity=HEADER_BYTES + len(body))
    put_uint(out, UInt64(SAVE_MAGIC), 4)
    put_uint(out, UInt64(SAVE_FORMAT if len(extra) > 0 else 1), 2)
    put_uint(out, UInt64(version), 4)
    put_uint(out, UInt64(generation), 8)
    put_uint(out, UInt64(len(body)), 4)
    var h = fnv1a64(out, 0, CHECKED_HEADER, FNV_BASIS)
    h = fnv1a64(body, 0, len(body), h)
    put_uint(out, h, 8)
    out.extend(body^)
    return out^


enum FileState(Equatable, ImplicitlyCopyable, Writable):
    """What `decode_save` found."""

    case absent
    case valid
    case corrupt
    case format_newer  # written by a build whose file format this one does not read


struct DecodedFile(Copyable, Movable):
    var state: FileState
    var reason: String
    var version: Int
    var generation: Int
    var payload: List[UInt8]
    var extra: List[UInt8]  # the host's data beside it, empty in a format 1 file

    def __init__(out self, state: FileState, reason: String = String()):
        self.state = state
        self.reason = reason
        self.version = 0
        self.generation = 0
        self.payload = List[UInt8]()
        self.extra = List[UInt8]()


def decode_save(data: List[UInt8]) -> DecodedFile:
    """Check one file. FileState.valid has version, generation and payload set; FileState.corrupt and FileState.format_newer have a reason."""
    if len(data) < HEADER_BYTES:
        return DecodedFile(FileState.corrupt, String("truncated: ") + String(len(data)) + String(" bytes, the header alone is ") + String(HEADER_BYTES))
    if get_uint(data, 0, 4) != UInt64(SAVE_MAGIC):
        return DecodedFile(FileState.corrupt, String("not a save file (bad magic)"))
    var n = Int(get_uint(data, 18, 4))
    if len(data) != HEADER_BYTES + n:
        return DecodedFile(FileState.corrupt, String("truncated or extended: the header says ") + String(n) + String(" payload bytes, the file has ") + String(len(data) - HEADER_BYTES))
    var h = fnv1a64(data, 0, CHECKED_HEADER, FNV_BASIS)
    h = fnv1a64(data, HEADER_BYTES, len(data), h)
    if h != get_uint(data, CHECKED_HEADER, 8):
        return DecodedFile(FileState.corrupt, String("checksum mismatch"))
    # `format` is trusted only after the checksum has passed, so one damaged byte there is corruption, not a newer build's file
    var fmt = Int(get_uint(data, 4, 2))
    if fmt > SAVE_FORMAT:
        return DecodedFile(FileState.format_newer, String("file format ") + String(fmt) + String(" is newer than this build reads (") + String(SAVE_FORMAT) + String(")"))
    var d = DecodedFile(FileState.valid)
    d.version = Int(get_uint(data, 6, 4))
    d.generation = Int(get_uint(data, 10, 8))
    var at = HEADER_BYTES
    if fmt >= 2:
        var ne = Int(get_uint(data, at, 4)) if n >= 4 else n
        if n < 4 or ne > n - 4:
            return DecodedFile(FileState.corrupt, String("the host data runs past the end"))
        at += 4
        for i in range(at, at + ne):
            d.extra.append(data[i])
        at += ne
    for i in range(at, len(data)):
        d.payload.append(data[i])
    return d^


trait Migrator:
    """The game's migration chain: one step per version, `migrate(v, payload)` turns a version-v payload into version v + 1."""

    def can_migrate(self, from_version: Int) -> Bool:
        ...

    def migrate(self, from_version: Int, payload: List[UInt8]) raises -> List[UInt8]:
        ...


def migrate_payload[M: Migrator](m: M, payload: List[UInt8], from_version: Int, to_version: Int) raises -> List[UInt8]:
    """Apply the steps from_version, from_version + 1, ... to_version - 1. A missing step raises with its version."""
    var data = payload.copy()
    var v = from_version
    while v < to_version:
        if not m.can_migrate(v):
            raise Error("save: no migration from version " + String(v) + " to " + String(v + 1))
        data = m.migrate(v, data)
        v += 1
    return data^


struct SaveEvent(Copyable, Movable):
    var op: Int
    var is_load: Bool
    var key: String
    var status: SaveStatus
    var message: String
    var version: Int  # of the payload, as stored (a load)
    var generation: Int
    var needs_migration: Bool  # the payload's version is older than the build's, whatever the status (a backup can be older too)
    var payload: List[UInt8]
    var extra: List[UInt8]  # the host's data beside it (`autosave_with_meta` `extra`)
    var what: SavePart
    var meta: SlotMeta  # SavePart.meta / SavePart.thumb

    def __init__(out self, op: Int, is_load: Bool, key: String, status: SaveStatus):
        self.op = op
        self.is_load = is_load
        self.key = key
        self.status = status
        self.message = String()
        self.version = 0
        self.generation = 0
        self.needs_migration = False
        self.payload = List[UInt8]()
        self.extra = List[UInt8]()
        self.what = .slot
        self.meta = SlotMeta()

    def usable(self) -> Bool:
        """True when `payload` holds a save the caller may use (after migrating it if status is SaveStatus.needs_migration). A
        SaveStatus.backup_offered payload is usable only if the caller accepts the backup."""
        return self.status == .ok or self.status == .needs_migration or self.status == .backup_offered


struct _Slot(Copyable, Movable):
    var key: String
    var known: Bool
    var generation: Int  # of the newest valid file
    var target: Int  # the file the next write goes to (0 or 1)
    var repair_both: Bool  # no valid file was found: the next write goes to both files, so no corrupt file is left behind

    def __init__(out self, key: String):
        self.key = key
        self.known = False
        self.generation = 0
        self.target = 0
        self.repair_both = False


struct _Op(Copyable, Movable):
    var id: Int
    var key: String
    var is_load: Bool
    var current_version: Int
    var got: List[Bool]  # per file
    var status: List[Int]  # STATUS_* of each read result
    var data: List[List[UInt8]]
    var write_version: Int
    var write_generation: Int
    var write_target: Int
    var writes_left: Int
    var write_failed: Bool
    var what: SavePart  # of a load
    var meta: SlotMeta  # a thumbnail load: the metadata that names it

    def __init__(out self, id: Int, key: String, is_load: Bool):
        self.id = id
        self.key = key
        self.is_load = is_load
        self.current_version = 0
        self.got = List[Bool](length=2, fill=False)
        self.status = List[Int](length=2, fill=0)
        self.data = List[List[UInt8]]()
        self.data.append(List[UInt8]())
        self.data.append(List[UInt8]())
        self.write_version = 0
        self.write_generation = 0
        self.write_target = 0
        self.writes_left = 1
        self.write_failed = False
        self.what = .slot
        self.meta = SlotMeta()


def valid_slot_name(name: String) -> Bool:
    var n = name.byte_length()
    if n == 0 or n > MAX_SLOT_NAME:
        return False
    for b in name.as_bytes():
        var c = Int(b)
        var ok = (c >= 48 and c <= 57) or (c >= 65 and c <= 90) or (c >= 97 and c <= 122) or c == 45 or c == 95
        if not ok:
            return False
    return True


struct SaveStore[C: CloudSave & Deinitable](Movable):
    """Run slots (`save` / `begin_load`), the autosave slot (AUTOSAVE_SLOT) and one profile, over any CloudSave. Every call
    that touches storage returns an op number at once (negative: refused, see `last_error`); `poll` returns the finished
    ones as SaveEvents."""

    var cloud: Self.C
    var max_payload: Int
    var last_error: String
    var _slots: List[_Slot]
    var _ops: List[_Op]
    var _next_op: Int
    var _buf: List[UInt8]
    var bytes_read: Int  # file bytes the storage has returned so far (what a load screen's listing costs)

    def __init__(out self, var cloud: Self.C, max_payload: Int = DEFAULT_MAX_PAYLOAD):
        self.cloud = cloud^
        self.max_payload = max_payload
        self.last_error = String()
        self._slots = List[_Slot]()
        self._ops = List[_Op]()
        self._next_op = 1
        self.bytes_read = 0
        self._buf = List[UInt8](length=PACKET_HEADER + HEADER_BYTES + max_payload, fill=0)

    def _slot(mut self, key: String) -> Int:
        for i in range(len(self._slots)):
            if self._slots[i].key == key:
                return i
        self._slots.append(_Slot(key))
        return len(self._slots) - 1

    def slot_known(mut self, key: String) -> Bool:
        return self._slots[self._slot(key)].known

    def _file(self, key: String, i: Int) -> String:
        return key + String(".") + String(i)

    def _side(self, key: String, what: SavePart, i: Int) -> String:
        """The name of file `i` of the metadata (what 1) or the thumbnail (what 2) of `key`."""
        return key + (String(".m") if what == .meta else String(".t")) + String(i)

    def _begin_load(mut self, key: String, current_version: Int, what: SavePart = .slot) -> Optional[Int]:
        var id = self._next_op
        self._next_op += 1
        var op = _Op(id, key, True)
        op.current_version = current_version
        op.what = what
        for i in range(2):
            var name = self._file(key, i) if what == .slot else self._side(key, what, i)
            if self.cloud.read_request(id * _IDS_PER_OP + 2 * what.code() + i, name) != REQ_QUEUED:
                self.last_error = String("storage refused the read of ") + name
                return None
        self._ops.append(op^)
        return id

    def _begin_save(mut self, key: String, version: Int, payload: List[UInt8]) -> Optional[Int]:
        var no_meta = SlotMeta()
        return self._begin_save(key, version, payload, no_meta, List[UInt8](), 0, 0)

    def _begin_save(mut self, key: String, version: Int, payload: List[UInt8], meta: SlotMeta, thumb: List[UInt8], tw: Int, th: Int, extra: List[UInt8] = List[UInt8]()) -> Optional[Int]:
        if version < 1 or version > 0x7FFFFFFF:
            self.last_error = String("save version must be 1 or more")
            return None
        if len(payload) + len(extra) > self.max_payload:
            self.last_error = String("payload of ") + String(len(payload) + len(extra)) + String(" bytes is over the limit of ") + String(self.max_payload)
            return None
        var s = self._slot(key)
        if not self._slots[s].known:
            self.last_error = String("slot ") + key + String(" has not been loaded: a save could overwrite a file this build has not looked at (a newer build's save, or the only valid copy)")
            return None
        var meta_bytes = List[UInt8]()
        var thumb_bytes = List[UInt8]()
        if meta.present:
            var m = meta.copy()
            m.generation = self._slots[s].generation + 1
            m.thumb_w = 0
            m.thumb_h = 0
            m.thumb_hash = 0
            if len(thumb) > 0:
                try:
                    thumb_bytes = encode_thumb(thumb, tw, th)
                except e:
                    self.last_error = String(e)
                    return None
                m.thumb_w = tw
                m.thumb_h = th
                m.thumb_hash = thumb_hash(thumb_bytes)
            meta_bytes = encode_meta(m)
        var id = self._next_op
        self._next_op += 1
        var op = _Op(id, key, False)
        op.write_version = version
        op.write_generation = self._slots[s].generation + 1
        op.write_target = self._slots[s].target
        var bytes = encode_save(version, op.write_generation, payload, extra)
        var both = self._slots[s].repair_both
        var base = id * _IDS_PER_OP
        var accepted = self.cloud.write_request(base, self._file(key, op.write_target), UInt64(Int(bytes.unsafe_ptr())), len(bytes))
        if accepted == REQ_QUEUED and both:
            accepted = self.cloud.write_request(base + 1, self._file(key, 1 - op.write_target), UInt64(Int(bytes.unsafe_ptr())), len(bytes))
            op.writes_left = 2
        # metadata and thumbnail go to the same file number as the save: the other copy describes the other save file
        if accepted == REQ_QUEUED and len(meta_bytes) > 0:
            accepted = self.cloud.write_request(base + 2, self._side(key, .meta, op.write_target), UInt64(Int(meta_bytes.unsafe_ptr())), len(meta_bytes))
            op.writes_left += 1
        if accepted == REQ_QUEUED and len(thumb_bytes) > 0:
            accepted = self.cloud.write_request(base + 4, self._side(key, .thumb, op.write_target), UInt64(Int(thumb_bytes.unsafe_ptr())), len(thumb_bytes))
            op.writes_left += 1
        _ = len(bytes)  # keep the buffers alive until the backend has copied them
        _ = len(meta_bytes)
        _ = len(thumb_bytes)
        if accepted != REQ_QUEUED:
            self.last_error = String("storage refused the write of ") + self._file(key, op.write_target)
            self._slots[s].known = False
            return None
        self._slots[s].repair_both = False
        self._slots[s].generation = op.write_generation
        self._slots[s].target = 1 - op.write_target
        self._ops.append(op^)
        return id

    def forget(mut self):
        """Drop what this store knows about the slots and any operation in flight, as a restart of the program would; the
        storage keeps its files. Every slot must be loaded again before it is saved."""
        self._slots = List[_Slot]()
        self._ops = List[_Op]()

    def begin_load(mut self, slot: String, current_version: Int) -> Optional[Int]:
        """Read run slot `slot` (two files). `current_version` is this build's payload version."""
        if not valid_slot_name(slot):
            self.last_error = String("invalid slot name `") + slot + String("`: 1 to 32 of A-Z a-z 0-9 - _")
            return None
        return self._begin_load(String("run/") + slot, current_version)

    def save(mut self, slot: String, version: Int, payload: List[UInt8]) -> Optional[Int]:
        """Write run slot `slot`. The slot must have been loaded in this session (a missing slot counts: the load says NOT_FOUND)."""
        if not valid_slot_name(slot):
            self.last_error = String("invalid slot name `") + slot + String("`")
            return None
        return self._begin_save(String("run/") + slot, version, payload)

    def autosave(mut self, version: Int, payload: List[UInt8]) -> Optional[Int]:
        """Write the AUTOSAVE_SLOT run slot. Call it at a safe point: between ticks, never inside one."""
        return self._begin_save(String("run/") + String(AUTOSAVE_SLOT), version, payload)

    def save_with_meta(mut self, slot: String, version: Int, payload: List[UInt8], meta: SlotMeta, thumb: List[UInt8] = List[UInt8](), thumb_w: Int = 0, thumb_h: Int = 0) -> Optional[Int]:
        """`save`, plus the slot's metadata (`meta.present` must be True; its generation and thumbnail fields are filled in
        here) and, when `thumb` is not empty, a `thumb_w` x `thumb_h` RGBA thumbnail. One event when every file is written."""
        if not valid_slot_name(slot):
            self.last_error = String("invalid slot name `") + slot + String("`")
            return None
        return self._begin_save(String("run/") + slot, version, payload, meta, thumb, thumb_w, thumb_h)

    def autosave_with_meta(mut self, version: Int, payload: List[UInt8], meta: SlotMeta, thumb: List[UInt8] = List[UInt8](), thumb_w: Int = 0, thumb_h: Int = 0, extra: List[UInt8] = List[UInt8]()) -> Optional[Int]:
        """`extra`: what the host keeps beside the game's payload; the load's event gives it back as `extra`."""
        return self._begin_save(String("run/") + String(AUTOSAVE_SLOT), version, payload, meta, thumb, thumb_w, thumb_h, extra)

    def begin_load_meta(mut self, slot: String) -> Optional[Int]:
        """Read only the metadata of run slot `slot` (two small files, no save and no pixels). The event has `what`
        SavePart.meta, status SaveStatus.ok with `meta` set, or SaveStatus.not_found with an empty `meta` (no metadata: an older
        build's save, a `save` without it, or no save). It does not count as a load: `save` still needs `begin_load`."""
        if not valid_slot_name(slot):
            self.last_error = String("invalid slot name `") + slot + String("`")
            return None
        return self._begin_load(String("run/") + slot, 0, .meta)

    def begin_load_thumbnail(mut self, slot: String, meta: SlotMeta) -> Optional[Int]:
        """Read the thumbnail that `meta` (from `begin_load_meta`) names. The event's `payload` is `meta.thumb_w` x
        `meta.thumb_h` RGBA, or empty with SaveStatus.not_found when there is none or it belongs to another write."""
        if not valid_slot_name(slot):
            self.last_error = String("invalid slot name `") + slot + String("`")
            return None
        var id = self._begin_load(String("run/") + slot, 0, .thumb)
        if id:
            self._ops[len(self._ops) - 1].meta = meta.copy()
        return id

    def begin_load_profile(mut self, current_version: Int) -> Optional[Int]:
        return self._begin_load(String("profile"), current_version)

    def save_profile(mut self, version: Int, payload: List[UInt8]) -> Optional[Int]:
        """Settings and progress that outlive a run. A separate slot, so deleting or corrupting a run save leaves it alone."""
        return self._begin_save(String("profile"), version, payload)

    def poll(mut self) -> List[SaveEvent]:
        """Take every result the storage has ready and return the operations they complete, oldest first."""
        var done = List[SaveEvent]()
        while True:
            var n = self.cloud.poll(UInt64(Int(self._buf.unsafe_ptr())), len(self._buf))
            if n == 0:
                break
            if n < 0:
                # A result over the buffer was dropped by the backend, and which request it answered is not known. Every
                # load still waiting would wait for ever, so each ends with an error that names the limit.
                done.extend(self._fail_pending_loads())
                continue
            if n < PACKET_HEADER:
                continue
            var kind = Int(self._buf[0])
            var rid = Int(get_uint(self._buf, 1, 4))
            var status = Int(self._buf[5])
            var oi = -1
            for i in range(len(self._ops)):
                if self._ops[i].id == rid // _IDS_PER_OP:
                    oi = i
            if oi < 0:
                continue
            if kind == KIND_SAVE_WRITE:
                self._ops[oi].writes_left -= 1
                if status != STATUS_OK:
                    self._ops[oi].write_failed = True
                if self._ops[oi].writes_left > 0:
                    continue
                var failed = self._ops[oi].write_failed
                var ev = SaveEvent(self._ops[oi].id, False, self._ops[oi].key, SaveStatus.write_failed if failed else SaveStatus.ok)
                ev.version = self._ops[oi].write_version
                ev.generation = self._ops[oi].write_generation
                if failed:
                    ev.message = String("the storage reported a failed write in ") + ev.key
                    # a file may be half written; the next save must not trust the slot's bookkeeping
                    self._slots[self._slot(ev.key)].known = False
                done.append(ev^)
                self._remove(oi)
            elif kind == KIND_SAVE_READ:
                var f = rid % 2
                self._ops[oi].got[f] = True
                self._ops[oi].status[f] = status
                if status == STATUS_OK:
                    self.bytes_read += n - PACKET_HEADER
                    self._ops[oi].data[f] = List[UInt8](length=n - PACKET_HEADER, fill=0)
                    for k in range(n - PACKET_HEADER):
                        self._ops[oi].data[f][k] = self._buf[PACKET_HEADER + k]
                if self._ops[oi].got[0] and self._ops[oi].got[1]:
                    done.append(self._finish_load(oi))
                    self._remove(oi)
        return done^

    def _fail_pending_loads(mut self) -> List[SaveEvent]:
        var failed = List[SaveEvent]()
        var keep = List[_Op]()
        while len(self._ops) > 0:
            var op = self._ops.pop()
            if op.is_load:
                var ev = SaveEvent(op.id, True, op.key, .corrupt)
                ev.message = String("a file of ") + op.key + String(" is larger than max_payload (") + String(self.max_payload) + String(" bytes) and was dropped by the storage; raise max_payload to load it")
                ev.what = op.what
                if op.what == .slot:
                    self._slots[self._slot(op.key)].known = False  # an unread file may hold the newest save: no write over it
                failed.append(ev^)
            else:
                keep.append(op^)
        while len(keep) > 0:
            self._ops.append(keep.pop())
        return failed^

    def _remove(mut self, oi: Int):
        _ = self._ops.pop(oi)

    def _finish_side(mut self, oi: Int) -> SaveEvent:
        """A metadata or thumbnail load: no slot bookkeeping changes."""
        var what = self._ops[oi].what
        var ev = SaveEvent(self._ops[oi].id, True, self._ops[oi].key, .not_found)
        ev.what = what
        if what == .meta:
            for i in range(2):
                if self._ops[oi].status[i] != STATUS_OK:
                    continue
                var m = decode_meta(self._ops[oi].data[i])
                if m.present and (not ev.meta.present or m.generation > ev.meta.generation):
                    ev.meta = m^
            if ev.meta.present:
                ev.status = .ok
                ev.generation = ev.meta.generation
            return ev^
        ev.meta = self._ops[oi].meta.copy()
        if ev.meta.thumb_w == 0:
            return ev^
        for i in range(2):
            if self._ops[oi].status[i] != STATUS_OK:
                continue
            var px = decode_thumb(self._ops[oi].data[i], ev.meta.thumb_hash)
            if len(px) == ev.meta.thumb_w * ev.meta.thumb_h * 4:
                ev.payload = px^
                ev.status = .ok
                return ev^
        ev.message = String("the thumbnail of ") + ev.key + String(" is missing or from another write")
        return ev^

    def _finish_load(mut self, oi: Int) -> SaveEvent:
        if self._ops[oi].what != .slot:
            return self._finish_side(oi)
        var op_id = self._ops[oi].id
        var op_key = self._ops[oi].key.copy()
        var current = self._ops[oi].current_version
        var files = List[DecodedFile]()
        for i in range(2):
            if self._ops[oi].status[i] == STATUS_NOT_FOUND:
                files.append(DecodedFile(FileState.absent))
            elif self._ops[oi].status[i] != STATUS_OK:
                files.append(DecodedFile(FileState.corrupt, String("the storage could not read it")))
            else:
                files.append(decode_save(self._ops[oi].data[i]))
        var ev = SaveEvent(op_id, True, op_key, .not_found)
        var s = self._slot(op_key)
        var best = -1
        var corrupt = -1
        for i in range(2):
            if files[i].state == FileState.format_newer:
                ev.status = .newer
                ev.message = self._file(op_key, i) + String(": ") + files[i].reason + String("; update the game to load it")
                self._slots[s].known = False
                return ev^
            if files[i].state == FileState.corrupt:
                corrupt = i
            if files[i].state == FileState.valid and (best < 0 or files[i].generation > files[best].generation):
                best = i
        if best < 0:
            self._slots[s].known = True
            self._slots[s].generation = 0
            self._slots[s].target = corrupt if corrupt >= 0 else 0
            self._slots[s].repair_both = corrupt >= 0
            if corrupt >= 0:
                ev.status = .corrupt
                ev.message = self._file(op_key, corrupt) + String(": ") + files[corrupt].reason + String("; no valid backup")
            return ev^
        ev.version = files[best].version
        ev.generation = files[best].generation
        if files[best].version > current:
            ev.status = .newer
            ev.message = String("save version ") + String(files[best].version) + String(" is newer than this build (") + String(current) + String("); update the game to load it")
            self._slots[s].known = False
            return ev^
        ev.payload = files[best].payload.copy()
        ev.extra = files[best].extra.copy()
        ev.needs_migration = files[best].version < current
        ev.status = .needs_migration if ev.needs_migration else .ok
        self._slots[s].known = True
        self._slots[s].repair_both = False
        self._slots[s].generation = files[best].generation
        self._slots[s].target = corrupt if corrupt >= 0 else 1 - best
        if corrupt >= 0:
            ev.status = .backup_offered
            ev.message = self._file(op_key, corrupt) + String(": ") + files[corrupt].reason + String("; the other copy (generation ") + String(files[best].generation) + String(", version ") + String(files[best].version) + String(") is offered")
        return ev^
