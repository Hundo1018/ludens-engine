"""The host side of `GameMode.service_requests` / `service_results` (game/services.mojo, docs/store-ads.md "From a game"):
sends the game's requests through `os_svc_request` and gives it the answers the router (app/os_router.mojo) holds.

Every host uses the same path: the Android shell answers with Play Billing, AdMob, Play Games and Play's review
(Services.java), the web page with nothing, or with the fake services of shell/web/services_fake.mjs when opened with
`?services=fake`, the Linux probe with nothing. A request the host refuses is answered here at once (`refused <code>`).

Nothing is asked of the platform before the game's first request to a service: until then `status()` reports it as
Availability.unsupported without calling `os_svc_available` (on Android that call would connect to Play Billing or start the ad
SDK) and `collect()` takes nothing."""
from os_router import OsRouter
from os_service import os_svc_available, os_svc_request
from game.services import ServiceRequest, ServiceResult, ServiceStatus, refused_result
from platform.packets import KIND_LOCATION, KIND_SIGN_IN, PACKET_HEADER
from platform.services import MAX_GAMES_SAVE, MAX_SVC_REQUEST, SERVICES, Service, kind_service

comptime _SVC_SLOTS = len(SERVICES) + 1


struct GameServiceHost(Movable):
    var _router: OsRouter
    var _used: List[Bool]  # by `Service.code()`
    var _now: List[ServiceResult]  # answers made here (refusals), given with the next collect
    var _buf: List[UInt8]  # PACKET_HEADER + MAX_GAMES_SAVE, made at the first request
    var sent: Int  # requests the host accepted
    var refused: Int  # requests the host refused (each answered with `refused <code>`)
    var dropped: Int  # answers larger than the buffer

    def __init__(out self, router: OsRouter):
        self._router = router
        self._used = List[Bool](length=_SVC_SLOTS, fill=False)
        self._now = List[ServiceResult]()
        self._buf = List[UInt8]()
        self.sent = 0
        self.refused = 0
        self.dropped = 0

    def used(self, svc: Service) -> Bool:
        return self._used[svc.code()]

    def any_used(self) -> Bool:
        for u in self._used:
            if u:
                return True
        return False

    def send(mut self, req: ServiceRequest):
        self._used[req.op.service().code()] = True
        if len(self._buf) == 0:
            self._buf = List[UInt8](length=PACKET_HEADER + MAX_GAMES_SAVE, fill=0)
        var bytes = req.payload()
        var r = -3
        if len(bytes) <= MAX_SVC_REQUEST:
            r = os_svc_request(req.op, req.id, UInt64(Int(bytes.unsafe_ptr())), len(bytes))
        _ = len(bytes)
        if r == 0:
            self.sent += 1
            return
        self.refused += 1
        if req.answer_kind() != 0:
            self._now.append(refused_result(req, r))

    def send_all(mut self, reqs: List[ServiceRequest]):
        for r in reqs:
            self.send(r)

    def status(self) -> ServiceStatus:
        var s = ServiceStatus()
        for svc in materialize[SERVICES]():
            if self.used(svc):
                s.set(svc, os_svc_available(svc))
        return s

    def collect(mut self) -> List[ServiceResult]:
        """The answers waiting: refusals first, then the host's, by kind (sign in, achievements, saved games, store,
        ads, review, share, notifications, location); the answers of one kind keep their order."""
        var out = self._now^
        self._now = List[ServiceResult]()
        if not self.any_used():
            return out^
        var buf = UInt64(Int(self._buf.unsafe_ptr()))
        var cap = len(self._buf)
        for kind in range(KIND_SIGN_IN, KIND_LOCATION + 1):
            guard case .some(svc) = kind_service(kind) else:
                continue
            if not self.used(svc):
                continue
            while True:
                var n = self._router.take_service(kind, buf, cap)
                if n == 0:
                    break
                if n < 0:
                    self.dropped += 1
                    continue
                out.append(ServiceResult.from_packet(buf, n))
        return out^
