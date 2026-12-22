"""The Store seam (docs/store-ads.md): in-app purchases through the platform's store (Google Play Billing on Android).

Every call is a request whose result is a packet (platform/packets.mojo), so a game asks in one frame and reads the answer
in a later one:

    query(id, products)    KIND_STORE_PRODUCTS: STATUS_OK, one line per product the store knows (unknown ids are left out):
                           `product \\t type \\t price \\t price_micros \\t currency \\t title` (type "inapp" or "subs";
                           price is the store's text for the player's country, e.g. "NT$30.00"). A subscription has one
                           line per offer (each base plan, and each offer on it), with five more fields:
                           `\\t base_plan \\t offer \\t offer_token \\t period \\t phases`; price, micros, currency and
                           period (ISO 8601, "P1M") are those of the recurring phase, and phases lists every phase in
                           order as `micros:period:cycles:recurrence` joined by "," (a free trial is a phase of 0 micros;
                           recurrence 1 infinite, 2 a fixed number of cycles, 3 none)
    purchase(id, product)  KIND_STORE_PURCHASE: STATUS_OK with one purchase line (below); STATUS_PENDING when the payment is
                           not done yet (cash at a shop: the purchase arrives later as an id 0 packet); STATUS_CANCELLED;
                           STATUS_OWNED (a product that is not consumed yet); STATUS_ERROR with the store's reason as text
    finish(id, token, consume)
                           KIND_STORE_FINISH: STATUS_OK or STATUS_ERROR. Consume a consumable after granting it (it can be
                           bought again), acknowledge anything else. Google Play refunds a purchase not finished within three
                           days.
    owned(id)              KIND_STORE_OWNED: STATUS_OK, one purchase line per purchase not consumed (a restore on a new phone),
                           one-time products and active subscriptions alike
    subscribe(id, product, offer_token, old_product, old_token, mode)
                           KIND_STORE_PURCHASE, the same answers as `purchase`. `offer_token` is one of the query's offer
                           lines. With `old_product` and `old_token` (an owned subscription) it is a change of plan: the
                           old one is replaced the way `mode` says (SUB_REPLACE_*). A subscription is acknowledged with
                           `finish(..., consume=False)` like any purchase that is not consumed
    manage(product)        opens the store's page where the player cancels or changes the subscription (no result)

A purchase line is `product \\t token \\t order \\t state \\t acknowledged \\t auto_renewing` (state 1 purchased,
2 pending; acknowledged and auto_renewing 0 or 1; auto_renewing is 1 only for a subscription the player has not
cancelled). The client does not know when a subscription ends: a cancelled one stays owned until the period it paid for
is over, then leaves `owned`; the game server reads the expiry with the Developer API `purchases.subscriptionsv2.get`. The token is what a game server checks with the store before granting anything paid for
(Google Play Developer API `purchases.products.get`): the client's word alone can be forged. Purchases that complete
outside a request (a pending one paid, one bought on another device) arrive as KIND_STORE_PURCHASE packets with id 0.

`availability()` is Availability.unsupported where there is no store (the web, a phone without Google Play), Availability.granted when
connected. MemoryStore is a store in memory for tests and for a build without a store. Standard library only."""
from platform.device import Availability
from platform.packets import (
    REQ_QUEUED,
    KIND_STORE_FINISH,
    KIND_STORE_OWNED,
    KIND_STORE_PRODUCTS,
    KIND_STORE_PURCHASE,
    PacketQueue,
    REQ_INVALID,
    STATUS_ERROR,
    STATUS_OK,
    packet,
    text_bytes,
)

comptime STATUS_CANCELLED = 3
comptime STATUS_PENDING = 4
comptime STATUS_OWNED = 5

comptime MAX_PRODUCT_ID = 128
comptime MAX_PRODUCTS = 64
comptime MAX_OFFER_TOKEN = 4096

comptime SUB_REPLACE_WITH_TIME_PRORATION = 1
"""The change takes effect now; the time left on the old plan is credited to the new one."""
comptime SUB_REPLACE_CHARGE_PRORATED_PRICE = 2
"""Now, for an upgrade: the player pays the difference for the rest of the period."""
comptime SUB_REPLACE_WITHOUT_PRORATION = 3
"""Now; the new price is charged at the next renewal."""
comptime SUB_REPLACE_CHARGE_FULL_PRICE = 4
"""Now; the player pays the new plan's full price at once."""
comptime SUB_REPLACE_DEFERRED = 5
"""At the next renewal of the old plan."""
comptime SUB_REPLACE_KEEP_EXISTING = 6
"""Keep the existing payment schedule (Play Billing 8.2 and later)."""


