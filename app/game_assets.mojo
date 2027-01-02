"""The host side of `GameMode.asset_requests` / `asset_result` (game/asset_files.mojo, #154): asks for packed files with
`os_asset_request` and collects the answers (packet kind 7) from the router.

At most MAX_ASKED requests are with the host at a time, so the router's queue cannot overflow however long the game does not
collect (photo mode); the rest wait here, in order. Every request is answered once. Answers to a game that is gone (a bug report
was opened) are dropped."""
from std.collections import Dict
from game.asset_files import ASSET_FAILED, ASSET_MISSING, ASSET_OK, AssetRequest, AssetResult
from os import os_asset_request
from os_router import OsRouter
from platform.packets import PACKET_HEADER

comptime MAX_ASKED = 256


struct GameAssetHost(Movable):
    var _router: OsRouter
    var _waiting: List[AssetRequest]
    var _head: Int  # the first of `_waiting` not sent yet
    var _asked: Dict[Int, Int]  # the host's id -> the game's
    var _next: Int
    var _stale: Int  # requests of an earlier game still with the host
    var _first: Int  # ids below it belong to an earlier game

    def __init__(out self, router: OsRouter):
        self._router = router
        self._waiting = List[AssetRequest]()
        self._head = 0
        self._asked = Dict[Int, Int]()
        self._next = 1
        self._stale = 0
        self._first = 1

    def send_all(mut self, var reqs: List[AssetRequest]):
        for r in reqs:
            self._waiting.append(r.copy())

    def forget(mut self):
        """Another game runs from now on: nothing the last one asked for reaches it."""
        self._waiting.clear()
        self._head = 0
        self._stale += len(self._asked)
        self._asked = Dict[Int, Int]()
        self._first = self._next

    def collect(mut self) raises -> List[AssetResult]:
        """The files that arrived since the last call, and ask for the next ones. Costs two comparisons for a game that asks for none."""
        var out = List[AssetResult]()
        while len(self._asked) + self._stale > 0:
            var p = self._router.take_asset()
            if len(p) < PACKET_HEADER:
                break
            var id = Int(p[1]) | (Int(p[2]) << 8) | (Int(p[3]) << 16) | (Int(p[4]) << 24)
            if id < self._first:
                self._stale -= 1
                continue
            var status = Int(p[5])
            var body = List[UInt8]()
            if status == ASSET_OK:
                body = List[UInt8](capacity=len(p) - PACKET_HEADER)
                body.extend(Span(p)[PACKET_HEADER:])  # a block copy; the constructor from a span goes byte by byte
            out.append(AssetResult(self._asked.pop(id), status if status <= ASSET_FAILED else ASSET_FAILED, body^))
        while self._head < len(self._waiting) and len(self._asked) + self._stale < MAX_ASKED:
            ref r = self._waiting[self._head]
            self._head += 1
            if os_asset_request(Int32(self._next), UInt64(Int(r.name.unsafe_ptr())), UInt64(r.name.byte_length())) == 0:
                self._asked[self._next] = r.id
            else:
                out.append(AssetResult(r.id, ASSET_MISSING, List[UInt8]()))
            self._next += 1
        if self._head == len(self._waiting):
            self._waiting.clear()
            self._head = 0
        return out^
