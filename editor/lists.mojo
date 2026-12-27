"""The two long lists of the editor's panel as the page draws them (editor/web/rows.mjs): 物件, every live body, and 素材,
the scene's imported assets by kind.

The page has only the rows near what is on screen. It asks for others as it is scrolled (`RowWindow.view`) and gets them
with how many there are in all and whether to scroll to one of them (`RowWindow.go`), so a scene of 10,007 bodies costs
the page what one of 60 does. A row is `[key, name, icon, note, flag]`: the key is what a tap on it names (`press entity
<key>`, `press asset <key>`: a body's handle, an asset's path), the note stands at its right end (a body's material; an
asset's size, 失敗 or 沒有載入), and the flag is 1 for a selected body and for an asset whose import failed. A group of bodies, and a
body in one, has a sixth part (`RowPlace`); a group's note is how many bodies it has."""
from collision.collider_set import ShapeKind
from editor.asset_view import size_text
from editor.assets import STATUS_OK
from editor.json_out import json_text
from editor.scene_text import scene_asset_rows
from editor.shelf import AssetKind, asset_kind
from editor.state import Editor
from embed.scene_io import BodyKind
from embed.world import EmbedWorld
from std.collections import Dict, Set

comptime LIST_ROWS = 60  # the rows a page that has not asked yet gets
comptime MAX_LIST_ROWS = 200  # the most it gets, whatever it asks for


def body_kind(world: EmbedWorld, h: Int64) -> BodyKind:
    """The shape a list shows for the live body `h`: a sphere, a capsule, else a box. Unlike `body_record` it
    reads one number, so 10,000 bodies a frame cost little."""
    var shape = world.scene.colliders.shape[Int(h & 0xFFFFFFFF)]
    if shape == .sphere:
        return .sphere
    return .capsule if shape == .capsule else .box


def body_name(kind: BodyKind, h: Int64) -> String:
    """The name of a body that was given none: its kind and its slot (the handle's low 32 bits; the high ones only count how
    often the slot was reused). `body_label` is what a body is called."""
    var slot = String(h & 0xFFFFFFFF)
    if kind == .sphere:
        return "球 " + slot
    if kind == .capsule:
        return "膠囊 " + slot
    return "方塊 " + slot


def body_label(ed: Editor, h: Int64) -> String:
    """What the editor calls the live body `h` everywhere: the name it was given, else its kind and slot."""
    var own = ed.names.names.get(h)
    return own.value() if own else body_name(body_kind(ed.world, h), h)


def _row(key: String, name: String, icon: String, note: String, flag: Bool, place: Optional[RowPlace] = None) -> String:
    var out = "[" + json_text(key) + "," + json_text(name) + ',"' + icon + '",' + json_text(note) + (",1" if flag else ",0")
    return out + ("," + String(place.value().code()) if place else String()) + "]"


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


enum RowPlace(Equatable, ImplicitlyCopyable):
    """What a row of 物件 is besides a body in no group; `code` is the sixth part of the row."""

    case member  # a body in the group above it
    case open  # a group, its bodies under it
    case folded  # a group alone

    def code(self) -> Int:
        match self:
            case .member:
                return 1
            case .open:
                return 2
            case .folded:
                return 3


