"""The menus the page draws over everything else (editor/web/menu.mjs): a body's, empty space's, the bodies at one place,
更多, and what to do with the values that play changed. `EditorMode.menu` says what is in the one that is open, and a tap on an
item comes back as `press <id>`; an id names what it does, or the body, never a place in the menu."""
from editor.json_out import json_bool, json_rect, json_text
from embed.scene_io import BodyKind
from ui.geom import Rect

comptime MENU_W_DP = Float32(300)
comptime MORE_W_DP = Float32(560)  # 更多: three columns
comptime MORE_H_DP = Float32(316)


struct MenuItem(Copyable, Movable):
    var id: String
    var label: String
    var icon: String  # a name in editor/web/icons.mjs
    var enabled: Bool
    var lit: Bool  # the one that the long press selected

    def __init__(out self, var id: String, var label: String, var icon: String, enabled: Bool = True, lit: Bool = False):
        self.id = id^
        self.label = label^
        self.icon = icon^
        self.enabled = enabled
        self.lit = lit


struct Menu(Copyable, Movable):
    var name: String  # what it is for
    var titled: Bool  # `name` stands over the items
    var groups: List[String]  # the headings of its columns; one that is empty: a single column without
    var items: List[List[MenuItem]]  # for each of them

    def __init__(out self, var name: String, titled: Bool = False):
        self.name = name^
        self.titled = titled
        self.groups = List[String]()
        self.items = List[List[MenuItem]]()

    def group(mut self, var heading: String = String()):
        """What `add` puts in the menu from here on stands under `heading`."""
        self.groups.append(heading^)
        self.items.append(List[MenuItem]())

    def add(mut self, var id: String, var label: String, var icon: String, enabled: Bool = True, lit: Bool = False):
        self.items[len(self.items) - 1].append(MenuItem(id^, label^, icon^, enabled, lit))

    def find(self, id: String) -> Optional[MenuItem]:
        """The item `id`, when it is there and can be tapped."""
        for g in self.items:
            for it in g:
                if it.id == id and it.enabled:
                    return it.copy()
        return None

    def json(self, rect: Rect) -> String:
        var out = String('{"rect":') + json_rect(rect) + String(',"name":') + json_text(self.name) + String(',"titled":') + json_bool(self.titled) + String(',"groups":[')
        for g in range(len(self.groups)):
            out += ("," if g > 0 else "") + String("[") + json_text(self.groups[g]) + ",["
            for i in range(len(self.items[g])):
                ref it = self.items[g][i]
                out += ("," if i > 0 else "") + String("[") + json_text(it.id) + "," + json_text(it.label) + "," + json_text(it.icon)
                out += "," + json_bool(it.enabled) + "," + json_bool(it.lit) + "]"
            out += "]]"
        return out + "]}"


union GroupOffer(Movable):
    """What the menu of a body offers to do with the selected bodies and groups."""

    case none()
    case make()  # a new group of them
    case join(String)  # all of them in this one, where some are
    case part(String)  # the group they are all in is no more


def body_icon(kind: BodyKind) -> String:
    """The icon of a body in the menu, as in 物件."""
    return "sphere" if kind == .sphere else ("capsule" if kind == .capsule else "box")
