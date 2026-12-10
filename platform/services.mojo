"""The request numbers of the platform services (docs/store-ads.md, docs/platform.md "Share, notifications, location"):
which service, which operation, and the kind of the packet that answers it. The host imports `os_svc_available` / `os_svc_request` (app/os_service.mojo) take them, the game
side (game/services.mojo) writes requests with them, and the hosts (shell/native/w2c_android_os.c with Services.java,
shell/web/services_fake.mjs) read them. Standard library only."""
from platform.packets import (
    KIND_ADS_CONSENT,
    KIND_ADS_LOAD,
    KIND_ADS_SHOW,
    KIND_LOCATION,
    KIND_NOTIFY,
    KIND_REVIEW,
    KIND_SHARE,
    KIND_SAVE_READ,
    KIND_SAVE_WRITE,
    KIND_SIGN_IN,
    KIND_STAT,
    KIND_STORE_FINISH,
    KIND_STORE_OWNED,
    KIND_STORE_PRODUCTS,
    KIND_STORE_PURCHASE,
    KIND_UNLOCK,
)

comptime SVC_STORE = 1
comptime SVC_ADS = 2
comptime SVC_GAMES = 3
comptime SVC_REVIEW = 4
comptime SVC_SHARE = 5
comptime SVC_NOTIFY = 6
comptime SVC_LOCATION = 7
comptime SVC_COUNT = 8  # services are numbered 1 to SVC_COUNT - 1

comptime STORE_OP_QUERY = 1
comptime STORE_OP_PURCHASE = 2
comptime STORE_OP_FINISH = 3
comptime STORE_OP_OWNED = 4
comptime STORE_OP_SUBSCRIBE = 5
comptime STORE_OP_MANAGE = 6
comptime ADS_OP_CONSENT = 1
comptime ADS_OP_LOAD = 2
comptime ADS_OP_SHOW = 3
comptime ADS_OP_BANNER = 4
comptime ADS_OP_HIDE = 5
comptime GAMES_OP_SIGN_IN = 1
comptime GAMES_OP_UNLOCK = 2
comptime GAMES_OP_STAT = 3
comptime GAMES_OP_SAVE = 4
comptime GAMES_OP_LOAD = 5
comptime GAMES_OP_SHOW = 6
comptime REVIEW_OP_REQUEST = 1
comptime SHARE_OP_SHARE = 1  # `title \t text \t url` -> KIND_SHARE: OK `shared` (web) or `opened` (Android: the chooser
                             # does not say what the player picked), STATUS_CANCELLED, STATUS_ERROR `unsupported`
comptime NOTIFY_OP_SCHEDULE = 1  # `key \t delay seconds \t title \t body` -> KIND_NOTIFY: OK the key, ERROR `denied`
comptime NOTIFY_OP_CANCEL = 2  # the key -> KIND_NOTIFY: OK the key
comptime NOTIFY_OP_PERMISSION = 3  # empty -> KIND_NOTIFY: OK `granted`, ERROR `denied` (asks the player when undecided)
comptime LOCATION_OP_START = 1  # `coarse` or `precise` -> KIND_LOCATION per fix: OK `lat \t lon \t accuracy m \t
                                # altitude m \t time ms`; ERROR `denied` or `unavailable` (then the updates stop)
comptime LOCATION_OP_STOP = 2  # empty, no result

comptime MAX_NOTIFY_DELAY = 30 * 24 * 3600
"""A local notification is scheduled at most 30 days ahead."""
comptime MAX_NOTIFY_KEY = 64

comptime MAX_GAMES_SAVE = 3 * 1024 * 1024
"""Play's saved games hold at most 3 MiB of data (SnapshotsClient.getMaxDataSize on current devices)."""
comptime MAX_GAMES_SLOT = 100
comptime MAX_SVC_REQUEST = 4 * 1024 * 1024
"""The largest request the Android host takes (w2c_android_os.c)."""


def result_kind(svc: Int, op: Int) -> Int:
    """The packet kind that answers `op` of `svc`; 0 for the operations with no result (manage, hide the banner, show
    Play's screens) and for unknown ones."""
    if svc == SVC_STORE:
        if op == STORE_OP_QUERY:
            return KIND_STORE_PRODUCTS
        if op == STORE_OP_PURCHASE or op == STORE_OP_SUBSCRIBE:
            return KIND_STORE_PURCHASE
        if op == STORE_OP_FINISH:
            return KIND_STORE_FINISH
        if op == STORE_OP_OWNED:
            return KIND_STORE_OWNED
    elif svc == SVC_ADS:
        if op == ADS_OP_CONSENT:
            return KIND_ADS_CONSENT
        if op == ADS_OP_LOAD or op == ADS_OP_BANNER:
            return KIND_ADS_LOAD
        if op == ADS_OP_SHOW:
            return KIND_ADS_SHOW
    elif svc == SVC_GAMES:
        if op == GAMES_OP_SIGN_IN:
            return KIND_SIGN_IN
        if op == GAMES_OP_UNLOCK:
            return KIND_UNLOCK
        if op == GAMES_OP_STAT:
            return KIND_STAT
        if op == GAMES_OP_SAVE:
            return KIND_SAVE_WRITE
        if op == GAMES_OP_LOAD:
            return KIND_SAVE_READ
    elif svc == SVC_REVIEW and op == REVIEW_OP_REQUEST:
        return KIND_REVIEW
    elif svc == SVC_SHARE and op == SHARE_OP_SHARE:
        return KIND_SHARE
    elif svc == SVC_NOTIFY and op >= NOTIFY_OP_SCHEDULE and op <= NOTIFY_OP_PERMISSION:
        return KIND_NOTIFY
    elif svc == SVC_LOCATION and op == LOCATION_OP_START:
        return KIND_LOCATION
    return 0


def kind_service(kind: Int) -> Int:
    """The service a result packet kind belongs to; 0 when it is none of them."""
    if kind >= KIND_STORE_PRODUCTS and kind <= KIND_STORE_OWNED:
        return SVC_STORE
    if kind >= KIND_ADS_CONSENT and kind <= KIND_ADS_SHOW:
        return SVC_ADS
    if kind >= KIND_SIGN_IN and kind <= KIND_SAVE_READ:
        return SVC_GAMES
    if kind == KIND_REVIEW:
        return SVC_REVIEW
    if kind == KIND_SHARE:
        return SVC_SHARE
    if kind == KIND_NOTIFY:
        return SVC_NOTIFY
    if kind == KIND_LOCATION:
        return SVC_LOCATION
    return 0


def games_slot_ok(slot: String) -> Bool:
    """A Play saved game name: 1 to MAX_GAMES_SLOT of `A-Z a-z 0-9 - . _ ~`."""
    var n = slot.byte_length()
    if n == 0 or n > MAX_GAMES_SLOT:
        return False
    for b in slot.as_bytes():
        var c = Int(b)
        var ok = (c >= 48 and c <= 57) or (c >= 65 and c <= 90) or (c >= 97 and c <= 122)
        if not (ok or c == 45 or c == 46 or c == 95 or c == 126):
            return False
    return True
