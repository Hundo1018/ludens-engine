"""Packed files a game asks for while it runs (ludens-engine #154): what `StreamSet` (game/streaming.mojo) plans, a host loads.

At the start the host offers every packed file that is not a mesh or a sound (`GameMode.wants_asset`). The ones the game does not
want then are named to it with their size (`GameMode.on_listed`). Later the game returns the names it needs from
`GameMode.asset_requests`; the host reads them without holding up a frame (the web page fetches, the native shells read on worker
threads) and hands each to `GameMode.asset_result` before a later frame's ticks, in the order they finished.

Only files of the pack can be asked for. A name the pack does not have is answered ASSET_MISSING in the next frame.

How long a file takes depends on the machine, so nothing the ticks compute may depend on it: what has arrived may change what is
drawn or heard, not where a body is.

Standard library only."""

comptime ASSET_OK = 0
comptime ASSET_MISSING = 1  # the pack has no such file
comptime ASSET_FAILED = 2  # it could not be read whole, or is larger than MAX_ASSET_BYTES; asking again may work
comptime MAX_ASSET_BYTES = (4 << 20) - 16  # of one file (the host's result buffer, app/os_router.mojo ROUTER_CAP)


@fieldwise_init
struct AssetRequest(Copyable, Movable):
    var id: Int  # the game's; the result carries it back
    var name: String  # `<asset name>.<kind>`, as `on_listed` gave it


struct AssetResult(Movable):
    var id: Int
    var status: Int  # ASSET_OK / ASSET_MISSING / ASSET_FAILED
    var bytes: List[UInt8]  # the file, with ASSET_OK

    def __init__(out self, id: Int, status: Int, var bytes: List[UInt8]):
        self.id = id
        self.status = status
        self.bytes = bytes^

    def take(mut self) -> List[UInt8]:
        """The bytes, without a copy; `bytes` is empty after it."""
        var out = List[UInt8]()
        swap(out, self.bytes)
        return out^
