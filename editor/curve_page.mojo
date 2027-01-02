"""路徑 as the page draws it (editor/web/curve.mjs): a curve's control points seen from above, x to the right and z down, with the
spline through them, and the chosen point's x, y and z. `CurvePage` holds which point and which axis are chosen; the page fits
the plot to its size, finds the point under a finger and says where that is dragged to. Every edit is a command line.

What a press does (`press`): `curve_pick <i>` chooses a point, `curve_axis <i>` the value that `curve_less` and `curve_more` change
by the step, `curve_step` takes the next step, `curve_add` puts a point after the chosen one, `curve_remove` takes that away.
`drag <i> <x> <z>` is a finger that moves the chosen point: from one `curve_pick` to the next it is one undo step.

`json` is `curve` of the page's JSON: `points`, `[x, z]` of each, `line`, of the spline, `chosen`, -1 without a point, `values`, its x, y and
z as words, `axis` and `step`. A coordinate that is no number is null."""
from editor.curve import sample_curve
from editor.curve_view import AXIS_X, STEP_COUNT, axis_name, new_point, nudged, step_metres
from editor.json_out import fixed, json_number, json_text
from editor.state import Editor
from game.table import real_text
from geometry.vec import Real, Vec3

comptime SAMPLES = 48  # points of the drawn spline


def _spot(p: Vec3) -> String:
    return "[" + json_number(Float64(p[0])) + "," + json_number(Float64(p[2])) + "]"


def _spots(points: List[Vec3]) -> String:
    var out = String("[")
    for i in range(len(points)):
        out += ("," if i > 0 else "") + _spot(points[i])
    return out + "]"


def _at(p: Vec3) -> String:
    return String(Float64(p[0])) + " " + String(Float64(p[1])) + " " + String(Float64(p[2]))


struct CurvePage(Movable):
    var sel: Int  # the chosen control point, -1 none
    var axis: Int  # the axis - and + move along (AXIS_X ...)
    var step: Int  # index into the nudge sizes
    var drag_key: Int  # names a drag, so two drags of one point are two undo steps
    var held: Int  # how many points there were at the last `curve_pick`, -1 once that changed (`i` is another point then) or an undo came
    var undos: Int  # `Editor.undos` then
    var _drawn: String  # `points` and `line` of the JSON
    var _drawn_for: String  # the edits they are from

    def __init__(out self):
        self.sel = -1
        self.axis = AXIS_X
        self.step = 1
        self.drag_key = 0
        self.held = -1
        self.undos = 0
        self._drawn = String()
        self._drawn_for = String()

    def settle(mut self, ed: Editor):
        """The chosen point is one that there is."""
        self.sel = min(max(self.sel, 0), len(ed.curve) - 1)
        if len(ed.curve) != self.held or ed.undos != self.undos:
            self.held = -1

    def press(mut self, id: String, mut ed: Editor) raises -> String:
        """What it did, for the log of taps; nothing when it did nothing."""
        self.settle(ed)
        var n = len(ed.curve)
        if id.startswith("curve_axis "):
            var i = Int(String(id[byte = 11 :]))
            if n == 0 or i < 0 or i > 2:
                return String()
            self.axis = i
            return "curve axis " + axis_name(i)
        if id == "curve_step":
            self.step = (self.step + 1) % STEP_COUNT
            return "curve step"
        if ed.playing:
            return String()
        if id == "curve_add":
            var made = new_point(ed.curve, self.sel)
            ed.request("curve_add " + _at(made[1]) + " " + String(made[0]))
            self.sel = made[0]
            return "curve add"
        if n == 0:
            return String()
        if id.startswith("curve_pick "):
            var i = Int(String(id[byte = 11 :]))
            if i < 0 or i >= n:
                return String()
            self.sel = i
            self.drag_key += 1
            self.held = n
            self.undos = ed.undos
            return "curve_pick " + String(i)
        if id == "curve_remove":
            ed.request("curve_delete " + String(self.sel))
            self.sel = min(self.sel, n - 2)
            return "curve delete"
        if id == "curve_less" or id == "curve_more":
            var more = id == "curve_more"
            var by = step_metres(self.step)
            ed.request("curve_move " + String(self.sel) + " " + _at(nudged(ed.curve[self.sel], self.axis, by if more else -by)))
            return "curve plus" if more else "curve minus"
        return String()

    def drag(mut self, words: String, mut ed: Editor) raises:
        """`<i> <x> <z>`: the finger has point i there; its height stays."""
        var w = List(words.split(" "))
        if len(w) != 3:
            raise Error("drag <point> <x> <z>")
        var i = Int(w[0])
        var x = Real(Float64(w[1]))
        var z = Real(Float64(w[2]))
        self.settle(ed)
        if ed.playing or i != self.sel or self.held < 0:  # its point went away; the page may not know yet
            return
        var to = Vec3(x, ed.curve[i][1], z, 0)
        ed.request("curve_move " + String(i) + " " + _at(to) + " drag " + String(self.drag_key), self.drag_key)

    def json(mut self, ed: Editor) raises -> String:
        self.settle(ed)
        var n = len(ed.curve)
        var made = String(ed.edits) + "/" + String(len(ed.order)) + "/" + String(len(ed.redo_order)) + "/" + String(n)
        if self._drawn_for != made:
            self._drawn_for = made^
            self._drawn = '"points":' + _spots(ed.curve) + ',"line":' + (_spots(sample_curve(ed.curve, SAMPLES)) if n >= 2 else String("[]"))
        var out = "{" + self._drawn + ',"chosen":' + String(self.sel) + ',"axis":' + String(self.axis)
        out += ',"step":' + json_text(real_text(Float64(Int(Float64(step_metres(self.step)) * 10 + 0.5)) / 10)) + ',"values":['
        if n > 0:
            for i in range(3):
                out += ("," if i > 0 else "") + json_text(fixed(Float64(ed.curve[self.sel][i])))
        return out + "]}"
