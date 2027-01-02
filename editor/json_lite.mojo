"""A small JSON reader for importers (ludens-engine #12): enough for a glTF document, nothing more. `set_int`, `drop` and
`add_object` change a document in place and `json_write` writes it (#312: a decompressed glTF).

`json_parse` turns UTF-8 bytes into a flat list of nodes (`JsonDoc.nodes`, the root is node 0); objects and arrays hold
the indices of their children, objects also the keys in file order. Numbers are read as Float64 (glTF counts and
offsets are integers well under 2^53). Strings are decoded for the escapes JSON has, `\\uXXXX` included (surrogate
pairs joined). An error names the byte offset. Standard library only."""


comptime MAX_DEPTH = 64


enum JsonKind(Equatable, ImplicitlyCopyable, Writable):
    """What a JSON value is."""

    case null
    case boolean
    case number
    case string
    case array
    case object


@fieldwise_init
struct JsonNode(Copyable, Movable):
    var kind: JsonKind
    var num: Float64
    var text: String
    var kids: List[Int]
    var keys: List[String]


struct JsonDoc(Copyable, Movable):
    var nodes: List[JsonNode]

    def __init__(out self):
        self.nodes = List[JsonNode]()

    def kind(self, n: Int) -> JsonKind:
        return self.nodes[n].kind

    def get(self, n: Int, key: String) -> Int:
        """The child of object `n` named `key`, or -1 (also when `n` is -1 or not an object)."""
        if n < 0 or self.nodes[n].kind != JsonKind.object:
            return -1
        ref node = self.nodes[n]
        for i in range(len(node.keys)):
            if node.keys[i] == key:
                return node.kids[i]
        return -1

    def at(self, n: Int, i: Int) -> Int:
        """Element i of array `n`, or -1."""
        if n < 0 or self.nodes[n].kind != JsonKind.array or i < 0 or i >= len(self.nodes[n].kids):
            return -1
        return self.nodes[n].kids[i]

    def length(self, n: Int) -> Int:
        if n < 0 or (self.nodes[n].kind != JsonKind.array and self.nodes[n].kind != JsonKind.object):
            return 0
        return len(self.nodes[n].kids)

    def int_of(self, n: Int, key: String, default: Int) raises -> Int:
        """Member `key` of object `n` as a whole number 0 .. 2^53; `default` when it is absent."""
        var c = self.get(n, key)
        if c < 0:
            return default
        if self.nodes[c].kind != JsonKind.number:
            raise Error("`" + key + "` must be a number")
        var v = self.nodes[c].num
        # 2^53: past it a JSON number no longer holds every whole number, and Int(v) of 2^63 or more is undefined
        if v < 0 or v > 9007199254740992.0 or v != Float64(Int(v)):
            raise Error("`" + key + "` must be a whole number 0 .. 2^53, got " + String(v))
        return Int(v)

    def str_of(self, n: Int, key: String) -> String:
        var c = self.get(n, key)
        if c < 0 or self.nodes[c].kind != JsonKind.string:
            return String()
        return self.nodes[c].text


    def add(mut self, kind: JsonKind, num: Float64 = 0) -> Int:
        """A new node that nothing holds yet."""
        self.nodes.append(JsonNode(kind, num, String(), List[Int](), List[String]()))
        return len(self.nodes) - 1

    def add_object(mut self, array: Int) raises -> Int:
        """An empty object at the end of `array`."""
        if array < 0 or self.nodes[array].kind != JsonKind.array:
            raise Error("there is no list to add to")
        var n = self.add(JsonKind.object)
        self.nodes[array].kids.append(n)
        return n

    def set_int(mut self, n: Int, key: String, v: Int):
        """Member `key` of object `n` is the number `v`. The old value's node stays as it is: nothing else holds it."""
        var c = self.add(JsonKind.number, Float64(v))
        for i in range(len(self.nodes[n].keys)):
            if self.nodes[n].keys[i] == key:
                self.nodes[n].kids[i] = c
                return
        self.nodes[n].keys.append(key)
        self.nodes[n].kids.append(c)

    def drop(mut self, n: Int, key: String):
        """Object `n` loses member `key`, if it has one."""
        if n < 0:
            return
        for i in range(len(self.nodes[n].keys)):
            if self.nodes[n].keys[i] == key:
                _ = self.nodes[n].keys.pop(i)
                _ = self.nodes[n].kids.pop(i)
                return

    def forget_extension(mut self, name: String):
        """Take `name` out of a glTF's `extensionsUsed` and `extensionsRequired`."""
        for key in ["extensionsUsed", "extensionsRequired"]:
            var a = self.get(0, key)
            for i in reversed(range(self.length(a))):
                if self.nodes[self.at(a, i)].text == name:
                    _ = self.nodes[a].kids.pop(i)
            if a >= 0 and self.length(a) == 0:
                self.drop(0, key)