trait Store(Movable):
    def availability(self) -> Availability:
        ...

    def query(mut self, id: Int, products: List[String]) -> Int:
        """REQ_QUEUED, or REQ_INVALID (no product, more than MAX_PRODUCTS, a bad product id)."""
        ...

    def purchase(mut self, id: Int, product: String) -> Int:
        ...

    def finish(mut self, id: Int, token: String, consume: Bool) -> Int:
        ...

    def owned(mut self, id: Int) -> Int:
        ...

    def subscribe(mut self, id: Int, product: String, offer_token: String, old_product: String, old_token: String, mode: Int) -> Int:
        """REQ_QUEUED, or REQ_INVALID (a bad product id or offer token; an old product without an old token or the other
        way round; a mode outside SUB_REPLACE_* when changing plan)."""
        ...

    def manage(mut self, product: String) -> Int:
        """REQ_QUEUED (no result packet) or REQ_INVALID."""
        ...

    def poll(mut self, buf: UInt64, cap: Int) -> Int:
        ...

    def dropped(self) -> Int:
        ...


def product_id_ok(p: String) -> Bool:
    """Google Play's rule for product ids: 1 to MAX_PRODUCT_ID of a-z, 0-9, '_' and '.', starting with a letter or digit."""
    var b = p.as_bytes()
    if len(b) == 0 or len(b) > MAX_PRODUCT_ID:
        return False
    for i in range(len(b)):
        var c = Int(b[i])
        var ok = (c >= 97 and c <= 122) or (c >= 48 and c <= 57) or ((c == 95 or c == 46) and i > 0)
        if not ok:
            return False
    return True


def subscribe_ok(product: String, offer_token: String, old_product: String, old_token: String, mode: Int) -> Bool:
    """The checks every Store makes on a subscribe request before it reaches the store."""
    if not product_id_ok(product) or offer_token.byte_length() == 0 or offer_token.byte_length() > MAX_OFFER_TOKEN:
        return False
    if not text_ok(offer_token) or not text_ok(old_token):
        return False
    if old_product.byte_length() == 0 and old_token.byte_length() == 0:
        return True
    if not product_id_ok(old_product) or old_token.byte_length() == 0:
        return False
    return mode >= SUB_REPLACE_WITH_TIME_PRORATION and mode <= SUB_REPLACE_KEEP_EXISTING


def subscribe_text(product: String, offer_token: String, old_product: String, old_token: String, mode: Int) -> String:
    """The request text of a subscribe: `product \\t offer_token \\t old_product \\t old_token \\t mode`."""
    return product + "\t" + offer_token + "\t" + old_product + "\t" + old_token + "\t" + String(mode)


def text_ok(s: String) -> Bool:
    """No tab or line break: a field of the packet text."""
    for b in s.as_bytes():
        if Int(b) == 9 or Int(b) == 10 or Int(b) == 13:
            return False
    return True


struct Product(Copyable, Movable):
    var product: String
    var type: String  # "inapp" or "subs"
    var price: String
    var price_micros: Int
    var currency: String
    var title: String
    var base_plan: String  # a subscription offer's fields; empty for "inapp"
    var offer: String
    var offer_token: String
    var period: String
    var phases: String

    def __init__(out self, product: String, type: String, price: String, price_micros: Int, currency: String, title: String):
        self.product = product
        self.type = type
        self.price = price
        self.price_micros = price_micros
        self.currency = currency
        self.title = title
        self.base_plan = String("")
        self.offer = String("")
        self.offer_token = String("")
        self.period = String("")
        self.phases = String("")

    def is_subscription(self) -> Bool:
        return self.type == "subs"


def product_line(c: Product) -> String:
    var line = c.product + "\t" + c.type + "\t" + c.price + "\t" + String(c.price_micros) + "\t" + c.currency + "\t" + c.title
    if c.is_subscription():
        line += "\t" + c.base_plan + "\t" + c.offer + "\t" + c.offer_token + "\t" + c.period + "\t" + c.phases
    return line


enum PurchaseState(Equatable, ImplicitlyCopyable, Writable):
    """Whether the money has arrived. Deliver only `purchased`."""

    case purchased
    case pending  # cash or a slow card: the store reports it again when it is paid
    case unspecified  # a number this build does not know

    def code(self) -> Int:
        """The number in a purchase line (Google Play's)."""
        match self:
            case .purchased:
                return 1
            case .pending:
                return 2
            case .unspecified:
                return 0

    @staticmethod
    def from_code(code: Int) -> PurchaseState:
        return PurchaseState.purchased if code == 1 else PurchaseState.pending if code == 2 else PurchaseState.unspecified


struct Purchase(Copyable, Movable):
    var product: String
    var token: String
    var order: String
    var state: PurchaseState
    var acknowledged: Bool
    var auto_renewing: Bool

    def __init__(out self, product: String, token: String, order: String, state: PurchaseState, acknowledged: Bool, auto_renewing: Bool = False):
        self.product = product
        self.token = token
        self.order = order
        self.state = state
        self.acknowledged = acknowledged
        self.auto_renewing = auto_renewing