struct EntityList(Movable):
    """物件: the groups, each with its bodies under it unless it is folded, then the bodies in none, all in slot order. A
    search leaves the bodies with the text in their name and those of a group with it in its name, and shows every group it
    leaves something of, folded or not."""
    var query: String  # the text in the search field, as it was typed
    var window: RowWindow
    var bodies: List[Int64]  # every live body, by slot
    var kinds: List[BodyKind]  # the shape of each: a loaded scene can have the same handles with other shapes
    var names: List[String]  # what the list calls each
    var group: List[Int]  # the group of each, a place in `groups`; -1: none
    var groups: List[String]  # the groups, by their first body
    var heads: List[Int]  # the first body of each, a place in `bodies`
    var hits: List[Int]  # how many bodies of each the search leaves; all of them without one
    var hit: List[Bool]  # whether the search leaves a body, also when its group is folded
    var folded: Dict[String, Bool]  # the groups that are folded, by name; what was folded in a search counts there alone
    var folded_found: Dict[String, Bool]
    var rows: List[Int]  # the rows: a place in `bodies`, or -1 - a place in `groups`
    var row_of: List[Int]  # the row of each body; -1: the search hides it or its group is folded
    var place: List[Int]  # by slot: the place in `bodies`; -1: none
    var seen: Int  # `Editor.names_seen` when the names were read

    def __init__(out self):
        self.query = String()
        self.window = RowWindow()
        self.bodies = List[Int64]()
        self.kinds = List[BodyKind]()
        self.names = List[String]()
        self.group = List[Int]()
        self.groups = List[String]()
        self.heads = List[Int]()
        self.hits = List[Int]()
        self.hit = List[Bool]()
        self.folded = Dict[String, Bool]()
        self.folded_found = Dict[String, Bool]()
        self.rows = List[Int]()
        self.row_of = List[Int]()
        self.place = List[Int]()
        self.seen = -1

    def refresh(mut self, ed: Editor):
        """What was added, removed, named, grouped or loaded since the last time; call it before `find` and `json`."""
        var now = ed.world.bodies()
        var same = len(now) == len(self.bodies) and self.seen == ed.names_seen
        for i in range(len(now)):
            if not same:
                break
            same = now[i] == self.bodies[i] and body_kind(ed.world, now[i]) == self.kinds[i]
        if same:
            return
        self._keep_folded(ed)
        self.seen = ed.names_seen
        self.kinds = List[BodyKind](capacity=len(now))
        self.names = List[String](capacity=len(now))
        self.group = List[Int](length=len(now), fill=-1)
        self.groups = List[String]()
        self.heads = List[Int]()
        self.place = List[Int](length=Int(now[len(now) - 1] & 0xFFFFFFFF) + 1 if len(now) > 0 else 0, fill=-1)
        var known = Dict[String, Int]()
        for i in range(len(now)):
            var kind = body_kind(ed.world, now[i])
            self.kinds.append(kind)
            self.names.append(ed.names.names.get(now[i]).or_else(body_name(kind, now[i])) if len(ed.names.names) > 0 else body_name(kind, now[i]))
            self.place[Int(now[i] & 0xFFFFFFFF)] = i
            if len(ed.names.groups) == 0:
                continue
            guard case .some(g) = ed.names.groups.get(now[i]) else:
                continue
            var at = known.get(g).or_else(-1)
            if at < 0:
                at = len(self.groups)
                known[g] = at
                self.groups.append(g)
                self.heads.append(i)
            self.group[i] = at
        self.bodies = now^
        self._match()

    def _keep_folded(mut self, ed: Editor):
        """A folded group that all got another name stays folded under it."""
        if len(self.folded) + len(self.folded_found) == 0:
            return
        var before = Set[String](self.groups)
        var used = Set[String]()  # the groups that some body here is still in
        for h in self.bodies:
            var g = ed.names.groups.get(h)
            if g:
                used.add(g.value())
        for g in range(len(self.groups)):
            var old = self.groups[g]
            if old not in self.folded and old not in self.folded_found:
                continue
            var new = ed.names.groups.get(self.bodies[self.heads[g]]).or_else(String())
            if new == "" or new == old or new in before or old in used:
                continue
            if old in self.folded:
                _ = self.folded.pop(old, False)
                self.folded[new] = True
            if old in self.folded_found:
                _ = self.folded_found.pop(old, False)
                self.folded_found[new] = True

    def _is_folded(self, g: Int) -> Bool:
        return self.groups[g] in (self.folded if self.query.strip() == "" else self.folded_found)

    def _match(mut self):
        var part = String(self.query.strip()).lower()
        var all = part.byte_length() == 0
        var whole = List[Bool](capacity=len(self.groups))  # the groups with the text in their own name
        for g in self.groups:
            whole.append(all or part in g.lower())
        var found = List[List[Int]](length=len(self.groups), fill=List[Int]())
        var alone = List[Int]()
        self.hit = List[Bool](length=len(self.bodies), fill=False)
        for i in range(len(self.bodies)):
            var g = self.group[i]
            if (g >= 0 and whole[g]) or all or part in self.names[i].lower():
                self.hit[i] = True
                if g >= 0:
                    found[g].append(i)
                else:
                    alone.append(i)
        self.rows = List[Int](capacity=len(self.bodies) + len(self.groups))
        self.row_of = List[Int](length=len(self.bodies), fill=-1)
        self.hits = List[Int](capacity=len(self.groups))
        for g in range(len(self.groups)):
            self.hits.append(len(found[g]))
            if len(found[g]) == 0:
                continue
            self.rows.append(-1 - g)
            if not self._is_folded(g):
                for i in found[g]:
                    self.row_of[i] = len(self.rows)
                    self.rows.append(i)
        for i in alone:
            self.row_of[i] = len(self.rows)
            self.rows.append(i)

    def search(mut self, text: String):
        """The rows are the bodies with `text` in their name or their group's, in capitals or not; a change goes to the top of the list."""
        if text == self.query:
            return
        self.query = text
        self.folded_found = Dict[String, Bool]()
        self._match()
        self.window.go(0)

    def fold(mut self, h: Int64):
        """Fold the group that body `h` is in, or open it."""
        var i = self._place(h)
        if i < 0 or self.group[i] < 0:
            return
        var g = self.groups[self.group[i]]
        var shut = not self._is_folded(self.group[i])
        if self.query.strip() == "":
            if shut:
                self.folded[g] = True
            else:
                _ = self.folded.pop(g, False)
        elif shut:
            self.folded_found[g] = True
        else:
            _ = self.folded_found.pop(g, False)
        self._match()

    def listed(self, h: Int64) -> List[Int64]:
        """The bodies the list shows for the group of `h`, those under a folded one too: what a tap on the group selects."""
        var out = List[Int64]()
        var at = self._place(h)
        if at >= 0 and self.group[at] >= 0:
            for i in range(len(self.bodies)):
                if self.group[i] == self.group[at] and self.hit[i]:
                    out.append(self.bodies[i])
        return out^

    def _place(self, h: Int64) -> Int:
        """Body `h`'s place in `bodies`, -1 when it is gone, also when its slot has another body now."""
        var slot = Int(h & 0xFFFFFFFF)
        var i = self.place[slot] if 0 <= slot < len(self.place) else -1
        return i if i >= 0 and self.bodies[i] == h else -1

    def find(mut self, h: Int64):
        """Scroll to body `h`, or to its group when that is folded; the list stays where it is when the search hides it."""
        var i = self._place(h)
        if i < 0:
            return
        if self.row_of[i] >= 0:
            self.window.go(self.row_of[i])
        elif self.group[i] >= 0:
            for r in range(len(self.rows)):
                if self.rows[r] == -1 - self.group[i] and self._is_folded(self.group[i]):
                    self.window.go(r)
                    return

    def json(self, ed: Editor) -> String:
        """A group's row has the key `g` and its first body, and stands for those of its bodies that the search leaves: selected when all are, `1/3` when one of three is."""
        var start = self.window.start(len(self.rows))
        var stop = min(start + self.window.rows, len(self.rows))
        var on = List[Bool](length=max(stop - start, 0), fill=False)
        var picked = List[Int](length=len(self.groups), fill=0)  # how many of each group are selected
        for h in ed.selection:  # one pass: it can hold every body
            var i = self._place(h)
            if i < 0:
                continue
            if self.group[i] >= 0 and self.hit[i]:
                picked[self.group[i]] += 1
            if start <= self.row_of[i] < stop:
                on[self.row_of[i] - start] = True
        var out = "{" + self.window.json(len(self.rows)) + ',"rows":['
        for r in range(start, stop):
            out += "," if r > start else ""
            var i = self.rows[r]
            if i < 0:
                var g = -1 - i
                var place = RowPlace.folded if self._is_folded(g) else RowPlace.open
                var count = String(self.hits[g])
                if 0 < picked[g] < self.hits[g]:
                    count = String(picked[g]) + "/" + String(self.hits[g])
                out += _row("g" + String(self.bodies[self.heads[g]]), self.groups[g], String(), count, picked[g] == self.hits[g], place)
                continue
            var h = self.bodies[i]
            var kind = self.kinds[i]
            var icon = String("sphere" if kind == .sphere else ("capsule" if kind == .capsule else "box"))
            var note = ed.materials.uses.get(h).or_else(String())
            if self.group[i] >= 0:
                out += _row(String(h), self.names[i], icon, note, on[r - start], RowPlace.member)
            else:
                out += _row(String(h), self.names[i], icon, note, on[r - start])
        return out + "]}"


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
                var at = entries.get(r.text)
                var note = String("沒有載入")
                var bad = False
                if case .some(i) = at:
                    ref e = ed.shelf.db.entries[i]
                    bad = e.status != STATUS_OK
                    note = String("失敗") if bad else size_text(len(e.artifact))
                self.failed += 1 if bad or not at else 0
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
