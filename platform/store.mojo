"""The Store seam (docs/store-ads.md): in-app purchases through the platform's store (Google Play Billing on Android).

Every call is a request whose result is a packet (platform/packets.mojo), so a game asks in one frame and reads the answer
in a later one:

    query(id, products)    KIND_STORE_PRODUCTS: STATUS_OK, one line per product the store knows (unknown ids are left out):
                           `product \\t type \\t price \\t price_micros \\t currency \\t title` (type "inapp" or "subs";
                           price is the store's text for the player's country, e.g. "NT$30.00")
    purchase(id, product)  KIND_STORE_PURCHASE: STATUS_OK with one purchase line (below); STATUS_PENDING when the payment is
                           not done yet (cash at a shop: the purchase arrives later as an id 0 packet); STATUS_CANCELLED;
                           STATUS_OWNED (a product that is not consumed yet); STATUS_ERROR with the store's reason as text
    finish(id, token, consume)
                           KIND_STORE_FINISH: STATUS_OK or STATUS_ERROR. Consume a consumable after granting it (it can be
                           bought again), acknowledge anything else. Google Play refunds a purchase not finished within three
                           days.
    owned(id)              KIND_STORE_OWNED: STATUS_OK, one purchase line per purchase not consumed (a restore on a new phone)

A purchase line is `product \\t token \\t order \\t state \\t acknowledged` (state PURCHASE_PURCHASED or PURCHASE_PENDING;
acknowledged 0 or 1). The token is what a game server checks with the store before granting anything paid for
(Google Play Developer API `purchases.products.get`): the client's word alone can be forged. Purchases that complete
outside a request (a pending one paid, one bought on another device) arrive as KIND_STORE_PURCHASE packets with id 0.

`availability()` is AVAIL_UNSUPPORTED where there is no store (the web, a phone without Google Play), AVAIL_GRANTED when
connected. MemoryStore is a store in memory for tests and for a build without a store. Standard library only."""
from platform.device import AVAIL_GRANTED
from platform.packets import (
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

comptime PURCHASE_PURCHASED = 1
comptime PURCHASE_PENDING = 2

comptime MAX_PRODUCT_ID = 128
comptime MAX_PRODUCTS = 64


trait Store(Movable):
    def availability(self) -> Int:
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


def text_ok(s: String) -> Bool:
    """No tab or line break: a field of the packet text."""
    for b in s.as_bytes():
        if Int(b) == 9 or Int(b) == 10 or Int(b) == 13:
            return False
    return True


@fieldwise_init
struct Product(Copyable, Movable):
    var product: String
    var type: String
    var price: String
    var price_micros: Int
    var currency: String
    var title: String


@fieldwise_init
struct Purchase(Copyable, Movable):
    var product: String
    var token: String
    var order: String
    var state: Int
    var acknowledged: Bool


def _fields(line: StringSlice) -> List[String]:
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
            out.append(Product(f[0], f[1], f[2], _int(f[3]), f[4], f[5]))
    return out^


def parse_purchases(text: String) -> List[Purchase]:
    """The lines of a KIND_STORE_PURCHASE or KIND_STORE_OWNED payload."""
    var out = List[Purchase]()
    for line in text.split("\n"):
        var f = _fields(line)
        if len(f) >= 5:
            out.append(Purchase(f[0], f[1], f[2], _int(f[3]), f[4] == "1"))
    return out^


def purchase_line(p: Purchase) -> String:
    return p.product + "\t" + p.token + "\t" + p.order + "\t" + String(p.state) + "\t" + ("1" if p.acknowledged else "0")


struct MemoryStore(Store):
    """A catalog given with `add`, purchases made at once (or held with `answer_next`), tokens "mem-<n>"."""

    var _catalog: List[Product]
    var _consumable: List[Bool]
    var _owned: List[Purchase]
    var _q: PacketQueue
    var _next: Int  # the status the next purchase answers with (STATUS_OK unless set)
    var _tokens: Int
    var available: Bool

    def __init__(out self):
        self._catalog = List[Product]()
        self._consumable = List[Bool]()
        self._owned = List[Purchase]()
        self._q = PacketQueue()
        self._next = STATUS_OK
        self._tokens = 0
        self.available = True

    def add(mut self, product: String, price: String, micros: Int, currency: String, title: String, consumable: Bool):
        self._catalog.append(Product(product, String("inapp"), price, micros, currency, title))
        self._consumable.append(consumable)

    def answer_next(mut self, status: Int):
        """The next purchase answers with this status (STATUS_CANCELLED, STATUS_PENDING, STATUS_ERROR) instead of buying."""
        self._next = status

    def complete_pending(mut self) -> Int:
        """Pay every pending purchase: each arrives as an id 0 KIND_STORE_PURCHASE packet. Returns how many."""
        var n = 0
        for i in range(len(self._owned)):
            if self._owned[i].state == PURCHASE_PENDING:
                self._owned[i].state = PURCHASE_PURCHASED
                _ = self._q.push(packet(KIND_STORE_PURCHASE, 0, STATUS_OK, text_bytes(purchase_line(self._owned[i]))))
                n += 1
        return n

    def _find(self, product: String) -> Int:
        for i in range(len(self._catalog)):
            if self._catalog[i].product == product:
                return i
        return -1

    def availability(self) -> Int:
        return AVAIL_GRANTED if self.available else 0

    def query(mut self, id: Int, products: List[String]) -> Int:
        if len(products) == 0 or len(products) > MAX_PRODUCTS:
            return REQ_INVALID
        var text = String("")
        for p in products:
            if not product_id_ok(p):
                return REQ_INVALID
            var i = self._find(p)
            if i >= 0:
                ref c = self._catalog[i]
                if text.byte_length() > 0:
                    text += "\n"
                text += c.product + "\t" + c.type + "\t" + c.price + "\t" + String(c.price_micros) + "\t" + c.currency + "\t" + c.title
        return self._q.push(packet(KIND_STORE_PRODUCTS, id, STATUS_OK, text_bytes(text)))

    def purchase(mut self, id: Int, product: String) -> Int:
        if not product_id_ok(product):
            return REQ_INVALID
        var i = self._find(product)
        if i < 0:
            return self._q.push(packet(KIND_STORE_PURCHASE, id, STATUS_ERROR, text_bytes("ITEM_UNAVAILABLE")))
        for o in self._owned:
            if o.product == product:
                return self._q.push(packet(KIND_STORE_PURCHASE, id, STATUS_OWNED, text_bytes(purchase_line(o))))
        var status = self._next
        self._next = STATUS_OK
        if status == STATUS_CANCELLED or status == STATUS_ERROR:
            var why = "USER_CANCELED" if status == STATUS_CANCELLED else "ERROR"
            return self._q.push(packet(KIND_STORE_PURCHASE, id, status, text_bytes(why)))
        self._tokens += 1
        var state = PURCHASE_PENDING if status == STATUS_PENDING else PURCHASE_PURCHASED
        var p = Purchase(product, "mem-" + String(self._tokens), "MEM." + String(self._tokens), state, False)
        self._owned.append(p.copy())
        return self._q.push(packet(KIND_STORE_PURCHASE, id, status, text_bytes(purchase_line(p))))

    def finish(mut self, id: Int, token: String, consume: Bool) -> Int:
        if token.byte_length() == 0 or not text_ok(token):
            return REQ_INVALID
        for i in range(len(self._owned)):
            if self._owned[i].token == token and self._owned[i].state == PURCHASE_PURCHASED:
                var j = self._find(self._owned[i].product)
                if consume and j >= 0 and self._consumable[j]:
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
