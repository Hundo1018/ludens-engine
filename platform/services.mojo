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


enum Service(Equatable, ImplicitlyCopyable, Writable):
    """The platform services, numbered 1 to 7 at the host import."""

    case store
    case ads
    case games
    case review
    case share
    case notify
    case location

    def code(self) -> Int:
        match self:
            case .store:
                return 1
            case .ads:
                return 2
            case .games:
                return 3
            case .review:
                return 4
            case .share:
                return 5
            case .notify:
                return 6
            case .location:
                return 7


comptime SERVICES = [
    Service.store, Service.ads, Service.games, Service.review, Service.share, Service.notify, Service.location
]


enum ServiceOp(Equatable, ImplicitlyCopyable, Writable):
    """One operation of one service: `service()` and `code()` are the two numbers the host import takes, so a request
    cannot pair an operation with another service's number."""

    case store_query
    case store_purchase
    case store_finish
    case store_owned
    case store_subscribe
    case store_manage
    case ads_consent
    case ads_load
    case ads_show
    case ads_banner
    case ads_hide
    case games_sign_in
    case games_unlock
    case games_stat
    case games_save
    case games_load
    case games_show
    case review_request
    # `title \t text \t url` -> KIND_SHARE: OK `shared` (web) or `opened` (Android: the chooser does not say
    # what the player picked), STATUS_CANCELLED, STATUS_ERROR `unsupported`
    case share
    # `key \t delay seconds \t title \t body` -> KIND_NOTIFY: OK the key, ERROR `denied`
    case notify_schedule
    # the key -> KIND_NOTIFY: OK the key
    case notify_cancel
    # empty -> KIND_NOTIFY: OK `granted`, ERROR `denied` (asks the player when undecided)
    case notify_permission
    # `coarse` or `precise` -> KIND_LOCATION per fix: OK `lat \t lon \t accuracy m \t altitude m \t time ms`;
    # ERROR `denied` or `unavailable` (then the updates stop)
    case location_start
    # empty, no result
    case location_stop

    def service(self) -> Service:
        match self:
            case .store_query | .store_purchase | .store_finish | .store_owned | .store_subscribe | .store_manage:
                return Service.store
            case .ads_consent | .ads_load | .ads_show | .ads_banner | .ads_hide:
                return Service.ads
            case .games_sign_in | .games_unlock | .games_stat | .games_save | .games_load | .games_show:
                return Service.games
            case .review_request:
                return Service.review
            case .share:
                return Service.share
            case .notify_schedule | .notify_cancel | .notify_permission:
                return Service.notify
            case .location_start | .location_stop:
                return Service.location

    def code(self) -> Int:
        """The operation's number within its service."""
        match self:
            case .store_query | .ads_consent | .games_sign_in | .review_request | .share | .notify_schedule | .location_start:
                return 1
            case .store_purchase | .ads_load | .games_unlock | .notify_cancel | .location_stop:
                return 2
            case .store_finish | .ads_show | .games_stat | .notify_permission:
                return 3
            case .store_owned | .ads_banner | .games_save:
                return 4
            case .store_subscribe | .ads_hide | .games_load:
                return 5
            case .store_manage | .games_show:
                return 6

    def result_kind(self) -> Int:
        """The packet kind that answers it; 0 for the operations with no result (manage, hide the banner, show Play's
        screens, stop the location updates)."""
        match self:
            case .store_query:
                return KIND_STORE_PRODUCTS
            case .store_purchase | .store_subscribe:
                return KIND_STORE_PURCHASE
            case .store_finish:
                return KIND_STORE_FINISH
            case .store_owned:
                return KIND_STORE_OWNED
            case .ads_consent:
                return KIND_ADS_CONSENT
            case .ads_load | .ads_banner:
                return KIND_ADS_LOAD
            case .ads_show:
                return KIND_ADS_SHOW
            case .games_sign_in:
                return KIND_SIGN_IN
            case .games_unlock:
                return KIND_UNLOCK
            case .games_stat:
                return KIND_STAT
            case .games_save:
                return KIND_SAVE_WRITE
            case .games_load:
                return KIND_SAVE_READ
            case .review_request:
                return KIND_REVIEW
            case .share:
                return KIND_SHARE
            case .notify_schedule | .notify_cancel | .notify_permission:
                return KIND_NOTIFY
            case .location_start:
                return KIND_LOCATION
            case .store_manage | .ads_hide | .games_show | .location_stop:
                return 0


comptime MAX_NOTIFY_DELAY = 30 * 24 * 3600
"""A local notification is scheduled at most 30 days ahead."""
comptime MAX_NOTIFY_KEY = 64

comptime MAX_GAMES_SAVE = 3 * 1024 * 1024
"""Play's saved games hold at most 3 MiB of data (SnapshotsClient.getMaxDataSize on current devices)."""
comptime MAX_GAMES_SLOT = 100
comptime MAX_SVC_REQUEST = 4 * 1024 * 1024
"""The largest request the Android host takes (w2c_android_os.c)."""


def kind_service(kind: Int) -> Optional[Service]:
    """The service a result packet kind belongs to; None when it is none of them."""
    if kind >= KIND_STORE_PRODUCTS and kind <= KIND_STORE_OWNED:
        return Service.store
    if kind >= KIND_ADS_CONSENT and kind <= KIND_ADS_SHOW:
        return Service.ads
    if kind >= KIND_SIGN_IN and kind <= KIND_SAVE_READ:
        return Service.games
    if kind == KIND_REVIEW:
        return Service.review
    if kind == KIND_SHARE:
        return Service.share
    if kind == KIND_NOTIFY:
        return Service.notify
    if kind == KIND_LOCATION:
        return Service.location
    return None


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