def _fields(line: StringSpan) -> List[String]:
    var out = List[String]()
    for f in line.split("\t"):
        out.append(String(f))
    return out^


def _int(s: String) -> Int:
    try:
        return Int(s)
    except:
        return 0


def parse_products(text: String) -> List[Product]:
    """The lines of a KIND_STORE_PRODUCTS payload; lines with too few fields are skipped."""
    var out = List[Product]()
    for line in text.split("\n"):
        var f = _fields(line)
        if len(f) >= 6:
            var p = Product(f[0], f[1], f[2], _int(f[3]), f[4], f[5])
            if len(f) >= 11:
                p.base_plan = f[6]
                p.offer = f[7]
                p.offer_token = f[8]
                p.period = f[9]
                p.phases = f[10]
            out.append(p^)
    return out^


def parse_purchases(text: String) -> List[Purchase]:
    """The lines of a KIND_STORE_PURCHASE or KIND_STORE_OWNED payload."""
    var out = List[Purchase]()
    for line in text.split("\n"):
        var f = _fields(line)
        if len(f) >= 5:
            out.append(Purchase(f[0], f[1], f[2], PurchaseState.from_code(_int(f[3])), f[4] == "1", len(f) >= 6 and f[5] == "1"))
    return out^


def purchase_line(p: Purchase) -> String:
    return (
        p.product + "\t" + p.token + "\t" + p.order + "\t" + String(p.state.code()) + "\t" + ("1" if p.acknowledged else "0") + "\t"
        + ("1" if p.auto_renewing else "0")
    )


