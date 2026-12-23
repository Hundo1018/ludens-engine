"""A small flex-style layout: rows and columns of boxes (ludens-engine #17).

One pass to measure, one to arrange, both plain `Float32` arithmetic in a fixed order: laying the same tree out
twice gives identical bits (tested). Measured: 200 generated trees (seed 12345) hash to 13514690443309195779 on native
x86-64 and on wasm64 (`pixi run -e wasm ui-same`, scripts/ui_same.py). Neither build contracts to FMA; a target
that does (aarch64) may differ in the last bit and has not been measured.

A node is a box with a direction (`ROW` or `COLUMN`), an optional fixed `width` / `height` (< 0 = size to content),
`grow` (its share of the space left on the main axis), `padding`, a `gap` between children, and how children sit on
the cross axis (`align`) and the main axis (`justify`). A leaf gets its content size from the caller
(`content_w` / `content_h`: a measured text run, an image). Children that do not fit shrink in proportion to their
size.

`ALIGN_BASELINE` (#198) lines up the children of a row on one baseline: each child's `baseline` is the distance from its top
to its first baseline (for text, `FontMetrics.baseline(size)` plus its top padding); a child without one (< 0) uses its
bottom edge. The row is as tall as the largest ascent plus the largest descent, and reports the shared baseline to its own
parent (`baseline_of`). In a column it acts as `ALIGN_START`.
"""
from std.math import isfinite
from ui.geom import Insets, Rect


enum Axis(Equatable, ImplicitlyCopyable, Writable):
    """The direction a node lays its children out in."""

    case row
    case column


enum Align(Equatable, ImplicitlyCopyable, Writable):
    """Where a child sits across its parent's direction."""

    case start
    case center
    case end
    case stretch
    case baseline  # rows: children share a baseline (#198)


enum Justify(Equatable, ImplicitlyCopyable, Writable):
    """How the free space along the direction is used."""

    case start
    case center
    case end
    case space_between


struct Node(Copyable, Movable):
    var direction: Axis
    var width: Float32
    var height: Float32
    var grow: Float32
    var padding: Insets
    var gap: Float32
    var align: Align
    var justify: Justify
    var content_w: Float32
    var content_h: Float32
    var baseline: Float32  # from the top to the first baseline, < 0 = none (Align.baseline)
    var children: List[Int]
    var rect: Rect

    def __init__(out self):
        self.direction = Axis.row
        self.width = -1
        self.height = -1
        self.grow = 0
        self.padding = Insets.none()
        self.gap = 0
        self.align = Align.stretch
        self.justify = Justify.start
        self.content_w = 0
        self.content_h = 0
        self.baseline = -1
        self.children = List[Int]()
        self.rect = Rect(0, 0, 0, 0)


