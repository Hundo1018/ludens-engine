"""The host side of `GameMode.asset_requests` / `asset_result` (game/asset_files.mojo, #154) and of the music and video files read while
they play (app/audio_stream.mojo, app/video_player.mojo, #142): asks for packed files, or pieces of them, with `os_asset_request` and collects the
answers (packet kind 7) from the router. Their pieces go ahead of the game's files, and `pump` takes them every frame,
also in those where the game collects nothing (photo mode).

At most MAX_ASKED requests are with the host at a time, so the router's queue cannot overflow however long the game does not
collect (photo mode); the rest wait here, in order. Every request is answered once. Answers to a game that is gone (a bug report
was opened) are dropped."""
from std.collections import Dict
from game.asset_files import ASSET_FAILED, ASSET_MISSING, ASSET_OK, AssetRequest, AssetResult
from os import os_asset_request
from os_router import OsRouter
from platform.packets import PACKET_HEADER

comptime MAX_ASKED = 256


enum PartOwner(Equatable, ImplicitlyCopyable, Writable):
    """Who asked for a part of a file."""

    case music  # `stream` is the mixer's stream
    case video  # `stream` is the video's serial number (app/video_player.mojo)


@fieldwise_init
struct PartAsk(Copyable, Movable):
    """`length` bytes from `offset` of a packed file, piece `index` of what `stream` names to its owner."""

    var owner: PartOwner
    var stream: Int
    var index: Int
    var name: String
    var offset: Int
    var length: Int


@fieldwise_init
struct PartResult(Movable):
    var owner: PartOwner
    var stream: Int
    var index: Int
    var ok: Bool
    var bytes: List[UInt8]


struct GameAssetHost(Movable):
    var _router: OsRouter
    var _waiting: List[AssetRequest]
    var _head: Int  # the first of `_waiting` not sent yet
    var _asked: Dict[Int, Int]  # the host's id -> the game's
    var _pieces: Dict[Int, Tuple[PartOwner, Int, Int]]  # the host's id -> the piece it is for (owner, stream, index)
    var _ready: List[AssetResult]  # what came for the game and was not collected yet
    var _next: Int
    var _stale: Int  # requests of an earlier game still with the host
    var _first: Int  # ids below it belong to an earlier game

    def __init__(out self, router: OsRouter):
        self._router = router
        self._waiting = List[AssetRequest]()
        self._head = 0
        self._asked = Dict[Int, Int]()
        self._pieces = Dict[Int, Tuple[PartOwner, Int, Int]]()
        self._ready = List[AssetResult]()
        self._next = 1
        self._stale = 0
        self._first = 1

    def send_all(mut self, var reqs: List[AssetRequest]):
        for r in reqs:
            self._waiting.append(r.copy())

    def forget(mut self):
        """Another game runs from now on: nothing the last one asked for reaches it."""
        self._ready.clear()
        self._waiting.clear()
        self._head = 0
        self._stale += len(self._asked)
        self._asked = Dict[Int, Int]()
        self._first = self._next

    def collect(mut self) -> List[AssetResult]:
        """The game's files that arrived since the last call."""
        var out = List[AssetResult]()
        swap(out, self._ready)
        return out^

    def pump(mut self, parts: List[PartAsk]) raises -> List[PartResult]:
        """Once a frame: take what arrived, ask for the music's and videos' `parts` and the game's next files. Returns the parts that
        arrived, or that the pack does not have. Costs a few comparisons when nothing is asked for."""
        var out = List[PartResult]()
        while len(self._asked) + len(self._pieces) + self._stale > 0:
            var p = self._router.take_asset()
            if len(p) < PACKET_HEADER:
                break
            var id = Int(p[1]) | (Int(p[2]) << 8) | (Int(p[3]) << 16) | (Int(p[4]) << 24)
            var status = Int(p[5])
            var piece = self._pieces.get(id)
            if not piece and id < self._first:
                self._stale -= 1
                continue
            var body = List[UInt8]()
            if status == ASSET_OK:
                body = List[UInt8](capacity=len(p) - PACKET_HEADER)
                body.extend(Span(p)[PACKET_HEADER:])  # a block copy; the constructor from a span goes byte by byte
            if piece:
                _ = self._pieces.pop(id)
                out.append(PartResult(piece.value()[0], piece.value()[1], piece.value()[2], status == ASSET_OK, body^))
                continue
            self._ready.append(AssetResult(self._asked.pop(id), status if status <= ASSET_FAILED else ASSET_FAILED, body^))
        for a in parts:
            if os_asset_request(
                Int32(self._next), UInt64(Int(a.name.unsafe_ptr())), UInt64(a.name.byte_length()), UInt64(a.offset), UInt64(a.length)
            ) == 0:
                self._pieces[self._next] = (a.owner, a.stream, a.index)
            else:
                out.append(PartResult(a.owner, a.stream, a.index, False, List[UInt8]()))
            self._next += 1
        while self._head < len(self._waiting) and len(self._asked) + self._stale < MAX_ASKED:
            ref r = self._waiting[self._head]
            self._head += 1
            if os_asset_request(Int32(self._next), UInt64(Int(r.name.unsafe_ptr())), UInt64(r.name.byte_length()), 0, 0) == 0:
                self._asked[self._next] = r.id
            else:
                self._ready.append(AssetResult(r.id, ASSET_MISSING, List[UInt8]()))
            self._next += 1
        if self._head == len(self._waiting):
            self._waiting.clear()
            self._head = 0
        return out^
