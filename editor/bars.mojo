"""The editor's bars as data (#10): the tools at one side, the top row, the strip of shapes at the other side, the panel's
tabs and its close button. `EditorMode.bars` fills them in from what the editor is doing and `page_panel` hands them to the
page, which draws them (editor/web/bars.mjs, docs/editor-web.md). A tap comes back as the line `press <id>`, and
`EditorMode.press` does what the button does.

Places are window pixels, from editor/a2_layout.mojo. An icon is a name in assets/icon/editor_icons.json."""
from editor.a2_layout import EDGE_DP, TOP_FILTER, TOP_FREEZE, A2Layout, Tab
from ui.geom import Rect

comptime ASSET_IMPORT = 5  # the strip's last button


enum BarKind(Equatable, ImplicitlyCopyable, Writable):
    case top
    case tools
    case shapes
    case tabs
    case close
    case handles

    def word(self) -> String:
        """The name the page knows it by."""
        match self:
            case .top:
                return "top"
            case .tools:
                return "tools"
            case .shapes:
                return "shapes"
            case .tabs:
                return "tabs"
            case .close:
                return "close"
            case .handles:
                return "handles"

    def title(self) -> String:
        """What a screen reader calls it."""
        match self:
            case .top:
                return "編輯器"
            case .tools:
                return "工具"
            case .shapes:
                return "形狀"
            case .tabs:
                return "分頁"
            case .close:
                return "面板"
            case .handles:
                return "控制桿"


enum Tone(Equatable, ImplicitlyCopyable, Writable):
    """What sets a button apart from the others of its bar."""

    case plain
    case primary  # 試玩
    case stop  # 停止
    case back  # to the page before
    case warn  # the scene has problems
    case error

    def word(self) -> String:
        match self:
            case .plain:
                return ""
            case .primary:
                return "primary"
            case .stop:
                return "stop"
            case .back:
                return "back"
            case .warn:
                return "warn"
            case .error:
                return "error"


union Press(Equatable, ImplicitlyCopyable):
    """What a button does."""

    case tool(Int)  # RAIL_*
    case page(Int)  # one that a page with buttons of its own puts in the place of the first three tools
    case top(Int)  # TOP_*
    case asset(Int)  # of the strip
    case tab(Tab)
    case close()
    case handle(Int)  # GizmoKind.code


@fieldwise_init
struct BarButton(Copyable, Movable):
    var id: String  # what `press` takes, and what the button does: one that does something else now has another id, so that
    # a finger still on it from before does not do that. No two buttons have the same
    var label: String  # written under the icon; in the top row and on close only a screen reader says it, but for a chip
    var icon: String
    var rect: Rect  # the icon and the name are in the middle of this
    var box: Rect  # what lights up and takes the finger: `rect`, out to the bar's sides and up to the window's edge
    var press: Press
    var tone: Tone
    var on: Optional[Bool]  # chosen or open; none: a button that only does something
    var enabled: Bool
    var chip: Bool  # it tells something, by its name beside the icon


struct Bar(Copyable, Movable):
    var kind: BarKind
    var rect: Rect  # its background; w = 0: none, what is between its buttons is the scene or the panel
    var buttons: List[BarButton]

    def __init__(out self, kind: BarKind, rect: Rect = Rect(0, 0, 0, 0)):
        self.kind = kind
        self.rect = rect
        self.buttons = List[BarButton]()

    def add(mut self, var id: String, var label: String, var icon: String, rect: Rect, box: Rect, press: Press, on: Optional[Bool] = None, enabled: Bool = True, tone: Tone = Tone.plain, chip: Bool = False):
        self.buttons.append(BarButton(id^, label^, icon^, rect, box, press, tone, on, enabled, chip))


def button_box(r: Rect, bar: Rect, lay: A2Layout) -> Rect:
    """The box of a button at `r` in the column `bar`: as wide as the column, and for the first one up to the window's edge.
    One of a row (`bar` is `r` itself) keeps its width."""
    var top = r.y if r.y > lay.safe.y + (EDGE_DP + 1) * lay.k else Float32(0)
    return Rect(bar.x, top, bar.w, r.y + r.h - top)


def rail_label(i: Int) -> String:
    return ["選取", "畫筆", "框選", "復原", "重做", "試玩"][i]


def rail_id(i: Int) -> String:
    """A tool's id, which is its icon's name too."""
    return ["select", "brush", "marquee", "undo", "redo", "play"][i]


def top_label(i: Int) -> String:
    if i == TOP_FILTER:
        return "顯示與鎖定"
    if i == TOP_FREEZE:
        return "暫停"
    return "更多"


def asset_label(i: Int) -> String:
    return ["方塊", "球", "膠囊", "平台", "柱子", "匯入"][i]


def asset_id(i: Int) -> String:
    """A shape's id, which is its icon's name too."""
    return ["box", "sphere", "capsule", "platform", "pillar", "import"][i]


def tab_label(t: Tab) -> String:
    match t:
        case .props:
            return "屬性"
        case .entities:
            return "物件"
        case .assets:
            return "素材"


def tab_id(t: Tab) -> String:
    return ["props", "entities", "assets"][t.code()]


def tab_icon(t: Tab) -> String:
    return ["sliders", "list", "image"][t.code()]


def handle_label(i: Int) -> String:
    return ["移動", "旋轉", "縮放"][i]


def handle_id(i: Int) -> String:
    return ["handle_move", "handle_turn", "handle_size"][i]