def json_text(s: String) -> String:
    """`s` as a JSON string, which the reader gives back as it was. Byte by byte, so text that is not ASCII (the controls'
    Chinese labels) passes unchanged."""
    var out = List[UInt8]()
    out.append(34)
    for b in s.as_bytes():
        if b == 34 or b == 92:  # " and \
            out.append(92)
            out.append(b)
        elif b == 10:
            out.append(92)
            out.append(110)
        elif b < 32:  # as \u0009
            for c in "\\u00".as_bytes():
                out.append(c)
            var low = b & 15
            out.append(b // 16 + 48)
            out.append(low + 48 if low < 10 else low + 87)
        else:
            out.append(b)
    out.append(34)
    return String(StringSpan(unsafe_from_utf8=Span(out)))



def json_write(doc: JsonDoc, n: Int = 0) -> String:
    """Node `n` and what it holds, as JSON without spaces. The document came from `json_parse`, so its depth is bounded."""
    var out = String()
    _write(doc, n, out)
    return out


def _write(doc: JsonDoc, n: Int, mut out: String):
    ref node = doc.nodes[n]
    if node.kind == JsonKind.null:
        out += "null"
    elif node.kind == JsonKind.boolean:
        out += "true" if node.num != 0 else "false"
    elif node.kind == JsonKind.number:
        if abs(node.num) < 9007199254740992.0 and node.num == Float64(Int(node.num)):
            out += String(Int(node.num))
        else:
            out += String(node.num)
    elif node.kind == JsonKind.string:
        out += json_text(node.text)
    else:
        var object = node.kind == JsonKind.object
        out += "{" if object else "["
        for i in range(len(node.kids)):
            if i > 0:
                out += ","
            if object:
                out += json_text(node.keys[i]) + ":"
            _write(doc, node.kids[i], out)
        out += "}" if object else "]"


struct _Parser:
    var b: List[UInt8]
    var i: Int

    def __init__(out self, var b: List[UInt8]):
        self.b = b^
        self.i = 0

    def err(self, what: String) -> Error:
        return Error("json: " + what + " at byte " + String(self.i))

    def ws(mut self):
        while self.i < len(self.b):
            var c = self.b[self.i]
            if c == 32 or c == 9 or c == 10 or c == 13:
                self.i += 1
            else:
                return

    def lit(mut self, word: String) raises:
        var wb = word.as_bytes()
        if self.i + len(wb) > len(self.b):
            raise self.err("unexpected end")
        for k in range(len(wb)):
            if self.b[self.i + k] != wb[k]:
                raise self.err("unexpected character")
        self.i += len(wb)

    def hex4(mut self) raises -> Int:
        if self.i + 4 > len(self.b):
            raise self.err("short \\u escape")
        var v = 0
        for _ in range(4):
            var c = Int(self.b[self.i])
            var d = -1
            if c >= 48 and c <= 57:
                d = c - 48
            elif c >= 97 and c <= 102:
                d = c - 87
            elif c >= 65 and c <= 70:
                d = c - 55
            if d < 0:
                raise self.err("bad \\u escape")
            v = v * 16 + d
            self.i += 1
        return v

    def string(mut self) raises -> String:
        self.i += 1  # the opening quote
        var out = List[UInt8]()
        while True:
            if self.i >= len(self.b):
                raise self.err("unterminated string")
            var c = self.b[self.i]
            self.i += 1
            if c == 34:
                break
            if c < 32:
                raise self.err("control character in string")
            if c != 92:
                out.append(c)
                continue
            if self.i >= len(self.b):
                raise self.err("unterminated escape")
            var e = self.b[self.i]
            self.i += 1
            if e == 34 or e == 92 or e == 47:
                out.append(e)
            elif e == 98:
                out.append(8)
            elif e == 102:
                out.append(12)
            elif e == 110:
                out.append(10)
            elif e == 114:
                out.append(13)
            elif e == 116:
                out.append(9)
            elif e == 117:
                var cp = self.hex4()
                if cp >= 0xD800 and cp <= 0xDBFF and self.i + 1 < len(self.b) and self.b[self.i] == 92 and self.b[self.i + 1] == 117:
                    self.i += 2
                    var lo = self.hex4()
                    if lo < 0xDC00 or lo > 0xDFFF:
                        raise self.err("bad surrogate pair")
                    cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00)
                _utf8(out, cp)
            else:
                raise self.err("bad escape")
        try:
            return String(from_utf8=out)
        except:
            raise self.err("text that is not UTF-8")

    def number(mut self) raises -> Float64:
        var start = self.i
        while self.i < len(self.b):
            var c = self.b[self.i]
            if (c >= 48 and c <= 57) or c == 45 or c == 43 or c == 46 or c == 101 or c == 69:
                self.i += 1
            else:
                break
        var s = List[UInt8]()
        for k in range(start, self.i):
            s.append(self.b[k])
        try:
            return Float64(String(unsafe_from_utf8=s))
        except:
            self.i = start
            raise self.err("bad number")

    def value(mut self, mut doc: JsonDoc, depth: Int) raises -> Int:
        if depth > MAX_DEPTH:
            raise self.err("nested deeper than " + String(MAX_DEPTH))
        self.ws()
        if self.i >= len(self.b):
            raise self.err("unexpected end")
        var c = self.b[self.i]
        var me = len(doc.nodes)
        doc.nodes.append(JsonNode(JsonKind.null, 0.0, String(), List[Int](), List[String]()))
        if c == 123:  # {
            doc.nodes[me].kind = JsonKind.object
            self.i += 1
            self.ws()
            if self.i < len(self.b) and self.b[self.i] == 125:
                self.i += 1
                return me
            while True:
                self.ws()
                if self.i >= len(self.b) or self.b[self.i] != 34:
                    raise self.err("expected a key")
                var key = self.string()
                self.ws()
                if self.i >= len(self.b) or self.b[self.i] != 58:
                    raise self.err("expected `:`")
                self.i += 1
                var kid = self.value(doc, depth + 1)
                doc.nodes[me].keys.append(key)
                doc.nodes[me].kids.append(kid)
                self.ws()
                if self.i < len(self.b) and self.b[self.i] == 44:
                    self.i += 1
                    continue
                if self.i < len(self.b) and self.b[self.i] == 125:
                    self.i += 1
                    return me
                raise self.err("expected `,` or `}`")
        elif c == 91:  # [
            doc.nodes[me].kind = JsonKind.array
            self.i += 1
            self.ws()
            if self.i < len(self.b) and self.b[self.i] == 93:
                self.i += 1
                return me
            while True:
                var kid = self.value(doc, depth + 1)
                doc.nodes[me].kids.append(kid)
                self.ws()
                if self.i < len(self.b) and self.b[self.i] == 44:
                    self.i += 1
                    continue
                if self.i < len(self.b) and self.b[self.i] == 93:
                    self.i += 1
                    return me
                raise self.err("expected `,` or `]`")
        elif c == 34:
            doc.nodes[me].kind = JsonKind.string
            doc.nodes[me].text = self.string()
        elif c == 116:
            self.lit("true")
            doc.nodes[me].kind = JsonKind.boolean
            doc.nodes[me].num = 1.0
        elif c == 102:
            self.lit("false")
            doc.nodes[me].kind = JsonKind.boolean
        elif c == 110:
            self.lit("null")
        else:
            doc.nodes[me].kind = JsonKind.number
            doc.nodes[me].num = self.number()
        return me


def _utf8(mut out: List[UInt8], cp: Int):
    if cp < 0x80:
        out.append(UInt8(cp))
    elif cp < 0x800:
        out.append(UInt8(0xC0 | (cp >> 6)))
        out.append(UInt8(0x80 | (cp & 0x3F)))
    elif cp < 0x10000:
        out.append(UInt8(0xE0 | (cp >> 12)))
        out.append(UInt8(0x80 | ((cp >> 6) & 0x3F)))
        out.append(UInt8(0x80 | (cp & 0x3F)))
    else:
        out.append(UInt8(0xF0 | (cp >> 18)))
        out.append(UInt8(0x80 | ((cp >> 12) & 0x3F)))
        out.append(UInt8(0x80 | ((cp >> 6) & 0x3F)))
        out.append(UInt8(0x80 | (cp & 0x3F)))


def json_parse(var data: List[UInt8]) raises -> JsonDoc:
    """Parse one JSON value; anything but whitespace after it is an error."""
    var p = _Parser(data^)
    var doc = JsonDoc()
    _ = p.value(doc, 0)
    p.ws()
    if p.i != len(p.b):
        raise p.err("trailing characters")
    return doc^
