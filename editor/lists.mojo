"""The two long lists of the editor's panel as the page draws them (editor/web/rows.mjs): 物件, every live body, and 素材,
the scene's imported assets by kind.

The page has only the rows near what is on screen. It asks for others as it is scrolled (`RowWindow.view`) and gets them
with how many there are in all and whether to scroll to one of them (`RowWindow.go`), so a scene of 10,007 bodies costs
the page what one of 60 does. A row is `[key, name, icon, note, flag]`: the key is what a tap on it names (`press entity
<key>`, `press asset <key>`: a body's handle, an asset's path), the note stands at its right end (a body's material; an
asset's size, 失敗 or 沒有載入), and the flag is 1 for a selected body and for an asset whose import failed."""
from collision.collider_set import SHAPE_CAPSULE, SHAPE_SPHERE
from editor.asset_view import size_text
from editor.assets import STATUS_OK
from editor.json_out import json_text
from editor.scene_text import scene_asset_rows
from editor.shelf import AssetKind, asset_kind
from editor.state import Editor
from embed.scene_io import BODY_BOX, BODY_CAPSULE, BODY_SPHERE
from embed.world import EmbedWorld

comptime LIST_ROWS = 60  # the rows a page that has not asked yet gets
comptime MAX_LIST_ROWS = 200  # the most it gets, whatever it asks for


def body_kind(world: EmbedWorld, h: Int64) -> Int:
    """The shape a list shows for the live body `h`: BODY_SPHERE, BODY_CAPSULE, else BODY_BOX. Unlike `body_record` it
    reads one number, so 10,000 bodies a frame cost little."""
    var shape = world.scene.colliders.shape[Int(h & 0xFFFFFFFF)]
    if shape == SHAPE_SPHERE:
        return BODY_SPHERE
    return BODY_CAPSULE if shape == SHAPE_CAPSULE else BODY_BOX


def body_name(kind: Int, h: Int64) -> String:
    """The name a list shows for a body until entities have names (step 4): its kind and its slot (the handle's low 32
    bits; the high ones only count how often the slot was reused)."""
    var slot = String(h & 0xFFFFFFFF)
    if kind == BODY_SPHERE:
        return "球 " + slot
    if kind == BODY_CAPSULE:
        return "膠囊 " + slot
    return "方塊 " + slot


def _row(key: String, name: String, icon: String, note: String, flag: Bool) -> String:
    return "[" + json_text(key) + "," + json_text(name) + ',"' + icon + '",' + json_text(note) + (",1]" if flag else ",0]")


struct RowWindow(Movable):
    """The rows of a long list the page has, and the row it should scroll to."""
    var first: Int  # the first row asked for; it can lie outside the list, which may have grown shorter since
    var rows: Int  # how many
    var show: Int  # goes up each time the page should scroll,
    var at: Int  # so that this row is the second from the top

    def __init__(out self):
        self.first = 0
        self.rows = LIST_ROWS
        self.show = 0
        self.at = 0

    def view(mut self, first: Int, rows: Int):
        """The page asks for `rows` rows from `first`."""
        self.first = first
        self.rows = min(max(rows, 1), MAX_LIST_ROWS)

    def go(mut self, at: Int):
        """The page is to scroll to row `at`; the rows it gets lie on both sides of it."""
        self.at = at
        self.show += 1
        self.first = at - self.rows // 2

    def start(self, count: Int) -> Int:
        """The first row to send of a list of `count`."""
        return max(min(self.first, count - self.rows), 0)

    def json(self, count: Int) -> String:
        """The list's length, where the rows sent start, and the scrolling: members of the list's object."""
        return '"count":' + String(count) + ',"from":' + String(self.start(count)) + ',"show":' + String(self.show) + ',"at":' + String(self.at)