struct MemoryStore(Store):
    """A catalog given with `add` and `add_subscription`, purchases made at once (or held with `answer_next`), tokens
    "mem-<n>". A subscription's offer token is "mem-offer-<product>-<base plan>"; `cancel` turns its renewal off and
    `expire` ends it, as the store would at the end of a paid period."""

    var _catalog: List[Product]
    var _consumable: List[Bool]
    var _owned: List[Purchase]
    var _q: PacketQueue
    var _next: Int  # the status the next purchase answers with (STATUS_OK unless set)
    var _tokens: Int
    var available: Bool
    var managed: List[String]  # the products `manage` was asked for

    def __init__(out self):
        self._catalog = List[Product]()
        self._consumable = List[Bool]()
        self._owned = List[Purchase]()
        self._q = PacketQueue()
        self._next = STATUS_OK
        self._tokens = 0
        self.available = True
        self.managed = List[String]()

    def add(mut self, product: String, price: String, micros: Int, currency: String, title: String, consumable: Bool):
        self._catalog.append(Product(product, String("inapp"), price, micros, currency, title))
        self._consumable.append(consumable)

    def add_subscription(mut self, product: String, base_plan: String, price: String, micros: Int, currency: String, period: String, title: String, trial: String = ""):
        """One base plan of a subscription; `trial` (an ISO 8601 period, "P7D") adds a free phase before it."""
        var c = Product(product, String("subs"), price, micros, currency, title)
        c.base_plan = base_plan
        c.offer_token = "mem-offer-" + product + "-" + base_plan
        c.period = period
        c.phases = String(micros) + ":" + period + ":0:1"
        if trial.byte_length() > 0:
            c.phases = String("0:", trial, ":1:2,", c.phases)
        self._catalog.append(c^)
        self._consumable.append(False)

    def cancel(mut self, product: String) -> Bool:
        """The player cancelled in the store: the subscription stays owned, without renewal. False when not owned."""
        for i in range(len(self._owned)):
            if self._owned[i].product == product and self._owned[i].auto_renewing:
                self._owned[i].auto_renewing = False
                return True
        return False

    def expire(mut self, product: String) -> Bool:
        """The paid period ended: the subscription leaves `owned`. False when not owned."""
        for i in range(len(self._owned)):
            if self._owned[i].product == product:
                _ = self._owned.pop(i)
                return True
        return False

    def answer_next(mut self, status: Int):
        """The next purchase answers with this status (STATUS_CANCELLED, STATUS_PENDING, STATUS_ERROR) instead of buying."""
        self._next = status

    def complete_pending(mut self) -> Int:
        """Pay every pending purchase: each arrives as an id 0 KIND_STORE_PURCHASE packet. Returns how many."""
        var n = 0
        for i in range(len(self._owned)):
            if self._owned[i].state == PurchaseState.pending:
                self._owned[i].state = PurchaseState.purchased
                _ = self._q.push(packet(KIND_STORE_PURCHASE, 0, STATUS_OK, text_bytes(purchase_line(self._owned[i]))))
                n += 1
        return n

    def _find(self, product: String) -> Optional[Int]:
        for i in range(len(self._catalog)):
            if self._catalog[i].product == product:
                return i
        return None

    def availability(self) -> Availability:
        return Availability.granted if self.available else Availability.unsupported

    def query(mut self, id: Int, products: List[String]) -> Int:
        if len(products) == 0 or len(products) > MAX_PRODUCTS:
            return REQ_INVALID
        var text = String("")
        for p in products:
            if not product_id_ok(p):
                return REQ_INVALID
            for j in range(len(self._catalog)):
                if self._catalog[j].product == p:
                    if text.byte_length() > 0:
                        text += "\n"
                    text += product_line(self._catalog[j])
        return self._q.push(packet(KIND_STORE_PRODUCTS, id, STATUS_OK, text_bytes(text)))

    def purchase(mut self, id: Int, product: String) -> Int:
        if not product_id_ok(product):
            return REQ_INVALID
        guard case .some(i) = self._find(product) else:
            return self._q.push(packet(KIND_STORE_PURCHASE, id, STATUS_ERROR, text_bytes("ITEM_UNAVAILABLE")))
        if self._catalog[i].is_subscription():
            return self._q.push(packet(KIND_STORE_PURCHASE, id, STATUS_ERROR, text_bytes("DEVELOPER_ERROR: a subscription needs subscribe")))
        return self._buy(id, product, False)

    def _buy(mut self, id: Int, product: String, subscription: Bool) -> Int:
        for o in self._owned:
            if o.product == product:
                return self._q.push(packet(KIND_STORE_PURCHASE, id, STATUS_OWNED, text_bytes(purchase_line(o))))
        var status = self._next
        self._next = STATUS_OK
        if status == STATUS_CANCELLED or status == STATUS_ERROR:
            var why = "USER_CANCELED" if status == STATUS_CANCELLED else "ERROR"
            return self._q.push(packet(KIND_STORE_PURCHASE, id, status, text_bytes(why)))
        self._tokens += 1
        var state = PurchaseState.pending if status == STATUS_PENDING else PurchaseState.purchased
        var p = Purchase(product, "mem-" + String(self._tokens), "MEM." + String(self._tokens), state, False, subscription)
        self._owned.append(p.copy())
        return self._q.push(packet(KIND_STORE_PURCHASE, id, status, text_bytes(purchase_line(p))))

    def subscribe(mut self, id: Int, product: String, offer_token: String, old_product: String, old_token: String, mode: Int) -> Int:
        if not subscribe_ok(product, offer_token, old_product, old_token, mode):
            return REQ_INVALID
        var found = False
        for c in self._catalog:
            if c.product == product and c.is_subscription() and c.offer_token == offer_token:
                found = True
        if not found:
            return self._q.push(packet(KIND_STORE_PURCHASE, id, STATUS_ERROR, text_bytes("ITEM_UNAVAILABLE")))
        if old_token.byte_length() > 0:
            var old = -1
            for i in range(len(self._owned)):
                if self._owned[i].product == old_product and self._owned[i].token == old_token:
                    old = i
            if old < 0:
                return self._q.push(packet(KIND_STORE_PURCHASE, id, STATUS_ERROR, text_bytes("ITEM_NOT_OWNED")))
            if self._next == STATUS_OK:
                _ = self._owned.pop(old)  # replaced at once, whatever the mode: the in-memory store has no billing periods
        return self._buy(id, product, True)

    def manage(mut self, product: String) -> Int:
        if not product_id_ok(product):
            return REQ_INVALID
        self.managed.append(product)
        return REQ_QUEUED

    def finish(mut self, id: Int, token: String, consume: Bool) -> Int:
        if token.byte_length() == 0 or not text_ok(token):
            return REQ_INVALID
        for i in range(len(self._owned)):
            if self._owned[i].token == token and self._owned[i].state == PurchaseState.purchased:
                var j = self._find(self._owned[i].product)
                if consume and j is not None and self._consumable[j.value()]:
                    _ = self._owned.pop(i)
                elif consume:
                    return self._q.push(packet(KIND_STORE_FINISH, id, STATUS_ERROR, text_bytes("not a consumable")))
                else:
                    self._owned[i].acknowledged = True
                return self._q.push(packet(KIND_STORE_FINISH, id, STATUS_OK, text_bytes(token)))
        return self._q.push(packet(KIND_STORE_FINISH, id, STATUS_ERROR, text_bytes("no such purchase")))

    def owned(mut self, id: Int) -> Int:
        var text = String("")
        for o in self._owned:
            if text.byte_length() > 0:
                text += "\n"
            text += purchase_line(o)
        return self._q.push(packet(KIND_STORE_OWNED, id, STATUS_OK, text_bytes(text)))

    def poll(mut self, buf: UInt64, cap: Int) -> Int:
        return self._q.poll(buf, cap)

    def dropped(self) -> Int:
        return self._q.dropped()