struct Tree(Movable):
    var nodes: List[Node]

    def __init__(out self):
        self.nodes = List[Node]()

    def add(mut self, var node: Node, parent: Int = -1) raises -> Int:
        """Append `node` (as the last child of `parent`, or as a root when `parent` < 0). Returns its id."""
        if not (isfinite(node.width) and isfinite(node.height) and isfinite(node.grow) and isfinite(node.gap)):
            raise Error("layout: sizes, grow and gap must be finite")
        if node.grow < 0 or node.gap < 0:
            raise Error("layout: grow and gap must be >= 0")
        if parent >= len(self.nodes):
            raise Error("layout: parent " + String(parent) + " does not exist")
        var id = len(self.nodes)
        self.nodes.append(node^)
        if parent >= 0:
            self.nodes[parent].children.append(id)
        return id

    def rect(self, id: Int) -> Rect:
        return self.nodes[id].rect

    # ------------------------------------------------------------ measure

    def _baseline_row(self, id: Int) -> Bool:
        return self.nodes[id].direction == Axis.row and self.nodes[id].align == Align.baseline and len(self.nodes[id].children) > 0

    def baseline_of(self, id: Int) -> Float32:
        """From the top of node `id` to its baseline: its own `baseline` when set, the shared baseline of a baseline-aligned
        row (padding included), else -1."""
        ref n = self.nodes[id]
        if n.baseline >= 0:
            return n.baseline
        if self._baseline_row(id):
            return n.padding.top + self._ascent(id)
        return -1

    def _child_baseline(self, c: Int, cross: Float32) -> Float32:
        var b = self.baseline_of(c)
        return b if b >= 0 else cross

    def _ascent(self, id: Int) -> Float32:
        """The largest baseline among the children of a baseline-aligned row."""
        var a = Float32(0)
        for k in range(len(self.nodes[id].children)):
            var c = self.nodes[id].children[k]
            var b = self._child_baseline(c, self.measure(c)[1])
            if b > a:
                a = b
        return a

    def measure(self, id: Int) -> Tuple[Float32, Float32]:
        """The size node `id` wants: its fixed size where set, else what its content / children need."""
        ref n = self.nodes[id]
        var w = n.content_w + n.padding.horizontal()
        var h = n.content_h + n.padding.vertical()
        if len(n.children) > 0:
            var main = Float32(0)
            var cross = Float32(0)
            for k in range(len(n.children)):
                var m = self.measure(n.children[k])
                var cm = m[0] if n.direction == Axis.row else m[1]
                var cc = m[1] if n.direction == Axis.row else m[0]
                main += cm
                if cc > cross:
                    cross = cc
            main += n.gap * Float32(len(n.children) - 1)
            if self._baseline_row(id):
                var asc = Float32(0)
                var desc = Float32(0)
                for k in range(len(n.children)):
                    var c = n.children[k]
                    var ch = self.measure(c)[1]
                    var b = self._child_baseline(c, ch)
                    asc = b if b > asc else asc
                    desc = (ch - b) if ch - b > desc else desc
                cross = asc + desc
            if n.direction == Axis.row:
                w = main + n.padding.horizontal()
                h = cross + n.padding.vertical()
            else:
                w = cross + n.padding.horizontal()
                h = main + n.padding.vertical()
        if n.width >= 0:
            w = n.width
        if n.height >= 0:
            h = n.height
        return (w, h)

    # ------------------------------------------------------------ arrange

    def layout(mut self, root: Int, available: Rect):
        """Place `root` in `available` (its own fixed size wins) and everything below it."""
        var w = self.nodes[root].width if self.nodes[root].width >= 0 else available.w
        var h = self.nodes[root].height if self.nodes[root].height >= 0 else available.h
        self._arrange(root, Rect(available.x, available.y, w, h))

    def _arrange(mut self, id: Int, r: Rect):
        self.nodes[id].rect = r
        var count = len(self.nodes[id].children)
        if count == 0:
            return
        var inner = r.inset(self.nodes[id].padding)
        var row = self.nodes[id].direction == Axis.row
        var gap = self.nodes[id].gap
        var inner_main = inner.w if row else inner.h
        var inner_cross = inner.h if row else inner.w

        var base = List[Float32]()
        var cross_want = List[Float32]()
        var total = Float32(0)
        var grow_sum = Float32(0)
        for k in range(count):
            var c = self.nodes[id].children[k]
            var m = self.measure(c)
            var b = m[0] if row else m[1]
            base.append(b)
            cross_want.append(m[1] if row else m[0])
            total += b
            grow_sum += self.nodes[c].grow
        total += gap * Float32(count - 1)

        var free = inner_main - total
        var sizes = List[Float32]()
        for k in range(count):
            var c = self.nodes[id].children[k]
            var s = base[k]
            if free > 0 and grow_sum > 0:
                s += free * self.nodes[c].grow / grow_sum
            elif free < 0 and total > 0:
                var content = total - gap * Float32(count - 1)
                if content > 0:
                    s += free * base[k] / content
                if s < 0:
                    s = 0
            sizes.append(s)

        var used = Float32(0)
        for k in range(count):
            used += sizes[k]
        used += gap * Float32(count - 1)
        var left = inner_main - used
        var start = Float32(0)
        var between = gap
        var j = self.nodes[id].justify
        if grow_sum == 0 and left > 0:
            if j == Justify.center:
                start = left * 0.5
            elif j == Justify.end:
                start = left
            elif j == Justify.space_between and count > 1:
                between = gap + left / Float32(count - 1)

        var pos = start
        var a = self.nodes[id].align
        var shared = Float32(0)
        if a == Align.baseline and row:
            shared = self._ascent(id)
        for k in range(count):
            var c = self.nodes[id].children[k]
            var cross = cross_want[k]
            var off = Float32(0)
            if a == Align.stretch:
                var fixed = self.nodes[c].height >= 0 if row else self.nodes[c].width >= 0
                if not fixed:
                    cross = inner_cross
            elif a == Align.center:
                off = (inner_cross - cross) * 0.5
            elif a == Align.end:
                off = inner_cross - cross
            elif a == Align.baseline and row:
                off = shared - self._child_baseline(c, cross)
            var cr: Rect
            if row:
                cr = Rect(inner.x + pos, inner.y + off, sizes[k], cross)
            else:
                cr = Rect(inner.x + off, inner.y + pos, cross, sizes[k])
            self._arrange(c, cr)
            pos += sizes[k] + between