struct EntityList(Movable):
    """物件: the live bodies in slot order that the search leaves."""
    var query: String  # the text in the search field, as it was typed
    var window: RowWindow
    var bodies: List[Int64]  # every live body, by slot
    var kinds: List[Int]  # the shape of each: a loaded scene can have the same handles with other shapes
    var found: List[Int]  # the ones the search leaves, as places in `bodies`

    def __init__(out self):
        self.query = String()
        self.window = RowWindow()
        self.bodies = List[Int64]()
        self.kinds = List[Int]()
        self.found = List[Int]()

    def refresh(mut self, world: EmbedWorld):
        """What was added, removed or loaded since the last time; call it before `find` and `json`."""
        var now = world.bodies()
        var same = len(now) == len(self.bodies)
        for i in range(len(now)):
            if not same:
                break
            same = now[i] == self.bodies[i] and body_kind(world, now[i]) == self.kinds[i]
        if same:
            return
        self.kinds = List[Int](capacity=len(now))
        for h in now:
            self.kinds.append(body_kind(world, h))
        self.bodies = now^
        self._match()

    def _match(mut self):
        self.found = List[Int]()
        var part = String(self.query.strip())
        for i in range(len(self.bodies)):
            if part.byte_length() == 0 or part in body_name(self.kinds[i], self.bodies[i]):
                self.found.append(i)

    def search(mut self, text: String):
        """The rows are the bodies with `text` in their name; a change goes to the top of the list."""
        if text == self.query:
            return
        self.query = text
        self._match()
        self.window.go(0)

    def find(mut self, h: Int64):
        """Scroll to body `h`; the list stays where it is when the search hides it."""
        for i in range(len(self.found)):
            if self.bodies[self.found[i]] == h:
                self.window.go(i)
                return

    def json(self, ed: Editor) -> String:
        var start = self.window.start(len(self.found))
        var stop = min(start + self.window.rows, len(self.found))
        var on = self._selected(ed.selection, start, stop)
        var out = "{" + self.window.json(len(self.found)) + ',"rows":['
        for i in range(start, stop):
            var h = self.bodies[self.found[i]]
            var kind = self.kinds[self.found[i]]
            var icon = "sphere" if kind == BODY_SPHERE else ("capsule" if kind == BODY_CAPSULE else "box")
            out += ("," if i > start else "") + _row(String(h), body_name(kind, h), icon, ed.materials.uses.get(h).or_else(String()), on[i - start])
        return out + "]}"

    def _selected(self, selection: List[Int64], start: Int, stop: Int) -> List[Bool]:
        """Which of the rows `start` .. `stop` are selected: one pass over the selection, which can hold every body, each
        looked up among the rows by its slot. A selected body that is gone does not mark the one that has its slot now."""
        var on = List[Bool](length=stop - start, fill=False)
        if stop == start:
            return on^
        var low = self.bodies[self.found[start]] & 0xFFFFFFFF
        var high = self.bodies[self.found[stop - 1]] & 0xFFFFFFFF
        for h in selection:
            var slot = h & 0xFFFFFFFF
            if slot < low or slot > high:
                continue
            var lo = start
            var hi = stop
            while lo < hi:
                var mid = (lo + hi) // 2
                if (self.bodies[self.found[mid]] & 0xFFFFFFFF) < slot:
                    lo = mid + 1
                else:
                    hi = mid
            if lo < stop and self.bodies[self.found[lo]] == h:
                on[lo - start] = True
        return on^


struct AssetList(Movable):
    """素材: the scene's asset rows by kind, as the scene file orders them within one."""
    var window: RowWindow
    var rows: List[String]  # each row's JSON
    var groups: String  # the kinds there are, `["網格",3]` each: a heading and how many rows are under it
    var failed: Int  # how many are not loaded, or failed
    var made_text: String  # what the rows were made from: the scene's asset rows
    var made_version: Int  # and the shelf's state; -1: not made yet

    def __init__(out self):
        self.window = RowWindow()
        self.rows = List[String]()
        self.groups = String()
        self.failed = 0
        self.made_text = String()
        self.made_version = -1

    def refresh(mut self, ed: Editor) raises:
        """What was imported, set, removed, undone or loaded since the last time; call it before `json`."""
        if ed.shelf.version == self.made_version and ed.asset_text == self.made_text:
            return
        var known = scene_asset_rows(ed.asset_text)
        var entries = Dict[String, Int]()
        for i in range(len(ed.shelf.db.entries)):
            entries[ed.shelf.db.entries[i].path] = i
        self.rows = List[String](capacity=len(known))
        self.groups = String()
        self.failed = 0
        for kind in List[AssetKind]([AssetKind.mesh, AssetKind.sound, AssetKind.sim, AssetKind.other]):
            var before = len(self.rows)
            for r in known:
                if asset_kind(r.text) != kind:
                    continue
                var at = entries.get(r.text).or_else(-1)
                var note = String("沒有載入")
                var bad = False
                if at >= 0:
                    ref e = ed.shelf.db.entries[at]
                    bad = e.status != STATUS_OK
                    note = String("失敗") if bad else size_text(len(e.artifact))
                self.failed += 1 if bad or at < 0 else 0
                var icon = "box" if kind == AssetKind.mesh else ("play" if kind == AssetKind.sound else "table")
                self.rows.append(_row(r.text, String(r.path[byte = 6 :]), icon, note, bad))
            if len(self.rows) > before:
                self.groups += ("," if self.groups.byte_length() > 0 else "") + "[" + json_text(kind.label()) + "," + String(len(self.rows) - before) + "]"
        self.made_text = ed.asset_text
        self.made_version = ed.shelf.version

    def json(self) -> String:
        var start = self.window.start(len(self.rows))
        var out = "{" + self.window.json(len(self.rows)) + ',"groups":[' + self.groups + '],"rows":['
        for i in range(start, min(start + self.window.rows, len(self.rows))):
            out += ("," if i > start else "") + self.rows[i]
        return out + "]}"
