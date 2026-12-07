"""The Ads seam (docs/store-ads.md): full-screen and rewarded ads, and a banner, through the platform's ad network
(Google AdMob on Android). Steam forbids ads as a source of income (rewarded ones too): a desktop build has none.

    consent(id)                  KIND_ADS_CONSENT: STATUS_OK with `can_request \\t status` (can_request 0 or 1; status
                                 CONSENT_*). Ask once at start, before any load: in the EEA, the UK and Switzerland the
                                 player is shown the consent form here (Google's User Messaging Platform)
    load(id, format, unit)       KIND_ADS_LOAD: STATUS_OK when the ad is ready, STATUS_ERROR with the network's reason.
                                 One loaded ad per format; a load replaces the one waiting
    show(id, format)             KIND_ADS_SHOW packets with the request's id, in order: `shown`, then for a rewarded ad
                                 `reward \\t amount \\t type` when the player earned it, then `closed`. STATUS_ERROR
                                 `not loaded` or the network's reason instead. The ad is used up: load the next
    banner(id, unit, top)        KIND_ADS_LOAD: STATUS_OK when the banner shows (top or bottom edge, inside the safe area)
    hide_banner()

The game pauses its sound and its clock between `shown` and `closed`: the ad covers the screen. Give a reward only on the
`reward` line, never on `closed`. Unit ids come from the ad network's console; `TEST_UNIT_*` are Google's test units,
which always fill and never pay (a real unit clicked in development can close the account).

MemoryAds answers at once (or fails with `fail_next`), for tests and a build without ads. Standard library only."""
from platform.device import AVAIL_GRANTED
from platform.packets import KIND_ADS_CONSENT, KIND_ADS_LOAD, KIND_ADS_SHOW, PacketQueue, REQ_INVALID, STATUS_ERROR, STATUS_OK, packet, text_bytes
from platform.store import text_ok

comptime AD_INTERSTITIAL = 1
comptime AD_REWARDED = 2
comptime AD_BANNER = 3

comptime CONSENT_UNKNOWN = 0
comptime CONSENT_NOT_REQUIRED = 1
comptime CONSENT_REQUIRED = 2
comptime CONSENT_OBTAINED = 3

comptime MAX_UNIT = 128

comptime TEST_UNIT_INTERSTITIAL = "ca-app-pub-3940256099942544/1033173712"
comptime TEST_UNIT_REWARDED = "ca-app-pub-3940256099942544/5224354917"
comptime TEST_UNIT_BANNER = "ca-app-pub-3940256099942544/9214589741"


trait Ads(Movable):
    def availability(self) -> Int:
        ...

    def consent(mut self, id: Int) -> Int:
        ...

    def load(mut self, id: Int, format: Int, unit: String) -> Int:
        """REQ_QUEUED, or REQ_INVALID (a format other than AD_INTERSTITIAL / AD_REWARDED, an empty or bad unit)."""
        ...

    def show(mut self, id: Int, format: Int) -> Int:
        ...

    def banner(mut self, id: Int, unit: String, top: Bool) -> Int:
        ...

    def hide_banner(mut self):
        ...

    def poll(mut self, buf: UInt64, cap: Int) -> Int:
        ...

    def dropped(self) -> Int:
        ...


def unit_ok(unit: String) -> Bool:
    return unit.byte_length() > 0 and unit.byte_length() <= MAX_UNIT and text_ok(unit)


struct MemoryAds(Ads):
    """Loads always fill, a rewarded ad always pays `reward` coins; `fail_next` makes the next load fail."""

    var _loaded: List[Bool]  # by format
    var _q: PacketQueue
    var _fail: Bool
    var reward: Int
    var banner_shown: Bool
    var shows: Int

    def __init__(out self):
        self._loaded = List[Bool](length=4, fill=False)
        self._q = PacketQueue()
        self._fail = False
        self.reward = 10
        self.banner_shown = False
        self.shows = 0

    def fail_next(mut self):
        self._fail = True

    def availability(self) -> Int:
        return AVAIL_GRANTED

    def consent(mut self, id: Int) -> Int:
        return self._q.push(packet(KIND_ADS_CONSENT, id, STATUS_OK, text_bytes("1\t" + String(CONSENT_NOT_REQUIRED))))

    def load(mut self, id: Int, format: Int, unit: String) -> Int:
        if (format != AD_INTERSTITIAL and format != AD_REWARDED) or not unit_ok(unit):
            return REQ_INVALID
        if self._fail:
            self._fail = False
            return self._q.push(packet(KIND_ADS_LOAD, id, STATUS_ERROR, text_bytes("no fill")))
        self._loaded[format] = True
        return self._q.push(packet(KIND_ADS_LOAD, id, STATUS_OK, List[UInt8]()))

    def show(mut self, id: Int, format: Int) -> Int:
        if format != AD_INTERSTITIAL and format != AD_REWARDED:
            return REQ_INVALID
        if not self._loaded[format]:
            return self._q.push(packet(KIND_ADS_SHOW, id, STATUS_ERROR, text_bytes("not loaded")))
        self._loaded[format] = False
        self.shows += 1
        _ = self._q.push(packet(KIND_ADS_SHOW, id, STATUS_OK, text_bytes("shown")))
        if format == AD_REWARDED:
            _ = self._q.push(packet(KIND_ADS_SHOW, id, STATUS_OK, text_bytes("reward\t" + String(self.reward) + "\tcoins")))
        return self._q.push(packet(KIND_ADS_SHOW, id, STATUS_OK, text_bytes("closed")))

    def banner(mut self, id: Int, unit: String, top: Bool) -> Int:
        if not unit_ok(unit):
            return REQ_INVALID
        self.banner_shown = True
        return self._q.push(packet(KIND_ADS_LOAD, id, STATUS_OK, List[UInt8]()))

    def hide_banner(mut self):
        self.banner_shown = False

    def poll(mut self, buf: UInt64, cap: Int) -> Int:
        return self._q.poll(buf, cap)

    def dropped(self) -> Int:
        return self._q.dropped()
