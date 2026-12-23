"""The Review seam (docs/store-ads.md): ask the platform's store to show its rating dialog inside the game (Google Play's
in-app review on Android).

`request(id)` answers with a KIND_REVIEW packet: STATUS_OK when the flow ran to its end, STATUS_ERROR with the store's
reason as text when it could not start. STATUS_OK does not say whether the dialog was shown or whether the player rated:
Google Play keeps both secret and shows the dialog at most a few times a year per player, so a game asks at a natural
pause (after a won level, not at a loss or in the middle of play) and goes on the same way whatever the answer.

MemoryReview answers STATUS_OK and counts the requests, for tests. Standard library only."""
from platform.device import Availability
from platform.packets import KIND_REVIEW, PacketQueue, STATUS_OK, packet, text_bytes


trait Review(Movable):
    def availability(self) -> Availability:
        """Availability.unsupported where there is no store (the web), Availability.granted otherwise."""
        ...

    def request(mut self, id: Int) -> Int:
        """REQ_QUEUED or REQ_FULL; the result is a KIND_REVIEW packet."""
        ...

    def poll(mut self, buf: UInt64, cap: Int) -> Int:
        ...

    def dropped(self) -> Int:
        ...


struct MemoryReview(Review):
    var requests: Int
    var _q: PacketQueue

    def __init__(out self):
        self.requests = 0
        self._q = PacketQueue()

    def availability(self) -> Availability:
        return Availability.granted

    def request(mut self, id: Int) -> Int:
        self.requests += 1
        return self._q.push(packet(KIND_REVIEW, id, STATUS_OK, text_bytes("done")))

    def poll(mut self, buf: UInt64, cap: Int) -> Int:
        return self._q.poll(buf, cap)

    def dropped(self) -> Int:
        return self._q.dropped()
