"""The editor as a `GameMode` (#10), so the engine's own shell runs it: `build/editor.wasm` is `AppOf[EditorMode, ...]`
(app/main.mojo with `-I editor/shell`, scripts/build_wasm.sh `LUDENS_SHELL_GAME=editor/shell`), drawn by the same
renderer, fed by the same input, in any shell that runs a game.

This module holds the parts every interface of the editor shares; the screens on top of it (the A2 layout, touch,
desktop keys) come in later steps and only call `ed.request(line)`:

- The world is drawn as a game draws its own (`scene`: one box or sphere per body, the selection in orange) from an
  orbit camera (`cam_yaw`, `cam_pitch`, `cam_dist` around `cam_target`).
- Every editor command, `undo`, `redo` and `save` is a console command (`window.game.console("move_body 3 0 2 0")`),
  run through the journal (editor/journal.mojo) like a line the interface asked for. That is how scripts and the
  browser check drive the module before the screens exist.
- While playing, every frame runs `tick 1` (journaled, summed).
- `state()` (`window.game.state()`) carries the world hash, the selection, play and undo state and the journal; the
  journal replayed by `ludens script` on the same scene gives the same hash (scripts/editor_web_check.mjs).
- `save` makes the scene text; `take_export` hands it to the shell as `world.scene`.
- Touch (step 2): the module asks the shells for raw fingers (`touch_input`) and recognizes gestures itself
  (ui/gesture.mojo): one finger dragged turns the orbit camera, two fingers pinch to zoom and move together to pan.
  The last `GESTURE_LOG` gestures are in `state()` as `gestures`, so a check can compare what each shell made of the
  same fingers.
- The A2 screen (step 3, editor/a2_layout.mojo): the module asks to fill the window (`fills_window`) and lays out the
  rail (選取, 畫筆, 框選, 復原, 重做, 試玩), the status chip and the panel (屬性, 物件, 素材) for the
  window's size, pixel density and safe area. A finger that goes down on a control drives the controls (ui/immediate.mojo,
  one `Ui` frame per press or release, so a tap inside one frame still clicks); any other finger drives the camera.
  A tap in the scene selects the nearest body under it (editor/pick.mojo) with `select <h>` and opens the panel on 屬性,
  or clears the selection on empty space; a long press with two or more bodies under it lists them near to far, and a
  row selects that one. In portrait the editor shows only "請轉成橫向". Every edit is still a command line through the
  journal.
- Step 3b: the top row (an eye opens 顯示與鎖定 in the panel: per kind a lock (shown, not picked) and an eye (hidden);
  更多; the status chip; 暫停, while playing), the asset strip at the right edge (方塊, 球, 膠囊, 平台,
  柱子; 匯入 comes with step 6): a tap on an asset takes the brush with it and a tap in the scene places one where the
  finger's ray meets the first pickable body or the ground (`add_box` / `add_sphere` / `add_capsule`), a second tap on
  the asset goes back to select; a long press on a body opens the nearest one's menu (複製, 貼上 as `duplicate_body`, 刪除,
  and 重疊的 N 個 when the ray passes through more: the list near to far), on empty space 貼上 and 放 <asset>; 更多 hides the strip and mirrors the screen for the left
  hand (`A2Layout.mirror`).
- Step 4: 框選 is a tool: a one-finger drag in the scene draws a box and selects every pickable body whose center is
  inside it (`select_many`, split into lines of at most 4096 bytes), and a tap adds a body to the selection or takes it
  out (`select <h> add`, `deselect <h>`); two fingers still zoom and pan. The 屬性 tab shows the selection's fields in
  groups (變換, 剛體, 物理材質), each with - and + (`nudge_body`: every body keeps its own value plus the step) and the
  value, or — when the bodies differ; 靜態 / 動態 is `set_body static`. Every edit is one line and one
  undo step for the whole selection.
- Step 5c, bug reports of a play (editor/report.mojo): 更多 has 匯出 bug 回報 (while playing: the play so far as a
  `.ludensbug` file, through the host's save dialog, `file_requests`) and 開啟 bug 回報 (the host's open dialog; the
  file comes back in `file_result`). A loaded report plays to its end, frozen, with its error frames as red marks on the
  timeline (overlap deeper than 0.1 m; the solver's NaN quarantine, darker) and 下一個錯誤 at the timeline's right end,
  which seeks to the next one, selects its bodies and turns the camera to them. The status chip says 重播; nothing a
  report replays is journaled, and 停止 puts the edited scene back.
- Step 6a, imported assets (ludens-engine #12; editor/shelf.mojo, editor/asset_view.mojo): 匯入 on the strip and in the
  素材 tab opens the host's file picker for the extensions `ludens import` takes; the picked file becomes
  `assets/<name>` and one line, `asset_import <path> <sha256>`, imports it with the same importers and bytes as `ludens
  import`. The 素材 tab lists the scene's assets (meshes, sounds, simulation caches) with size and state, a failed import
  with its reason; a row opens the asset: what `ludens bake` / `ludens preview` print for it, its collision vertices or
  cache points as a top and a front view, for a mesh the collision triangle budget and the active-edge angle (each
  change is `asset_settings`, a re-import like `ludens bake`), 預設 and a bin button (`asset_remove`)."""
from std.collections import Set
from std.math import ceil, sqrt
from editor.a2_layout import (
    BOARD_W_DP, EDGE_DP, PANEL_W_DP, RAIL_BRUSH, RAIL_COUNT, RAIL_MARQUEE, RAIL_PLAY, RAIL_REDO, RAIL_SELECT, RAIL_UNDO, ROW_DP, SHEET_W_DP,
    STRIP_COUNT, TAB_COUNT, TARGET_DP, TOP_COUNT, TOP_FILTER, TOP_FREEZE, TOP_MORE, TOP_STATUS, A2Layout, Tab, Tool, UiHit,
)
from editor.asset_view import AssetView, asset_view, size_text, view_key
from editor.assets import STATUS_OK
from editor.builtin import body_field
from editor.scene_text import SceneField, scene_asset_rows
from editor.shelf import AssetKind, asset_kind, asset_kind_label, check_asset_path, import_extensions
from editor.command import Standard, StandardGraphs
from editor.sheet_edit import (
    dialogue_templates, event_span, is_header, is_machine, is_section, machine_name, machine_states, next_event_id, next_machine_name,
    next_section_name, next_state_name, section_name, section_span, sheet_event_count, sheet_lines, sheet_templates, state_insert_at,
    state_name,
)
from editor.graph_view import NONE_TEXT, board_cells, kind_label, next_node_id, node_title, port_label, param_keys, param_value, source_choices, source_text, type_label
from editor.curve import sample_curve
from editor.graph import Graph, GraphType
from editor.curve_view import (
    AXIS_X, PICK_DP, POINT_DP, PlotView, STEP_COUNT, axis_name, fit_view, nearest, new_point, nudged, page_layout,
    step_metres, to_plot, to_world,
)
from editor.pick import Hit, hits_along
from editor.demo_scene import demo
from editor.shortcuts import EDITOR_ACTIONS, EditorAction, shortcut_table, shortcuts_of, text_key_of
from editor.draft import DRAFT_SUFFIX, Merged, draft_file, draft_payload, lineage_add, lineage_has, merge_scenes, read_draft, read_payload, resolve, text_hash
from editor.scene_apply import apply_scene_text
from editor.scene_file import scene_text_of
from editor.hotspot import heat_report
from editor.journal import Journal, MAX_MESSAGES
from editor.report import REPORT_SUFFIX, make_report, replay_load
from editor.materials import MAX_LAYER, MAX_MATERIALS, kind_name, next_kind
from editor.state import Editor, KeptValue, MarkKind
from editor.table_edit import TableView, apply_overrides, table_order, table_view
from editor.table_sim import LootSim, SIM_CAP, loot_sequence, loot_sim_start
from editor.checks import (
    IssueTarget, Severity, SceneIssue, error_count, group_issues,
    scene_issues, table_reason, table_views,
)
from game.table import FieldKind, real_text
from embed.scene_io import BODY_CAPSULE, BODY_SPHERE, body_record
from game.console import CommandSpec, ConsoleLine
from std.time import perf_counter_ns
from game.camera_view import View
from game.draw_item import DrawItem
from game.files import FILE_CANCELLED, FILE_OK, FILE_OPEN, FILE_SAVE, FileRequest, FileResult
from game.game_input import GameInput
from game.mode import GameMode
from game.text import TextWant
from geometry.trig import cos, sin
from geometry.vec import Real, Vec3
from procedural.camera_math import CameraPose, look_rotation
from ui.draw import Color, DrawList
from ui.geom import Rect
from ui.gesture import GestureEvent, GestureKind, GestureRecognizer, TouchPhase
from editor.icons import DISC, editor_atlas, icon_id, line_image
from editor.line_fields import LineFieldKind, LineField, line_fields, next_op, with_field
from editor.sheet_words import dialogue_words, event_actions, event_conditions, event_name, event_rows, go_when, line_icon, line_kind, line_words, op_text, template_name
from editor.icon_lines import (
    IC_ADD, IC_BOX, IC_BRUSH, IC_BUG, IC_CAPSULE, IC_CHECK, IC_CHEVLEFT, IC_CHEVRIGHT, IC_CLOCK, IC_CLOSE, IC_COMMENT, IC_CURVE,
    IC_DELETE, IC_DICE, IC_DUP, IC_EVENT, IC_EYE, IC_EYEOFF, IC_GRAPH, IC_HELP, IC_IMAGE, IC_IMPORT, IC_LINK, IC_LIST, IC_LOCK,
    IC_MARQUEE, IC_MINUS, IC_MORE, IC_OPEN, IC_PASTE, IC_PAUSE, IC_PILLAR, IC_PIN, IC_PLATFORM, IC_PLAY, IC_REDO, IC_SAVE, IC_SEARCH, IC_SELECT, IC_SLIDERS,
    IC_SPHERE, IC_STOP, IC_SWAP, IC_TABLE, IC_THROUGH, IC_UNDO, IC_WARN, IC_EXPORT, IC_TYPE, IC_UNLOCK,
)
from editor.skin import (
    AMBER, BG, BLUE, GREEN, GLASS, INK, LINE2, MUTED, PRIMARY, RED, STOP, SURF, SURF2, SURF3, Skin, TEXT_BODY, TEXT_SMALL, TEXT_TITLE, TEXT_VALUE, axis_ink, bar_look, button_look, card_look, item_look,
    BUTTON_GAP_DP, CORNER_DP, GRID_DP, cell_look, editor_theme, plain_look, row_look, segment_look, tool_look,
)
from game.sprite_atlas import SpriteAtlas
from ui.immediate import EditKey, Look, TextAlign, Ui
from ui.sdf_font import FontMetrics
from ui.scroll import ScrollState
from ui.scale import UiEnv

comptime NO_VALUE = "—"  # where a number would stand: the selection's values differ, or it has none
comptime STATIC_COLOR = Vec3(0.42, 0.44, 0.48, 0.0)
comptime BODY_COLOR = Vec3(0.30, 0.55, 0.85, 0.0)
comptime SELECTED_COLOR = Vec3(0.55, 0.75, 1.0, 0.0)  # mixed into a selected body's colour, SELECTED_MIX of it
comptime SELECTED_MIX = Real(0.22)  # its own colour stays readable; the white frame says it is selected
comptime SELECTED_MIX_MANY = Real(0.35)  # above FRAMES_MOST bodies, which have no frames
comptime FRAMES_MOST = 6  # up to this many selected bodies get a frame each, more get a dot each
comptime MAX_ARGS = 64  # the most arguments a console line may carry (a graph node's settings)
comptime GESTURE_LOG = 256  # gestures kept for `state()`
comptime TURN_PER_PX = 0.008  # radians of orbit per pixel of one-finger drag
comptime PAN_PER_PX = 0.0015  # world units per pixel of two-finger movement, per unit of camera distance
comptime PITCH_LIMIT = 1.45
comptime DIST_MIN = 1.0
comptime DIST_MAX = 400.0
comptime TEXT_DP = TEXT_BODY  # the controls' text size, dp, before the player's text scale
comptime PANEL_COLOR = SURF
comptime RAIL_COLOR = BG
comptime HEAD_DP = Float32(32)  # a group's heading (`_group`)
comptime FOOT_GAP_DP = Float32(8)  # between the line over a page's bottom row and its buttons
comptime TOAST_FRAMES = 210  # how long the newest message shows over the scene
comptime ASSET_IMPORT = 5  # the strip's last button
comptime SIM_SEED = 1  # the simulation's seed: the same table gives the same numbers on every device
comptime SIM_FRAME_DRAWS = 100000  # draws per frame (about 9 ms native with asserts): a long simulation runs over frames instead of stopping the page
comptime FLASH_FRAMES = 30  # how long the transition a machine took stays marked (step 12b, T30)
comptime BREAK_COLOR = Color(0.85, 0.3, 0.25, 1.0)  # a line with a breakpoint (step 12c)
comptime EVENT_LINE_DP = Float32(20)  # a condition or an action on an event's card
comptime EVENT_LINES = 5  # lines on a card before it says how many more
comptime GAP = "\x01"  # a space inside a body's name while the words of its line are still to be told apart (`_named`)
comptime NOW_FILL = Color(0.13, 0.25, 0.17, 1.0)  # what is running: the state now, its machine in the list
comptime LIT_FILL = Color(0.30, 0.23, 0.09, 1.0)  # the transition that was just taken

# step 7: the autosave waits for a pause in the edits (frames of 1/60 s), but at most this long while they go on
comptime AUTOSAVE_IDLE = 30
comptime AUTOSAVE_MAX = 600
comptime AUTOSAVE_BYTES = 4 * 1024 * 1024 - 64  # the save store's limit for one payload (platform/save_store.mojo DEFAULT_MAX_PAYLOAD)
comptime FILTER_COUNT = 5  # 靜態, 動態, 方塊, 球, 膠囊
comptime MENU_W_DP = Float32(300)
comptime MORE_W_DP = Float32(560)  # 更多: three columns
comptime MORE_H_DP = Float32(316)
comptime NEXT_W_DP = Float32(150)  # 下一個錯誤 at the timeline's right end, while a report plays
comptime LINE_MAX = 4000  # bytes of one select_many line (the journal takes 4096)
comptime FIELD_COUNT = 10


enum Visibility(Equatable, ImplicitlyCopyable, Writable):
    """What the filter does with a class of bodies."""

    case pick
    case lock  # shown, not picked
    case hide  # neither

    def code(self) -> Int:
        """The number `state()` prints (scripts/editor_web_check.mjs reads it)."""
        match self:
            case .pick:
                return 0
            case .lock:
                return 1
            case .hide:
                return 2


enum LineDoc(Equatable, ImplicitlyCopyable, Writable):
    """Which text the page of lines edits."""

    case sheet  # the page edits the event sheet (`sheet_*` commands)
    case dialogue  # the page edits the dialogue (`dialogue_*` commands)

    def code(self) -> Int:
        """The number `state()` prints (scripts/editor_web_check.mjs reads it)."""
        match self:
            case .sheet:
                return 0
            case .dialogue:
                return 1


enum SheetMode(Equatable, ImplicitlyCopyable, Writable):
    """The view of the event sheet page."""

    case list  # the event sheet page: every event, one row each
    case event  # one event: its lines, each a text field
    case add  # which condition or action line to add
    case pick  # a new transition of a state machine: pick its from state, then its to state (T30)

    def code(self) -> Int:
        """The number `state()` prints (scripts/editor_web_check.mjs reads it)."""
        match self:
            case .list:
                return 0
            case .event:
                return 1
            case .add:
                return 2
            case .pick:
                return 3


enum GraphMode(Equatable, ImplicitlyCopyable, Writable):
    """The view of the node graph page."""

    case list  # the node graph page: every node, one row each
    case node  # one node: its inputs and parameters
    case kind  # which kind of node to add
    case source  # which output feeds the input being wired
    case types  # which graph type the graph is

    def code(self) -> Int:
        """The number `state()` prints (scripts/editor_web_check.mjs reads it)."""
        match self:
            case .list:
                return 0
            case .node:
                return 1
            case .kind:
                return 2
            case .source:
                return 3
            case .types:
                return 4


enum TableMode(Equatable, ImplicitlyCopyable, Writable):
    """The view of the 資料表 page."""

    case list  # the 資料表 page: the open tables
    case grid  # one table: search, sort, a column pair at a time
    case cell  # one cell: its value, kind and range, its error
    case sim  # a cell's column as drop weights: how many kills the cell's entry takes (step 14b, T37)
    case seq  # one simulated run, drop by drop

    def code(self) -> Int:
        """The number `state()` prints (scripts/editor_web_check.mjs reads it)."""
        match self:
            case .list:
                return 0
            case .grid:
                return 1
            case .cell:
                return 2
            case .sim:
                return 3
            case .seq:
                return 4


enum Page(Equatable, ImplicitlyCopyable, Writable):
    """What the panel shows: its tabs or one page."""

    case tabs  # the panel shows its tabs (屬性, 物件, 素材, ...); every other page replaces them
    case filter  # the filter
    case heat  # the hotspots
    case merge  # the conflicts of a draft being merged (step 7)
    case help  # 說明: touch, desktop shortcuts, which devices run the editor (step 9)
    case curve  # the curve page (step 10a, editor/curve_view.mojo)
    case graph  # the node graph page (step 10b, editor/graph_view.mojo)
    case sheet  # the page of lines: event sheet or dialogue (step 10c, editor/sheet_edit.mojo)
    case table  # 資料表: the data tables (step 14a, editor/table_edit.mojo)
    case check  # 問題: the scene's problems (step 14c, editor/checks.mojo), from the status chip

    def code(self) -> Int:
        """A number for the page, part of the key that tells one view from another."""
        match self:
            case .tabs:
                return 0
            case .filter:
                return 1
            case .heat:
                return 2
            case .merge:
                return 3
            case .help:
                return 4
            case .curve:
                return 5
            case .graph:
                return 6
            case .sheet:
                return 7
            case .table:
                return 8
            case .check:
                return 9


enum Popup(Equatable, ImplicitlyCopyable, Writable):
    """The menu open over the scene."""

    case closed
    case hits  # the bodies under a long press
    case body  # a body's menu
    case space  # empty space's menu
    case more  # 更多
    case keep  # after stop: keep the values play changed, or not

    def code(self) -> Int:
        """The number `state()` prints (scripts/editor_web_check.mjs reads it)."""
        match self:
            case .closed:
                return 0
            case .hits:
                return 1
            case .body:
                return 2
            case .space:
                return 3
            case .more:
                return 4
            case .keep:
                return 5


def field_key(i: Int) -> String:
    """The 屬性 tab's fields in their groups' order (editor.builtin `body_field` names)."""
    if i == 0:
        return "x"
    if i == 1:
        return "y"
    if i == 2:
        return "z"
    if i == 3:
        return "static"
    if i == 4:
        return "mass"
    if i == 5:
        return "friction"
    if i == 6:
        return "restitution"
    if i == 7:
        return "gravity_scale"
    if i == 8:
        return "lin_damping"
    return "ang_damping"


def field_label(i: Int) -> String:
    if i == 0:
        return "x"
    if i == 1:
        return "y"
    if i == 2:
        return "z"
    if i == 3:
        return "種類"
    if i == 4:
        return "質量"
    if i == 5:
        return "摩擦"
    if i == 6:
        return "彈性"
    if i == 7:
        return "重力倍率"
    if i == 8:
        return "線性阻尼"
    return "角阻尼"


def material_label(i: Int) -> String:
    """The values of a draw material, in the order of ADJ_RED .. ADJ_LAYER."""
    return ["紅", "綠", "藍", "粗糙度", "金屬度", "貼圖層"][i]


def material_kind_label(kind: Int) -> String:
    return "PBR" if kind_name(kind) == "pbr" else kind_name(kind)


def field_group(i: Int) -> String:
    """The group a field starts, or "" (its group continues)."""
    if i == 0:
        return "變換"
    if i == 3:
        return "剛體"
    if i == 5:
        return "物理材質"
    return String()


def field_low(i: Int) -> Float64:
    """The smallest value a field takes (-1e30: none); mass must stay above it."""
    if i >= 4 and i != 7:
        return 0.0
    return -1e30


def field_high(i: Int) -> Float64:
    return 1.0 if i == 6 else 1e30


@fieldwise_init
struct PointerSample(Copyable, ImplicitlyCopyable, Movable):
    """One state of the finger that drives the controls: a `Ui` frame is built for each (editor_mode `_controls`)."""
    var x: Float32
    var y: Float32
    var down: Bool
    var cancel: Bool


def rail_label(i: Int) -> String:
    if i == RAIL_SELECT:
        return "選取"
    if i == RAIL_BRUSH:
        return "畫筆"
    if i == RAIL_MARQUEE:
        return "框選"
    if i == RAIL_UNDO:
        return "復原"
    if i == RAIL_REDO:
        return "重做"
    return "試玩"


def rail_icon(i: Int) -> Int:
    return [IC_SELECT, IC_BRUSH, IC_MARQUEE, IC_UNDO, IC_REDO, IC_PLAY][i]


def tab_icon(i: Int) -> Int:
    return [IC_SLIDERS, IC_LIST, IC_IMAGE][i]


def top_icon(i: Int) -> Int:
    return IC_EYE if i == TOP_FILTER else (IC_PAUSE if i == TOP_FREEZE else IC_MORE)


def asset_icon(i: Int) -> Int:
    return [IC_BOX, IC_SPHERE, IC_CAPSULE, IC_PLATFORM, IC_PILLAR, IC_IMPORT][i]


def body_icon(kind: Int) -> Int:
    return IC_SPHERE if kind == BODY_SPHERE else (IC_CAPSULE if kind == BODY_CAPSULE else IC_BOX)


def _is_number(t: String) -> Bool:
    try:
        _ = Float64(t)
        return t.byte_length() > 0
    except:
        return False


def notice_icon(text: String) -> Int:
    """A refusal reads 「what：why」 and a tap that needs something first 「先 …」; any other notice is about something done."""
    return IC_WARN if "：" in text or ": " in text or text.startswith("先") else IC_CHECK


def menu_icon(label: String) -> Int:
    """The icon of a menu row, by its label."""
    var names = ["複製", "貼上", "刪除", "從這裡試玩", "捨棄", "匯出草稿", "合併草稿", "說明", "路徑", "節點圖", "事件表", "對話", "資料表",
                 "匯出 bug 回報", "開啟 bug 回報", "隱藏形狀列", "顯示形狀列", "工具列放右邊", "工具列放左邊"]
    var icons = [IC_DUP, IC_PASTE, IC_DELETE, IC_PLAY, IC_CLOSE, IC_EXPORT, IC_IMPORT, IC_HELP, IC_CURVE, IC_GRAPH, IC_EVENT, IC_COMMENT, IC_TABLE,
                 IC_BUG, IC_OPEN, IC_EYEOFF, IC_EYE, IC_SWAP, IC_SWAP]
    for i in range(len(names)):
        if names[i] == label:
            return icons[i]
    if label.startswith("同位置"):
        return IC_THROUGH
    if label.startswith("保留"):
        return IC_CHECK
    return IC_ADD


def asset_label(i: Int) -> String:
    if i == 0:
        return "方塊"
    if i == 1:
        return "球"
    if i == 2:
        return "膠囊"
    if i == 3:
        return "平台"
    if i == 4:
        return "柱子"
    return "匯入"


def asset_half_height(i: Int) -> Float64:
    """How far the asset's center sits above the point it is placed on."""
    if i == 2:
        return 0.9  # radius 0.4 + half length 0.5
    if i == 3:
        return 0.25
    if i == 4:
        return 2.0
    return 0.5


def asset_line(i: Int, x: Float64, y: Float64, z: Float64) -> String:
    """The command that places asset `i` with its center at (x, y, z): until step 6 the strip's assets are these five
    shapes (dynamic 方塊 / 球 / 膠囊 of mass 1, static 平台 and 柱子)."""
    var at = _fixed(x) + " " + _fixed(y) + " " + _fixed(z)
    if i == 1:
        return "add_sphere " + at + " 0.5 1"
    if i == 2:
        return "add_capsule " + at + " 0.4 0.5 1"
    if i == 3:
        return "add_box " + at + " 2 0.25 2 0"
    if i == 4:
        return "add_box " + at + " 0.5 2 0.5 0"
    return "add_box " + at + " 0.5 0.5 0.5 1"


def top_label(i: Int) -> String:
    if i == TOP_FILTER:
        return "顯示與鎖定"
    if i == TOP_FREEZE:
        return "暫停"
    return "更多"


def filter_label(i: Int) -> String:
    if i == 0:
        return "靜態"
    if i == 1:
        return "動態"
    if i == 2:
        return "方塊"
    if i == 3:
        return "球"
    return "膠囊"


def vis_label(v: Visibility) -> String:
    if v == Visibility.lock:
        return "鎖住"
    if v == Visibility.hide:
        return "隱藏"
    return "可選"


def tab_label(t: Tab) -> String:
    match t:
        case .props:
            return "屬性"
        case .entities:
            return "物件"
        case .assets:
            return "素材"


def _lmesh_u32(b: List[UInt8], o: Int) -> Int:
    if o + 4 > len(b):
        return 0
    return Int(b[o]) | (Int(b[o + 1]) << 8) | (Int(b[o + 2]) << 16) | (Int(b[o + 3]) << 24)


def _setting_int(settings: String, key: String, default: Int) -> Int:
    """A whole-number setting from `key = value` lines (the ones the 素材 page itself writes), or `default`."""
    for l in settings.split("\n"):
        var eq = l.find("=").or_else(-1)
        if eq > 0 and String(l[byte=:eq].strip()) == key:
            try:
                return Int(Float64(String(l[byte = eq + 1 :].strip())))
            except:
                return default
    return default


def _settings_line(path: String, settings: String, tris: Int, angle: Int) -> String:
    """`asset_settings` for a mesh: the collision triangle budget (-1: none) and the active-edge angle (5: the default);
    other keys of `settings` (weld_tol, simplify_error, set from a script) are kept."""
    var out = "asset_settings " + path
    for l in settings.split("\n"):
        var eq = l.find("=").or_else(-1)
        if eq <= 0:
            continue
        var key = String(l[byte=:eq].strip())
        if key != "simplify_tris" and key != "active_angle_deg":
            out += " " + key + "=" + String(l[byte = eq + 1 :].strip())
    if tris > 0:
        out += " simplify_tris=" + String(tris)
    if angle != 5:
        out += " active_angle_deg=" + String(angle)
    return out^


def body_name(kind: Int, h: Int64) -> String:
    """The name a list shows for a body until entities have names (step 4): its kind and its slot (the handle's low 32
    bits; the high ones only count how often the slot was reused)."""
    var slot = String(h & 0xFFFFFFFF)
    if kind == BODY_SPHERE:
        return "球 " + slot
    if kind == BODY_CAPSULE:
        return "膠囊 " + slot
    return "方塊 " + slot


def _refusal(name: String, what: String, why: String) -> String:
    """The notice for a picked file that was not taken: another kind of file or a damaged one, else what its reader said."""
    for t in ["too short", "checksum", "magic", "truncated", "not a ludens draft", "not a readable draft"]:
        if t in why:
            return name + "：不是有效的" + what
    return name + "：" + why


def _gesture_name(kind: GestureKind) -> String:
    if kind == GestureKind.tap:
        return "tap"
    if kind == GestureKind.long_press:
        return "long_press"
    if kind == GestureKind.drag_start:
        return "drag_start"
    if kind == GestureKind.drag:
        return "drag"
    if kind == GestureKind.drag_end:
        return "drag_end"
    if kind == GestureKind.pinch_start:
        return "pinch_start"
    if kind == GestureKind.pinch:
        return "pinch"
    if kind == GestureKind.pinch_end:
        return "pinch_end"
    if kind == GestureKind.double_tap:
        return "double_tap"
    return "?"


def _round2(v: Float64) -> Float64:
    """`v` rounded to two decimals, so repeated 0.1 steps do not pile up float noise (0.30000000000000004)."""
    return Float64(Int(v * 100.0 + (0.5 if v >= 0 else -0.5))) / 100.0


def _entry_name(view: TableView, e: Int) -> String:
    """What a list calls entry `e`: its text field `name` when the table has one, else its id."""
    for f in range(len(view.schema.fields)):
        if view.schema.fields[f].name == "name":
            var t = String(view.cells[e * len(view.schema.fields) + f].text.strip("\""))
            if t.byte_length() > 0 and t != "none":
                return t^
    return view.ids[e]


def _port_y(at: Int, count: Int) -> Float32:
    """Where input `at` of `count` sits on a node card, dp from its top: under the card's title (74 dp high)."""
    return 47.0 if count == 1 else 36.0 + 34.0 * (Float32(at) + 0.5) / Float32(count)


def _fixed(v: Float64) -> String:
    """`v` with two decimals (the panel's numbers)."""
    var n = Int(abs(v) * 100.0 + 0.5)
    var out = ("-" if v < 0 and n > 0 else "") + String(n // 100) + "."
    var f = n % 100
    return out + ("0" if f < 10 else "") + String(f)


def _turned(v: Vec3, x: Float64, y: Float64, z: Float64, w: Float64) -> Vec3:
    """`v` turned by the unit quaternion (x, y, z, w)."""
    var vx = Float64(v[0])
    var vy = Float64(v[1])
    var vz = Float64(v[2])
    var tx = 2 * (y * vz - z * vy)
    var ty = 2 * (z * vx - x * vz)
    var tz = 2 * (x * vy - y * vx)
    return Vec3(Real(vx + w * tx + y * tz - z * ty), Real(vy + w * ty + z * tx - x * tz), Real(vz + w * tz + x * ty - y * tx), 0.0)


def _unquoted(text: String) -> String:
    """A quoted string of a table without its quotes, for showing."""
    if text.byte_length() >= 2 and text.startswith('"') and text.endswith('"'):
        return String(text[byte = 1 : text.byte_length() - 1])
    return text


def _shown(v: Float64) -> Float32:
    """A linear colour channel as the screen shows it (gamma 2.2), for a swatch among the controls' colours."""
    return Float32(max(v, 0.0) ** (1.0 / 2.2))


# the 材質 group's buttons, in `mat_rects` and `state().ui.rects.material` (step 6b)
comptime MAT_PREV = 0  # the previous material (none first)
comptime MAT_NEXT = 1
comptime MAT_NEW = 2  # a new pbr material for the selection
comptime MAT_KIND = 3  # color -> uv -> triplanar -> pbr
comptime MAT_COLOR_MINUS = 4  # r-, r+, g-, g+, b-, b+ at 4..9
comptime MAT_ROUGH_MINUS = 10
comptime MAT_METAL_MINUS = 12
comptime MAT_LAYER_MINUS = 14
comptime MAT_DELETE = 16
comptime MAT_BUTTONS = 17
comptime ADJ_RED = 10  # after the ten fields: the material's red, green, blue,
comptime ADJ_ROUGH = 13
comptime ADJ_METAL = 14
comptime ADJ_LAYER = 15
comptime ADJ_COUNT = 16


def _rect(r: Rect) -> String:
    return "[" + String(r.x) + "," + String(r.y) + "," + String(r.w) + "," + String(r.h) + "]"


def _rects(rs: List[Rect]) -> String:
    var out = String("[")
    for i in range(len(rs)):
        out += ("," if i > 0 else "") + _rect(rs[i])
    return out + "]"


def json_number(x: Float64) -> String:
    """A number as JSON has it: no NaN and no infinity there, so both are null."""
    return String(x) if x - x == 0 else String("null")


def _json(s: String) -> String:
    """`s` as a JSON string. Byte by byte, so text that is not ASCII (the controls' Chinese labels) passes unchanged."""
    var out = List[UInt8]()
    out.append(34)
    for b in s.as_bytes():
        if b == 34 or b == 92:  # " and \
            out.append(92)
            out.append(b)
        elif b == 10:
            out.append(92)
            out.append(110)
        elif b < 32:
            out.append(32)
        else:
            out.append(b)
    out.append(34)
    return String(StringSpan(unsafe_from_utf8=Span(out)))


comptime HEAT_FRAMES = 30  # the hotspot times are the mean of this many frames
comptime SEG_LINES = 0  # the command lines the controls asked for
comptime SEG_PHYSICS = 1  # the play frame (`tick 1`)
comptime SEG_SCENE = 2  # the scene's draw list
comptime SEG_UI = 3  # the controls
comptime SEG_COUNT = 4


def seg_label(i: Int) -> String:
    if i == SEG_LINES:
        return "指令"
    if i == SEG_PHYSICS:
        return "物理"
    if i == SEG_SCENE:
        return "繪製"
    return "介面"



def _pct(x: Float64) -> String:
    """A share as a percentage with one decimal (0.0275 -> `2.8 %`)."""
    return real_text(Float64(Int(x * 1000 + 0.5)) / 10) + " %"


def _fnv(v: List[Int]) -> UInt64:
    """FNV-1a over a run's drops: the Chrome check compares it with the native number in tests/editor_table_sim.mojo."""
    var h = UInt64(14695981039346656037)
    for x in v:
        h = (h ^ UInt64(x)) * 1099511628211
    return h


@fieldwise_init
struct RailItem(Copyable, ImplicitlyCopyable, Movable):
    """One button of the rail while a page of its own is open."""
    var label: String
    var icon: Int
    var enabled: Bool


def _kills_text(n: Int) -> String:
    return ("超過 " + String(SIM_CAP)) if n > SIM_CAP else String(n) + " 次"

struct EditorMode(GameMode):
    var ed: Editor
    var journal: Journal
    var cam_yaw: Float64
    var cam_pitch: Float64
    var cam_dist: Float64
    var cam_target: Vec3
    var aspect: Float64
    var gestures: GestureRecognizer
    var gesture_log: List[String]
    var gesture_total: Int
    var pinch_dist: Float64  # cam_dist when the pinch started
    var env: UiEnv
    var ui: Ui
    var skin: Skin  # this frame's scale for the controls' looks (editor/skin.mojo)
    var toast: String  # the newest message, over the scene for TOAST_FRAMES frames
    var toast_left: Int
    var toast_seen: Int  # what the message log ended with (its hash) when the toast was last set
    var layout: A2Layout
    var view_w: Float32  # the window, pixels (from the last frame's input)
    var view_h: Float32
    var panel_open: Bool
    var tab: Tab
    var tool: Tool
    var ui_finger: Int  # the finger driving the controls, -1 = none
    var mouse_seen: Bool  # a mouse has moved or pressed on this page
    var ui_x: Float32
    var ui_y: Float32
    var popup: Rect  # the hit list, w = 0: closed
    var popup_hits: List[Hit]
    var list_scroll: ScrollState  # the entity list
    var help_scroll: ScrollState
    var pop: Popup  # what `popup` holds
    var menu_rects: List[Rect]  # the open menu's items as last drawn, and their labels
    var menu_labels: List[String]
    var menu_body: Int64  # Popup.body: the body
    var menu_x: Float32  # where the long press was (paste and place go there)
    var menu_y: Float32
    var clipboard: Int64  # the body 複製 took, -1 none
    var asset: Int  # the strip's asset the brush places
    var strip_hidden: Bool
    var mirror: Bool  # left-hand mode
    var frozen: Bool  # play paused (暫停)
    var page: Page  # what the panel shows: its tabs or one page; one at a time
    var filter: List[Visibility]  # FILTER_COUNT of them
    var box_on: Bool  # a box selection is being drawn (框選)
    var box_x0: Float32
    var box_y0: Float32
    var box_x1: Float32
    var box_y1: Float32
    var nudge_step: Float64  # the step of x, y, z and mass (1, 0.5 or 0.1); the material fields step by 0.05
    var props_scroll: ScrollState
    var adjust: Int  # which value the - and + of the bar change (ADJ_*): a field's index, or a material value
    var fine_step: Float64  # the step of friction, elasticity, damping, colour, roughness (0.1, 0.05 or 0.01)
    var asset_adjust: Int  # an asset's page: 0 the triangle budget, 1 the active edge angle
    var step_rects: List[Rect]  # the three 步距 buttons as last drawn (window pixels)
    var field_rects: List[Rect]  # per field two: the bar's − and + when it is the chosen field (種類: 靜態 and 動態), else empty
    var pin_rects: List[Rect]  # per value (ADJ_*): its cell; a tap chooses it, and pins it while playing (not mass)
    var drawn: DrawList  # the controls as the last `Ui` frame drew them
    var clicks: List[String]  # what the controls did, for state() (the last GESTURE_LOG)
    var page_panel_on: Bool  # the page draws the 屬性 tab's content (page_panel)
    var pinned: List[Bool]  # FIELD_COUNT: fields pinned in 屬性 (the ones - and + change while playing)
    var scrubbing: Bool  # a finger (or the mouse) holds the timeline: no `tick` while it does
    var scrub_key: Int  # the drag key of the current scrub: its `seek` lines are one journal line
    var mouse_was_down: Bool
    var was_playing: Bool  # playing at the end of the last frame (play start and stop are seen as they happen)
    var view_saved: Bool  # the camera and selection from before play are kept (restored on stop)
    var saved_yaw: Float64
    var saved_pitch: Float64
    var saved_dist: Float64
    var saved_target: Vec3
    var saved_sel: List[Int64]
    var seg_ms: List[Float64]  # HEAT_FRAMES x SEG_COUNT, ms of each segment in the last frames (measured, display only)
    var seg_at: Int  # the ring's next frame
    var seg_frames: Int  # frames in the ring (up to HEAT_FRAMES)
    var phys_ms: List[Float64]  # HEAT_FRAMES: ms of the last play frames that ran (frozen frames do not count)
    var phys_at: Int
    var phys_frames: Int
    var heat_rects: List[Rect]  # the hotspot groups' rows as last drawn
    var check_issues: List[SceneIssue]  # the scene's problems (editor/checks.mojo), redone when the scene changed
    var check_key: String
    var check_ms: Float64  # what the last run of the checks took
    var check_rows: List[Rect]  # the 問題 page's rows as last drawn
    var check_buttons: List[Rect]  # its fix buttons and 效能, as last drawn
    var check_scroll: ScrollState
    var heat_groups: Int  # groups the hotspots last showed (rows may be fewer)
    var file_out: List[FileRequest]  # dialogs to ask the host for (file_requests hands them over)
    var file_id: Int  # the last request's id
    var open_id: Int  # the 開啟 bug 回報 request waiting for its file, -1 none
    var mark_at: Int  # the error mark 下一個錯誤 went to last, -1 none
    var focus_pending: Bool  # turn the camera to the selection once the frame's lines ran (after 下一個錯誤)
    var next_rect: Rect  # 下一個錯誤 as last drawn
    var import_id: Int  # the 匯入 request waiting for its file, -1 none
    var asset_open: String  # the 素材 tab shows this asset's page (its path); empty: the list
    var asset_top: Int  # the asset list's first visible row
    var asset_scroll: ScrollState
    var aview: AssetView  # the open asset's lines and dots, made when its artifact or settings change
    var asset_rects: List[Rect]  # the list's rows as last drawn
    var asset_buttons: List[Rect]  # 匯入 (list) or 返回, 移除, 預設 and the settings' - and + (page), as last drawn
    var mat_rects: List[Rect]  # the 材質 group's MAT_BUTTONS buttons (MAT_PREV ... MAT_DELETE), zero when not drawn
    var curve_sel: Int  # the chosen control point, -1 none
    var curve_drag: Int  # the point a finger is dragging, -1 none
    var curve_drag_key: Int  # names the drag so two drags of one point are two undo steps
    var curve_axis: Int  # the axis - and + move along (AXIS_X ...)
    var curve_step: Int  # index into the nudge sizes
    var curve_view: PlotView  # fixed while a finger drags, so the plot does not slide under it
    var graph_mode: GraphMode
    var graph_sel: Int  # the node the page is on (GraphMode.node, GraphMode.source), -1 none
    var graph_port: String  # the input being wired (GraphMode.source)
    var graph_scroll: ScrollState
    var graph_rows: List[Rect]  # the rows as last drawn (some may be scrolled out of view)
    var graph_buttons: List[Rect]  # the bottom buttons and a row's - and + as last drawn
    var sheet_mode: SheetMode
    var sheet_doc: LineDoc  # which text the page edits: LineDoc.sheet (事件表) or LineDoc.dialogue (對話)
    var sheet_add: Int  # what SheetMode.add lists: 0 conditions / lines, 1 actions / choices, 2 steps (dialogue), 3 a `go` line's condition
    var view_key: Int  # page and sub-page drawn last frame (`_panel`): a change drops the stale focus
    var state_now_row: Int  # while playing, the sheet line marked as the state a machine is in (-1 = none this frame)
    var state_flash_row: Int  # and the `go` line marked as the transition it just took
    var break_seen: Int  # Editor.break_hits when play last froze on a breakpoint
    var break_rows: List[Int]  # the sheet lines drawn with a breakpoint mark this frame
    var break_buttons: List[Rect]  # the 停 buttons of this frame, in row order
    var watch_text: String  # the strip above the timeline: watched variables and the latest stop
    var go_from: String  # SheetMode.pick and the `go` SheetMode.add: the chosen from state ("" while picking it) and to state
    var go_to: String
    var sheet_at: Int  # the header line of the event the page is on (SheetMode.event, SheetMode.add)
    var sheet_scroll: ScrollState
    var sheet_rows: List[Rect]
    var sheet_buttons: List[Rect]
    var filter_rects: List[Rect]  # 鎖住 and 隱藏 of each kind, as last drawn
    var graph_param: String  # the node's number that - and + change
    var ent_query: String  # what 物件 lists: a part of the name or number
    var ent_find: Bool  # 物件 was just opened: scroll to the selected body
    var sheet_field: Int  # the part of the open line that is a text field (editor/line_fields.mojo), -1 none
    var field_cells: List[Rect]  # the open line's parts as last drawn, then its buttons in `line_buttons`: 中斷點 (a transition), 刪除
    var line_buttons: List[Rect]
    var sheet_edit: Int  # the line shown as a text field, -1 none: a tap on a line opens it
    var sheet_focus: Bool  # the field was just opened: it takes the keyboard
    var sheet_sel: Int  # SheetMode.event of a machine: the state last tapped (its 刪除 row), -1 none
    var rail_hit: Int  # on a page whose rail has its own buttons: the one tapped in this frame, -1 none
    var sheet_since: Int  # len(ed.messages) when the page last asked for an edit: a newer `sheet_` message says it was refused
    var table_mode: TableMode
    var table_sel: Int  # the table (index in ed.tables) TableMode.grid and TableMode.cell show
    var table_query: String  # the search text (view state: not a command)
    var table_bad_only: Bool  # 問題 N: only the entries with a cell `ludens check` refuses
    var table_sort: Int  # the field the rows are sorted by, -1 the file's order
    var table_desc: Bool
    var table_col: Int  # the first of the two value columns shown
    var table_entry: String  # TableMode.cell: the cell
    var table_field: Int
    var table_scroll: ScrollState
    var table_rows: List[Rect]  # the cells (TableMode.grid) or the tables (TableMode.list) as last drawn
    var table_buttons: List[Rect]  # the column heads, then the bottom buttons (TableMode.grid); the value buttons, then the bottom ones (TableMode.cell)
    var table_since: Int  # len(ed.messages) when the page last asked: a newer `table_` message says why it was refused
    var table_view: TableView  # the parse of the table the page shows, for `table_view_key`
    var table_view_key: String
    var table_view_error: String  # the table's files are not loaded, or did not parse
    var table_order: List[Int]  # the entries listed, for `table_order_key`
    var table_order_key: String
    var table_pick_id: Int  # 開啟 .table: the .table request waiting, -1 none
    var schema_pick_id: Int  # then the .schema request
    var table_picked: String  # the picked table's path and SHA-256 (`data/<name>.table <sha>`), until its schema comes
    var table_wait: Int  # a `table_open` was asked with this many tables open: the page shows the new one when it runs
    var table_pct_field: Int  # 顯示 %: this column's numbers are also shown as a share of the column's sum, -1 none
    var table_sim_runs: Int  # 1000, 10000 or 100000
    var table_sim: LootSim  # the last run of 執行 (runs 0: none yet)
    var table_sim_key: String  # what it was run on: table, field, entry and the table's state
    var table_sim_ms: Float64
    var table_seq: List[Int]  # TableMode.seq: the entries a run dropped
    var text_typed: List[Int]  # code points committed since the last frame (`text_input`), given to the first `Ui` frame
    var text_preedit: String  # the IME's composition
    var text_cursor: Int
    var text_key: Optional[EditKey]  # the editing key of this frame, given to the first `Ui` frame
    var text_want_now: TextWant  # what the last frame's focused text field asked of the host
    var text_draft: String  # a text parameter being typed: nothing is sent to the journal until Enter or the field loses focus
    var text_draft_key: String  # which one: "<node id> <key>", empty when none
    var text_rects: List[Rect]  # the text fields as last drawn (a test taps them)
    var text_row_drawn: Bool  # a text parameter row was drawn this frame: when none was, a draft is sent
    var curve_dots: List[Rect]  # the control points as drawn, one square each
    var curve_rects: List[Rect]  # the page as last drawn: add, remove, x, y, z, minus, plus, step, the plot (w = 0: not shown)
    var merge: Merged
    var merge_take: List[Bool]  # per conflict: True = the draft's rows, False = ours
    var merge_theirs: String  # the draft's scene text
    var merge_lineage: List[UInt64]  # the draft's lineage
    var merge_name: String
    var merge_top: Int  # the first conflict row shown
    var merge_rects: List[Rect]  # the conflict rows, then 套用, 全部用我的, 全部用對方的, 下一頁, as last drawn
    var draft_open_id: Int  # the 合併草稿 request waiting for its file, -1 none
    var draft_save_id: Int  # the 匯出草稿 request waiting for its answer, -1 none
    var draft_sent: String  # the scene text that request carries: the base once the file is saved
    var report_save_id: Int
    var saved_edits: Int  # `ed.edits` when the autosave last took the scene
    var seen_edits: Int
    var idle_frames: Int
    var wait_frames: Int
    var pending: List[UInt8]  # the payload autosave_due made, for save_state to hand over
    var pending_edits: Int
    var autosaves: Int  # payloads made for the host's autosave
    var autosave_big: Bool  # the scene is over the save store's limit: said once, not saved

    def __init__(out self, var ed: Editor):
        self.ed = ed^
        self.journal = Journal()
        self.cam_yaw = 0.6
        self.cam_pitch = 0.35
        self.cam_dist = 22.0
        self.cam_target = Vec3(0.0, 3.0, 0.0, 0.0)
        self.aspect = 844.0 / 390.0  # the phone in landscape (the layout's target)
        self.gestures = GestureRecognizer()
        self.gesture_log = List[String]()
        self.gesture_total = 0
        self.pinch_dist = self.cam_dist
        self.env = UiEnv.default()
        self.ui = Ui(editor_theme())
        self.skin = Skin()
        self.graph_param = String()
        self.ent_query = String()
        self.ent_find = True
        self.menu_rects = List[Rect]()
        self.menu_labels = List[String]()
        self.toast = String()
        self.toast_left = 0
        self.toast_seen = 0
        self.view_w = 844
        self.view_h = 390
        self.layout = A2Layout(self.view_w, self.view_h, 1, self.env.insets, False, True, False)
        self.panel_open = False
        self.tab = Tab.props
        self.tool = Tool.select
        self.ui_finger = -1
        self.mouse_seen = False
        self.ui_x = -1
        self.ui_y = -1
        self.popup = Rect(0, 0, 0, 0)
        self.popup_hits = List[Hit]()
        self.list_scroll = ScrollState()
        self.help_scroll = ScrollState()
        self.pop = Popup.closed
        self.menu_body = -1
        self.menu_x = 0
        self.menu_y = 0
        self.clipboard = -1
        self.asset = 0
        self.strip_hidden = False
        self.mirror = False
        self.frozen = False
        self.page = Page.tabs
        self.filter = List[Visibility]()
        for _ in range(FILTER_COUNT):
            self.filter.append(Visibility.pick)
        self.box_on = False
        self.box_x0 = 0
        self.box_y0 = 0
        self.box_x1 = 0
        self.box_y1 = 0
        self.nudge_step = 0.5
        self.adjust = 0
        self.fine_step = 0.05
        self.asset_adjust = 0
        self.props_scroll = ScrollState()
        self.step_rects = List[Rect]()
        self.field_rects = List[Rect]()
        self.pin_rects = List[Rect]()
        self.drawn = DrawList()
        self.clicks = List[String]()
        self.page_panel_on = False
        self.pinned = List[Bool]()
        for _ in range(FIELD_COUNT):
            self.pinned.append(False)
        self.scrubbing = False
        self.scrub_key = 0
        self.mouse_was_down = False
        self.was_playing = False
        self.view_saved = False
        self.saved_yaw = 0
        self.saved_pitch = 0
        self.saved_dist = 0
        self.saved_target = Vec3(0.0, 0.0, 0.0, 0.0)
        self.saved_sel = List[Int64]()
        self.page = Page.tabs
        self.curve_sel = -1
        self.curve_drag = -1
        self.curve_drag_key = 0
        self.curve_axis = AXIS_X
        self.curve_step = 1
        self.curve_view = PlotView(0, 0, 1)
        self.curve_rects = List[Rect]()
        self.curve_dots = List[Rect]()
        self.graph_mode = GraphMode.list
        self.graph_sel = -1
        self.graph_port = String()
        self.graph_scroll = ScrollState()
        self.graph_rows = List[Rect]()
        self.graph_buttons = List[Rect]()
        self.sheet_mode = SheetMode.list
        self.sheet_edit = -1
        self.sheet_field = -1
        self.sheet_sel = -1
        self.sheet_at = -1
        self.sheet_doc = LineDoc.sheet
        self.sheet_add = 0
        self.go_from = String()
        self.go_to = String()
        self.view_key = -1
        self.state_now_row = -1
        self.state_flash_row = -1
        self.break_seen = 0
        self.break_rows = List[Int]()
        self.break_buttons = List[Rect]()
        self.watch_text = String()
        self.table_mode = TableMode.list
        self.table_sel = -1
        self.table_query = String()
        self.table_bad_only = False
        self.table_sort = -1
        self.table_desc = False
        self.table_col = 0
        self.table_entry = String()
        self.table_field = 0
        self.table_scroll = ScrollState()
        self.table_since = 0
        self.table_view = TableView(String())
        self.table_view_key = String()
        self.table_view_error = String()
        self.table_order = List[Int]()
        self.table_order_key = String()
        self.table_pick_id = -1
        self.schema_pick_id = -1
        self.table_picked = String()
        self.table_wait = -1
        self.table_pct_field = -1
        self.table_sim_runs = 10000
        self.table_sim = LootSim()
        self.table_sim_key = String()
        self.table_sim_ms = 0
        self.table_seq = List[Int]()
        self.sheet_scroll = ScrollState()
        self.sheet_rows = List[Rect]()
        self.sheet_buttons = List[Rect]()
        self.field_cells = List[Rect]()
        self.line_buttons = List[Rect]()
        self.filter_rects = List[Rect]()
        self.table_rows = List[Rect]()
        self.table_buttons = List[Rect]()
        self.sheet_edit = -1
        self.sheet_field = -1
        self.sheet_focus = False
        self.sheet_sel = -1
        self.rail_hit = -1
        self.sheet_since = 0
        self.text_typed = List[Int]()
        self.text_preedit = String()
        self.text_cursor = 0
        self.text_key = None
        self.text_want_now = TextWant()
        self.text_draft = String()
        self.text_draft_key = String()
        self.text_rects = List[Rect]()
        self.text_row_drawn = False
        self.seg_ms = List[Float64](length=HEAT_FRAMES * SEG_COUNT, fill=0.0)
        self.seg_at = 0
        self.seg_frames = 0
        self.phys_ms = List[Float64](length=HEAT_FRAMES, fill=0.0)
        self.phys_at = 0
        self.phys_frames = 0
        self.heat_rects = List[Rect]()
        self.heat_groups = 0
        self.check_issues = List[SceneIssue]()
        self.check_key = String()
        self.check_ms = 0
        self.check_rows = List[Rect]()
        self.check_buttons = List[Rect]()
        self.check_scroll = ScrollState()
        self.file_out = List[FileRequest]()
        self.file_id = 0
        self.open_id = -1
        self.mark_at = -1
        self.focus_pending = False
        self.next_rect = Rect(0, 0, 0, 0)
        self.import_id = -1
        self.merge = Merged()
        self.merge_take = List[Bool]()
        self.merge_theirs = String()
        self.merge_lineage = List[UInt64]()
        self.merge_name = String()
        self.merge_top = 0
        self.merge_rects = List[Rect]()
        self.draft_open_id = -1
        self.draft_save_id = -1
        self.draft_sent = String()
        self.report_save_id = -1
        self.saved_edits = 0
        self.seen_edits = 0
        self.idle_frames = 0
        self.wait_frames = 0
        self.pending = List[UInt8]()
        self.pending_edits = -1
        self.autosaves = 0
        self.autosave_big = False
        self.asset_open = String()
        self.asset_top = 0
        self.asset_scroll = ScrollState()
        self.aview = AssetView()
        self.asset_rects = List[Rect]()
        self.asset_buttons = List[Rect]()
        self.mat_rects = List[Rect]()
        self.curve_rects = List[Rect]()
        self.curve_dots = List[Rect]()
        if self.ed.base_text.byte_length() == 0:  # the scene the editor starts from is the first thing a draft can be merged against
            try:
                var t = scene_text_of(self.ed)
                lineage_add(self.ed.lineage, text_hash(t))
                self.ed.base_text = t^
            except e:
                pass

    @staticmethod
    def create() raises -> Self:
        return Self(demo())  # `__init__` makes the demo scene its own first base

    def line(mut self, line: String, drag: Int = 0) raises -> Bool:
        """Run one line through the journal now (what a queued request does at the end of the frame)."""
        return self.journal.run[Standard](self.ed, line, drag)

    def touch_input(self) -> Bool:
        return True

    def save_version(self) -> Int:
        return 1

    def save_summary(self) -> String:
        return String(len(self.ed.world.bodies())) + " 個物件"

    def autosave_on_start(self) -> Bool:
        return True

    def on_suspend(mut self, reason: Int) -> Bool:
        """The page is hidden or going away: write what has not been written (not while a play runs: the world is then not
        the authored scene)."""
        if self.ed.playing or self.ed.replaying or self.ed.edits == self.saved_edits:
            return False
        self.saved_edits = self.ed.edits
        self.pending = List[UInt8]()
        self.pending_edits = -1
        return True

    def autosave_due(mut self) -> Bool:
        """After a pause in the edits (AUTOSAVE_IDLE frames), or AUTOSAVE_MAX frames into a run of them: the scene as a draft
        payload, for `save_state`. A scene over the store's limit is not saved and the log says so once."""
        if self.ed.playing or self.ed.replaying:
            return False
        if self.ed.edits == self.saved_edits:
            self.idle_frames = 0
            self.wait_frames = 0
            return False
        if self.ed.edits != self.seen_edits:
            self.seen_edits = self.ed.edits
            self.idle_frames = 0
        else:
            self.idle_frames += 1
        self.wait_frames += 1
        if self.idle_frames < AUTOSAVE_IDLE and self.wait_frames < AUTOSAVE_MAX:
            return False
        self.idle_frames = 0
        self.wait_frames = 0
        self.saved_edits = self.ed.edits
        try:
            self.pending = self._payload()
        except e:
            self.pending = List[UInt8]()
            self.say("自動存：" + String(e))
            return False
        self.pending_edits = self.ed.edits
        if len(self.pending) > AUTOSAVE_BYTES:
            if not self.autosave_big:
                self.say("沒有自動存：場景超過 " + String((AUTOSAVE_BYTES + 64) // 1048576) + " MB，請匯出草稿")
            self.autosave_big = True
            self.pending = List[UInt8]()
            self.pending_edits = -1
            return False
        self.autosave_big = False
        self.autosaves += 1
        return True

    def save_state(self) raises -> List[UInt8]:
        """The scene, its base and its lineage (editor/draft.mojo). Empty while a play runs: the world is not the scene."""
        if self.ed.playing or self.ed.replaying:
            return List[UInt8]()
        if len(self.pending) > 0 and self.pending_edits == self.ed.edits:
            return self.pending.copy()
        var out = self._payload()
        if len(out) > AUTOSAVE_BYTES:
            raise Error("the scene is " + String(len(out) // 1024) + " KiB, over the autosave's " + String(AUTOSAVE_BYTES // 1024) + " KiB")
        return out^

    def load_state(mut self, data: List[UInt8]) raises -> Bool:
        """The autosave read at the start: the scene it kept replaces the demo scene, unless an edit was already made."""
        if self.ed.edits > 0 or self.ed.playing:
            return False
        var d = read_payload(data)
        apply_scene_text(self.ed, d.scene)
        self.ed.base_text = d.base.copy()
        self.ed.lineage = d.lineage.copy()
        self.saved_edits = self.ed.edits
        self.seen_edits = self.ed.edits
        self.say("已還原上次的場景")
        return True

    def reset(mut self, seed: UInt64, scene: String) raises -> Bool:
        """Open a scene file's text (`?scenefile=`; "" = the demo scene) as a fresh scene. It is the draft's base, not an
        edit, so an autosave that arrives after it still replaces it (`load_state`)."""
        if scene.byte_length() > 0:
            apply_scene_text(self.ed, scene)
            self.ed.base_text = scene.copy()
            _ = self.ed.messages.pop()  # "reloaded the scene": nobody asked for a reload, so no notice comes up
        return True

    def actions_text(self) -> String:
        return String(EDITOR_ACTIONS)

    def run_shortcuts(mut self, input: GameInput):
        """The keys of this frame (editor/shortcuts.mojo): each asks for what a button of the A2 screen asks for, so the journal
        of a key and of a tap is the same. Nothing edits while a play runs, as with the buttons."""
        for sc in shortcuts_of(input):
            if sc == EditorAction.select:
                self._rail(RAIL_SELECT)
            elif sc == EditorAction.brush:
                self._rail(RAIL_BRUSH)
            elif sc == EditorAction.marquee:
                self._rail(RAIL_MARQUEE)
            elif sc == EditorAction.undo:
                if self.ed.can_undo() and not self.ed.playing:
                    self._rail(RAIL_UNDO)
            elif sc == EditorAction.redo:
                if self.ed.can_redo() and not self.ed.playing:
                    self._rail(RAIL_REDO)
            elif sc == EditorAction.play:
                self._rail(RAIL_PLAY)
            elif sc == EditorAction.delete:
                if not self.ed.playing and len(self.ed.selection) > 0:
                    self.ed.request("delete_body selection")
                    self._log_click("key delete " + String(len(self.ed.selection)))
            elif sc == EditorAction.copy_bodies:
                for h in self.ed.selection:
                    if self.ed.world.is_alive(h):
                        self.clipboard = h
                        self._log_click("key copy " + String(h))
                        break
            elif sc == EditorAction.paste:
                if not self.ed.playing:
                    try:
                        self.paste(self.layout.scene.x + self.layout.scene.w / 2, self.layout.scene.y + self.layout.scene.h / 2)
                    except e:
                        self.say("貼上：" + String(e))
            elif sc == EditorAction.escape:
                if self.pop != Popup.closed:
                    self.close_popup()
                elif self.panel_open:
                    self.panel_open = False
                    self.page = Page.tabs
                else:
                    self.ed.request("deselect")
                self._log_click("key escape")
            elif sc == EditorAction.help:
                self.open_help()

    def open_help(mut self):
        """說明: touch, the keys, and which devices run the editor. A second call closes it."""
        if self.page == Page.help and self.panel_open:
            self.page = Page.tabs
            self.panel_open = False
            return
        self.panel_open = True
        self.page = Page.help
        self.close_popup()
        self._log_click("help")

    def open_curve(mut self):
        """路徑: the curve page (step 10a). A second call closes it."""
        if self.page == Page.curve and self.panel_open:
            self.page = Page.tabs
            self.panel_open = False
            self.curve_drag = -1
            return
        self.panel_open = True
        self.page = Page.curve
        self.curve_drag = -1
        self.close_popup()
        self._log_click("curve")

    def open_graph(mut self):
        """節點圖: the node graph page (step 10b). A second call closes it."""
        if self.page == Page.graph and self.panel_open:
            self.page = Page.tabs
            self.panel_open = False
            return
        self.panel_open = True
        self.page = Page.graph
        self.graph_mode = GraphMode.list
        self.graph_sel = -1
        self.graph_scroll = ScrollState()
        self.close_popup()
        self._log_click("graph")

    def open_sheet(mut self, doc: LineDoc = LineDoc.sheet):
        """事件表 (LineDoc.sheet) or 對話 (LineDoc.dialogue): the page of lines (step 10c). A second call for the same text closes it."""
        if self.page == Page.sheet and self.panel_open and self.sheet_doc == doc:
            self.page = Page.tabs
            self.panel_open = False
            return
        self.panel_open = True
        self.page = Page.sheet
        self.sheet_doc = doc
        self.sheet_mode = SheetMode.list
        self.sheet_edit = -1
        self.sheet_field = -1
        self.sheet_sel = -1
        self.sheet_at = -1
        self.sheet_since = len(self.ed.messages)
        self.sheet_scroll = ScrollState()
        self.close_popup()
        self._log_click("sheet" if doc == LineDoc.sheet else "dialogue")

    def fills_window(self) -> Bool:
        return True

    def hud_images(self) raises -> List[SpriteAtlas]:
        return [editor_atlas()]

    def set_font_metrics(mut self, metrics: FontMetrics):
        self.ui.set_metrics(metrics)

    def set_ui_env(mut self, env: UiEnv):
        self.env = env

    def _log_click(mut self, text: String):
        if len(self.clicks) >= GESTURE_LOG:
            _ = self.clicks.pop(0)
        self.clicks.append(text)

    def view(self) -> View:
        return View(self.camera(), Real(self.aspect))

    def visibility(self, h: Int64) raises -> Visibility:
        """The visibility of a body under the filter: the strictest of its kind's and its static or dynamic setting."""
        var rec = body_record(self.ed.world, h)
        var v = self.filter[0] if rec.is_static else self.filter[1]
        var kv = self.filter[3] if rec.kind == BODY_SPHERE else (self.filter[4] if rec.kind == BODY_CAPSULE else self.filter[2])
        return kv if kv.code() > v.code() else v

    def hits_at(self, x: Float32, y: Float32) raises -> List[Hit]:
        """The pickable bodies under window pixel (x, y), nearest first (bodies the filter locks or hides are left out)."""
        var all = hits_along(self.ed.world, self.view().unproject(Real(x), Real(y), Real(self.view_w), Real(self.view_h)))
        var out = List[Hit]()
        for hit in all:
            if self.visibility(hit.handle) == Visibility.pick:
                out.append(hit)
        return out^

    def place_point(self, x: Float32, y: Float32) raises -> Tuple[Bool, Vec3]:
        """Where the ray of window pixel (x, y) first meets a pickable body, else the ground (y = 0); False when it meets
        neither (above the horizon)."""
        var ray = self.view().unproject(Real(x), Real(y), Real(self.view_w), Real(self.view_h))
        var hits = self.hits_at(x, y)
        if len(hits) > 0:
            return (True, ray.origin + ray.dir * hits[0].t)
        if ray.dir[1] < Real(-1e-6):
            var t = -ray.origin[1] / ray.dir[1]
            return (True, ray.origin + ray.dir * t)
        return (False, Vec3(0.0, 0.0, 0.0, 0.0))

    def place(mut self, i: Int, x: Float32, y: Float32) raises:
        """Request asset `i` with its base where window pixel (x, y) lands (`place_point`)."""
        var at = self.place_point(x, y)
        if not at[0]:
            self._log_click("place none")
            return
        var p = at[1]
        self.ed.request(asset_line(i, Float64(p[0]), Float64(p[1]) + asset_half_height(i), Float64(p[2])))
        self._log_click("place " + asset_label(i))

    def paste(mut self, x: Float32, y: Float32) raises:
        """Request a copy of the clipboard's body standing where window pixel (x, y) lands."""
        if self.clipboard < 0 or not self.ed.world.is_alive(self.clipboard):
            return
        var at = self.place_point(x, y)
        if not at[0]:
            return
        var rec = body_record(self.ed.world, self.clipboard)
        var up = rec.size[0] if rec.kind == BODY_SPHERE else (rec.size[0] + rec.size[1] if rec.kind == BODY_CAPSULE else rec.size[1])
        var p = at[1]
        self.ed.request("duplicate_body " + String(self.clipboard) + " " + _fixed(Float64(p[0])) + " " +
                        _fixed(Float64(p[1] + up)) + " " + _fixed(Float64(p[2])))
        self._log_click("paste " + String(self.clipboard))

    def close_popup(mut self):
        self.popup = Rect(0, 0, 0, 0)
        self.pop = Popup.closed

    def open_menu(mut self, kind: Popup, x: Float32, y: Float32, rows: Int):
        self.pop = kind
        self.menu_x = x
        self.menu_y = y
        self.popup = self.layout.popup_at(x, y, rows, MENU_W_DP)

    def tap_scene(mut self, x: Float32, y: Float32, long: Bool) raises:
        """A tap (or a long press) on the scene at window pixel (x, y). Select: the nearest pickable body under it is
        selected and the panel opens on 屬性, empty space clears the selection. Brush: the asset is placed there. A long
        press over a body selects the nearest one (unless it is selected already) and opens its menu (with 同位置物件 when
        the ray passes through more, which lists them near to far), over nothing empty space's menu."""
        if self.view_w <= 0 or self.view_h <= 0:
            return
        var hits = self.hits_at(x, y)
        if long:
            if len(hits) >= 1:
                self.menu_body = hits[0].handle
                if not self.ed.is_selected(self.menu_body):  # what the menu acts on is what the scene marks
                    self.ed.request("select " + String(self.menu_body))
                var n = len(hits)
                self.popup_hits = hits^
                self.open_menu(Popup.body, x, y, 6 if n >= 2 else 5)
                self._log_click("menu " + String(self.menu_body))
            else:
                self.open_menu(Popup.space, x, y, 3)
                self._log_click("menu space")
            return
        if self.tool == Tool.brush:
            self.place(self.asset, x, y)
            return
        if self.tool == Tool.marquee:  # a tap adds a body to the selection or takes it out
            if len(hits) > 0:
                var h = hits[0].handle
                self.ed.request(("deselect " if self.ed.is_selected(h) else "select ") + String(h) + ("" if self.ed.is_selected(h) else " add"))
            return
        if len(hits) == 0:
            if len(self.ed.selection) > 0:
                self.ed.request("deselect")
            return
        self.ed.request("select " + String(hits[0].handle))
        self.panel_open = True
        self.tab = Tab.props
        self.page = Page.tabs

    def request_selection(mut self, hs: List[Int64]):
        """Ask for exactly `hs` selected: `deselect` for none, else `select_many` lines of at most `LINE_MAX` bytes."""
        if len(hs) == 0:
            self.ed.request("deselect")
            return
        var line = String("select_many")
        for h in hs:
            var part = " " + String(h)
            if line.byte_length() + part.byte_length() > LINE_MAX:
                self.ed.request(line)
                line = String("select_many add")
            line += part
        self.ed.request(line)

    # ---- step 7: the autosave, drafts and merging

    def share_base(mut self, text: String):
        """`text` is the scene as last shared with a draft: the start of the next merge."""
        self.ed.base_text = text
        lineage_add(self.ed.lineage, text_hash(text))

    def save_draft(mut self):
        """匯出草稿: the scene, the scene it was last shared at and the lineage, as a file; the host asks where it goes. The
        scene text becomes the base once the host says the file is saved."""
        try:
            var t = scene_text_of(self.ed)
            var lin = self.ed.lineage.copy()
            lineage_add(lin, text_hash(t))
            var data = draft_file(t, self.ed.base_text, lin)
            self.file_id += 1
            self.draft_save_id = self.file_id
            self.draft_sent = t^
            self.file_out.append(FileRequest.save(self.file_id, "ludens-scene" + DRAFT_SUFFIX, data^))
        except e:
            self.say("匯出草稿：" + String(e))

    def open_draft(mut self):
        """合併草稿: ask the host for a file; `file_result` merges it."""
        self.file_id += 1
        self.draft_open_id = self.file_id
        self.file_out.append(FileRequest.open(self.file_id, DRAFT_SUFFIX))

    def merge_draft(mut self, name: String, data: List[UInt8]):
        """Merge the draft in `data` into the scene: against the scene last shared (`ed.base_text`) when the draft descends
        from it, else against nothing. No conflict: the merged scene is in at once. Conflicts: the panel lists them and 套用
        puts the merge in. A refused file leaves the scene as it was and says why."""
        if self.ed.playing:
            self.say("合併草稿：先停止試玩")
            return
        try:
            var d = read_draft(data)
            var ours = scene_text_of(self.ed)
            var theirs = d.scene.copy()
            var known = lineage_has(d.lineage, text_hash(self.ed.base_text)) and self.ed.base_text.byte_length() > 0
            if not known:
                self.say(name + "：來源場景不同")
            self.merge = merge_scenes(self.ed.base_text if known else String(), ours, theirs)
            self.merge_name = name
            self.merge_theirs = theirs^
            self.merge_lineage = d.lineage.copy()
            self.merge_take = List[Bool]()
            for _ in range(len(self.merge.conflicts)):
                self.merge_take.append(False)
            self.merge_top = 0
            if len(self.merge.conflicts) == 0:
                self.apply_merge()
            else:
                self.panel_open = True
                self.page = Page.merge
        except e:
            self.say(_refusal(name, "草稿檔", String(e)))

    def apply_merge(mut self):
        """Put the merge in, each conflict taken as `merge_take` says; the draft's scene becomes the base. The undo history
        is cleared (the bodies' numbers may have moved)."""
        try:
            var text = resolve(self.merge, self.merge_take)
            apply_scene_text(self.ed, text)
        except e:
            self.say("合併：" + String(e))
            return
        var theirs_text = self.merge_theirs.copy()
        self.share_base(theirs_text)
        for h in self.merge_lineage:
            lineage_add(self.ed.lineage, h)
        lineage_add(self.ed.lineage, text_hash(self.merge_theirs))
        self.ed.edits += 1
        self.say("合併完成，復原紀錄已清空")
        self.page = Page.tabs
        self.merge_theirs = String()
        self.merge = Merged()
        self.merge_take = List[Bool]()
        self.prune_selection_now()

    def prune_selection_now(mut self):
        self.ed.prune_selection()

    def _payload(self) raises -> List[UInt8]:
        return draft_payload(scene_text_of(self.ed), self.ed.base_text, self.ed.lineage)

    def say(mut self, text: String):
        """A notice in the editor's log (`ed.messages`, the newest MAX_MESSAGES)."""
        self.ed.messages.append(text)
        if len(self.ed.messages) > MAX_MESSAGES:
            _ = self.ed.messages.pop(0)

    def pick_asset(mut self):
        """匯入: ask the host for one file of a kind `ludens import` takes; `file_result` imports it."""
        var accept = String()
        for e in import_extensions():
            accept += ("," if accept.byte_length() > 0 else "") + "." + e
        self.file_id += 1
        self.import_id = self.file_id
        self.file_out.append(FileRequest.open(self.file_id, accept))

    def import_picked(mut self, name: String, var data: List[UInt8]):
        """A picked file becomes `assets/<name>` (bytes other than letters, digits, `_`, `-` and `.` become `_`) and one
        `asset_import` line; the 素材 tab opens on it. A file the importers do not take is refused with the reason."""
        var clean = String()
        for c in name.as_bytes():
            if (c >= 48 and c <= 57) or (c >= 65 and c <= 90) or (c >= 97 and c <= 122) or c == 95 or c == 45 or c == 46:
                clean += chr(Int(c))
            else:
                clean += "_"
        while clean.startswith("."):
            var rest = String(clean[byte = 1 :])
            clean = rest^
        var path = "assets/" + clean
        try:
            check_asset_path(path, "匯入")
            var sha = self.ed.shelf.put_blob(data^)
            self.ed.request("asset_import " + path + " " + sha)
        except e:
            self.say(name + "：" + String(e))
            return
        self.panel_open = True
        self.page = Page.tabs
        self.tab = Tab.assets
        self.asset_open = path
        self.asset_scroll = ScrollState()

    def save_report(mut self) raises:
        """匯出 bug 回報: the play so far as a file; the host asks where it goes."""
        var data = make_report(self.ed)
        self.file_id += 1
        var name = String("editor-play-") + String(self.ed.play_frame) + REPORT_SUFFIX
        self.report_save_id = self.file_id
        self.file_out.append(FileRequest.save(self.file_id, name, data^))

    def open_report(mut self):
        """開啟 bug 回報: ask the host for a file; `file_result` plays it."""
        self.file_id += 1
        self.open_id = self.file_id
        self.file_out.append(FileRequest.open(self.file_id, REPORT_SUFFIX))

    def load_report(mut self, name: String, data: List[UInt8]):
        """Play a report file: freeze at its end, then go to its first error (if any). A refused file leaves the editor as
        it was and says why in the log."""
        var saved = self.view_saved
        if not saved:
            self.save_view()  # 停止 returns to the camera and selection from before the load, as after a play
        try:
            replay_load(self.ed, data)
        except e:
            self.view_saved = saved
            self.say(_refusal(name, " bug 回報檔", String(e)))
            return
        self.frozen = True
        self.mark_at = -1
        var said = String(self.ed.report_frames) + " 幀 · " + String(len(self.ed.marks)) + " 個錯誤"
        self.say(said if self.ed.report_same == 1 else said + "：重播結果不同")
        if len(self.ed.marks) > 0:
            self.next_mark()

    def next_mark(mut self):
        """下一個錯誤: seek to the next error frame, select its bodies and turn the camera to them."""
        if len(self.ed.marks) == 0 or not self.ed.playing:
            return
        self.mark_at = (self.mark_at + 1) % len(self.ed.marks)
        var m = self.ed.marks[self.mark_at].copy()
        self.ed.request("seek " + String(m.frame))
        var hs = List[Int64]()
        if m.a >= 0:
            hs.append(m.a)
        if m.b >= 0:
            hs.append(m.b)
        self.request_selection(hs)
        self.focus_pending = len(hs) > 0
        self.frozen = True
        self.panel_open = True
        self.page = Page.tabs
        self.tab = Tab.props

    def save_view(mut self):
        """Keep the camera and the selection as they are before play; `stop` puts them back."""
        self.saved_yaw = self.cam_yaw
        self.saved_pitch = self.cam_pitch
        self.saved_dist = self.cam_dist
        self.saved_target = self.cam_target
        self.saved_sel = self.ed.selection.copy()
        self.view_saved = True

    def play_from(mut self, at: Vec3):
        """從這裡試玩: the camera turns to `at` (the body or the ground under the finger) and play starts; stop returns to
        the camera and selection from before."""
        self.save_view()
        self.cam_target = at
        self.ed.request("play")

    def _play_changed(mut self) raises:
        """After the frame's lines ran: at a play start the view is kept (if 從這裡試玩 did not keep it already); at a
        stop the camera and selection come back, and 保留 / 捨棄 opens when play changed fields."""
        if self.ed.playing and not self.was_playing:
            self.phys_frames = 0  # the hotspots' physics time is this play's
            self.phys_at = 0
            if not self.view_saved:
                self.save_view()
        elif not self.ed.playing and self.was_playing:
            self.mark_at = -1
            if self.view_saved:
                self.cam_yaw = self.saved_yaw
                self.cam_pitch = self.saved_pitch
                self.cam_dist = self.saved_dist
                self.cam_target = self.saved_target
                var alive = List[Int64]()
                for h in self.saved_sel:
                    if self.ed.world.is_alive(h):
                        alive.append(h)
                var same = len(alive) == len(self.ed.selection)
                if same:
                    for i in range(len(alive)):
                        same = same and alive[i] == self.ed.selection[i]
                if not same:
                    self.request_selection(alive)
                self.view_saved = False
            if len(self.ed.kept) > 0:
                var pr = self.layout.rail_buttons[RAIL_PLAY]
                self.open_menu(Popup.keep, pr.x + pr.w / 2, pr.y + pr.h / 2, 2)
                self._log_click("keep " + String(len(self.ed.kept)))
        self.was_playing = self.ed.playing

    def box_select(mut self, x: Float32, y: Float32, w: Float32, h: Float32) raises:
        """Select every pickable body whose center lands inside the window rect (x, y, w, h) and in front of the camera:
        `select_many` lines of at most `LINE_MAX` bytes, the first replacing the selection, the rest adding to it; the
        panel opens at 屬性 when it selected any."""
        var view = self.view()
        var lines = List[String]()
        var line = String("select_many")
        var n = 0
        for hb in self.ed.world.bodies():
            if self.visibility(hb) != Visibility.pick:
                continue
            var sp = view.screen(body_record(self.ed.world, hb).pos, Real(self.view_w), Real(self.view_h))
            if not sp[2]:
                continue
            var px = Float32(sp[0])
            var py = Float32(sp[1])
            if px < x or py < y or px > x + w or py > y + h:
                continue
            var part = " " + String(hb)
            if line.byte_length() + part.byte_length() > LINE_MAX:
                lines.append(line)
                line = String("select_many add")
            line += part
            n += 1
        lines.append(line)
        for l in lines:
            self.ed.request(l)
        self._log_click("box " + String(n))
        if n > 0:  # as a tap that selects: the panel at 屬性, which shows the selection's fields
            self.panel_open = True
            self.tab = Tab.props
            self.page = Page.tabs

    def gesture(mut self, g: GestureEvent) raises:
        """What a recognized gesture does now: orbit, zoom and pan the camera, select with a tap, list with a long press;
        every gesture is logged."""
        if g.kind == GestureKind.tap:
            self.tap_scene(g.x, g.y, False)
        elif g.kind == GestureKind.long_press:
            self.tap_scene(g.x, g.y, True)
        elif self.tool == Tool.marquee and (g.kind == GestureKind.drag_start or g.kind == GestureKind.drag or g.kind == GestureKind.drag_end):
            if g.kind == GestureKind.drag_start:
                self.box_on = True
                self.box_x0 = g.x
                self.box_y0 = g.y
                self.box_x1 = g.x
                self.box_y1 = g.y
            elif g.kind == GestureKind.drag:
                self.box_x1 = g.x
                self.box_y1 = g.y
            elif self.box_on:
                self.box_on = False
                self.box_select(min(self.box_x0, self.box_x1), min(self.box_y0, self.box_y1), abs(self.box_x1 - self.box_x0), abs(self.box_y1 - self.box_y0))
        elif g.kind == GestureKind.drag:
            self.cam_yaw -= Float64(g.dx) * TURN_PER_PX
            self.cam_pitch = min(max(self.cam_pitch + Float64(g.dy) * TURN_PER_PX, -PITCH_LIMIT), PITCH_LIMIT)
        elif g.kind == GestureKind.pinch_start:
            self.pinch_dist = self.cam_dist
        elif g.kind == GestureKind.pinch:
            if g.scale > 0:
                self.cam_dist = min(max(self.pinch_dist / Float64(g.scale), DIST_MIN), DIST_MAX)
            var yaw = Real(self.cam_yaw)
            var right = Vec3(cos(yaw), 0.0, -sin(yaw), 0.0)
            var k = Real(self.cam_dist * PAN_PER_PX)
            self.cam_target = self.cam_target - right * (Real(g.dx) * k) + Vec3(0.0, 1.0, 0.0, 0.0) * (Real(g.dy) * k)
        var text = _gesture_name(g.kind) + " " + String(g.x) + " " + String(g.y)
        if g.kind == GestureKind.drag or g.kind == GestureKind.pinch:
            text += " " + String(g.dx) + " " + String(g.dy)
        if g.kind == GestureKind.pinch:
            text += " " + String(g.scale)
        self.gesture_total += 1
        if len(self.gesture_log) >= GESTURE_LOG:
            _ = self.gesture_log.pop(0)
        self.gesture_log.append(text^)

    def text_input(mut self, typed: List[Int], preedit: String, cursor: Int):
        """Typed text for the panel's text fields (game/text.mojo): kept for the next `Ui` frame."""
        for cp in typed:
            self.text_typed.append(cp)
        self.text_preedit = preedit
        self.text_cursor = cursor

    def text_want(self) -> TextWant:
        return self.text_want_now.copy()

    def step_input(mut self, mut input: GameInput, frame_dt: Float64) raises:
        var p = input.pointer
        if p.width > 0 and p.height > 0:
            self.aspect = Float64(p.width) / Float64(p.height)
            self.view_w = Float32(p.width)
            self.view_h = Float32(p.height)
        var strip = not self.panel_open and not self.strip_hidden and not self.ed.playing
        self.layout = A2Layout(self.view_w, self.view_h, self.env.px_per_dp, self.env.insets, self.panel_open, strip, self.mirror, self.ed.playing, self._panel_dp())
        var samples = List[PointerSample]()
        if self.layout.portrait:  # only "請轉成橫向": fingers do nothing, and none is held when the phone turns back
            self.gestures = GestureRecognizer()
            self.ui_finger = -1
            self.close_popup()
            self._controls(PointerSample(-1, -1, False, False))
            return
        if self.text_want_now.wants:
            self.text_key = text_key_of(input)  # a text field has focus: keys edit it, the shortcuts stand still
        else:
            self.run_shortcuts(input)
        for e in input.touches:
            if e.id == self.ui_finger:
                var up = e.phase == TouchPhase.up or e.phase == TouchPhase.cancel
                samples.append(PointerSample(e.x, e.y, not up, e.phase == TouchPhase.cancel))
                self.ui_x = e.x
                self.ui_y = e.y
                if up:
                    self.ui_finger = -1
                    self.scrubbing = False
                continue
            if e.phase == TouchPhase.down:
                if self.popup.w > 0 and not self.popup.contains(e.x, e.y):
                    self.close_popup()  # a finger anywhere else closes the list or menu
                var on = self.layout.hit(e.x, e.y, self.popup)
                if on != UiHit.popup() and on != UiHit.rail(RAIL_PLAY) and self.ed.playing and self.layout.rail.contains(e.x, e.y) and len(self._page_rail()) == 0:
                    on = UiHit.scene()  # the scene shows there while playing
                if self.ui_finger < 0 and on != UiHit.scene():
                    if on == UiHit.timeline():
                        self.scrubbing = True
                        self.scrub_key += 1
                    self.ui_finger = e.id
                    self.ui_x = e.x
                    self.ui_y = e.y
                    samples.append(PointerSample(e.x, e.y, True, False))
                    continue
            for g in self.gestures.touch(e):
                self.gesture(g)
        for g in self.gestures.tick(input.touch_ms):
            self.gesture(g)
        if len(samples) == 0:  # no finger on the controls changed: the held finger, or the mouse
            if self.ui_finger >= 0:
                samples.append(PointerSample(self.ui_x, self.ui_y, True, False))
            else:
                # until a mouse moves its place is (0, 0), which is inside the first button: a phone would show it lit
                self.mouse_seen = self.mouse_seen or p.down or p.x != 0 or p.y != 0
                samples.append(PointerSample(Float32(p.x), Float32(p.y), p.down, False) if self.mouse_seen else PointerSample(-1, -1, False, False))
                if p.down and not self.mouse_was_down and self.layout.hit(Float32(p.x), Float32(p.y), self.popup) == UiHit.timeline():
                    self.scrubbing = True
                    self.scrub_key += 1
                elif not p.down and self.mouse_was_down and self.ui_finger < 0:
                    self.scrubbing = False
                self.mouse_was_down = p.down
        var t0 = perf_counter_ns()
        for s in samples:
            self._controls(s)
        var t1 = perf_counter_ns()
        self.journal.run_requests[Standard](self.ed)
        self._play_changed()
        if self.focus_pending:
            self.focus_pending = False
            for h in self.ed.selection:
                if self.ed.world.is_alive(h):
                    self.cam_target = body_record(self.ed.world, h).pos
                    break
        var t2 = perf_counter_ns()
        var ticked = False
        if not self.ed.playing:
            self.frozen = False
            self.scrubbing = False
            self.watch_text = String()
        elif not self.frozen and not self.scrubbing:
            _ = self.line("tick 1")
            ticked = True
            if self.ed.break_hits != self.break_seen:
                self.break_seen = self.ed.break_hits
                self.frozen = True  # 暫停: a tap on it runs on from the next frame
                self._show_break()
            self.phys_ms[self.phys_at] = Float64(perf_counter_ns() - t2) / 1e6
            self.phys_at = (self.phys_at + 1) % HEAT_FRAMES
            self.phys_frames = min(self.phys_frames + 1, HEAT_FRAMES)
        var t3 = perf_counter_ns()
        self._seg(SEG_UI, t1 - t0)
        self._seg(SEG_LINES, t2 - t1)
        self._seg(SEG_PHYSICS, Int(t3 - t2) if ticked else 0)
        self.seg_at = (self.seg_at + 1) % HEAT_FRAMES  # SEG_SCENE of this frame is written by `scene` after it
        self.seg_frames = min(self.seg_frames + 1, HEAT_FRAMES)

    def _seg(mut self, seg: Int, ns: Int):
        self.seg_ms[self.seg_at * SEG_COUNT + seg] = Float64(ns) / 1e6

    def seg_mean(self, seg: Int) -> Float64:
        """The mean ms of segment `seg` over the frames in the ring (0 before the first frame)."""
        if self.seg_frames == 0:
            return 0.0
        var sum = 0.0
        for f in range(self.seg_frames):
            sum += self.seg_ms[f * SEG_COUNT + seg]
        return sum / Float64(self.seg_frames)

    def physics_ms(self) -> Float64:
        """The mean ms of the last play frames that ran physics (a frozen or scrubbed frame runs none)."""
        if self.phys_frames == 0:
            return 0.0
        var sum = 0.0
        for f in range(self.phys_frames):
            sum += self.phys_ms[f]
        return sum / Float64(self.phys_frames)

    def frame_ms(self) -> Float64:
        var sum = 0.0
        for i in range(SEG_COUNT):
            sum += self.seg_mean(i)
        return sum

    def _selection_marks(mut self, lay: A2Layout) raises:
        """What is selected, over the scene and under every control: a white frame around each body (its box's twelve edges)
        with a dark edge, so that it shows on any background. Above FRAMES_MOST bodies the frames would cover the scene:
        `_scene` tints them more strongly instead."""
        if len(self.ed.selection) > FRAMES_MOST:
            return
        var k = lay.k
        var view = self.view()
        var w = Real(lay.width)
        var h = Real(lay.height)
        var dark = Color(0, 0, 0, 0.7)
        for hb in self.ed.selection:
            if not self.ed.world.is_alive(hb):
                continue
            var rec = body_record(self.ed.world, hb)
            var half = rec.size
            if rec.kind == BODY_SPHERE:
                half = Vec3(rec.size[0], rec.size[0], rec.size[0], 0.0)
            elif rec.kind == BODY_CAPSULE:
                half = Vec3(rec.size[0], rec.size[1] + rec.size[0], rec.size[0], 0.0)
            var xs = List[Float32]()
            var ys = List[Float32]()
            var front = List[Bool]()
            for c in range(8):
                var o = Vec3(half[0] if c & 1 else -half[0], half[1] if c & 2 else -half[1], half[2] if c & 4 else -half[2], 0.0)
                var at = rec.pos + _turned(o, Float64(rec.rot.x), Float64(rec.rot.y), Float64(rec.rot.z), Float64(rec.rot.w))
                var p = view.screen(at, w, h)
                xs.append(Float32(p[0]))
                ys.append(Float32(p[1]))
                front.append(view.depth(at) > view.near)
            for layer in range(2):  # every dark edge first, then the white ones over them
                for a in range(8):
                    for axis in [1, 2, 4]:
                        var b = a | axis
                        if a & axis or not front[a] or not front[b]:
                            continue
                        self.ui.list.line(xs[a], ys[a], xs[b], ys[b], (Float32(4) if layer == 0 else Float32(2)) * k, dark if layer == 0 else INK, line_image())

    def _controls(mut self, s: PointerSample) raises:
        """One `Ui` frame of the controls with the pointer at `s`; what they do goes through `ed.request` like any line."""
        self.step_rects = List[Rect]()  # drawn again below when the 屬性 tab shows
        self.mat_rects = List[Rect]()
        self.graph_rows = List[Rect]()
        self.graph_buttons = List[Rect]()
        self.sheet_rows = List[Rect]()
        self.sheet_buttons = List[Rect]()
        self.field_cells = List[Rect]()
        self.line_buttons = List[Rect]()
        self.filter_rects = List[Rect]()
        self.table_rows = List[Rect]()
        self.table_buttons = List[Rect]()
        self.text_rects = List[Rect]()
        self.text_row_drawn = False
        self.curve_rects = List[Rect]()
        self.curve_dots = List[Rect]()
        self.field_rects = List[Rect]()
        self.pin_rects = List[Rect]()
        self.heat_rects = List[Rect]()
        self.check_rows = List[Rect]()
        self.check_buttons = List[Rect]()
        self.merge_rects = List[Rect]()
        self.next_rect = Rect(0, 0, 0, 0)
        var lay = self.layout.copy()
        var k = lay.k
        self.skin = Skin(k, self.env.text_scale)
        self.ui.use_skin(DISC, k, 0)  # a typed field is a cell or a row: square. What has corners says so in its Look
        self.ui.scroll_slop = 8 * k
        self.ui.theme.font_size = TEXT_DP * self.skin.t
        self.ui.compose(self.text_preedit, self.text_cursor)
        self.ui.begin_frame_typed(s.x, s.y, s.down, self.text_key, self.text_typed)
        self.text_typed = List[Int]()  # a second `_controls` in the same step must not type it again
        self.text_key = None
        if s.cancel:
            self.ui.cancel_pointer()
        if lay.portrait or lay.width <= 0:
            self.ui.list.fill(Rect(0, 0, lay.width, lay.height), RAIL_COLOR)
            self.ui.label(lay.notice, "請轉成橫向")
            self.ui.end_frame()
            self._keep_overlay()
            return
        self._selection_marks(lay)
        self.rail_hit = -1
        var own = self._page_rail()  # a page of its own (事件表, 對話, 節點圖) replaces the three tools
        var bare = self.ed.playing and len(own) == 0  # play: the scene takes the window, the rail is only 停止
        var hair = max(k, Float32(1))
        if lay.bar.w > 0:  # with the rail gone it runs on to the window's edge, or a piece of the scene shows in the corner
            self.ui.list.fill(Rect(min(lay.bar.x, lay.rail.x), 0, lay.bar.w + lay.rail.w, lay.bar.h) if bare else lay.bar, RAIL_COLOR)
        if not bare:
            self.ui.list.fill(lay.rail, RAIL_COLOR)
            self.ui.list.fill(Rect(lay.rail.x if self.mirror else lay.rail.w - hair, 0, hair, lay.height), SURF3)
        for i in range(RAIL_COUNT):
            var r = lay.rail_buttons[i]
            if r.w <= 0 or (self.ed.playing and i != RAIL_PLAY and (bare or i > RAIL_MARQUEE)):
                continue
            if len(own) > 0 and i <= RAIL_MARQUEE:
                if i < len(own):
                    var look = tool_look(self.skin, own[i].icon)
                    if i == 0:
                        look.ink = BLUE
                    if self.ui.face(r, own[i].label, look, own[i].enabled):
                        if i == 1 and self.ed.playing:
                            self.frozen = not self.frozen
                        else:
                            self.rail_hit = i
                        self._log_click("rail " + own[i].label)
                continue
            var label = rail_label(i)
            var enabled = True
            if i == RAIL_UNDO:
                enabled = self.ed.can_undo() and not self.ed.playing
            elif i == RAIL_REDO:
                enabled = self.ed.can_redo() and not self.ed.playing
            elif i == RAIL_PLAY and self.ed.playing:
                label = "停止"
            var icon = IC_STOP if i == RAIL_PLAY and self.ed.playing else rail_icon(i)
            var look = tool_look(self.skin, icon, i == self.tool.code(), i == RAIL_PLAY)
            if i == RAIL_PLAY and self.ed.playing:
                look.fill = STOP
            if i == self.tool.code():
                var bar = lay.rail
                if not bar.contains(r.x, r.y):  # in the top row of a short window
                    bar = r
                self._band(r, bar, lay)
            if self.ui.face(r, label, look, enabled):
                self._rail(i)
        self._check_refresh()
        var issues = len(self.check_issues) if not self.ed.playing else 0
        # editing: is the scene saved, has it problems; playing: how long a frame takes
        var saved = self.ed.edits == self.saved_edits
        var status = String("已儲存" if saved else "未儲存")
        var chip_icon = IC_CHECK if saved else IC_SAVE
        if self.ed.playing:
            var ms = String(Int(self.frame_ms() * 10 + 0.5) // 10) + "." + String(Int(self.frame_ms() * 10 + 0.5) % 10) + " ms"
            status = ("重播 " if self.ed.replaying else ("暫停 " if self.frozen else String())) + ms
            chip_icon = IC_CLOCK
        elif issues > 0:
            status = "問題 " + String(issues)
            chip_icon = IC_WARN
        if lay.status.w > 0:
            var shown = self.panel_open and (self.page == Page.heat or self.page == Page.check)
            var chip = bar_look(self.skin, chip_icon, shown)
            chip.icon_px = 18 * k
            chip.icon = icon_id(chip_icon, chip.icon_px)
            if issues > 0:
                chip.ink = RED if error_count(self.check_issues) > 0 else AMBER
            if self.ui.face(lay.status, status, chip):
                if (self.page == Page.heat or self.page == Page.check) and self.panel_open:
                    self.page = Page.tabs
                    self._log_click("status close")
                elif not self.ed.playing:
                    self.open_checks()
                else:
                    self.page = Page.heat
                    self.panel_open = True
                    self._log_click("heat")
            for x in [lay.status.x, lay.status.x + lay.status.w]:  # it says something, its neighbours do something
                if x > lay.bar.x + 1 and x < lay.bar.x + lay.bar.w - 1:
                    self.ui.list.fill(Rect(x - hair / 2, lay.status.y + 16 * k, hair, lay.status.h - 32 * k), SURF3)
            if shown:
                self._underline(lay.status, 4 * k)
        self._top(lay)
        if lay.strip.w > 0:
            self._strip(lay)
        if lay.panel.w > 0:
            self._panel(lay)
        if self.box_on:
            var bx = Rect(min(self.box_x0, self.box_x1), min(self.box_y0, self.box_y1), abs(self.box_x1 - self.box_x0), abs(self.box_y1 - self.box_y0))
            self.ui.list.fill(bx, Color(1.0, 0.58, 0.12, 0.15))
            self.ui.list.stroke(bx, Color(1.0, 0.58, 0.12, 1.0), 2 * k)
        if lay.timeline.w > 0 and self.ed.playing:
            self._timeline(lay)
        self._notes(lay)
        if self.popup.w > 0:
            self.ui.list.layer()  # the menu covers the text under it
            if self.pop == Popup.hits:
                self._hit_list(k)
            else:
                self._menu(k)
        if not self.text_row_drawn and self.text_draft_key.byte_length() > 0:
            self._commit_text_draft()  # the page was left with a name half typed
        self.ui.end_frame()
        var tr = self.ui.text_input_rect()
        self.text_want_now = TextWant(self.ui.wants_text(), tr.x, tr.y, tr.w, tr.h)
        self._keep_overlay()

    def _notes(mut self, lay: A2Layout):
        """Under the top row: the newest message for a while."""
        var k = lay.k
        var n = len(self.ed.messages)
        if n > 0:
            var h = Int(hash(self.ed.messages[n - 1])) ^ n
            if h != self.toast_seen:
                self.toast_seen = h
                self.toast = self.ed.messages[n - 1]
                self.toast_left = TOAST_FRAMES
        var x = lay.scene.x + 8 * k
        var w = lay.scene.w - 16 * k
        var y = max(lay.bar.h, lay.safe.y) + 6 * k
        if w < 80 * k:
            return
        if self.toast_left > 0:
            self.toast_left -= 1
            var r = Rect(x, y, min(w, self.ui.text_width(self.toast) + 60 * k), 40 * k)
            self._plate(r, INK)
            var ipx = 18 * k
            self.ui.list.image(Rect(r.x + 12 * k, r.y + (r.h - ipx) / 2, ipx, ipx), icon_id(notice_icon(self.toast), ipx), BG)
            self.ui.text_in(Rect(r.x + 38 * k, r.y, r.w - 50 * k, r.h), self.toast, TEXT_BODY * self.skin.t, BG)

    def _head_w(self, lay: A2Layout) -> Rect:
        """The panel's top row beside the close button."""
        var k = lay.k
        var y = lay.close.y
        if lay.close.x < lay.panel.x + lay.panel.w / 2:  # mirrored: the close button is at the left
            var x = lay.close.x + lay.close.w + 8 * k
            return Rect(x, y, lay.panel.x + lay.panel.w - x - 10 * k, lay.close.h)
        var x = lay.panel.x + 12 * k
        return Rect(x, y, lay.close.x - x - 4 * k, lay.close.h)

    def _head_button(self, lay: A2Layout, i: Int) -> Rect:
        """The i-th button beside the close button."""
        var step = Float32(i + 1) * 58 * lay.k
        var x = lay.close.x + step if lay.close.x < lay.panel.x + lay.panel.w / 2 else lay.close.x - step
        return Rect(x, lay.close.y, lay.close.w, lay.close.h)

    def _head_title(self, lay: A2Layout, buttons: Int = 0) -> Rect:
        """What `buttons` head buttons leave for the title."""
        var r = self._head_w(lay)
        var cut = Float32(buttons) * 58 * lay.k
        if lay.close.x < lay.panel.x + lay.panel.w / 2:
            return Rect(r.x + cut, r.y, r.w - cut, r.h)
        return Rect(r.x, r.y, r.w - cut, r.h)

    def _head(mut self, lay: A2Layout, title: String, sub: String = String(), buttons: Int = 0, sub_ink: Color = MUTED):
        """A page's title on the panel's top row, with a muted line under it."""
        var k = lay.k
        var r = self._head_title(lay, buttons)
        if sub.byte_length() == 0:
            self.ui.text_in(r, title, TEXT_TITLE * self.skin.t, INK, TextAlign.left, True)
            return
        var y = r.y + (r.h - 44 * k) / 2
        self.ui.text_in(Rect(r.x, y, r.w, 24 * k), title, TEXT_TITLE * self.skin.t, INK, TextAlign.left, True)
        self.ui.text_in(Rect(r.x, y + 26 * k, r.w, 18 * k), sub, TEXT_SMALL * self.skin.t, sub_ink)

    def _panel_dp(self) -> Float32:
        """How wide the panel is: the pages that show cards or a board take more than the tabs."""
        if self.page == Page.graph:
            return BOARD_W_DP
        if self.page == Page.table:  # a grid and the simulation take the window beside the rail
            return Float32(4096) if self.table_mode == TableMode.grid or self.table_mode == TableMode.sim else SHEET_W_DP
        if self.page != Page.sheet:
            return PANEL_W_DP
        if self.sheet_doc == LineDoc.sheet and self.sheet_mode != SheetMode.list:
            var lines = sheet_lines(self.ed.sheet_text)
            if self.sheet_at >= 0 and self.sheet_at < len(lines) and is_machine(lines[self.sheet_at]):
                return BOARD_W_DP
        return SHEET_W_DP

    def _page_rail(self) -> List[RailItem]:
        """The first three rail buttons while a page of its own is open: back, by the name of the page it goes to, and what
        the page adds. Empty: the tools."""
        var out = List[RailItem]()
        if not self.panel_open or (self.page != Page.sheet and self.page != Page.graph and self.page != Page.table):
            return out^
        if self.page == Page.table:
            var up = ["場景", "資料表", "資料表", "數值", "模擬"][self.table_mode.code()]  # list, grid, cell, sim, seq
            out.append(RailItem(String(up), IC_CHEVLEFT, True))
            return out^
        out.append(RailItem(self._up_name(), IC_CHEVLEFT, True))
        var can = not self.ed.playing
        if not can:  # nothing can be added: the top row may have no room for 暫停 beside a wide page, so it is here
            out.append(RailItem("繼續" if self.frozen else "暫停", IC_PLAY if self.frozen else IC_PAUSE, True))
            return out^
        if self.page == Page.graph:
            if self.graph_mode == GraphMode.list:
                out.append(RailItem("節點", IC_ADD, self.ed.graph.type_name.byte_length() > 0))
            return out^
        var dlg = self.sheet_doc == LineDoc.dialogue
        if self.sheet_mode == SheetMode.list:
            out.append(RailItem("對話" if dlg else "事件", IC_ADD, True))
            if not dlg:
                out.append(RailItem("狀態機", IC_ADD, True))
        elif self.sheet_mode == SheetMode.event:
            var machine = self._on_machine()
            out.append(RailItem("台詞" if dlg else ("狀態" if machine else "條件"), IC_ADD, True))
            out.append(RailItem("選項" if dlg else ("轉換" if machine else "動作"), IC_ADD, True))
        return out^

    def _on_machine(self) -> Bool:
        """The page of lines shows a state machine, not an event or a dialogue."""
        var lines = sheet_lines(self.ed.sheet_text)
        return self.sheet_doc == LineDoc.sheet and self.sheet_at >= 0 and self.sheet_at < len(lines) and is_machine(lines[self.sheet_at])

    def _up_name(self) -> String:
        """The page that back goes to from a graph or a page of lines."""
        if self.page == Page.graph:
            return String("場景" if self.graph_mode == GraphMode.list else ("節點" if self.graph_mode == GraphMode.source else "節點圖"))
        if self.sheet_mode == SheetMode.list:
            return "場景"
        if self.sheet_doc == LineDoc.dialogue:
            return "對話"
        if self.sheet_mode == SheetMode.event:
            return "事件表"
        return String("狀態機" if self._on_machine() else "事件")

    def _link(mut self, a: Rect, b: Rect, ink: Color, width: Float32, back: Bool = False):
        """An arrow from card `a` to card `b`, its head where it enters `b`. `back`: the opposite arrow is there too, so
        this one leaves and enters at the cards' lower edges and runs below them."""
        var k = self.skin.k
        var x0 = a.x + a.w / 2
        var y0 = a.y + a.h / 2
        var x1 = b.x + b.w / 2
        var y1 = b.y + b.h / 2
        if back:
            var low = max(a.y + a.h, b.y + b.h) + 7 * k
            x0 += 14 * k if x1 > x0 else -14 * k
            x1 += -14 * k if x1 > x0 else 14 * k
            self.ui.list.line(x0, a.y + a.h, x0, low, width, ink, line_image())
            self.ui.list.line(x0, low, x1, low, width, ink, line_image())
            self.ui.list.line(x1, low, x1, b.y + b.h, width, ink, line_image())
            self._arrow_head(x1, b.y + b.h, 0, -1, ink, width)
            return
        var dx = x1 - x0
        var dy = y1 - y0
        self.ui.list.line(x0, y0, x1, y1, width, ink, line_image())
        var out = max(abs(dx) / max(b.w / 2, Float32(1)), abs(dy) / max(b.h / 2, Float32(1)))  # the target's edge, as a share of the way
        if out > 1:
            var t = 1 - 1 / out
            var n = max(sqrt(dx * dx + dy * dy), Float32(1))
            self._arrow_head(x0 + dx * t, y0 + dy * t, dx / n, dy / n, ink, width)

    def _arrow_head(mut self, x: Float32, y: Float32, dx: Float32, dy: Float32, ink: Color, width: Float32):
        """Two strokes that meet at (x, y), for a line that arrives in the direction (dx, dy)."""
        var h = 6 * self.skin.k
        self.ui.list.line(x, y, x - h * (dx + dy), y - h * (dy - dx), width, ink, line_image())
        self.ui.list.line(x, y, x - h * (dx - dy), y - h * (dy + dx), width, ink, line_image())

    def _wire(mut self, x0: Float32, y0: Float32, x1: Float32, y1: Float32, ink: Color, width: Float32):
        """A curve from an output (leaving to the right) to an input (entering from the left), with a dot on each."""
        var k = self.skin.k
        var bend = max(abs(x1 - x0) * 0.5, 24 * k)
        var px = x0
        var py = y0
        var steps = 14
        for i in range(1, steps + 1):
            var t = Float32(i) / Float32(steps)
            var u = 1 - t
            var x = u * u * u * x0 + 3 * u * u * t * (x0 + bend) + 3 * u * t * t * (x1 - bend) + t * t * t * x1
            var y = u * u * u * y0 + 3 * u * u * t * y0 + 3 * u * t * t * y1 + t * t * t * y1
            self.ui.list.line(px, py, x, y, width, ink, line_image())
            px = x
            py = y
        var d = 9 * k
        self.ui.list.image(Rect(x0 - d / 2, y0 - d / 2, d, d), DISC, ink)
        self.ui.list.image(Rect(x1 - d / 2, y1 - d / 2, d, d), DISC, ink)

    def _stepper_rects(self, r: Rect) -> Tuple[Rect, Rect]:
        var bw = TARGET_DP * self.skin.k
        return (Rect(r.x, r.y, bw, r.h), Rect(r.x + r.w - bw, r.y, bw, r.h))

    def _icon_button(mut self, r: Rect, icon: Int, ink: Color = MUTED, enabled: Bool = True) -> Bool:
        """A button that is only an icon, for the end of a row."""
        var look = plain_look(self.skin, icon)
        look.icon_px = 18 * self.skin.k
        look.icon = icon_id(icon, look.icon_px)
        look.ink = ink
        return self.ui.face(r, "", look, enabled)

    def _named(self, line: String) -> String:
        """`line` with its body references (`@3`, the fourth body) as the names the lists show. A name's space is GAP, so
        that the words of the line can still be told apart; `_said` puts it back."""
        if "@" not in line:
            return line
        var out = String()
        var hs = self.ed.world.bodies()
        for w in line.split(" "):
            if out.byte_length() > 0:
                out += " "
            if w.startswith("@"):
                try:
                    var i = Int(String(w[byte=1:]))
                    if i >= 0 and i < len(hs):
                        out += body_name(body_record(self.ed.world, hs[i]).kind, hs[i]).replace(" ", GAP)
                    else:
                        out += "已刪除"
                    continue
                except:
                    pass
            out += w
        return out^

    def _said(self, line: String) -> String:
        """A line of an event, a machine or a dialogue as people read it, bodies by their names."""
        return line_words(self._named(line)).replace(GAP, " ")

    def _two_lines(mut self, r: Rect, text: String):
        """Body text on one line, or on two when it is longer, the second cut with …."""
        var size = Float32(13) * self.skin.t
        var scale = size / self.ui.theme.font_size
        if self.ui.text_width(text) * scale <= r.w:
            self.ui.text_in(r, text, size, INK)
            return
        var cut = self.ui.cut(text, size, r.w)
        var first = String(cut[byte = : cut.byte_length() - 3])  # without its …
        var space = first.rfind(" ").or_else(-1)
        if space > first.byte_length() * 2 // 3:  # not in the middle of a word
            first = String(cut[byte = : space + 1])
        var lh = size * 1.4
        var y = r.y + r.h / 2 - lh
        self.ui.text_in(Rect(r.x, y, r.w * 1.05, lh), first, size, INK)
        self.ui.text_in(Rect(r.x, y + lh, r.w, lh), String(text[byte = first.byte_length() :]), size, INK)

    def _group(mut self, c: Rect, y: Float32, text: String) -> Float32:
        """A group's heading at `y`, nearer to its group than to what is above it. Returns where the group starts."""
        var k = self.skin.k
        self.ui.text_in(Rect(c.x + 2 * k, y + 8 * k, c.w - 4 * k, 22 * k), text, TEXT_SMALL * self.skin.t, MUTED, TextAlign.left, True)
        return y + HEAD_DP * k

    def _part(self, r: Rect, i: Int, n: Int) -> Rect:
        """The i-th of the `n` equal parts of a choice."""
        return Rect(r.x + r.w * Float32(i) / Float32(n), r.y, r.w / Float32(n), r.h)

    def _track(mut self, r: Rect, n: Int):
        """Behind a choice of `n` parts: one dark track, a line between two of them."""
        self.ui.list.fill(r, BG)
        var h = max(self.skin.k, Float32(1))
        for i in range(1, n):
            self.ui.list.fill(Rect(self._part(r, i, n).x - h / 2, r.y + r.h / 5, h, r.h * 3 / 5), SURF3)

    def _plate(mut self, r: Rect, c: Color):
        """The background of something that stands alone, over the scene or on a page."""
        self.ui.list.round_fill(r, CORNER_DP * self.skin.k, c, DISC)

    def _rule(mut self, r: Rect):
        """A hairline along the lower edge of `r`: under a row of a list, under a page's top row."""
        var h = max(self.skin.k, Float32(1))
        self.ui.list.fill(Rect(r.x, r.y + r.h - h, r.w, h), SURF3)

    def _wide(self, c: Rect) -> Rect:
        """Where the rows of a list on the page go: `c` out to the panel's edges."""
        return Rect(c.x - 10 * self.skin.k, c.y, c.w + 20 * self.skin.k, c.h)

    def _page(self, lay: A2Layout) -> Rect:
        """What scrolls on a page: from the line under its top row down to the window's edge, as wide as its rows."""
        var w = self._wide(lay.content)
        var y = lay.close.y + lay.close.h
        return Rect(w.x, y, w.w, max(lay.height - y, Float32(0)))

    def _under(self, lay: A2Layout) -> Float32:
        """The room to leave after the last row of `_page`, so that it can be scrolled clear of the window's edge."""
        return lay.height - lay.content.y - lay.content.h

    def _foot(mut self, lay: A2Layout) -> Rect:
        """Where the row of buttons at a page's lower end goes, and the line over it: what scrolls ends there
        (`FOOT_GAP_DP` over the buttons)."""
        var k = lay.k
        var c = lay.content
        var r = Rect(c.x, c.y + c.h - TARGET_DP * k, c.w, TARGET_DP * k)
        self._rule(self._wide(Rect(c.x, c.y, c.w, r.y - FOOT_GAP_DP * k + max(k, Float32(1)) - c.y)))
        return r

    def _over(self, lay: A2Layout, foot: Rect) -> Rect:
        """`_page`, down to the line over `foot`."""
        var p = self._page(lay)
        p.h = max(foot.y - FOOT_GAP_DP * lay.k - p.y, Float32(0))
        return p^

    def _search(mut self, r: Rect, text: String) raises -> String:
        """A list's search: a row like the list's, but dark, with its icon and text where theirs are."""
        var k = self.skin.k
        self.text_rects.append(r)
        var plate = Color(copy=self.ui.theme.fill)
        self.ui.theme.fill = Color(copy=BG)
        var next = self.ui.text_field(r, text, True, 41 * k)
        self.ui.theme.fill = plate^
        var px = 20 * k
        self.ui.list.image(Rect(r.x + 12 * k, r.y + (r.h - px) / 2, px, px), icon_id(IC_SEARCH, px), MUTED)
        if text.byte_length() == 0:
            self.ui.text_in(Rect(r.x + 41 * k, r.y, r.w - 44 * k, r.h), "搜尋", TEXT_BODY * self.skin.t, MUTED)
        self._rule(r)
        return next^

    def _row(mut self, r: Rect, label: String, look: Look, enabled: Bool = True) -> Bool:
        """One row of a list, with the hairline under it."""
        var hit = self.ui.face(r, label, look, enabled)
        self._rule(r)
        return hit

    def _band(mut self, r: Rect, bar: Rect, lay: A2Layout):
        """The mark behind the chosen one (`r`) of a bar: as wide as the bar, and up to the window's edge for the first."""
        var top = r.y if r.y > lay.safe.y + (EDGE_DP + 1) * lay.k else Float32(0)
        self.ui.list.fill(Rect(bar.x, top, bar.w, r.y + r.h - top), SURF3)

    def _underline(mut self, r: Rect, lift: Float32 = 0):
        """The mark of the chosen one of a row of buttons: on the line under the tabs; in the top bar `lift` over its edge,
        where the scene, a sky perhaps as light as the mark, does not touch it."""
        var side = 10 * self.skin.k if lift > 0 else Float32(0)
        self.ui.list.fill(Rect(r.x + side, r.y + r.h - 2 * self.skin.k - lift, r.w - 2 * side, 2 * self.skin.k), BLUE)

    def _keep_overlay(mut self):
        self.drawn = DrawList()
        self.drawn.extend(self.ui.list)

    def _rail(mut self, i: Int):
        if i == RAIL_UNDO:
            self.ed.request("undo")
        elif i == RAIL_REDO:
            self.ed.request("redo")
        elif i == RAIL_PLAY:
            self.ed.request("stop" if self.ed.playing else "play")
        elif i == RAIL_SELECT:
            self.tool = Tool.select
        elif i == RAIL_BRUSH:
            self.tool = Tool.brush
        elif i == RAIL_MARQUEE:
            self.tool = Tool.select if self.tool == Tool.marquee else Tool.marquee
        self._log_click("rail " + rail_label(i))

    def _top(mut self, lay: A2Layout) raises:
        """顯示與鎖定, 更多 and, while playing, 暫停 (the status chip is drawn with the rail)."""
        var k = lay.k
        for i in range(TOP_COUNT):
            var r = lay.top[i]
            if i == TOP_STATUS or r.w <= 0:
                continue
            var on = (i == TOP_FILTER and self.panel_open and self.page == Page.filter) or (i == TOP_FREEZE and self.frozen) or (i == TOP_MORE and self.pop == Popup.more)
            if self.ui.face(r, "", bar_look(self.skin, IC_PLAY if i == TOP_FREEZE and self.frozen else top_icon(i), on)):
                if i == TOP_FILTER:
                    if self.panel_open and self.page == Page.filter:
                        self.panel_open = False
                    else:
                        self.panel_open = True
                        self.page = Page.filter
                elif i == TOP_FREEZE:
                    self.frozen = not self.frozen
                elif i == TOP_MORE:
                    if self.pop == Popup.more:
                        self.close_popup()
                    else:
                        self.pop = Popup.more
                        var w = min(MORE_W_DP * k, lay.safe.w - 16 * k)
                        # in the corner of the two bars
                        self.popup = Rect(lay.rail.x - w if self.mirror else lay.rail.w, lay.bar.h, w, min(MORE_H_DP * k, lay.height - lay.bar.h - 6 * k))
                self._log_click("top " + top_label(i))
            if on:
                self._underline(r, 4 * k)

    def _strip(mut self, lay: A2Layout) raises:
        """The asset strip: a tap takes the brush with that asset; a second tap goes back to select."""
        self.ui.list.fill(lay.strip, RAIL_COLOR)
        for i in range(STRIP_COUNT):
            var r = lay.strip_buttons[i]
            if r.w <= 0:
                continue
            var on = self.tool == Tool.brush and i == self.asset
            if on:
                self._band(r, lay.strip, lay)
            if self.ui.face(r, asset_label(i), tool_look(self.skin, asset_icon(i), on), i != ASSET_IMPORT or (self.import_id < 0 and not self.ed.playing)):
                if i == ASSET_IMPORT:
                    self.pick_asset()
                    self._log_click("asset 匯入")
                    continue
                if self.tool == Tool.brush and i == self.asset:
                    self.tool = Tool.select
                else:
                    self.asset = i
                    self.tool = Tool.brush
                self._log_click("asset " + asset_label(i))

    def _timeline(mut self, lay: A2Layout) raises:
        """While playing: the frames played so far along the scene's bottom; a drag on it seeks (one `seek` line per
        drag, play holds while the finger is on it); marks where play changed a field (yellow) and, for a report, its error
        frames (red) with 下一個錯誤 at the right end."""
        var k = lay.k
        var tl = lay.timeline
        self._plate(tl, GLASS)
        self.watch_text = self._watch_line()
        if self.watch_text.byte_length() > 0:
            var strip = Rect(tl.x, tl.y - 30 * k, tl.w, 26 * k)
            self._plate(strip, GLASS)
            self.ui.label(Rect(strip.x + 8 * k, strip.y, strip.w - 16 * k, strip.h), self.watch_text)
        var lw = 96 * k
        self.ui.text_in(Rect(tl.x + 14 * k, tl.y, lw - 14 * k, tl.h), "第 " + String(self.ed.play_frame) + " 幀", TEXT_BODY * self.skin.t, INK, TextAlign.left, True)
        var nw = Float32(0)
        self.next_rect = Rect(0, 0, 0, 0)
        if self.ed.replaying and len(self.ed.marks) > 0:
            nw = NEXT_W_DP * k
            self.next_rect = Rect(tl.x + tl.w - nw, tl.y, nw - 4 * k, tl.h)  # the full timeline height: 56 dp, like every target
            var at = String(self.mark_at + 1) if self.mark_at >= 0 else "-"
            if self.ui.face(self.next_rect, "下一個錯誤 " + at + "/" + String(len(self.ed.marks)), button_look(self.skin, IC_WARN)):
                self._log_click("next_error")
                self.next_mark()
        var bar = Rect(tl.x + lw + 12 * k, tl.y + 4 * k, max(tl.w - lw - nw - 34 * k, Float32(0)), tl.h - 8 * k)
        var hi = Float32(max(self.ed.play_len, 1))
        var v = self.ui.slider(bar, Float32(self.ed.play_frame), 0, hi)
        if self.ed.break_line >= 0:  # the latest breakpoint stop
            var bx = bar.x + bar.w * Float32(self.ed.break_frame) / hi
            self.ui.list.fill(Rect(bx - 1 * k, bar.y + 6 * k, 2 * k, bar.h - 12 * k), BREAK_COLOR)
        for t in self.ed.play_tunes:
            var tx = bar.x + bar.w * Float32(t.frame) / hi
            self.ui.list.fill(Rect(tx - 1 * k, bar.y + 6 * k, 2 * k, bar.h - 12 * k), Color(1.0, 0.85, 0.2, 1.0))
        for m in self.ed.marks:  # error frames of a report: red, a quarantine darker
            var mx = bar.x + bar.w * Float32(m.frame) / hi
            var c = Color(0.65, 0.0, 0.0, 1.0) if m.kind == MarkKind.non_finite else Color(1.0, 0.2, 0.2, 1.0)
            self.ui.list.fill(Rect(mx - 1.5 * k, bar.y - 4 * k, 3 * k, bar.h + 8 * k), c)
        if self.scrubbing:
            var f = Int(v + 0.5)
            if f != self.ed.play_frame:
                self.ed.request("seek " + String(f), self.scrub_key)

    def _menu_back(mut self, b: Rect):
        """A menu's plate and its shadow."""
        var k = self.skin.k
        self._plate(Rect(b.x - k, b.y + k, b.w + 2 * k, b.h + 3 * k), Color(0, 0, 0, 0.25))
        self._plate(b, LINE2)
        self.ui.list.round_fill(Rect(b.x + k, b.y + k, b.w - 2 * k, b.h - 2 * k), (CORNER_DP - 1) * k, SURF, DISC)

    def _menu(mut self, k: Float32) raises:
        """A body's menu, empty space's menu or 更多: one row per item."""
        var r = self.popup
        self.menu_rects = List[Rect]()
        self.menu_labels = List[String]()
        if self.pop == Popup.more:
            self._more(k)
            return
        self._menu_back(r)
        var row = ROW_DP * k
        var n = Int((r.h - 16 * k) / row)
        var labels = List[String]()
        var enabled = List[Bool]()
        var can_paste = self.clipboard >= 0 and self.ed.world.is_alive(self.clipboard)
        if self.pop == Popup.body:
            if not self.ed.world.is_alive(self.menu_body):
                self.close_popup()
                return
            var rec = body_record(self.ed.world, self.menu_body)
            labels.append(body_name(rec.kind, self.menu_body))
            enabled.append(False)
            for t in ["複製", "貼上", "刪除"]:
                labels.append(t)
            enabled.append(True)
            enabled.append(can_paste)
            enabled.append(not self.ed.playing)
            if len(self.popup_hits) >= 2:
                labels.append("同位置物件（" + String(len(self.popup_hits)) + "）")
                enabled.append(True)
            labels.append("從這裡試玩")
            enabled.append(not self.ed.playing)
        elif self.pop == Popup.space:
            labels.append("貼上")
            enabled.append(can_paste)
            labels.append("放" + asset_label(self.asset))
            enabled.append(not self.ed.playing)
            labels.append("從這裡試玩")
            enabled.append(not self.ed.playing and self.place_point(self.menu_x, self.menu_y)[0])
        elif self.pop == Popup.keep:
            labels.append("保留 " + String(len(self.ed.kept)) + " 個改動")
            enabled.append(len(self.ed.kept) > 0)
            labels.append("捨棄")
            enabled.append(True)
        for i in range(min(n, len(labels))):
            var rr = Rect(r.x + k, r.y + 8 * k + Float32(i) * row, r.w - 2 * k, row)
            if self.pop == Popup.body and i == 0:
                self.ui.text_in(Rect(rr.x + 12 * k, rr.y, rr.w - 24 * k, rr.h), labels[i], TEXT_TITLE * self.skin.t, INK, TextAlign.left, True)
                continue
            self.menu_rects.append(rr)
            self.menu_labels.append(labels[i])
            if self.ui.face(rr, labels[i], row_look(self.skin, menu_icon(labels[i])), enabled[i]):
                self._menu_pick(labels[i])
                return

    def _more(mut self, k: Float32) raises:
        """更多: three columns under their headings, one level: the pages that edit, the files, the view."""
        var r = self.popup
        self._menu_back(r)
        var cols = ["編輯器", "檔案", "畫面"]
        var items = List[List[String]]()
        items.append(["事件表", "對話", "資料表", "節點圖", "路徑"])
        items.append(["匯出草稿", "合併草稿", "匯出 bug 回報", "開啟 bug 回報"])
        items.append([String("顯示形狀列" if self.strip_hidden else "隱藏形狀列"), String("工具列放左邊" if self.mirror else "工具列放右邊"), String("說明")])
        var idle = not self.ed.playing
        var cw = (r.w - 16 * k) / 3
        var row = min(ROW_DP * k, (r.h - 34 * k) / 5)
        for c in range(3):
            var x = r.x + 8 * k + Float32(c) * cw
            self.ui.text_in(Rect(x + 14 * k, r.y + 6 * k, cw - 16 * k, 22 * k), cols[c], TEXT_SMALL * self.skin.t, MUTED, TextAlign.left, True)
            if c > 0:
                self.ui.list.fill(Rect(x - max(k, Float32(1)) / 2, r.y + 14 * k, max(k, Float32(1)), r.h - 28 * k), LINE2)
            for i in range(len(items[c])):
                var label = items[c][i].copy()
                var can = True
                if label == "匯出草稿":
                    can = idle and self.draft_save_id < 0
                elif label == "合併草稿":
                    can = idle and self.draft_open_id < 0
                elif label == "匯出 bug 回報":
                    can = not idle
                elif label == "開啟 bug 回報":
                    can = idle and self.open_id < 0
                var rr = Rect(x + 4 * k, r.y + 28 * k + Float32(i) * row, cw - 8 * k, row - 2 * k)
                self.menu_rects.append(rr)
                self.menu_labels.append(label)
                if self.ui.face(rr, label, row_look(self.skin, menu_icon(label)), can):
                    self._menu_pick(label)
                    return

    def _menu_pick(mut self, label: String) raises:
        var kind = self.pop
        self.close_popup()
        self._log_click("menu " + label)
        if label == "複製":
            self.clipboard = self.menu_body
        elif label == "貼上":
            self.paste(self.menu_x, self.menu_y)
        elif label == "刪除":
            self.ed.request("delete_body " + String(self.menu_body))
        elif label == "從這裡試玩":
            if kind == Popup.body and self.ed.world.is_alive(self.menu_body):
                self.play_from(body_record(self.ed.world, self.menu_body).pos)
            else:
                var pp = self.place_point(self.menu_x, self.menu_y)
                if pp[0]:
                    self.play_from(pp[1])
        elif label.startswith("保留"):
            self.ed.request("keep_tuned")
        elif label == "捨棄":
            self.ed.kept = List[KeptValue]()
        elif label.startswith("同位置"):
            self.pop = Popup.hits
            self.popup = self.layout.popup_at(self.menu_x, self.menu_y, len(self.popup_hits))
            self._log_click("hit_list " + String(len(self.popup_hits)))
        elif kind == Popup.space:
            self.place(self.asset, self.menu_x, self.menu_y)
        elif label == "隱藏形狀列" or label == "顯示形狀列":
            self.strip_hidden = not self.strip_hidden
        elif label == "工具列放右邊" or label == "工具列放左邊":
            self.mirror = not self.mirror
        elif label == "說明":
            self.open_help()
        elif label == "路徑":
            self.open_curve()
        elif label == "節點圖":
            self.open_graph()
        elif label == "事件表":
            self.open_sheet(LineDoc.sheet)
        elif label == "對話":
            self.open_sheet(LineDoc.dialogue)
        elif label == "資料表":
            self.open_table()
        elif label == "匯出草稿":
            self.save_draft()
        elif label == "合併草稿":
            self.open_draft()
        elif label == "匯出 bug 回報":
            try:
                self.save_report()
            except e:
                self.say("匯出 bug 回報：" + String(e))
        elif label == "開啟 bug 回報":
            self.open_report()

    def _panel(mut self, lay: A2Layout) raises:
        var k = lay.k
        self.ui.list.fill(lay.panel, PANEL_COLOR)
        self._rule(Rect(lay.panel.x, lay.close.y, lay.panel.w, lay.close.h))
        # widget ids are positions in a frame: after a tap changes the page, the id that had focus belongs to another widget,
        # and a text field there would take the keyboard (and Ctrl+Z) without being touched
        var view = self.page.code() * 1000 + self.sheet_mode.code() * 100 + self.graph_mode.code() * 10 + self.table_mode.code()
        if view != self.view_key:
            self.view_key = view
            self.ui.focus = -1
        if self.page == Page.help:
            self._help(lay)
            return
        if self.page == Page.curve:
            self._curve(lay)
            return
        if self.page == Page.graph:
            self._graph(lay)
            return
        if self.page == Page.sheet:
            self._sheet(lay)
            return
        if self.page == Page.table:
            self._table(lay)
            return
        if self.page == Page.filter:
            self._filter(lay)
            return
        if self.page == Page.heat:
            self._heat(lay)
            return
        if self.page == Page.check:
            self._checks(lay)
            return
        if self.page == Page.merge:
            self._merge(lay)
            return
        for t in [Tab.props, Tab.entities, Tab.assets]:
            var i = t.code()
            var on = t == self.tab
            var look = tool_look(self.skin, tab_icon(i), on)
            if not on:
                look.ink = MUTED
            if self.ui.face(lay.tabs[i], tab_label(t), look):
                self.tab = t
                self.ent_find = True
                self._log_click("tab " + tab_label(t))
            if on:
                self._underline(lay.tabs[i])
        if self.ui.face(lay.close, "", plain_look(self.skin, IC_CLOSE)):
            self.panel_open = False
            self._log_click("close")
        var c = lay.content
        var row = ROW_DP * k
        if self.tab == Tab.props:
            if len(self.ed.selection) == 0:
                self.ui.text_in(Rect(c.x, c.y + 20 * k, c.w, 24 * k), "沒有選取", TEXT_BODY * self.skin.t, MUTED, TextAlign.center)
                return
            if not self._page_props():  # else the page draws it (page_panel)
                self._props(lay)
        elif self.tab == Tab.assets:
            self._assets(lay)
        elif self.tab == Tab.entities:
            var page = self._page(lay)
            var was = self.ent_query.copy()
            self.ent_query = self._search(Rect(page.x, page.y, page.w, row), was)
            if self.ent_query != was:
                self.list_scroll = ScrollState()
            var hs = List[Int64]()
            for h in self.ed.world.bodies():
                if self.ent_query.byte_length() == 0 or String(self.ent_query.strip()) in body_name(body_record(self.ed.world, h).kind, h):
                    hs.append(h)
            var area = Rect(page.x, page.y + row, page.w, page.h - row)
            var all = Float32(len(hs)) * row + self._under(lay)
            if self.ent_find:  # the selected body is in view when the list opens
                self.ent_find = False
                for j in range(len(hs)):
                    if len(self.ed.selection) > 0 and hs[j] == self.ed.selection[len(self.ed.selection) - 1]:
                        self.list_scroll.pos = max(min(Float32(j) * row - row, all - area.h), Float32(0))
            if len(hs) == 0:
                self.ui.text_in(Rect(c.x, area.y + 20 * k, c.w, 24 * k), "沒有結果", TEXT_BODY * self.skin.t, MUTED, TextAlign.center)
            var top = self.ui.begin_scroll(area, self.list_scroll, all)
            for j in range(len(hs)):
                var r = Rect(area.x, top + Float32(j) * row, area.w, row)
                if r.y > area.y + area.h or r.y + r.h < area.y:
                    self.ui.counter += 1  # out of view: the rows after it keep their ids
                    continue
                var h = hs[j]
                var rec = body_record(self.ed.world, h)
                var on = self.ed.is_selected(h)
                var note = self.ed.materials.uses[h] if h in self.ed.materials.uses else String()
                if self._row(r, body_name(rec.kind, h), row_look(self.skin, body_icon(rec.kind), note, on)):
                    if self.tool == Tool.marquee:
                        self.ed.request(("deselect " if on else "select ") + String(h) + ("" if on else " add"))
                    elif not on or len(self.ed.selection) > 1:
                        self.ed.request("select " + String(h))
                    self._log_click("list " + String(h))
            self.ui.end_scroll()

    def _props(mut self, lay: A2Layout) raises:
        """The selection's values as cells, three to a row: x y z in one row, then 種類 and mass, the physics material and the
        draw material. A tap on a cell chooses it (blue border). One bar under them changes the chosen value: -, its name
        and number, +, the step. So the page has one - and one +, not a pair per value. While playing a tap also pins the
        value: only pinned ones change."""
        var k = lay.k
        var c = lay.content
        var row = (ROW_DP + GRID_DP) * k  # 56 dp targets that make one grid
        var n_sel = len(self.ed.selection)
        var lo = List[Float64]()
        var hi = List[Float64]()
        var any_static = self._field_ranges(lo, hi)
        self.step_rects = List[Rect]()
        self.field_rects = List[Rect](length=2 * FIELD_COUNT, fill=Rect(0, 0, 0, 0))
        self.pin_rects = List[Rect](length=ADJ_COUNT, fill=Rect(0, 0, 0, 0))
        self.mat_rects = List[Rect](length=MAT_BUTTONS, fill=Rect(0, 0, 0, 0))
        var has_material = self._selected_material() >= 0
        if (self.adjust >= ADJ_RED and not has_material) or (self.adjust == 4 and any_static):
            self.adjust = 0  # that value went away with the selection
        var bar = Rect(c.x, c.y + c.h - 64 * k, c.w, 64 * k)
        var area = self._page(lay)
        area.h = max(bar.y - area.y, Float32(0))
        var content = (8 + 28 + 2 * HEAD_DP + 70 + 6) * k + Float32(7 if has_material else 5) * row
        var y = self.ui.begin_scroll(area, self.props_scroll, content) + 8 * k
        var last = self.ed.selection[n_sel - 1]
        var title = body_name(body_record(self.ed.world, last).kind, last) if n_sel == 1 else "已選 " + String(n_sel) + " 個"
        self.ui.text_in(Rect(c.x + 2 * k, y, c.w - 4 * k, 24 * k), title, TEXT_TITLE * self.skin.t, INK, TextAlign.left, True)
        y += 28 * k
        var gap = GRID_DP * k
        var cw = (c.w - 2 * gap) / 3
        var h = ROW_DP * k
        # x y z | 種類, mass | friction, elasticity, gravity | linear and angular damping
        for i in range(FIELD_COUNT):
            var col = i if i < 3 else (0 if i == 3 else (2 if i == 4 else (i - 5) % 3))
            if col == 0 and i > 0:
                y += row
            if i == 5:
                y = self._group(c, y, field_group(i))
            var same = lo[i] == hi[i]
            var cell = Rect(c.x + Float32(col) * (cw + gap), y, cw, h)
            if i == 3:  # 種類: 靜態 / 動態, neither marked when mixed
                var both = Rect(c.x, y, 2 * cw + gap, h)
                self._track(both, 2)
                for j in range(2):
                    var r = self._part(both, j, 2)
                    self.field_rects[2 * i + j] = r
                    var on = same and ((j == 0) == (lo[i] == 1.0))
                    if self.ui.face(r, "靜態" if j == 0 else "動態", segment_look(self.skin, on), not self.ed.playing):
                        self.ed.request("set_body static " + ("1" if j == 0 else "0"))
                        self._log_click("set static " + ("1" if j == 0 else "0"))
                continue
            if i == 4 and any_static:  # a static body has no mass
                var look = cell_look(self.skin, field_label(i))
                look.ink = MUTED
                _ = self.ui.face(cell, NO_VALUE, look, False)
                continue
            self._value_cell(cell, i, field_label(i), _fixed(lo[i]) if same else String(NO_VALUE), i != 4 and self.pinned[i])
        y += row
        y = self._material_group(lay, y)
        self.ui.end_scroll()
        self._adjust_bar(bar, lo, hi)

    def _field_ranges(self, mut lo: List[Float64], mut hi: List[Float64]) raises -> Bool:
        """One pass over the selection: every field's range into `lo` and `hi`, and whether a body is static. A friction
        nobody set reads as the world's default."""
        for _ in range(FIELD_COUNT):
            lo.append(1e300)
            hi.append(-1e300)
        var any_static = False
        var mu0 = Float64(self.ed.world.cfg.default_friction)
        for h in self.ed.selection:
            if not self.ed.world.is_alive(h):
                continue
            var rec = body_record(self.ed.world, h)
            any_static = any_static or rec.is_static
            for i in range(FIELD_COUNT):
                var v = body_field(rec, field_key(i))
                if i == 5 and v < 0:
                    v = mu0
                lo[i] = min(lo[i], v)
                hi[i] = max(hi[i], v)
        return any_static

    def _page_props(self) -> Bool:
        """The 屬性 tab is up with something selected and nothing drawn over it: the page may draw its content."""
        return self.page_panel_on and self.panel_open and self.page == Page.tabs and self.tab == Tab.props and self.pop == Popup.closed and len(self.ed.selection) > 0 and self.layout.panel.w > 0

    def page_panel(mut self, on: Bool) raises -> String:
        """The 屬性 tab's content for a page that draws it in HTML (editor/web/panel.mjs): where it goes in window pixels
        (`under`: how much of its lower end stays empty), the selection's fields with their ranges and limits, and its
        material. "" while the tab is not up."""
        self.page_panel_on = on
        if not self._page_props():
            return String()
        var last = Int64(-1)
        var n = 0
        for h in self.ed.selection:
            if self.ed.world.is_alive(h):
                last = h
                n += 1
        if n == 0:
            return String()
        var lo = List[Float64]()
        var hi = List[Float64]()
        var any_static = self._field_ranges(lo, hi)
        var out = String('{"rect":') + _rect(self._page(self.layout)) + String(',"under":') + String(self._under(self.layout))
        out += String(',"k":') + String(self.layout.k) + String(',"text":') + String(self.env.text_scale)
        out += String(',"count":') + String(n) + String(',"title":') + _json(body_name(body_record(self.ed.world, last).kind, last))
        out += String(',"playing":') + ("true" if self.ed.playing else "false") + String(',"static":') + ("true" if any_static else "false") + String(',"fields":[')
        for i in range(FIELD_COUNT):
            out += ("," if i > 0 else "") + String('{"key":"') + field_key(i) + String('","label":') + _json(field_label(i)) + String(',"group":') + _json(field_group(i))
            out += String(',"lo":') + json_number(lo[i]) + String(',"hi":') + json_number(hi[i]) + String(',"least":') + String(field_low(i)) + String(',"most":') + String(field_high(i)) + "}"
        var at = self._selected_material()
        out += String('],"material":{"at":') + String(at) + String(',"max":') + String(MAX_MATERIALS) + String(',"max_layer":') + String(MAX_LAYER) + String(',"names":[')
        for i in range(len(self.ed.materials.defs)):
            out += ("," if i > 0 else "") + _json(self.ed.materials.defs[i].name)
        out += "]"
        if at >= 0:
            ref d = self.ed.materials.defs[at]
            var users = 0
            for e in self.ed.materials.uses.items():
                if e.value == d.name and self.ed.world.is_alive(e.key):
                    users += 1
            out += String(',"users":') + String(users) + String(',"kind":') + _json(material_kind_label(d.kind)) + String(',"next_kind":"') + kind_name(next_kind(d.kind))
            out += String('","labels":[')
            for i in range(ADJ_COUNT - ADJ_RED):
                out += ("," if i > 0 else "") + _json(material_label(i))
            out += String('],"values":[') + String(d.r) + "," + String(d.g) + "," + String(d.b) + "," + String(d.roughness) + "," + String(d.metallic) + "," + String(d.layer) + "]"
        return out + "}}"

    def _value_cell(mut self, r: Rect, which: Int, caption: String, text: String, pinned: Bool) raises:
        """One value: its name over it. A tap chooses it for the bar; while playing it also pins it (the pin in its corner
        turns blue), and a tap on the chosen one lets it go."""
        self.pin_rects[which] = r
        var k = self.skin.k
        var pins = self.ed.playing and which < FIELD_COUNT and which != 4
        var look = cell_look(self.skin, caption)
        look.note_ink = axis_ink(which)
        if self.adjust == which:
            look.edge = BLUE
            look.edge_px = 2 * k
            look.fill = SURF3
        var hit = self.ui.face(r, text, look)
        if pins:
            var px = 14 * k
            self.ui.list.image(Rect(r.x + r.w - px - 7 * k, r.y + 7 * k, px, px), icon_id(IC_PIN, px), BLUE if pinned else MUTED)
        if hit:
            var chosen = self.adjust == which
            self.adjust = which
            if pins:
                self.pinned[which] = not self.pinned[which] if chosen else True
                self._log_click(("pin " if self.pinned[which] else "unpin ") + field_key(which))
            else:
                self._log_click("adjust " + String(which))

    def _selected_material(self) -> Int:
        """The material every selected body has: its index, -1 none, -2 mixed, -3 nothing alive is selected."""
        var at = -3
        for h in self.ed.selection:
            if self.ed.world.is_alive(h):
                var m = self.ed.materials.of_body(h)
                at = m if at == -3 or at == m else -2
        return at

    def _bar(mut self, r: Rect, name: String, value: String, step: String, less: Bool, more: Bool, ink: Color = MUTED) -> Tuple[Int, Rect, Rect, Rect]:
        """The one - and + of a page, under a line across it: the chosen value's name and number between them, then how much
        a tap changes it, a cell that goes to the next step (`step` empty: there is only one, and no cell). One row of
        cells, as the values above it. Returns what was tapped (-1, 1, 2 for the step, 0 nothing) and where -, + and the
        step are."""
        var k = self.skin.k
        var bw = TARGET_DP * k
        var gap = GRID_DP * k
        var y = r.y + r.h - bw
        self._rule(self._wide(Rect(r.x, r.y, r.w, max(k, Float32(1)))))
        var step_w = 64 * k if step.byte_length() > 0 else Float32(0)
        var minus = Rect(r.x, y, bw, bw)
        var plus = Rect(r.x + r.w - bw - (step_w + gap if step_w > 0 else Float32(0)), y, bw, bw)
        var at = Rect(r.x + r.w - step_w, y, step_w, bw)
        var mid = Rect(minus.x + bw + gap, y, plus.x - minus.x - bw - 2 * gap, bw)
        self.ui.list.fill(mid, SURF2)
        self.ui.text_in(Rect(mid.x, y + 8 * k, mid.w, 16 * k), name, TEXT_SMALL * self.skin.t, ink, TextAlign.center)
        self.ui.text_in(Rect(mid.x, y + 25 * k, mid.w, 24 * k), value, TEXT_VALUE * self.skin.t, INK, TextAlign.center, True)
        var way = 0
        if self.ui.face(minus, "", button_look(self.skin, IC_MINUS, in_grid=True), less):
            way = -1
        if self.ui.face(plus, "", button_look(self.skin, IC_ADD, in_grid=True), more):
            way = 1
        if step_w > 0 and self.ui.face(at, step, cell_look(self.skin, "步距")):
            way = 2
        return (way, minus, plus, at)

    def _adjust_bar(mut self, r: Rect, lo: List[Float64], hi: List[Float64]) raises:
        """The property page's bar, for the chosen value."""
        var a = self.adjust
        var low = 0.0  # the chosen value's range over the selection, and what it may be
        var high = 0.0
        var least = 0.0
        var most = 1.0
        var can = not self.ed.playing
        var coarse = a <= 4
        if a < FIELD_COUNT:
            low = lo[a]
            high = hi[a]
            least = field_low(a) + (1e-6 if a == 4 else 0.0)
            most = field_high(a)
            can = can or (a != 4 and self.pinned[a])
        else:
            ref d = self.ed.materials.defs[self._selected_material()]
            low = d.r if a == ADJ_RED else (d.g if a == ADJ_RED + 1 else (d.b if a == ADJ_RED + 2 else (d.roughness if a == ADJ_ROUGH else (d.metallic if a == ADJ_METAL else Float64(d.layer)))))
            high = low
            if a == ADJ_LAYER:
                most = Float64(MAX_LAYER)
        var steps = [1.0, 0.5, 0.1] if coarse else [0.1, 0.05, 0.01]
        var step = self.nudge_step if coarse else self.fine_step
        if a == ADJ_LAYER:
            step = 1.0
        var clamps = a >= FIELD_COUNT  # a material value stops at its end; a body field's last step must fit whole
        var low_ok = low > least + 1e-9 if clamps else low - step >= least - 1e-9
        var high_ok = high < most - 1e-9 if clamps else high + step <= most + 1e-9
        var name = field_label(a) if a < FIELD_COUNT else material_label(a - ADJ_RED)
        var value = String(NO_VALUE) if low != high else (String(Int(low)) if a == ADJ_LAYER else _fixed(low))
        var bar = self._bar(r, name, value, String() if a == ADJ_LAYER else real_text(step), can and low_ok, can and high_ok, axis_ink(a))
        var minus = bar[1]
        var plus = bar[2]
        if a != ADJ_LAYER:
            self.step_rects.append(bar[3])
        var way = bar[0]
        if way == 2:  # the next step
            var j = 0
            while j < 2 and steps[j] != step:
                j += 1
            if coarse:
                self.nudge_step = steps[(j + 1) % 3]
            else:
                self.fine_step = steps[(j + 1) % 3]
            self._log_click("step " + real_text(steps[(j + 1) % 3]))
            way = 0
        if a < FIELD_COUNT:
            self.field_rects[2 * a] = minus
            self.field_rects[2 * a + 1] = plus
            if way != 0:
                self.ed.request("nudge_body " + field_key(a) + " " + _fixed(step * Float64(way)))
                self._log_click("nudge " + field_key(a) + (" +" if way > 0 else " -"))
            return
        self.mat_rects[MAT_COLOR_MINUS + 2 * (a - ADJ_RED)] = minus
        self.mat_rects[MAT_COLOR_MINUS + 2 * (a - ADJ_RED) + 1] = plus
        if way == 0:
            return
        var d = self.ed.materials.defs[self._selected_material()].copy()
        var v = min(max(low + step * Float64(way), least), most)
        var sign = "+" if way > 0 else "-"
        if a < ADJ_ROUGH:
            var w = [d.r, d.g, d.b]
            w[a - ADJ_RED] = v
            self.ed.request("material_set " + d.name + " color " + _fixed(w[0]) + " " + _fixed(w[1]) + " " + _fixed(w[2]))
            self._log_click("material color " + sign)
        elif a == ADJ_LAYER:
            self.ed.request("material_set " + d.name + " layer " + String(Int(v)))
            self._log_click("material layer " + sign)
        else:
            var key = "roughness" if a == ADJ_ROUGH else "metallic"
            self.ed.request("material_set " + d.name + " " + key + " " + _fixed(v))
            self._log_click("material " + key + " " + sign)

    def _mat_button(mut self, r: Rect, idx: Int, label: String, enabled: Bool, icon: Int) raises -> Bool:
        self.mat_rects[idx] = r
        var look = button_look(self.skin, icon)
        if idx == MAT_DELETE:
            look.ink = RED
        return self.ui.face(r, label, look, enabled)

    def _material_group(mut self, lay: A2Layout, y0: Float32) raises -> Float32:
        """The selection's draw material (step 6b): < name > steps through none and every material for all of the
        selection (one `body_material` line), 新增 makes a pbr material for it, and when the selection shares one
        material its kind, colour, roughness, metallic and texture layer, which every body using it shows."""
        var k = lay.k
        var c = lay.content
        var row = (ROW_DP + GRID_DP) * k  # as `_props`
        var bw = TARGET_DP * k
        var y = y0
        var can = not self.ed.playing
        # which material the selection has: one index, -1 none, -2 mixed
        var at = self._selected_material()
        var handles = String(" selection")  # the journaled selection: a box selection does not fit one line of handles
        if at == -3:
            return y
        y = self._group(c, y, "材質")
        var n = len(self.ed.materials.defs)
        var name = String(NO_VALUE) if at == -2 else ("無" if at < 0 else self.ed.materials.defs[at].name)
        var cur = at if at >= -1 else -1
        var users = 0
        if at >= 0:
            for e in self.ed.materials.uses.items():
                if e.value == name and self.ed.world.is_alive(e.key):
                    users += 1
        var line = Rect(c.x, y, c.w, bw)
        var ends = self._stepper_rects(line)
        self.mat_rects[MAT_PREV] = ends[0]
        self.mat_rects[MAT_NEXT] = ends[1]
        if self.ui.face(ends[0], "", button_look(self.skin, IC_CHEVLEFT, in_grid=True), can and n > 0):
            var to = cur - 1 if cur > -1 else n - 1
            self.ed.request("body_material " + ("none" if to < 0 else self.ed.materials.defs[to].name) + handles)
            self._log_click("material <")
        var gap = GRID_DP * k
        var cell = Rect(line.x + bw + gap, y, line.w - 2 * (bw + gap), bw)
        _ = self.ui.face(cell, name, cell_look(self.skin, "名稱"))
        if at >= 0:  # its colour, and how many bodies show it when more than one does
            ref m = self.ed.materials.defs[at]
            var dot = Rect(cell.x + cell.w - 40 * k, y + 14 * k, 28 * k, 28 * k)
            if users > 1:
                self.ui.text_in(Rect(cell.x + cell.w / 2, y, dot.x - 8 * k - cell.x - cell.w / 2, bw), "×" + String(users), TEXT_SMALL * self.skin.t, MUTED, TextAlign.right)
            self.ui.list.fill(Rect(dot.x - k, dot.y - k, dot.w + 2 * k, dot.h + 2 * k), MUTED)
            self.ui.list.fill(dot, Color(_shown(m.r), _shown(m.g), _shown(m.b), 1))
        if self.ui.face(ends[1], "", button_look(self.skin, IC_CHEVRIGHT, in_grid=True), can and n > 0):
            var to = cur + 1 if cur + 1 < n else -1
            self.ed.request("body_material " + ("none" if to < 0 else self.ed.materials.defs[to].name) + handles)
            self._log_click("material >")
        y += row
        var free = String("mat1")
        for j in range(1, MAX_MATERIALS + 2):
            free = "mat" + String(j)
            if self.ed.materials.find(free) < 0:
                break
        # what makes, changes and deletes the material: buttons, apart from the values over and under them
        y += 6 * k
        var apart = BUTTON_GAP_DP * k
        var q = (c.w - 2 * apart) / 3
        if self._mat_button(Rect(c.x, y, c.w if at < 0 else q, bw), MAT_NEW, "新增", can and n < MAX_MATERIALS, IC_ADD):
            self.ed.request("material_new " + free + " pbr" + handles)
            self._log_click("material new")
        if at < 0:
            return y + bw + 8 * k
        var d = self.ed.materials.defs[at].copy()
        if self._mat_button(Rect(c.x + q + apart, y, q, bw), MAT_KIND, material_kind_label(d.kind), can, IC_SWAP):
            self.ed.request("material_set " + d.name + " kind " + kind_name(next_kind(d.kind)))
            self._log_click("material kind")
        if self._mat_button(Rect(c.x + 2 * (q + apart), y, q, bw), MAT_DELETE, "刪除", can, IC_DELETE):
            self.ed.request("material_delete " + d.name)
            self._log_click("material delete")
        y += bw + 8 * k
        var cw = (c.w - 2 * gap) / 3
        var values = [_fixed(d.r), _fixed(d.g), _fixed(d.b), _fixed(d.roughness), _fixed(d.metallic), String(d.layer)]
        for i in range(6):
            var cell = Rect(c.x + Float32(i % 3) * (cw + gap), y + Float32(i // 3) * row, cw, bw)
            self._value_cell(cell, ADJ_RED + i, material_label(i), values[i], False)
        return y + 2 * row

    def _all_selected(self, bodies: List[Int64]) -> Bool:
        if len(bodies) == 0 or len(bodies) != len(self.ed.selection):
            return False
        for h in bodies:
            if not self.ed.is_selected(h):
                return False
        return True

    def _filter(mut self, lay: A2Layout) raises:
        """The filter in the panel: per kind 鎖住 or 隱藏, neither is 可選 (view state, not journaled)."""
        var k = lay.k
        self._head(lay, "顯示與鎖定")
        if self.ui.face(lay.close, "", plain_look(self.skin, IC_CLOSE)):
            self.panel_open = False
            self._log_click("close")
        var c = lay.content
        var bw = TARGET_DP * k
        var page = self._page(lay)
        var row = ROW_DP * k
        var changed = False
        var count = List[Int](length=FILTER_COUNT, fill=0)
        for h in self.ed.world.bodies():
            var rec = body_record(self.ed.world, h)
            count[0 if rec.is_static else 1] += 1
            count[3 if rec.kind == BODY_SPHERE else (4 if rec.kind == BODY_CAPSULE else 2)] += 1
        var y = page.y
        for i in range(FILTER_COUNT):
            if i == 2:  # static and dynamic, then the shapes: a body is in one row of each group
                self.ui.list.fill(Rect(page.x, y, page.w, 8 * k), BG)
                y += 8 * k
            self.ui.text_in(Rect(c.x + 2 * k, y, c.w, row), filter_label(i), TEXT_VALUE * self.skin.t, INK, TextAlign.left, True)
            self.ui.text_in(Rect(c.x + 56 * k, y + k, c.w, row), String(count[i]), TEXT_SMALL * self.skin.t, MUTED)
            for j in range(2):  # neither: the kind is seen and picked
                var v = Visibility.lock if j == 0 else Visibility.hide
                var on = self.filter[i] == v
                var r = Rect(c.x + c.w - Float32(2 - j) * bw, y, bw, row)
                self.filter_rects.append(r)
                # the icon is the state: an open or a closed lock, an open or a crossed eye
                var look = plain_look(self.skin, (IC_LOCK if on else IC_UNLOCK) if j == 0 else (IC_EYEOFF if on else IC_EYE))
                look.ink = BLUE if on else MUTED
                if self.ui.face(r, "", look):
                    self.filter[i] = Visibility.pick if on else v
                    changed = True
                    self._log_click("filter " + filter_label(i) + " " + vis_label(self.filter[i]))
            self._rule(Rect(page.x, y, page.w, row))
            y += row
        if changed:  # the selected bodies the filter now locks or hides are let go; the others stay selected
            var kept = String("select_many")
            var dropped = 0
            for h in self.ed.selection:
                if self.ed.world.is_alive(h) and self.visibility(h) != Visibility.pick:
                    dropped += 1
                else:
                    kept += " " + String(h)
            if dropped > 0:
                self.ed.request(kept if dropped < len(self.ed.selection) else "deselect")

    def _assets(mut self, lay: A2Layout) raises:
        """素材: the scene's assets, or one asset's page (`asset_open`)."""
        self.asset_rects = List[Rect]()
        self.asset_buttons = List[Rect]()
        if self.asset_open.byte_length() > 0:
            self._asset_page(lay)
            return
        var k = lay.k
        var c = lay.content
        var row = ROW_DP * k
        var rows = scene_asset_rows(self.ed.asset_text)
        var counts = List[Int](length=4, fill=0)
        var failed = 0
        for r in rows:
            counts[asset_kind(r.text).code()] += 1
            var ek = self.ed.shelf.entry(r.text)
            if ek < 0 or self.ed.shelf.db.entries[ek].status != STATUS_OK:
                failed += 1
        var page = self._page(lay)
        var ib = Rect(c.x, page.y + 8 * k, 2 * TARGET_DP * k, row - 4 * k)
        self.asset_buttons.append(ib)
        if self.ui.face(ib, "匯入", button_look(self.skin, IC_IMPORT, len(rows) == 0), self.import_id < 0 and not self.ed.playing):
            self.pick_asset()
            self._log_click("assets 匯入")
        if len(rows) > 0:
            var said = String(len(rows)) + " 個素材" + ("，失敗 " + String(failed) if failed > 0 else String())
            self.ui.text_in(Rect(ib.x + ib.w + 12 * k, ib.y, c.w - ib.w - 12 * k, ib.h), said, TEXT_BODY * self.skin.t, AMBER if failed > 0 else MUTED)
        var tools = Rect(page.x, page.y, page.w, ib.h + 16 * k)
        var area = Rect(page.x, page.y + tools.h, page.w, page.h - tools.h)
        if len(rows) == 0:
            self.ui.text_in(Rect(area.x, area.y + 20 * k, area.w, 24 * k), "沒有素材", TEXT_BODY * self.skin.t, MUTED, TextAlign.center)
            return
        var order = List[Int]()  # the rows by kind, each kind under its heading
        for kd in range(4):
            for i in range(len(rows)):
                if asset_kind(rows[i].text).code() == kd:
                    order.append(i)
        var kinds = 0
        for n in counts:
            kinds += 1 if n > 0 else 0
        self._rule(tools)
        var y = self.ui.begin_scroll(area, self.asset_scroll, Float32(len(rows)) * row + Float32(kinds) * HEAD_DP * k + self._under(lay))
        var before = Optional[AssetKind]()
        for i in order:
            var path = rows[i].text
            var kd = asset_kind(path)
            if before != kd:
                before = kd
                y = self._group(c, y, asset_kind_label(path))
            var ek = self.ed.shelf.entry(path)
            var state = String("沒有載入")
            if ek >= 0:
                ref e = self.ed.shelf.db.entries[ek]
                state = size_text(len(e.artifact)) if e.status == STATUS_OK else String("失敗")
            var r = Rect(area.x, y, area.w, row)
            y += row
            if r.y > area.y + area.h or r.y + r.h < area.y:
                self.ui.counter += 1  # out of view: the rows after it keep their ids
                continue
            self.asset_rects.append(r)
            var look = row_look(self.skin, IC_BOX if kd == AssetKind.mesh else (IC_PLAY if kd == AssetKind.sound else IC_TABLE), state)
            if ek >= 0 and self.ed.shelf.db.entries[ek].status != STATUS_OK:
                look.note_ink = RED
            if self._row(r, String(rows[i].path[byte = 6 :]), look):
                self.asset_open = path
                self.asset_scroll = ScrollState()
                self._log_click("asset_open " + path)
        self.ui.end_scroll()

    def _asset_page(mut self, lay: A2Layout) raises:
        """One asset: 返回, 移除; what bake / preview say about it; a mesh's settings; its points from above and the front."""
        var k = lay.k
        var c = lay.content
        var row = (ROW_DP + 4) * k  # 56 dp targets, 4 dp apart
        var page = self._page(lay)
        var head = Rect(page.x, page.y, page.w, ROW_DP * k)  # back, the name, 移除: a second top row
        self._rule(head)
        var path = self.asset_open
        var ek = self.ed.shelf.entry(path)
        var si = self.ed.shelf.find(path)
        var bw = TARGET_DP * k
        var back = Rect(c.x - 10 * k, head.y, bw, head.h)
        self.asset_buttons.append(back)
        if self.ui.face(back, "", plain_look(self.skin, IC_CHEVLEFT)):
            self.asset_open = String()
            self.asset_scroll = ScrollState()
            self._log_click("asset_back")
            return
        var rm = Rect(c.x + c.w - bw, head.y, bw, head.h)
        self.asset_buttons.append(rm)
        if self._icon_button(rm, IC_DELETE, RED, not self.ed.playing):
            self.ed.request("asset_remove " + path)
            self.asset_open = String()
            self.asset_scroll = ScrollState()
            self._log_click("asset_remove " + path)
            return
        var slash = path.rfind("/").or_else(-1)
        self.ui.text_in(Rect(back.x + bw, head.y, rm.x - back.x - bw - 4 * k, head.h), String(path[byte = slash + 1 :]), TEXT_TITLE * self.skin.t, INK, TextAlign.left, True)
        var c0 = head.y + head.h
        if ek < 0 or si < 0:
            self.ui.text_in(Rect(c.x, c0 + 20 * k, c.w, 24 * k), "沒有載入", TEXT_BODY * self.skin.t, MUTED, TextAlign.center)
            var again = Rect(c.x + (c.w - 2 * bw) / 2, c0 + row, 2 * bw, row - 4 * k)
            self.asset_buttons.append(again)
            if self.ui.face(again, "匯入", button_look(self.skin, IC_IMPORT, True), self.import_id < 0 and not self.ed.playing):
                self.pick_asset()
                self._log_click("assets 匯入")
            return
        var settings = self.ed.shelf.sources[si].settings
        if self.aview.key != view_key(self.ed.shelf.db.entries[ek], settings):  # made once per artifact and settings
            var b = self.ed.shelf.blob_index(self.ed.shelf.sources[si].sha)
            self.aview = asset_view(self.ed.shelf.db.entries[ek], self.ed.shelf.blobs[b].data, settings)
        var line_h = row * 0.5
        var mesh = asset_kind(path) == AssetKind.mesh and self.ed.shelf.db.entries[ek].status == STATUS_OK
        var n_set = 2 if mesh else (1 if settings.byte_length() > 0 else 0)
        var bar_h = 64 * k if mesh else Float32(0)
        var area = Rect(page.x, c0, page.w, max((c.y + c.h - bar_h if mesh else lay.height) - c0, Float32(0)))
        var dots_h = min(min(c.w * 0.5, Float32(160) * k), max(area.h - row - 16 * k, 100 * k))  # the two values stay in view below it
        var wraps = List[Int]()  # a long line (an importer's error, a cache's summary) wraps: give it the lines it takes
        var text_lines = 0
        for l in self.aview.lines:
            var n = max(1, Int(ceil(self.ui.text_width(l) * 1.1 / max(c.w - 4 * k, Float32(1)))))
            wraps.append(n)
            text_lines += n
        var content_h = Float32(text_lines) * line_h + Float32(n_set) * row + (dots_h + 8 * k if len(self.aview.dots) > 0 else Float32(0))
        var y = self.ui.begin_scroll(area, self.asset_scroll, content_h + 8 * k + self._under(lay)) + 8 * k
        var col = _lmesh_u32(self.ed.shelf.db.entries[ek].artifact, 24) if mesh else 0
        var angle = _setting_int(settings, "active_angle_deg", 5)
        if len(self.aview.dots) > 0:  # what it looks like comes first
            self._dots(Rect(c.x, y, c.w, dots_h), k)
            y += dots_h + 8 * k
        if mesh:
            var half = (c.w - GRID_DP * k) / 2
            for f in range(2):  # two values, the chosen one changed by the bar
                var cr = Rect(c.x + Float32(f) * (half + GRID_DP * k), y, half, row - 4 * k)
                self.asset_buttons.append(cr)
                var look = cell_look(self.skin, "碰撞面數" if f == 0 else "平滑角度")
                if self.asset_adjust == f:
                    look.edge = BLUE
                    look.edge_px = 2 * k
                    look.fill = SURF3
                if self.ui.face(cr, String(col) if f == 0 else String(angle) + "°", look):
                    self.asset_adjust = f
                    self._log_click("asset_value " + String(f))
            y += row
        if n_set > 0:
            var dr = Rect(c.x, y, 2 * TARGET_DP * k, row - 4 * k)
            self.asset_buttons.append(dr)
            if self.ui.face(dr, "預設", button_look(self.skin, IC_UNDO), settings.byte_length() > 0 and not self.ed.playing):
                self.ed.request("asset_settings " + path)
                self._log_click("asset_defaults")
            if settings.byte_length() > 0:
                self.ui.label(Rect(dr.x + dr.w + 8 * k, y, c.w - dr.w - 8 * k, row - 4 * k), settings.replace("\n", "；"))
            y += row
        for i in range(len(self.aview.lines)):  # what bake / preview print, last: the shape and the values come first
            self.ui.label(Rect(c.x, y, c.w, line_h * Float32(wraps[i])), self.aview.lines[i])
            y += line_h * Float32(wraps[i])
        self.ui.end_scroll()
        if not mesh:
            return
        # the collision triangle budget: halve or double what the mesh has now; doubling past the draw mesh drops it
        var edge = self.asset_adjust == 1
        var tris = _lmesh_u32(self.ed.shelf.db.entries[ek].artifact, 12)
        var budget = _setting_int(settings, "simplify_tris", -1)
        var can = not self.ed.playing
        var bar = self._bar(Rect(c.x, c.y + c.h - bar_h, c.w, bar_h), "平滑角度" if edge else "碰撞面數", String(angle) + "°" if edge else String(col), String(),
                            can and (angle > 0 if edge else col > 4), can and (angle < 180 if edge else budget > 0))
        self.asset_buttons.append(bar[1])
        self.asset_buttons.append(bar[2])
        var way = bar[0]
        if way != 0 and edge:
            self.ed.request(_settings_line(path, settings, budget, min(180, max(0, angle + 5 * way))))
            self._log_click("asset_angle " + ("-" if way < 0 else "+"))
        elif way != 0:
            self.ed.request(_settings_line(path, settings, max(4, col // 2) if way < 0 else (-1 if col * 2 >= tris else col * 2), angle))
            self._log_click("asset_tris " + ("-" if way < 0 else "+"))

    def _dots(mut self, r: Rect, k: Float32):
        """The view's points from above (x, z) on the left and from the front (x, y) on the right, each fitted to its half."""
        var d = self.aview.dots.copy()
        var n = len(d) // 3
        var lo = List[Float64](length=3, fill=1e300)
        var hi = List[Float64](length=3, fill=-1e300)
        for i in range(n):
            for a in range(3):
                lo[a] = min(lo[a], d[3 * i + a])
                hi[a] = max(hi[a], d[3 * i + a])
        var half = (r.w - GRID_DP * k) / 2
        var dot = 2 * k
        for v in range(2):
            var box = Rect(r.x + Float32(v) * (half + GRID_DP * k), r.y, half, r.h)
            self.ui.list.fill(box, BG)
            var ax = 0
            var ay = 2 if v == 0 else 1
            var wide = hi[ax] - lo[ax]
            var tall = hi[ay] - lo[ay]
            var span = max(max(wide, tall), 1e-9)
            var room = min(half, r.h) - 34 * k  # the points stay 12 dp off the sides and under the caption
            var left = box.x + (half - room) / 2
            for i in range(n):
                var fx = (d[3 * i + ax] - lo[ax] + (span - wide) / 2) / span  # the shorter side is centred
                var fy = (d[3 * i + ay] - lo[ay] + (span - tall) / 2) / span
                var px = left + Float32(fx) * room - dot / 2
                var py = box.y + r.h - 10 * k - Float32(fy) * room - dot / 2
                self.ui.list.image(Rect(px, py, dot * 1.4, dot * 1.4), DISC, BLUE)
            self.ui.text_in(Rect(box.x + 10 * k, box.y + 4 * k, half - 20 * k, 20 * k), "上視" if v == 0 else "前視", TEXT_SMALL * self.skin.t, MUTED)

    def _heat(mut self, lay: A2Layout) raises:
        """效能: each segment's measured ms (mean of the last HEAT_FRAMES frames), then the groups of touching bodies
        with the most contact points; a group's ms is the physics ms split by contact points (an estimate). A tap on a
        group selects its bodies and turns the camera to them."""
        var k = lay.k
        self._head(lay, "效能")
        if self.ui.face(lay.close, "", plain_look(self.skin, IC_CLOSE)):
            self.panel_open = False
            self.page = Page.tabs
            self._log_click("close")
        var c = lay.content
        var row = ROW_DP * k
        var y = c.y
        var says = String()
        for i in range(SEG_COUNT):  # a part that took no time is left out
            var part = _fixed(self.seg_mean(i))
            if part != _fixed(0):
                says += ("　" if says.byte_length() > 0 else "") + seg_label(i) + " " + part
        if says.byte_length() > 0:
            self.ui.text_in(Rect(c.x + 2 * k, y, c.w - 4 * k, 24 * k), says + " ms", TEXT_SMALL * self.skin.t, INK)
        y += 28 * k
        var physics = self.physics_ms()
        var report = heat_report(self.ed.world)
        self.heat_groups = report.count
        if report.count == 0:
            self.ui.text_in(Rect(c.x, y + 20 * k, c.w, 24 * k), "沒有接觸", TEXT_BODY * self.skin.t, MUTED, TextAlign.center)
            return
        y = self._group(c, y - 6 * k, "碰撞群組 " + String(report.count))
        for i in range(len(report.groups)):
            if y + row > c.y + c.h + Float32(0.001):
                break
            ref g = report.groups[i]
            var ms = physics * Float64(g.points) / Float64(max(report.points, 1))
            var first = body_name(body_record(self.ed.world, g.bodies[0]).kind, g.bodies[0])
            var name = first if len(g.bodies) == 1 else first + " +" + String(len(g.bodies) - 1)
            var r = self._wide(Rect(c.x, y, c.w, row))
            self.heat_rects.append(r)
            var hit = self._row(r, name, row_look(self.skin, None, "接觸 " + String(g.points) + "　" + _fixed(ms) + " ms", self._all_selected(g.bodies)))
            self.ui.list.fill(Rect(c.x + 2 * k, y + row - 12 * k, max((c.w - 4 * k) * Float32(g.points) / Float32(max(report.groups[0].points, 1)), 3 * k), 3 * k), AMBER)
            if hit:
                self.request_selection(g.bodies)
                self.cam_target = g.center
                self._log_click("heat_pick " + String(i))
            y += row

    def _graph(mut self, lay: A2Layout) raises:
        """節點圖: a graph as lists (editor/graph_view.mojo). 列表: one row per node; a node's page: its inputs (a tap lists
        the outputs that may feed it) and its parameters (- and + for numbers); 節點 lists the kinds of the graph's
        type. Every tap is one command line (graph_add, graph_wire, graph_disconnect, graph_set, graph_remove,
        graph_type), so the journal replays it and one undo step takes it back. Nothing needs a drag."""
        var k = lay.k
        var g = self.ed.graph.copy()
        var busy = self.ed.playing
        var gt = GraphType(String("none"))
        var typed = g.type_name.byte_length() > 0
        if typed:
            try:
                gt = StandardGraphs.find(g.type_name)
            except:
                typed = False
        if self.graph_mode != GraphMode.list and self.graph_mode != GraphMode.types and self.graph_mode != GraphMode.kind and g.node_index(self.graph_sel) < 0:
            self.graph_mode = GraphMode.list  # the node went away (an undo)
        if (self.graph_mode == GraphMode.kind or self.graph_mode == GraphMode.source) and not typed:
            self.graph_mode = GraphMode.list
        var problems = List[String]()
        if typed:
            problems = StandardGraphs.problems(g)
        var tap = self.rail_hit
        var mode = self.graph_mode  # a tap changes self.graph_mode: what follows still belongs to this frame's page
        var title = "節點圖 · " + g.name
        var head = String()
        if mode == GraphMode.node:
            title = node_title(g, self.graph_sel)
        elif mode == GraphMode.kind:
            title = "新增節點"
        elif mode == GraphMode.types:
            title = "類型"
        elif mode == GraphMode.source:
            title = node_title(g, self.graph_sel) + " · " + port_label(self.graph_port)
        if busy:
            head = "試玩中"
        var warn = mode == GraphMode.list and len(problems) > 0
        var head_btns = (1 if (mode == GraphMode.list and typed) or mode == GraphMode.node else 0) + (1 if warn else 0)
        self._head(lay, title, head, head_btns, AMBER)
        if self.ui.face(lay.close, "", plain_look(self.skin, IC_CLOSE)):
            self.page = Page.tabs
            self.panel_open = False
            self._log_click("close")
            return
        var c = lay.content
        var bh = 56 * k
        var area = self._page(lay)
        var row = (ROW_DP + GRID_DP if self.graph_mode == GraphMode.node else ROW_DP) * k  # a node's values are a grid, the rest a list
        var labels = List[String]()
        var keys = List[String]()  # what a tap on the row means: a node id, a kind, a type, `src.port`, or `-`
        if self.graph_mode == GraphMode.list:
            for n in g.nodes:
                labels.append(node_title(g, n.id))
                keys.append(String(n.id))
        elif self.graph_mode == GraphMode.node:
            var i = g.node_index(self.graph_sel)
            var kd = gt.find(g.nodes[i].kind)
            if kd >= 0:
                for p in gt.kinds[kd].inputs:
                    labels.append(port_label(p.name) + "\n" + self._graph_source(g, p.name))
                    keys.append("in " + p.name)
            for key in param_keys(g, gt, self.graph_sel):
                var v = param_value(g, self.graph_sel, key)
                labels.append(port_label(key) + "\n" + (v if v.byte_length() > 0 else String("未設")))
                keys.append("param " + key)
        elif self.graph_mode == GraphMode.kind:
            for kd in gt.kinds:
                labels.append(kind_label(kd.name))
                keys.append(kd.name)
        elif self.graph_mode == GraphMode.types:
            for tn in StandardGraphs.names():
                labels.append(type_label(tn))
                keys.append(tn)
        else:
            labels.append("不接")
            keys.append(String("-"))
            for sc in source_choices(g, gt, self.graph_sel, self.graph_port):
                labels.append(sc.text)
                keys.append(String(sc.node) + "." + sc.port)
        if mode == GraphMode.list:
            if typed:
                self._graph_board(g, gt, lay)
        else:
            var nums = List[String]()  # the node's numeric parameters: one of them is chosen, one - and + change it
            if mode == GraphMode.node:
                for key in keys:
                    if key.startswith("param "):
                        var pk = String(key[byte=6:])
                        if not gt.is_text_param(g.nodes[g.node_index(self.graph_sel)].kind, pk) and _is_number(param_value(g, self.graph_sel, pk)):
                            nums.append(pk)
                if len(nums) > 0 and not (self.graph_param in nums):
                    self.graph_param = nums[0].copy()
            if len(nums) > 0:
                var br = Rect(c.x, c.y + c.h - 64 * k, c.w, 64 * k)
                area.h = max(br.y - area.y, Float32(0))
                var shown = param_value(g, self.graph_sel, self.graph_param)
                var bar = self._bar(br, port_label(self.graph_param), shown, String(), not busy, not busy)
                self.graph_buttons.append(bar[1])
                self.graph_buttons.append(bar[2])
                var way = bar[0]
                if way != 0:
                    var cur = Float64(shown)
                    self.ed.request("graph_set " + String(self.graph_sel) + " " + self.graph_param + " " + String(_round2(cur + 0.1 * Float64(way))))
                    self._log_click("graph param " + ("plus" if way > 0 else "minus"))
            var over = 8 * k if mode == GraphMode.node else Float32(0)
            var top = self.ui.begin_scroll(area, self.graph_scroll, Float32(len(labels)) * row + over + self._under(lay)) + over
            for i in range(len(labels)):
                var r = Rect(c.x if mode == GraphMode.node else area.x, top + Float32(i) * row, c.w if mode == GraphMode.node else area.w, ROW_DP * k)
                var parts = labels[i].split("\n")
                if mode == GraphMode.node and keys[i].startswith("param "):
                    var pk = String(keys[i][byte=6:])
                    if gt.is_text_param(g.nodes[g.node_index(self.graph_sel)].kind, pk):
                        self._graph_text_row(g, r, pk, busy, k)
                        continue
                    if pk in nums:
                        self.graph_rows.append(r)
                        var look = cell_look(self.skin, port_label(pk))
                        if pk == self.graph_param:
                            look.edge = BLUE
                            look.edge_px = 2 * k
                            look.fill = SURF3
                        if self.ui.face(r, param_value(g, self.graph_sel, pk), look):
                            self.graph_param = pk
                            self._log_click("graph value " + pk)
                        continue
                self.graph_rows.append(r)
                var hit = False
                if len(parts) == 2:
                    var look = cell_look(self.skin, String(parts[0]))
                    hit = self.ui.face(r, String(parts[1]), look, not busy)
                else:
                    hit = self._row(r, labels[i], row_look(self.skin, IC_LINK if mode == GraphMode.source else IC_GRAPH), not busy)
                if hit:
                    self._graph_tap(keys[i], g)
            self.ui.end_scroll()
        # what adds and removes: the rail and the top row
        var back = lay.rail_buttons[0]
        if mode == GraphMode.list:
            var ty = self._head_button(lay, 0) if typed else Rect(c.x, c.y, c.w, bh)
            self.graph_buttons.append(lay.rail_buttons[1])
            self.graph_buttons.append(ty)
            if tap == 1 and typed and not busy:
                self.graph_mode = GraphMode.kind
                self.graph_scroll = ScrollState()
                self._log_click("graph add_open")
            if self.ui.face(ty, type_label(g.type_name) if typed else "選擇類型", tool_look(self.skin, IC_TYPE) if typed else button_look(self.skin, IC_TYPE, True), not busy):
                self.graph_mode = GraphMode.types
                self.graph_scroll = ScrollState()
                self._log_click("graph type_open")
            if warn:
                var pr = self._head_button(lay, 1)
                self.graph_buttons.append(pr)
                var look = tool_look(self.skin, IC_WARN)
                look.ink = AMBER
                if self.ui.face(pr, "問題 " + String(len(problems)), look, not busy):
                    self.open_checks()
                    return
            if tap == 0:
                self.page = Page.tabs
                self.panel_open = False
                self._log_click("close")
            return
        self.graph_buttons.append(back)
        if mode == GraphMode.node:
            var rm = self._head_button(lay, 0)
            self.graph_buttons.append(rm)
            var gone = tool_look(self.skin, IC_DELETE)
            gone.ink = RED
            if self.ui.face(rm, "刪除", gone, not busy):
                self.ed.request("graph_remove " + String(self.graph_sel))
                self.graph_mode = GraphMode.list
                self.graph_scroll = ScrollState()
                self._log_click("graph remove")
        if tap == 0:
            self.graph_mode = GraphMode.node if mode == GraphMode.source else GraphMode.list
            self.graph_scroll = ScrollState()
            self._log_click("graph back")

    def _graph_source(self, g: Graph, port: String) -> String:
        """What feeds the chosen node's input, by the node's name."""
        for e in g.edges:
            if e.dst == self.graph_sel and e.dst_port == port:
                return node_title(g, e.src)
        return "沒接"

    def _port(mut self, x: Float32, y: Float32, ink: Color):
        """A port that has no wire: a ring on the card's edge."""
        var k = self.skin.k
        self.ui.list.image(Rect(x - 5 * k, y - 5 * k, 10 * k, 10 * k), DISC, ink)
        self.ui.list.image(Rect(x - 3 * k, y - 3 * k, 6 * k, 6 * k), DISC, BG)

    def _graph_board(mut self, g: Graph, gt: GraphType, lay: A2Layout) raises:
        """The nodes as cards, each right of what feeds it (`board_cells`), with a wire per edge from the source's right edge
        to the input's dot at the left edge, and a ring on every port without one (amber: an input that needs it); a tap on
        a card opens the node. `graph_rows` is in the order of the nodes."""
        var k = self.skin.k
        var cells = board_cells(g)
        var rows = 0
        for q in cells:
            rows = max(rows, q[1] + 1)
        var gx = 22 * k
        var c = lay.content
        var cw = (c.w - 3 * gx - 12 * k) / 4
        var ch = 74 * k
        var pitch = ch + 12 * k
        var top = self.ui.begin_scroll(self._page(lay), self.graph_scroll, Float32(rows) * pitch + 8 * k + self._under(lay)) + 8 * k
        var rects = List[Rect]()
        for q in cells:
            rects.append(Rect(c.x + 6 * k + Float32(q[0]) * (cw + gx), top + Float32(q[1]) * pitch, cw, ch))
        for i in range(len(g.nodes)):
            ref n = g.nodes[i]
            var r = rects[i]
            self.graph_rows.append(r)
            var look = card_look(self.skin, String(), n.id == self.graph_sel)
            if self.ui.face(r, "", look):
                self._graph_tap(String(n.id), g)
            var name = param_value(g, n.id, "name")
            var small = TEXT_SMALL * self.skin.t
            self.ui.text_in(Rect(r.x + 12 * k, r.y + 14 * k, r.w - 20 * k, 20 * k), kind_label(n.kind), 13 * self.skin.t, INK, TextAlign.left, True)
            var sub = name
            if sub.byte_length() == 0:
                for key in param_keys(g, gt, n.id):
                    var v = param_value(g, n.id, key)
                    if v.byte_length() > 0:
                        sub = port_label(key) + " " + v
                        break
            var kd = gt.find(n.kind)
            var has_in = kd >= 0 and len(gt.kinds[kd].inputs) > 0
            # with inputs the value goes to the right, beside the input names
            self.ui.text_in(Rect(r.x + 12 * k, r.y + 38 * k, r.w - 20 * k, 18 * k), sub, small, BLUE, TextAlign.right if has_in else TextAlign.left)
            var used = kd >= 0 and len(gt.kinds[kd].outputs) == 0  # the output node feeds nothing by design
            for e in g.edges:
                used = used or e.src == n.id
            if not used:
                self._port(r.x + r.w, r.y + r.h / 2, MUTED)
            if kd >= 0:  # each input's name beside the dot its wire ends in
                var np = len(gt.kinds[kd].inputs)
                for j in range(np):
                    var py = r.y + _port_y(j, np) * k
                    ref p = gt.kinds[kd].inputs[j]
                    self.ui.text_in(Rect(r.x + 12 * k, py - 9 * k, r.w - 20 * k, 18 * k), port_label(p.name), small, MUTED)
                    var wired = False
                    for e in g.edges:
                        wired = wired or (e.dst == n.id and e.dst_port == p.name)
                    if not wired:
                        self._port(r.x, py, AMBER if p.required else MUTED)
        for e in g.edges:
            var a = g.node_index(e.src)
            var d = g.node_index(e.dst)
            if a < 0 or d < 0:
                continue
            var kd = gt.find(g.nodes[d].kind)
            var at = 0
            var count = 1
            if kd >= 0:
                count = max(len(gt.kinds[kd].inputs), 1)
                for j in range(len(gt.kinds[kd].inputs)):
                    if gt.kinds[kd].inputs[j].name == e.dst_port:
                        at = j
            var ra = rects[a]
            var rd = rects[d]
            self._wire(ra.x + ra.w, ra.y + ra.h / 2, rd.x, rd.y + _port_y(at, count) * k, BLUE, 2 * k)
        self.ui.end_scroll()

    def _graph_tap(mut self, key: String, g: Graph) raises:
        """A row of the graph page was tapped: `key` says which (see `_graph`)."""
        if self.graph_mode == GraphMode.list:
            self.graph_sel = Int(key)
            self.graph_mode = GraphMode.node
            self.graph_scroll = ScrollState()
            self._log_click("graph node " + key)
        elif self.graph_mode == GraphMode.node:
            if key.startswith("in "):
                self.graph_port = String(key[byte=3:])
                self.graph_mode = GraphMode.source
                self.graph_scroll = ScrollState()
                self._log_click("graph input " + self.graph_port)
            else:
                self.ed.request("graph_set " + String(self.graph_sel) + " " + String(key[byte=6:]) + " 0")
                self._log_click("graph param set")
        elif self.graph_mode == GraphMode.kind:
            var id = next_node_id(g)
            self.ed.request("graph_add " + String(id) + " " + key)
            self.graph_sel = id
            self.graph_mode = GraphMode.node
            self.graph_scroll = ScrollState()
            self._log_click("graph add " + key)
        elif self.graph_mode == GraphMode.types:
            self.ed.request("graph_type " + key)
            self.graph_mode = GraphMode.list
            self.graph_scroll = ScrollState()
            self._log_click("graph type " + key)
        else:
            var target = String(self.graph_sel) + "." + self.graph_port
            if key == "-":
                if source_text(g, self.graph_sel, self.graph_port) != String(NONE_TEXT):
                    self.ed.request("graph_disconnect " + target)
            else:
                self.ed.request("graph_wire " + key + " " + target)
            self.graph_mode = GraphMode.node
            self.graph_scroll = ScrollState()
            self._log_click("graph wire " + key)

    def _graph_text_row(mut self, g: Graph, r: Rect, key: String, busy: Bool, k: Float32) raises:
        """A text parameter (the `name` of a clip): the key, then a text field. What is typed stays a draft; Enter, or leaving
        the field, sends one `graph_set`, so a name is one journal line and one undo step, not one per letter. A space
        becomes `_`: a value is one word in a `graph_set` line."""
        var id = "graph " + String(self.graph_sel) + " " + key
        var cur = param_value(g, self.graph_sel, key)
        var shown = self.text_draft if self.text_draft_key == id else cur
        var half = (r.w - 6 * k) * 0.35
        self.graph_rows.append(Rect(r.x, r.y, half, r.h))
        self.ui.text_in(Rect(r.x + 2 * self.skin.k, r.y, half, r.h), port_label(key), TEXT_BODY * self.skin.t, MUTED)
        var field = Rect(r.x + half + 6 * k, r.y, r.w - half - 6 * k, r.h)
        self.text_rects.append(field)
        var next = self.ui.text_field(field, shown, not busy)
        self.text_row_drawn = True
        var at = next.replace(" ", "_")
        if at != shown:
            self.text_draft = at
            self.text_draft_key = id
        if self.text_draft_key == id:
            var elsewhere = self.ui.pressed() and not field.contains(self.ui.mx, self.ui.my)
            if self.ui.key == EditKey.enter or elsewhere or not self.ui.wants_text():
                self._commit_text_draft()
                self.ui.focus = -1  # the field is done: the host's keyboard closes

    def _commit_text_draft(mut self) raises:
        """Send the text being typed as one command, when it changed and is not empty, and drop the draft. The draft key is
        `graph <node> <key>` (a `graph_set`), `sheet <line>` or `dialogue <line>` (a `sheet_replace` or `dialogue_replace`;
        spaces stay: a line has many words)."""
        if self.text_draft_key.byte_length() > 0:
            var draft_key = self.text_draft_key.copy()  # the parts below point into it while `self` changes
            var parts = draft_key.split(" ")
            if len(parts) == 3 and String(parts[0]) == "graph" and self.text_draft.byte_length() > 0:
                var cur = param_value(self.ed.graph, Int(String(parts[1])), String(parts[2]))
                if self.text_draft != cur:
                    self.ed.request("graph_set " + String(parts[1]) + " " + String(parts[2]) + " " + self.text_draft)
                    self._log_click("graph text " + String(parts[2]))
            elif len(parts) == 2 and (String(parts[0]) == "sheet" or String(parts[0]) == "dialogue") and self.text_draft.byte_length() > 0:
                var doc = LineDoc.sheet if String(parts[0]) == "sheet" else LineDoc.dialogue
                var lines = sheet_lines(self.ed.sheet_text if doc == LineDoc.sheet else self.ed.dialogue_text)
                var at = Int(String(parts[1]))
                var text = String(self.text_draft.strip())
                if at >= 0 and at < len(lines) and text != lines[at] and text.byte_length() > 0:
                    var old = state_name(lines[at]) if doc == LineDoc.sheet else String()
                    var new = state_name(text)
                    if old.byte_length() > 0 and new.byte_length() > 0 and len(text.split()) == 2:
                        self._sheet_ask("sheet_state_rename " + String(at) + " " + new)  # the transitions follow the name
                    else:
                        self._sheet_ask(String(parts[0]) + "_replace " + String(at) + " " + text)
                    self._log_click(String(parts[0]) + " text " + String(at))
            elif len(parts) == 3 and (String(parts[0]) == "sheet" or String(parts[0]) == "dialogue"):
                self._field_set(String(parts[0]), Int(String(parts[1])), Int(String(parts[2])), String(self.text_draft.strip()))
            elif len(parts) == 3 and String(parts[0]) == "table" and self.table_sel >= 0 and self.table_sel < len(self.ed.tables):
                var text = String(self.text_draft.strip())
                if text.byte_length() > 0:
                    self._table_ask("table_set " + self.ed.tables[self.table_sel].name + " " + String(parts[1]) + " " + String(parts[2]) + " " + text)
                    self._log_click("table text " + String(parts[2]))
        self.text_draft = String()
        self.text_draft_key = String()

    def _check_refresh(mut self):
        """The scene's problems, redone only when a command changed the scene (an undo step, a redo, a loaded file) or
        the bodies changed: a 600-row table parses in about 1.5 ms, too slow for every frame."""
        var key = String(self.ed.edits) + "/" + String(len(self.ed.order)) + "/" + String(len(self.ed.redo_order)) + "/" + String(len(self.ed.world.bodies()))
        key += "/" + String(len(self.ed.shelf.blobs)) + "/" + String(len(self.ed.shelf.sources)) + "/" + String(len(self.ed.tables))
        if key == self.check_key:
            return
        self.check_key = key
        var t0 = perf_counter_ns()
        try:
            self.check_issues = scene_issues(self.ed, table_views(self.ed))
        except e:
            self.check_issues = List[SceneIssue]()
            self.check_issues.append(SceneIssue.at(Severity.error, IssueTarget.none(), "檢查失敗：" + String(e)))
        self.check_issues = group_issues(self.check_issues)
        self.check_ms = Float64(perf_counter_ns() - t0) / 1e6

    def open_checks(mut self):
        """問題: the page of the scene's problems (step 14c, T38), from the status chip. A tap on a row opens where the
        problem is; a row's button (刪除) runs its fix as one command (one undo step)."""
        self.panel_open = True
        self.page = Page.check
        self.check_scroll = ScrollState()
        self.close_popup()
        self._log_click("checks")

    def _go_line(mut self, doc: LineDoc, line: Int) raises:
        """Open the page of lines at the event or section that holds `line` (0-based)."""
        self.open_sheet(doc)
        var lines = sheet_lines(self.ed.sheet_text if doc == LineDoc.sheet else self.ed.dialogue_text)
        var at = min(line, len(lines) - 1)
        while at > 0 and not (is_header(lines[at]) if doc == LineDoc.sheet else is_section(lines[at])):
            at -= 1
        if at >= 0 and at < len(lines):
            self.sheet_at = at
            self.sheet_mode = SheetMode.event

    def _check_go(mut self, i: Int) raises:
        """Open the page where problem i is: the event sheet or dialogue at the event or section holding the line, the
        node graph, a table's cell, the asset list."""
        var go = self.check_issues[i].go.copy()
        match go:
            case .none():
                pass
            case .sheet(line):
                self._go_line(LineDoc.sheet, line)
            case .dialogue(line):
                self._go_line(LineDoc.dialogue, line - 1)  # the dialogue's lines are counted from 1
            case .graph():
                if self.page != Page.graph:
                    self.open_graph()
            case .table(table, entry, field):
                if table < len(self.ed.tables):
                    if self.page != Page.table:
                        self.open_table()
                    self.table_sel = table
                    self.table_mode = TableMode.grid
                    self._table_refresh()
                    if case .some(f) = self.table_view.schema.find(field):
                        if self.table_view.entry(entry):
                            self.table_entry = entry.copy()
                            self.table_field = f
                            self.table_mode = TableMode.cell
            case .asset(_):
                self.page = Page.tabs
                self.tab = Tab.assets
                self.panel_open = True
        self._log_click("check go " + String(i))

    def _checks(mut self, lay: A2Layout) raises:
        var k = lay.k
        self._head(lay, "問題")
        if self.ui.face(lay.close, "", plain_look(self.skin, IC_CLOSE)):
            self.panel_open = False
            self.page = Page.tabs
            self._log_click("close")
        var c = lay.content
        var row = ROW_DP * k
        var fix_w = 96 * k
        var heat = self._foot(lay)
        var view = self._over(lay, heat)
        var total = Float32(len(self.check_issues)) * row
        if len(self.check_issues) == 0:
            self.ui.text_in(Rect(c.x, c.y + 20 * k, c.w, 24 * k), "沒有問題", TEXT_BODY * self.skin.t, MUTED, TextAlign.center)
        var top = self.ui.begin_scroll(view, self.check_scroll, total)
        var lo = max(0, Int((view.y - top) / row) - 1)
        var hi = min(len(self.check_issues), lo + Int(view.h / row) + 3)
        var go = -1
        var fix = -1
        for i in range(lo, hi):
            ref s = self.check_issues[i]
            var y = top + Float32(i) * row
            var has_fix = s.fix.byte_length() > 0
            var r = Rect(view.x, y, view.w - (fix_w if has_fix else 0), row)
            self.check_rows.append(r)
            var ink = RED if s.severity == Severity.error else AMBER
            var ipx = 20 * k
            var said = s.text.copy()
            var fix_label = s.fix_label.copy()
            var hit = self.ui.face(r, "", row_look(self.skin))
            self.ui.list.image(Rect(r.x + 12 * k, r.y + (r.h - ipx) / 2, ipx, ipx), icon_id(IC_WARN, ipx), ink)
            self._two_lines(Rect(r.x + 40 * k, r.y, r.w - 46 * k, r.h), said)
            if hit:
                go = i
            if has_fix:
                var fr = Rect(r.x + r.w, y, fix_w, row)
                self.check_buttons.append(fr)
                var look = plain_look(self.skin, menu_icon(fix_label))
                look.ink = BLUE
                if self.ui.face(fr, fix_label, look, not self.ed.playing):
                    fix = i
            self._rule(Rect(view.x, y, view.w, row))
        self.ui.end_scroll()
        self.check_buttons.append(heat)
        if self.ui.face(heat, "效能", button_look(self.skin, IC_CLOCK)):
            self.page = Page.heat
            self._log_click("heat")
        if fix >= 0:
            self.ed.request(self.check_issues[fix].fix)
            self._log_click("check fix " + String(fix))
        elif go >= 0:
            self._check_go(go)

    def open_table(mut self):
        """資料表: the page of data tables (step 14a, T35 / T36). A second call closes it."""
        if self.page == Page.table and self.panel_open:
            self.page = Page.tabs
            self.panel_open = False
            return
        self.panel_open = True
        self.page = Page.table
        self.table_mode = TableMode.list if self.table_sel < 0 or self.table_sel >= len(self.ed.tables) else self.table_mode
        if self.table_mode == TableMode.cell:
            self.table_mode = TableMode.grid
        self.table_since = len(self.ed.messages)
        self.table_scroll = ScrollState()
        self.close_popup()
        self._log_click("table")

    def pick_table(mut self):
        """開啟 .table: ask the host for a `.table` file; once one is picked the same button asks for its `.schema`. Two taps,
        not one tap and two dialogs: a browser opens a picker only right after a tap or a key, and the time spent in the
        first dialog uses that up."""
        self.file_id += 1
        if self.table_picked.byte_length() > 0:
            self.schema_pick_id = self.file_id
            self.file_out.append(FileRequest.open(self.file_id, ".schema"))
            return
        self.table_pick_id = self.file_id
        self.schema_pick_id = -1
        self.file_out.append(FileRequest.open(self.file_id, ".table"))

    def table_file(mut self, result: FileResult) raises:
        """A picked `.table` asks for its `.schema`; the schema makes one `table_open data/<name>.schema <sha>
        data/<name>.table <sha>`. The bytes go to the shelf first (by SHA-256), as an imported asset's do."""
        if result.id == self.table_pick_id:
            self.table_pick_id = -1
            if result.status != FILE_OK:
                return
            if not result.name.endswith(".table"):
                self.say(result.name + "：不是 .table 檔")
                return
            var sha = self.ed.shelf.put_blob(result.bytes.copy())
            self.table_picked = "data/" + result.name + " " + sha
            return
        self.schema_pick_id = -1
        var picked = self.table_picked.copy()
        self.table_picked = String()
        if result.status != FILE_OK or picked.byte_length() == 0:
            return
        if not result.name.endswith(".schema"):
            self.say(result.name + "：不是 .schema 檔")
            return
        var sha = self.ed.shelf.put_blob(result.bytes.copy())
        self.table_wait = len(self.ed.tables)
        self._table_ask("table_open data/" + result.name + " " + sha + " " + picked)
        self._log_click("table open")

    def _picked_schema(self) -> String:
        """The `.schema` the picked `.table` needs: `data/weapons.table <sha>` -> `weapons.schema`."""
        var sp = self.table_picked.find(" ").or_else(-1)
        var path = String(self.table_picked[byte = 5 : sp]) if sp > 5 else String()
        return String(path[byte = : max(path.byte_length() - 6, 0)]) + ".schema"

    def _table_ask(mut self, line: String):
        self.table_since = len(self.ed.messages)
        self.ed.request(line)

    def _table_refresh(mut self):
        """The parse and the listed order of the shown table, redone only when the tables, the search or the sort changed:
        600 entries x 14 fields parse in about 17 ms, too slow for every frame."""
        var key = String(len(self.ed.table_past)) + "/" + String(len(self.ed.table_future)) + "/" + String(self.table_sel) + "/" + String(len(self.ed.shelf.blobs))
        if self.table_sel >= 0 and self.table_sel < len(self.ed.tables):
            key += "/" + self.ed.tables[self.table_sel].table_sha + "/" + String(len(self.ed.tables[self.table_sel].keys))
            for v in self.ed.tables[self.table_sel].values:
                key += "/" + String(v.byte_length())
        if key != self.table_view_key:
            self.table_view_key = key
            self.table_order_key = String()
            self.table_view_error = String()
            if self.table_sel >= 0 and self.table_sel < len(self.ed.tables):
                try:
                    self.table_view = self.ed.table_view_of(self.table_sel)
                except e:
                    self.table_view = TableView(self.ed.tables[self.table_sel].name)
                    self.table_view_error = String(e)
            else:
                self.table_view = TableView(String())
        var okey = self.table_query + "/" + String(self.table_sort) + "/" + String(self.table_desc) + "/" + String(self.table_bad_only)
        if okey != self.table_order_key:
            self.table_order_key = okey
            self.table_order = table_order(self.table_view, self.table_query, self.table_sort, self.table_desc, self.table_bad_only)

    def _table_base_text(self, entry: String, field: Int) raises -> Tuple[String, Bool]:
        """What the file says for one cell, and whether that value is legal (重設 sends it back)."""
        var txt = self.ed.table_texts(self.table_sel)
        var base = table_view(self.ed.tables[self.table_sel].name, txt[0], txt[1], List[String](), List[String]())
        guard case .some(e) = base.entry(entry) else:
            return (String(), False)
        if field < 0 or field >= base.fields():
            return (String(), False)
        var c = base.cell(e, field)
        return (c.text, c.error.byte_length() == 0)

    def _table(mut self, lay: A2Layout) raises:
        """資料表: the game's data tables (docs/data-tables.md) as lists, no drag (step 14a). 列表: one row per open table
        (problems, edited cells) and 開啟資料表 (then 開啟 its `.schema`). A table: a search field, two
        value columns at a time (< and >) whose heads sort (小到大, 大到小, off), only the visible rows drawn, a red cell where
        `ludens check` refuses it, an amber one where it was edited, 問題 (only the rows with one), 匯出 (the `.table` with
        the edits written in). A cell: its error, a text field (Enter sends one `table_set`), the words of an enumeration, true /
        false, - / + for numbers, 重設 (back to the file's value). Commands: editor/builtin_table.mojo; the model:
        editor/table_edit.mojo."""
        var k = lay.k
        var busy = self.ed.playing
        if self.table_wait >= 0:
            if len(self.ed.tables) > self.table_wait:  # the table_open ran: show the new table
                self.table_sel = len(self.ed.tables) - 1
                self.table_mode = TableMode.grid
                self.table_sort = -1
                self.table_col = 0
                self.table_query = String()
                self.table_bad_only = False
                self.table_scroll = ScrollState()
                self.table_wait = -1
            elif len(self.ed.messages) > self.table_since and self.ed.messages[len(self.ed.messages) - 1].startswith("table_open"):
                self.table_wait = -1  # refused, or it replaced a table of the same name
        if self.table_sel >= len(self.ed.tables):
            self.table_sel = -1  # closed, or an undo took it away
        if self.table_mode != TableMode.list and self.table_sel < 0:
            self.table_mode = TableMode.list
        self._table_refresh()
        var view = self.table_view.copy()
        if self.table_mode != TableMode.list and self.table_mode != TableMode.grid and (view.entry(self.table_entry) is None or self.table_field >= view.fields()):
            self.table_mode = TableMode.grid  # the entry went away
        var mode = self.table_mode  # a tap changes self.table_mode: the rows after it still belong to this frame's page
        var nf = view.fields()
        var tap = self.rail_hit
        var head = String()
        var sub = String()
        var warn = False
        if mode == TableMode.list:
            head = "資料表"
        elif mode == TableMode.sim:
            head = "模擬掉落 · " + _entry_name(view, view.entry(self.table_entry).value())
            sub = view.schema.fields[self.table_field].name
        elif mode == TableMode.seq:
            head = _entry_name(view, view.entry(self.table_entry).value()) + " · " + String(len(self.table_seq)) + " 次"
        elif mode == TableMode.grid:
            head = view.name
            sub = (String(len(self.table_order)) + " / " if len(self.table_order) != len(view.ids) else String()) + String(len(view.ids)) + " 列"
        else:
            head = _entry_name(view, view.entry(self.table_entry).value()) + " · " + view.schema.fields[self.table_field].name
        if busy:
            sub = "試玩中"
            warn = True
        elif self.table_view_error.byte_length() > 0 and mode != TableMode.list:
            sub = self.table_view_error
            warn = True
        elif len(self.ed.messages) > self.table_since and self.ed.messages[len(self.ed.messages) - 1].startswith("table_"):
            sub = self.ed.messages[len(self.ed.messages) - 1]
            warn = True
        self._head(lay, head, sub, 4 if mode == TableMode.grid else 0, AMBER if warn else MUTED)
        if self.ui.face(lay.close, "", plain_look(self.skin, IC_CLOSE)):
            self._commit_text_draft()
            self.page = Page.tabs
            self.panel_open = False
            self._log_click("close")
            return
        var c = lay.content
        var gap = 6 * k
        var bh = 56 * k
        var row = ROW_DP * k
        if mode == TableMode.list:
            var foot = self._foot(lay)
            var area = self._over(lay, foot)
            var half = self.table_picked.byte_length() > 0  # a `.table` is picked, its `.schema` is not yet
            var top = self.ui.begin_scroll(area, self.table_scroll, Float32(len(self.ed.tables) + (1 if half else 0)) * row)
            for i in range(len(self.ed.tables)):
                var r = Rect(area.x, top + Float32(i) * row, area.w, row)
                var t = self.ed.tables[i].copy()
                var text = String()
                if self.ed.shelf.blob_index(t.table_sha) < 0 or self.ed.shelf.blob_index(t.schema_sha) < 0:
                    text = "沒有載入"
                elif i == self.table_sel and self.table_view_error.byte_length() == 0 and view.bad_cells > 0:
                    text = "問題 " + String(view.bad_cells)
                if len(t.keys) > 0:
                    text += ("　" if text.byte_length() > 0 else "") + "已改 " + String(len(t.keys))
                self.table_rows.append(r)
                if self._row(r, t.name, row_look(self.skin, IC_TABLE, text, i == self.table_sel)):
                    self.table_sel = i
                    self.table_mode = TableMode.grid
                    self.table_sort = -1
                    self.table_col = 0
                    self.table_query = String()
                    self.table_bad_only = False
                    self.table_scroll = ScrollState()
                    self._log_click("table " + t.name)
            if half:
                var look = row_look(self.skin, IC_TABLE, "缺 " + self._picked_schema())
                look.note_ink = AMBER
                _ = self._row(Rect(area.x, top + Float32(len(self.ed.tables)) * row, area.w, row), String(self._picked_schema().removesuffix(".schema")), look, False)
            self.ui.end_scroll()
            var none = len(self.ed.tables) == 0
            if none and not half:
                self.ui.text_in(Rect(area.x, area.y + 20 * k, area.w, 24 * k), "沒有資料表", TEXT_BODY * self.skin.t, MUTED, TextAlign.center)
            var q = c.w if none else (c.w - gap) / 2
            var open = Rect(c.x, foot.y, q, bh)
            self.table_buttons.append(open)
            var label = "開啟 " + self._picked_schema() if half else String("開啟資料表")
            if self.ui.face(open, label, button_look(self.skin, IC_OPEN, none or half), not busy and self.table_pick_id < 0 and self.schema_pick_id < 0):
                self.pick_table()
                self._log_click("table pick")
            var close = Rect(c.x + q + gap, foot.y, q if not none else 0, bh)
            self.table_buttons.append(close)
            if not none and self.ui.face(close, "關閉", button_look(self.skin, IC_CLOSE), not busy and self.table_sel >= 0):
                self._table_ask("table_close " + self.ed.tables[self.table_sel].name)
                self.table_sel = -1
                self._log_click("table close")
            if tap == 0:
                self.page = Page.tabs
                self.panel_open = False
                self._log_click("close")
            return
        if mode == TableMode.grid:
            # one row: the search field over the id column, then as many column heads as fit 116 dp each, at least two
            var page = self._page(lay)
            var idw = min(c.w * 0.34, 190 * k)
            var cols = max(min(Int((c.w - idw) / (116 * k + gap)), nf), 2)
            var cw = (c.w - idw - Float32(cols) * gap) / Float32(cols)
            var sr = Rect(page.x, page.y, c.x + idw - page.x, bh)
            self.table_rows.append(sr)
            self.ui.list.fill(Rect(page.x, page.y, page.w, bh), SURF2)
            var query = self.table_query.copy()
            var typed = self._search(sr, query)
            self.text_row_drawn = True
            if typed != self.table_query:
                self.table_query = typed
                self.table_scroll = ScrollState()
            if self.table_col > max(nf - cols, 0):
                self.table_col = max(nf - cols, 0)
            for j in range(cols):
                var f = self.table_col + j
                var hr = Rect(c.x + idw + gap + Float32(j) * (cw + gap), page.y, cw, bh)
                self.table_buttons.append(hr)
                if f >= nf:
                    continue
                var name = view.schema.fields[f].name
                var hl = plain_look(self.skin)
                hl.pad = 12 * k
                var fk = view.schema.fields[f].kind
                hl.align = TextAlign.right if fk == FieldKind.integer or fk == FieldKind.real else TextAlign.left  # over its column
                if self.table_sort == f:
                    name += " ▼" if self.table_desc else " ▲"
                    hl.ink = BLUE
                if self.ui.face(hr, name, hl):
                    if self.table_sort != f:
                        self.table_sort = f
                        self.table_desc = False
                    elif not self.table_desc:
                        self.table_desc = True
                    else:
                        self.table_sort = -1
                    self.table_scroll = ScrollState()
                    self._log_click("table sort " + view.schema.fields[f].name)
            # the rows: only the visible ones are drawn
            self._rule(Rect(page.x, page.y, page.w, bh))
            var area = Rect(page.x, page.y + bh, page.w, max(page.h - bh, Float32(0)))
            var n = len(self.table_order)
            var pct_sum = 0.0  # 顯示 %: the column's sum over every entry (not only the listed ones)
            if self.table_pct_field >= self.table_col and self.table_pct_field < self.table_col + cols and self.table_pct_field < nf:
                for e2 in range(len(view.ids)):
                    var c2 = view.cell(e2, self.table_pct_field)
                    if c2.has_num and c2.error.byte_length() == 0:
                        pct_sum += c2.num
            var top = self.ui.begin_scroll(area, self.table_scroll, Float32(n) * row + self._under(lay))
            var first = max(Int((area.y - top) / row) - 1, 0)
            var stop = min(n, first + Int(area.h / row) + 3)
            for i in range(first, stop):
                var e = self.table_order[i]
                var y = top + Float32(i) * row
                var idr = Rect(c.x, y, idw, row)
                self._rule(Rect(area.x, y, area.w, row))
                var bad = False
                for f in range(nf):
                    if view.cell(e, f).error.byte_length() > 0:
                        bad = True
                        break
                if bad:
                    self.ui.list.image(Rect(idr.x + 4 * k, idr.y + 20 * k, 16 * k, 16 * k), icon_id(IC_WARN, 16 * k), RED)
                self.ui.text_in(Rect(idr.x + 31 * k, idr.y, idr.w - 33 * k, idr.h), view.ids[e], TEXT_BODY * self.skin.t, INK, TextAlign.left, True)
                for j in range(cols):
                    var f = self.table_col + j
                    if f >= nf:
                        continue
                    var cr = Rect(c.x + idw + gap + Float32(j) * (cw + gap), y, cw, row)
                    var cell = view.cell(e, f)
                    self.table_rows.append(cr)
                    var shown_text = _unquoted(cell.text)
                    if f == self.table_pct_field and cell.has_num and cell.error.byte_length() == 0 and pct_sum > 0:
                        shown_text += " · " + _pct(cell.num / pct_sum)
                    var ink = RED if cell.error.byte_length() > 0 else (AMBER if cell.edited else INK)
                    var hit = self.ui.face(cr, "", plain_look(self.skin))
                    var fk = view.schema.fields[f].kind
                    self.ui.text_in(Rect(cr.x + 12 * k, cr.y, cr.w - 24 * k, cr.h), shown_text, TEXT_BODY * self.skin.t, ink, TextAlign.right if fk == FieldKind.integer or fk == FieldKind.real else TextAlign.left)
                    if hit:
                        self._commit_text_draft()
                        self.table_entry = view.ids[e]
                        self.table_field = f
                        self.table_mode = TableMode.cell
                        self._log_click("table cell " + view.ids[e] + "." + view.schema.fields[f].name)
            self.ui.end_scroll()
            var names = [String(), String(), "問題 " + String(view.bad_cells), String("匯出")]
            var icons = [IC_CHEVLEFT, IC_CHEVRIGHT, IC_WARN, IC_EXPORT]
            for b in range(4):
                var r = self._head_button(lay, 3 - b)
                self.table_buttons.append(r)
                var on = True
                if b == 0:
                    on = self.table_col > 0
                elif b == 1:
                    on = self.table_col + cols < nf
                elif b == 3:
                    on = self.table_view_error.byte_length() == 0
                var hl = tool_look(self.skin, icons[b], b == 2 and self.table_bad_only)
                if b == 2 and view.bad_cells > 0 and not self.table_bad_only:
                    hl.ink = RED
                if self.ui.face(r, names[b], hl, on):
                    if b == 0:
                        self.table_col = max(self.table_col - cols, 0)
                    elif b == 1:
                        self.table_col = min(self.table_col + cols, max(nf - cols, 0))
                    elif b == 2:
                        self.table_bad_only = not self.table_bad_only
                        self.table_scroll = ScrollState()
                    else:
                        self.export_table()
                    self._log_click("table " + ("columns <" if b == 0 else ("columns >" if b == 1 else names[b])))
            self.table_buttons.append(lay.rail_buttons[0])
            if tap == 0:
                self.table_mode = TableMode.list
                self.table_scroll = ScrollState()
                self._log_click("table back")
            return
        if mode == TableMode.sim or mode == TableMode.seq:
            self._table_sim_page(lay, view, mode)
            return
        # TableMode.cell
        var e = view.entry(self.table_entry).value()  # the page closes when the entry goes
        var f = self.table_field
        var fd = view.schema.fields[f].copy()
        var cell = view.cell(e, f)
        var ey = c.y
        if cell.error.byte_length() > 0:
            var er = Rect(c.x, ey, c.w, 26 * k)
            self.ui.list.image(Rect(er.x + 2 * k, er.y + 5 * k, 16 * k, 16 * k), icon_id(IC_WARN, 16 * k), RED)
            self.ui.text_in(Rect(er.x + 24 * k, er.y, er.w - 24 * k, er.h), table_reason(cell.error), TEXT_SMALL * self.skin.t, RED)
            ey += 26 * k
        var stepped = (fd.kind == FieldKind.integer or fd.kind == FieldKind.real) and cell.has_num  # - and + at the two ends of the field
        gap = GRID_DP * k
        row = bh + gap
        var fr = Rect(c.x + (bh + gap if stepped else 0), ey + 6 * k, c.w - (2 * (bh + gap) if stepped else 0), bh)
        var id = "table " + self.table_entry + " " + fd.name
        var shown = self.text_draft if self.text_draft_key == id else cell.text
        self.text_rects.append(fr)
        self.table_rows.append(fr)
        var list_kind = fd.kind == FieldKind.list
        var next = self.ui.text_field(fr, shown, not busy and not list_kind)
        self.text_row_drawn = True
        if next != shown:
            self.text_draft = next
            self.text_draft_key = id
        if self.text_draft_key == id:
            var elsewhere = self.ui.pressed() and not fr.contains(self.ui.mx, self.ui.my)
            if self.ui.key == EditKey.enter or elsewhere or not self.ui.wants_text():
                self._commit_text_draft()
                self.ui.focus = -1
        # quick values: the words, true / false, - / +
        var quick = List[String]()
        var sends = List[String]()
        var fix_label = String()
        var fix_text = String()
        if fd.kind == FieldKind.enumeration:
            for w in fd.values:
                quick.append(w)
                sends.append(w)
        elif fd.kind == FieldKind.boolean:
            quick.append("true")
            sends.append("true")
            quick.append("false")
            sends.append("false")
        elif (fd.kind == FieldKind.integer or fd.kind == FieldKind.real) and cell.has_num:
            var step = 1.0 if fd.kind == FieldKind.integer or abs(cell.num) >= 10 else 0.1
            var lo = cell.num - step
            var hi = cell.num + step
            if fd.has_min:  # an out-of-range value steps back into the range
                lo = max(lo, fd.lo)
                hi = max(hi, fd.lo)
            if fd.has_max:
                hi = min(hi, fd.hi)
                lo = min(lo, fd.hi)
            if fd.has_max and cell.num > fd.hi or fd.has_min and cell.num < fd.lo:  # the nearest value that is allowed
                var near = fd.hi if fd.has_max and cell.num > fd.hi else fd.lo
                fix_label = "改成 " + real_text(near)
                fix_text = String(Int(near)) if fd.kind == FieldKind.integer else real_text(near)
            quick.append("-")
            sends.append(String(Int(lo)) if fd.kind == FieldKind.integer else real_text(lo))
            quick.append("+")
            sends.append(String(Int(hi)) if fd.kind == FieldKind.integer else real_text(hi))
        if fd.optional:
            quick.append("空白")
            sends.append("none")
        var acts = len(quick)  # from here: what does something, after what the cell can be
        if fix_label.byte_length() > 0:
            quick.append(fix_label)
            sends.append(fix_text)
        if fd.kind == FieldKind.integer or fd.kind == FieldKind.real:  # the column as a whole (not a value: no command)
            quick.append("顯示 %")
            sends.append("#pct")
        if fd.kind == FieldKind.integer:
            quick.append("模擬掉落")
            sends.append("#sim")
        var ends = 0
        if stepped:
            ends = 2
        # the values as a grid of cells, then one row of buttons
        var foot = self._foot(lay)
        var qy = fr.y + bh + 8 * k
        var area = Rect(c.x, qy, c.w, max(foot.y - FOOT_GAP_DP * k - qy, Float32(0)))
        var per = 2 if acts - ends <= 2 else 3
        var qw = (c.w - Float32(per - 1) * gap) / Float32(per)
        var values_h = Float32((acts - ends + per - 1) // per) * row + (6 * k if acts > ends else 0)
        var apart = BUTTON_GAP_DP * k
        var in_row = Float32(max(len(quick) - acts, 2))
        var aw = (c.w - (in_row - 1) * apart) / in_row
        var top = area.y
        for i in range(len(quick)):
            if i == ends:
                top = self.ui.begin_scroll(area, self.table_scroll, values_h + (bh + 8 * k if len(quick) > acts else 0))
            var at = i - ends
            var r = Rect(c.x + Float32(at % per) * (qw + gap), top + Float32(at // per) * row, qw, bh)
            if i < ends:
                r = Rect(c.x if i == 0 else c.x + c.w - bh, fr.y, bh, bh)
            elif i >= acts:
                r = Rect(c.x + Float32(i - acts) * (aw + apart), top + values_h, aw, bh)
            self.table_buttons.append(r)
            var view_only = sends[i].startswith("#")
            var icon: Optional[Int] = None
            if quick[i] == "-":
                icon = IC_MINUS
            elif quick[i] == "+":
                icon = IC_ADD
            elif sends[i] == "#sim":
                icon = IC_DICE
            var on = i >= ends and i < acts and sends[i] == cell.text or sends[i] == "#pct" and self.table_pct_field == f
            var look = button_look(self.skin, icon, in_grid=i < acts, chosen=on)
            if self.ui.face(r, String() if icon == IC_MINUS or icon == IC_ADD else quick[i], look, view_only or not busy):
                if sends[i] == "#pct":
                    self.table_pct_field = -1 if self.table_pct_field == f else f
                elif sends[i] == "#sim":
                    self.table_mode = TableMode.sim
                    self.table_scroll = ScrollState()
                elif sends[i] != cell.text:
                    self._table_ask("table_set " + view.name + " " + self.table_entry + " " + fd.name + " " + sends[i])
                self._log_click("table quick " + quick[i])
        if len(quick) > ends:
            self.ui.end_scroll()
        var q = (c.w - apart) / 2
        var back = Rect(c.x, foot.y, q, bh)
        self.table_buttons.append(back)
        if self.ui.face(back, "重設", button_look(self.skin, IC_UNDO), not busy and cell.edited):
            var base = self._table_base_text(self.table_entry, f)
            if base[1]:
                self._table_ask("table_set " + view.name + " " + self.table_entry + " " + fd.name + " " + base[0])
            else:
                self.say("重設：檔案裡的值不合法")
            self._log_click("table restore")
        var ret = Rect(c.x + q + apart, foot.y, q, bh)
        self.table_buttons.append(ret)
        if self.ui.face(ret, "完成", button_look(self.skin, IC_CHECK, True)) or tap == 0:
            self._commit_text_draft()
            self.table_mode = TableMode.grid
            self._log_click("table back")

    def _sim_weights(self, view: TableView) -> Tuple[List[Int], String]:
        """The column of the cell's field as integer weights, one per entry in file order; or why it cannot be."""
        var w = List[Int]()
        var f = self.table_field
        for e in range(len(view.ids)):
            var c = view.cell(e, f)
            if not c.has_num or c.error.byte_length() > 0 or c.num < 0 or Float64(Int(c.num)) != c.num:
                return (List[Int](), view.ids[e] + " 的 " + view.schema.fields[f].name + " 不是 0 以上的整數")
            w.append(Int(c.num))
        return (w^, String())

    def _table_sim_page(mut self, lay: A2Layout, view: TableView, mode: TableMode) raises:
        """模擬掉落 (step 14b, T37): the cell's column read as drop weights, the cell's entry as the drop; 1000, 1 萬 or 10 萬
        runs of kills until it drops, rolled as ludens-core `LootTable.roll` rolls (editor/table_sim.mojo), from a fixed
        seed. The page lists the chance of one kill, the mean, the median, 90 % and the worst 1 % (99 %); 最差 1 % shows
        that run drop by drop. A view: nothing is changed or journaled."""
        var k = lay.k
        var c = lay.content
        var gap = 6 * k
        var bh = 56 * k
        var row = (ROW_DP + 4) * k
        var tap = self.rail_hit
        var e = view.entry(self.table_entry).value()  # the page closes when the entry goes
        var wv = self._sim_weights(view)
        var weights = wv[0].copy()
        var key = self.table_view_key + "/" + String(self.table_field) + "/" + self.table_entry + "/" + String(self.table_sim_runs)
        if self.table_sim.runs > 0 and key != self.table_sim_key:
            self.table_sim = LootSim()  # the table or the choice changed: the numbers are stale
        if mode == TableMode.seq:
            var per = 4  # a grid: the whole run in a few screens
            var cw = (c.w - Float32(per - 1) * gap) / Float32(per)
            var ph = 40 * k
            var n = len(self.table_seq)
            var area = self._page(lay)
            var top = self.ui.begin_scroll(area, self.table_scroll, Float32((n + per - 1) // per) * ph + 8 * k + self._under(lay)) + 8 * k
            var first = max(Int((area.y - top) / ph) - 1, 0) * per
            var stop = min(n, first + (Int(area.h / ph) + 3) * per)
            for i in range(first, stop):
                var r = Rect(c.x + Float32(i % per) * (cw + gap), top + Float32(i // per) * ph, cw, ph)
                self.table_rows.append(r)
                var got = self.table_seq[i] == e
                if got:
                    self.ui.list.fill(r, NOW_FILL)
                self.ui.text_in(Rect(r.x + 10 * k, r.y, r.w * 0.4, r.h), String(i + 1), TEXT_SMALL * self.skin.t, MUTED)
                self.ui.text_in(Rect(r.x + r.w * 0.3, r.y, r.w * 0.7 - 10 * k, r.h), _entry_name(view, self.table_seq[i]), TEXT_BODY * self.skin.t, GREEN if got else INK, TextAlign.right, got)
            self.ui.end_scroll()
            self.table_buttons.append(lay.rail_buttons[0])
            if tap == 0:
                self.table_mode = TableMode.sim
                self.table_scroll = ScrollState()
                self._log_click("table seq back")
            return
        var total = 0
        for w in weights:
            total += w
        var line = String()
        if len(weights) == 0:
            line = wv[1]
        else:
            line = "掉落率 " + _pct(Float64(weights[e]) / Float64(max(total, 1)))
        self.ui.text_in(Rect(c.x + 2 * k, c.y, c.w, 26 * k), line, TEXT_BODY * self.skin.t, INK, TextAlign.left, True)
        var y = c.y + 26 * k + gap
        var counts = List[Int]()
        counts.append(1000)
        counts.append(10000)
        counts.append(100000)
        var names = List[String]()
        names.append("1000 次")
        names.append("1 萬次")
        names.append("10 萬次")
        var q = (c.w - 3 * gap) / 4
        var many = Rect(c.x, y, 3 * q + 2 * gap, bh)
        self._track(many, 3)
        for i in range(3):
            var r = self._part(many, i, 3)
            self.table_buttons.append(r)
            if self.ui.face(r, names[i], segment_look(self.skin, counts[i] == self.table_sim_runs)):
                self.table_sim_runs = counts[i]
                self._log_click("table sim runs " + String(counts[i]))
        var run = Rect(c.x + 3 * (q + gap), y, q, bh)
        self.table_buttons.append(run)
        var can = len(weights) > 0 and weights[e] > 0
        if self.ui.face(run, "執行", button_look(self.skin, IC_DICE, True), can and (self.table_sim.runs == 0 or self.table_sim.finished())):
            self.table_sim = loot_sim_start(weights, e, self.table_sim_runs, SIM_SEED)
            self.table_sim_ms = 0
            self.table_sim_key = self.table_view_key + "/" + String(self.table_field) + "/" + self.table_entry + "/" + String(self.table_sim_runs)
            self._log_click("table sim run")
        y += bh + gap
        if self.table_sim.runs > 0 and not self.table_sim.finished():
            var t0 = perf_counter_ns()
            self.table_sim.step(SIM_FRAME_DRAWS)
            self.table_sim_ms += Float64(perf_counter_ns() - t0) / 1e6
            self.ui.text_in(Rect(c.x + 2 * k, y, c.w, 26 * k), "模擬中 " + String(self.table_sim.done) + " / " + String(self.table_sim.runs), TEXT_BODY * self.skin.t, MUTED)
        elif self.table_sim.runs > 0:
            # the worst 1 % first, as the one button; the rest as 26 dp lines: a 390 dp landscape panel has room for both
            var s = self.table_sim.copy()
            var left = Rect(c.x, y, c.w * 0.42, max(c.y + c.h - y, Float32(0)))
            var wr = Rect(left.x, y, left.w, bh)
            self.table_rows.append(wr)
            var wl = cell_look(self.skin, "99 %")
            wl.edge = AMBER
            wl.edge_px = 1.5 * k
            if self.ui.face(wr, _kills_text(s.percentile(0.99)), wl, s.worst_run >= 0):
                self.table_seq = loot_sequence(weights, SIM_SEED, s.worst_run, s.kills[s.worst_run])
                self.table_mode = TableMode.seq
                self.table_scroll = ScrollState()
                self._log_click("table sim worst")
            self.ui.list.image(Rect(wr.x + wr.w - 28 * k, wr.y + (wr.h - 18 * k) / 2, 18 * k, 18 * k), icon_id(IC_CHEVRIGHT, 18 * k), MUTED)
            var caps = ["中位數", "90 %", "平均"]
            var vals = [_kills_text(s.percentile(0.5)), _kills_text(s.percentile(0.9)), real_text(Float64(Int(s.mean * 10 + 0.5)) / 10) + " 次"]
            var lh = min(48 * k, (left.h - bh) / 4)
            var ly = y + bh + gap
            for i in range(3):
                var lr = Rect(left.x, ly + Float32(i) * lh, left.w, lh)
                self.table_rows.append(lr)
                self.ui.text_in(Rect(lr.x + 2 * k, lr.y, lr.w * 0.62, lr.h), caps[i], TEXT_BODY * self.skin.t, MUTED)
                self.ui.text_in(Rect(lr.x + lr.w * 0.6, lr.y, lr.w * 0.4 - 4 * k, lr.h), vals[i], TEXT_VALUE * self.skin.t, INK, TextAlign.right, True)
            if s.capped > 0:
                self.ui.text_in(Rect(left.x + 2 * k, ly + 3 * lh, left.w, 24 * k), "未掉落 " + String(s.capped), TEXT_SMALL * self.skin.t, AMBER)
            # how many of the runs took how many kills, up to the worst 1 %; what is past it is the last, amber bar
            var plot = Rect(left.x + left.w + 16 * k, y, c.w - left.w - 16 * k, left.h)
            self.ui.list.fill(plot, BG)
            var bins = 24
            var hist = List[Int](length=bins, fill=0)
            var span = max(s.percentile(0.99), 1)
            for v in s.kills:
                hist[min((v * (bins - 1)) // span, bins - 1)] += 1
            var most = 1
            for h in hist:
                most = max(most, h)
            var bw = (plot.w - 24 * k) / Float32(bins)
            var base = plot.y + plot.h - 26 * k
            for i in range(bins):
                var bhh = max((plot.h - 60 * k) * Float32(hist[i]) / Float32(most), Float32(1))
                self.ui.list.fill(Rect(plot.x + 12 * k + Float32(i) * bw, base - bhh, bw - 2 * k, bhh), AMBER if i == bins - 1 else PRIMARY)
            var small = TEXT_SMALL * self.skin.t
            self.ui.text_in(Rect(plot.x + 12 * k, plot.y + 6 * k, plot.w - 24 * k, 20 * k), "掉落所需次數", small, MUTED)
            self.ui.text_in(Rect(plot.x + 12 * k, base + 3 * k, plot.w / 2, 20 * k), "0", small, MUTED)
            self.ui.text_in(Rect(plot.x + plot.w / 2, base + 3 * k, plot.w / 2 - 12 * k, 20 * k), String(span), small, MUTED, TextAlign.right)
        self.table_buttons.append(lay.rail_buttons[0])
        if tap == 0:
            self.table_mode = TableMode.cell
            self.table_scroll = ScrollState()
            self._log_click("table sim back")

    def export_table(mut self) raises:
        """匯出: the shown table's `.table` with the edited cells written in (comments and order kept)."""
        if self.table_sel < 0 or self.table_sel >= len(self.ed.tables):
            return
        var t = self.ed.tables[self.table_sel].copy()
        var txt = self.ed.table_texts(self.table_sel)
        var out = apply_overrides(txt[1], t.name, t.keys, t.values)
        self.file_id += 1
        self.file_out.append(FileRequest.save(self.file_id, t.name + ".table", List[UInt8](out.as_bytes())))

    def _sheet_ask(mut self, line: String):
        self.sheet_since = len(self.ed.messages)
        self.sheet_edit = -1
        self.sheet_field = -1
        self.ed.request(line)

    def _doc_cmd(self) -> String:
        return String("sheet") if self.sheet_doc == LineDoc.sheet else String("dialogue")

    def _doc_head(self, line: String) -> Bool:
        return is_header(line) if self.sheet_doc == LineDoc.sheet else is_section(line)

    def _doc_span(self, lines: List[String], at: Int) -> Int:
        return event_span(lines, at) if self.sheet_doc == LineDoc.sheet else section_span(lines, at)

    def _typed_field(mut self, r: Rect, shown: String) raises -> String:
        """The part being typed: a blue frame round a square field, so it keeps the shape of the row or cell it stands in."""
        var o = 2 * self.skin.k
        self.ui.list.fill(Rect(r.x - o, r.y - o, r.w + 2 * o, r.h + 2 * o), BLUE)
        return self.ui.text_field(r, shown, True)

    def _doc_line(mut self, r: Rect, at: Int, line: String, words: String, look: Look, busy: Bool) raises:
        """One line of the text: what it says; a tap turns it into a text field with the line itself. Enter, or a
        tap elsewhere, sends one `<sheet|dialogue>_replace`."""
        self.sheet_rows.append(r)
        self.text_rects.append(r)
        if self.sheet_edit != at or busy:
            if self.ui.face(r, words, look, not busy):
                self._commit_text_draft()
                self.sheet_edit = at
                self.sheet_focus = True
                self._log_click(self._doc_cmd() + " edit " + String(at))
            return
        if self.sheet_focus:
            self.sheet_focus = False
            self.ui.focus = self.ui.counter  # the field below
            self.ui.caret = line.byte_length()  # cut to the text's end by the field
        var id = self._doc_cmd() + " " + String(at)
        var shown = self.text_draft if self.text_draft_key == id else line
        var next = self._typed_field(r, shown)
        self.text_row_drawn = True
        if next != shown:
            self.text_draft = next
            self.text_draft_key = id
        var elsewhere = self.ui.pressed() and not r.contains(self.ui.mx, self.ui.my)
        if self.ui.key == EditKey.enter or elsewhere or not self.ui.wants_text():
            if self.text_draft_key == id:
                self._commit_text_draft()
            self.sheet_edit = -1
            self.ui.focus = -1

    def _machine_of(self, lines: List[String], at: Int) -> String:
        """The state machine that line `at` is in, or an empty string."""
        var h = at
        while h >= 0 and h < len(lines) and not is_header(lines[h]):
            h -= 1
        return machine_name(lines[h]) if h >= 0 and h < len(lines) and is_machine(lines[h]) else String()

    def _field_set(mut self, cmd: String, at: Int, j: Int, text: String) raises:
        """Write one part of a line back as one command (one undo step)."""
        var lines = sheet_lines(self.ed.sheet_text if cmd == "sheet" else self.ed.dialogue_text)
        if at < 0 or at >= len(lines):
            return
        var fs = line_fields(lines[at], self._machine_of(lines, at) if cmd == "sheet" else String())
        if j < 0 or j >= len(fs) or (text.byte_length() == 0 and fs[j].mark.byte_length() == 0):
            return
        var new = with_field(lines[at], fs[j], text)
        if new == lines[at]:
            return
        if fs[j].kind == LineFieldKind.name:
            self._sheet_ask("sheet_state_rename " + String(at) + " " + text)  # the transitions follow the name
        else:
            self._sheet_ask(cmd + "_replace " + String(at) + " " + new)
        self.sheet_edit = at  # the line stays open: its other parts are often next
        self._log_click(cmd + " field " + String(at) + " " + String(j))

    def _field_tap(mut self, lines: List[String], at: Int, j: Int, f: LineField) raises:
        """A tap on a part: a comparison or a state takes the next one, a body the selected one, the rest is typed."""
        self._commit_text_draft()
        var cmd = self._doc_cmd()
        var cur = f.text(lines[at])
        if f.kind == LineFieldKind.op:
            self._field_set(cmd, at, j, next_op(cur))
        elif f.kind == LineFieldKind.state:
            for h in range(len(lines)):
                if is_machine(lines[h]) and machine_name(lines[h]) == f.of:
                    var names = machine_states(lines, h)
                    for i in range(len(names)):
                        if names[i] == cur:
                            self._field_set(cmd, at, j, names[(i + 1) % len(names)])
                            break
                    break
        elif f.kind == LineFieldKind.body:
            var hs = self.ed.world.bodies()
            var i = -1
            if len(self.ed.selection) == 1:
                for b in range(len(hs)):
                    if hs[b] == self.ed.selection[0]:
                        i = b
            if i >= 0:
                self._field_set(cmd, at, j, "@" + String(i))
            else:
                self.toast = "先選取一個物件"
                self.toast_left = TOAST_FRAMES
        else:
            self.sheet_field = j
            self.sheet_focus = True
            self._log_click(cmd + " edit " + String(at) + " " + String(j))

    def _open_px(self, line: String) -> Float32:
        """How much taller a line is while it is open: its parts four to a row, then its buttons."""
        var n = 0 if self.ed.playing else len(line_fields(line))
        return (Float32((n + 3) // 4) * (56 + GRID_DP) + 68) * self.skin.k

    def _line_card(mut self, r: Rect, at: Int, line: String, words: String, look: Look, busy: Bool) raises:
        """A line as a row, a state as a box of the board. A tap opens it: its parts become cells and its buttons show, and it
        says only what kind of line it is (a state keeps its name); another tap closes it."""
        self.sheet_rows.append(r)
        var on = self.sheet_edit == at
        var l = look.copy()
        var says = words
        if line.startswith("state "):
            if on:
                l.edge = BLUE
                l.edge_px = 2 * self.skin.k
        elif on:
            l.fill = SURF3
            says = line_kind(line)
            l.note = String()
        if self.ui.face(r, says, l, not busy or line.startswith("go ")):
            self._commit_text_draft()
            self.sheet_edit = -1 if on else at
            self.sheet_field = -1
            self._log_click(self._doc_cmd() + (" close " if on else " open line ") + String(at))
        if not on and not line.startswith("state "):
            self._rule(r)
        if line.startswith("go ") and self._break_on(line):
            self.break_rows.append(at)
            var d = 12 * self.skin.k
            self.ui.list.image(Rect(r.x + r.w - d - 14 * self.skin.k, r.y + (r.h - d) / 2, d, d), DISC, RED)

    def _line_open(mut self, r: Rect, lines: List[String], at: Int, busy: Bool, no_delete: Bool = False) raises:
        """Under an open line, on the same band: its parts as one grid, then 中斷點 (a transition) and 刪除."""
        var k = self.skin.k
        var cmd = self._doc_cmd()
        var line = lines[at].copy()
        var y = r.y
        var grid = GRID_DP * k
        self.ui.list.fill(self._wide(r), SURF3)
        if not busy:
            var fs = line_fields(line, self._machine_of(lines, at) if cmd == "sheet" else String())
            var n = len(fs)
            for j in range(n):
                var row = j // 4
                var in_row = min(n - row * 4, 4)
                var w = (r.w + grid) / Float32(in_row)
                var x = r.x + Float32(j % 4) * w
                var cw = w - grid
                if cmd == "dialogue" and n == 2:  # who speaks is short, the line is long
                    var a = r.w * 0.28
                    x = r.x if j == 0 else r.x + a + grid
                    cw = a if j == 0 else r.w - a - grid
                var cell = Rect(x, y + Float32(row) * (56 * k + grid), cw, 56 * k)
                self.field_cells.append(cell)
                var text = fs[j].text(line)
                if self.sheet_field == j:
                    if self.sheet_focus:
                        self.sheet_focus = False
                        self.ui.focus = self.ui.counter  # the field below
                        self.ui.caret = text.byte_length()  # cut to the text's end by the field
                    var id = cmd + " " + String(at) + " " + String(j)
                    var shown = self.text_draft if self.text_draft_key == id else text
                    self.text_rects.append(cell)
                    var next = self._typed_field(cell, shown)
                    self.text_row_drawn = True
                    if next != shown:
                        self.text_draft = next
                        self.text_draft_key = id
                    var elsewhere = self.ui.pressed() and not cell.contains(self.ui.mx, self.ui.my)
                    if self.ui.key == EditKey.enter or elsewhere or not self.ui.wants_text():
                        if self.text_draft_key == id:
                            self._commit_text_draft()
                        self.sheet_field = -1
                        self.ui.focus = -1
                    continue
                var says = self._named(text).replace(GAP, " ")
                if fs[j].kind == LineFieldKind.op:
                    says = op_text(text)
                if text.byte_length() == 0:
                    says = "不限" if j == 1 else "沒有"
                var look = cell_look(self.skin, fs[j].label, True)
                if text.byte_length() == 0:
                    look.ink = MUTED
                if self.ui.face(cell, says, look):
                    self._field_tap(lines, at, j, fs[j])
            y += Float32((n + 3) // 4) * (56 * k + grid)
        y += 6 * k
        var bw = min(170 * k, (r.w - BUTTON_GAP_DP * k) / 2)
        var x = r.x
        if line.startswith("go "):
            var b = Rect(x, y, bw, 52 * k)
            var on = self._break_on(line)
            self.break_buttons.append(b)
            var d = 14 * k
            var look = button_look(self.skin, lit=True)
            look.align = TextAlign.left
            look.pad = 16 * k + d
            var hit = self.ui.face(b, "　中斷點", look)
            self.ui.list.image(Rect(b.x + 16 * k, b.y + (b.h - d) / 2, d, d), DISC, RED if on else MUTED)
            if not on:  # a ring: not set
                self.ui.list.image(Rect(b.x + 18 * k, b.y + (b.h - d) / 2 + 2 * k, d - 4 * k, d - 4 * k), DISC, SURF)
            if hit:
                self._sheet_ask("sheet_break " + String(at))
                self._log_click("sheet break " + String(at))
            x += bw + BUTTON_GAP_DP * k
        if not busy and not no_delete:
            var b = Rect(x, y, bw, 52 * k)
            self.line_buttons.append(b)
            var look = button_look(self.skin, IC_DELETE, lit=True)
            look.ink = RED
            var state = line.startswith("state ")
            if self.ui.face(b, "刪除狀態" if state else "刪除", look):
                self._commit_text_draft()
                self._sheet_ask(("sheet_state_delete " if state else cmd + "_delete ") + String(at))
                self.sheet_edit = -1
                self._log_click(cmd + (" state delete" if state else " line delete"))

    def _column(mut self, r: Rect, words: List[String], ink: Color):
        """Words one to a line; past EVENT_LINES the last line counts the rest."""
        var h = EVENT_LINE_DP * self.skin.k
        var n = len(words)
        var shown = n if n <= EVENT_LINES else EVENT_LINES - 1
        for i in range(shown):
            self.ui.text_in(Rect(r.x, r.y + Float32(i) * h, r.w, h), words[i].replace(GAP, " "), TEXT_BODY * self.skin.t, ink)
        if shown < n:
            self.ui.text_in(Rect(r.x, r.y + Float32(shown) * h, r.w, h), "+" + String(n - shown), TEXT_BODY * self.skin.t, MUTED)

    def _event_row(mut self, r: Rect, block: List[String], dot: Bool) raises -> Bool:
        """An event of the list: what has to hold on the left, what it does on the right, one to a line; the line between the
        two runs through all the events, as in a table."""
        var k = self.skin.k
        var hit = self._row(r, "", row_look(self.skin))
        var ifs = event_conditions(block)
        var dos = event_actions(block)
        if len(dos) == 0:
            dos.append("—")
        var rows = min(max(len(ifs), len(dos)), EVENT_LINES)
        var y = r.y + (r.h - Float32(rows) * EVENT_LINE_DP * k) / 2
        var mid = r.x + r.w * 0.48
        self._column(Rect(r.x + 12 * k, y, mid - r.x - 22 * k, 0), ifs, INK)
        self.ui.list.fill(Rect(mid, r.y, max(k, Float32(1)), r.h), SURF3)
        self._column(Rect(mid + 12 * k, y, r.x + r.w - mid - (Float32(36) if dot else Float32(22)) * k, 0), dos, INK)
        return hit

    def _delete_block(mut self, r: Rect, label: String, span: Int, busy: Bool) raises:
        """The last row of an event, a machine or a section: delete all of it."""
        self.sheet_buttons.append(r)
        var look = row_look(self.skin, IC_DELETE)
        look.ink = RED
        if self._row(self._wide(r), label, look, not busy):
            self._commit_text_draft()
            self._sheet_ask(self._doc_cmd() + "_delete " + String(self.sheet_at) + " " + String(span))
            self._sheet_show(SheetMode.list)
            self._log_click(self._doc_cmd() + " delete block")

    def _sheet_show(mut self, mode: SheetMode):
        """Another view of the page: its list starts at the top, no line is open."""
        self.sheet_mode = mode
        self.sheet_scroll = ScrollState()
        self.sheet_edit = -1
        self.sheet_field = -1
        self.sheet_sel = -1

    def _break_button(mut self, r: Rect, at: Int, line: String, label: Bool = False) raises:
        """Sets or clears a breakpoint on a line, while playing too."""
        var on = self._break_on(line)
        if on and at not in self.break_rows:  # an open card shows its mark and this button
            self.break_rows.append(at)
        self.break_buttons.append(r)
        var hit: Bool
        if label:
            var look = tool_look(self.skin, IC_PAUSE)
            look.icon = DISC  # a round dot: 暫停 has the two bars
            look.icon_px = 16 * self.skin.k
            look.ink = RED if on else MUTED
            hit = self.ui.face(r, "中斷點", look)
            if not on:  # a ring: a full dot is a breakpoint that is set
                var d = look.icon_px - 4 * self.skin.k
                var mid = r.y + (r.h - 3 * self.skin.k - look.size) / 2  # the icon sits over its label (Ui.face, column)
                self.ui.list.image(Rect(r.x + (r.w - d) / 2, mid - d / 2, d, d), DISC, BG)
        else:
            hit = self._icon_button(r, IC_PAUSE, RED if on else MUTED)
        if hit:
            self._commit_text_draft()
            self._sheet_ask("sheet_break " + String(at))
            self._log_click("sheet break " + String(at))

    def _sheet(mut self, lay: A2Layout) raises:
        """事件表 and 對話: a text of lines as rows that say it in words (editor/sheet_words.mojo), no drag anywhere. The event
        sheet (game/eventsheet.mojo) is events of `when` / `do` lines and state machines; the dialogue
        (game/dialogue_text.mojo) is `=== sections` of lines, `*` choices and `->` / `~` steps.

        The list: one row per event (`_event_row`: conditions, actions), machine or section. Its page: one row per line,
        an event's under 條件 and 動作; a machine's states are a board with a line for every transition, then the
        transitions. The rail's first three buttons are the page's: back, and what can be added (`_page_rail`); they list
        lines that parse (`_insert` at the end of the block). A refused edit
        (the text no longer parses) leaves the text and the history as they were, and the line under the title says why.
        Lines: editor/sheet_edit.mojo; commands: editor/builtin_sheet.mojo, editor/builtin_dialogue.mojo.

        A tap on a line opens it (`_line_open`): its parts as cells (`field_cells`) and its 刪除 (`line_buttons`).
        `sheet_buttons` holds 刪除 of the whole block (the list's last row), then what adds (rail, top row), back (rail)."""
        var k = lay.k
        var tap = self.rail_hit
        var dlg = self.sheet_doc == LineDoc.dialogue
        var cmd = self._doc_cmd()
        var lines = sheet_lines(self.ed.dialogue_text if dlg else self.ed.sheet_text)
        var busy = self.ed.playing
        self.state_now_row = -1
        self.state_flash_row = -1
        self.break_rows = List[Int]()
        self.break_buttons = List[Rect]()
        if self.sheet_mode != SheetMode.list and (self.sheet_at < 0 or self.sheet_at >= len(lines) or not self._doc_head(lines[self.sheet_at])):
            self._sheet_show(SheetMode.list)  # the event or section went away (an undo)
            tap = -1
        var mode = self.sheet_mode  # a tap changes self.sheet_mode: the rows after it still belong to this frame's page
        var machine = mode != SheetMode.list and not dlg and is_machine(lines[self.sheet_at])
        var span = self._doc_span(lines, self.sheet_at) if mode != SheetMode.list else 0
        # the top row
        var title = String("對話") if dlg else String("事件表")
        var sub = String()
        if mode == SheetMode.event:
            title = "對話 · " + section_name(lines[self.sheet_at]) if dlg else (line_words(lines[self.sheet_at]) if machine else event_name(lines[self.sheet_at]))
        elif mode == SheetMode.pick:
            title = "新增轉換 · " + ("從" if self.go_from.byte_length() == 0 else self.go_from + " →")
        elif mode == SheetMode.add and self.sheet_add == 3:
            title = "新增轉換 · " + self.go_from + " → " + self.go_to
        elif mode == SheetMode.add:
            title = ("新增台詞" if self.sheet_add == 0 else ("新增選項" if self.sheet_add == 1 else "新增動作")) if dlg else ("新增條件" if self.sheet_add == 0 else "新增動作")
        var sub_ink = MUTED
        if busy:
            sub = "試玩中"
            sub_ink = AMBER
        elif len(self.ed.messages) > self.sheet_since and self.ed.messages[len(self.ed.messages) - 1].startswith(cmd + "_"):
            sub = self.ed.messages[len(self.ed.messages) - 1]
            sub_ink = AMBER
        var head_buttons = 0
        if mode == SheetMode.event:
            head_buttons = 0 if machine else 1
        if self.ui.face(lay.close, "", plain_look(self.skin, IC_CLOSE)) or (mode == SheetMode.list and tap == 0):
            self._commit_text_draft()
            self.page = Page.tabs
            self.panel_open = False
            self._log_click("close")
            return
        if mode != SheetMode.event:
            self._head(lay, title, sub, 0, sub_ink)
        else:
            var look = plain_look(self.skin)
            look.align = TextAlign.left
            look.under = True
            look.bold = True
            look.size = TEXT_TITLE * self.skin.t
            look.note = sub
            look.note_ink = sub_ink
            look.pad = 0.5
            self._doc_line(self._head_title(lay, head_buttons), self.sheet_at, lines[self.sheet_at], title, look, busy)
        var c = lay.content
        var gap = GRID_DP * k
        var area = self._page(lay)
        var under = self._under(lay)
        if mode == SheetMode.list:
            var pitch = 58 * k
            var at = List[Int]()
            for i in range(len(lines)):
                if self._doc_head(lines[i]):
                    at.append(i)
            var vars = len(self.ed.play_sheet.var_names) if busy and not dlg and self.ed.play_sheet_on else 0
            var hs = List[Float32]()  # an event is as tall as its longer column
            var all = Float32(0)
            for i in range(len(at) + vars):
                var h = pitch
                if not dlg and i < len(at) and not is_machine(lines[at[i]]):
                    h = max(h, Float32(min(event_rows(lines, at[i], self._doc_span(lines, at[i])), EVENT_LINES)) * EVENT_LINE_DP * k + 20 * k)
                hs.append(h)
                all += h
            if len(at) + vars == 0:
                self.ui.text_in(Rect(c.x, c.y + 20 * k, c.w, 24 * k), "沒有對話" if dlg else "沒有事件", TEXT_BODY * self.skin.t, MUTED, TextAlign.center)
            var y = self.ui.begin_scroll(area, self.sheet_scroll, all + under)
            for i in range(len(at) + vars):
                var r = Rect(area.x, y, area.w, hs[i])
                y += hs[i]
                self.sheet_rows.append(r)
                if r.y > area.y + area.h or r.y + r.h < area.y:
                    self.ui.counter += 1  # out of view: not worded, but the rows after it keep their ids
                    continue
                if i >= len(at):  # while playing: every variable, a tap watches it
                    var vn = self.ed.play_sheet.var_names[i - len(at)]
                    var watched = False
                    for w in self.ed.watches:
                        watched = watched or w == vn
                    var look = row_look(self.skin, IC_EYE if watched else IC_SLIDERS, String(self.ed.play_sheet.var_values[i - len(at)]), watched)
                    look.note_size = TEXT_BODY * self.skin.t
                    if self._row(r, "變數 " + vn, look):
                        self._sheet_tap("var " + vn, lines)
                    continue
                var n = self._doc_span(lines, at[i])
                var block = List[String]()
                var dot = False  # a breakpoint inside
                for j in range(at[i], at[i] + n):
                    block.append(lines[j] if dlg else self._named(lines[j]))
                    dot = dot or self._break_on(lines[j])
                var event = not dlg and not is_machine(block[0])
                var name = String()
                var note = String()
                var lit = False
                if dlg:
                    name = section_name(block[0]) if is_section(block[0]) else String("開頭")
                    for j in range(1, n):  # its first line said by someone, else its first line
                        if not block[j].startswith("*") and block[j].find(":").or_else(-1) > 0:
                            note = dialogue_words(block[j])[0]
                            break
                    if note.byte_length() == 0:
                        note = dialogue_words(block[1])[0] if n > 1 else String("沒有台詞")
                elif not event:
                    var states = machine_states(lines, at[i])
                    name = line_words(block[0])
                    note = String(len(states)) + " 狀態 " + String(n - 1 - len(states)) + " 轉換"
                    if busy and self.ed.play_sheet_on:
                        if case .some(mi) = self.ed.play_sheet.machine(machine_name(block[0])):
                            note = "目前 " + self.ed.play_sheet.machines[mi].state()
                            lit = True
                var look = item_look(self.skin, note)
                if lit:
                    look.note_ink = GREEN
                    look.fill = NOW_FILL
                if self._event_row(r, block, dot) if event else self._row(r, name, look):
                    self._sheet_tap(String(at[i]), lines)
                if dot:
                    var d = 12 * k
                    self.ui.list.image(Rect(r.x + r.w - d - 14 * k, r.y + (r.h - d) / 2, d, d), DISC, RED)
            self.ui.end_scroll()
            for b in range(1 if dlg else 2):
                self.sheet_buttons.append(lay.rail_buttons[b + 1])
            if tap > 0:
                var line = ("=== " + next_section_name(lines)) if dlg else ("event " + String(next_event_id(lines)))
                if tap == 2:
                    line = "machine " + next_machine_name(lines)
                self._sheet_ask(cmd + "_insert " + String(len(lines)) + " " + line)
                self.sheet_at = len(lines)
                self._sheet_show(SheetMode.event)
                self._log_click(cmd + (" add head" if tap == 1 else " add machine"))
            return
        if mode == SheetMode.event:
            if machine:
                self._machine(lay, lines, span, busy)
            else:
                var pitch = 56 * k
                var open = self.sheet_edit
                var more = self._open_px(lines[open]) if open > self.sheet_at and open < self.sheet_at + span else Float32(0)
                var heads = 0  # 條件, 動作: above the first line and wherever the kind changes
                if not dlg:
                    for i in range(1, span):
                        var at = self.sheet_at + i
                        if i == 1 or lines[at].startswith("do ") != lines[at - 1].startswith("do "):
                            heads += 1
                var top = self.ui.begin_scroll(area, self.sheet_scroll, Float32(span - 1) * pitch + Float32(heads) * HEAD_DP * k + more + 64 * k + under)
                var y = top
                if span == 1:
                    self.ui.text_in(Rect(c.x, y + 6 * k, c.w, 44 * k), "沒有內容", TEXT_BODY * self.skin.t, MUTED, TextAlign.center)
                    y += pitch
                for i in range(1, span):
                    var at = self.sheet_at + i
                    var does = lines[at].startswith("do ")
                    if not dlg and (i == 1 or does != lines[at - 1].startswith("do ")):
                        y = self._group(c, y, "動作" if does else "條件")
                    var inset = 24 * k if dlg and lines[at].startswith("*") else Float32(0)
                    var words = String()
                    var look: Look
                    if dlg:
                        var w = dialogue_words(lines[at])
                        words = w[0]
                        look = item_look(self.skin, w[1])
                        if lines[at].startswith("*"):
                            look.bold = False
                            look.icon_px = 20 * k
                            look.icon = icon_id(IC_LIST, look.icon_px)
                    else:
                        words = self._said(lines[at])
                        look = row_look(self.skin, line_icon(lines[at]))
                    look.pad += inset
                    self._line_card(Rect(area.x, y, area.w, pitch), at, lines[at], words, look, busy)
                    y += pitch
                    if at == open and more > 0:
                        self._line_open(Rect(c.x, y, c.w, more), lines, at, busy)
                        y += more
                self._delete_block(Rect(c.x, y + 8 * k, c.w, 56 * k), "刪除對話" if dlg else "刪除事件", span, busy)
                self.ui.end_scroll()
            self.sheet_buttons.append(lay.rail_buttons[1])
            self.sheet_buttons.append(lay.rail_buttons[2])
            var add = tap - 1 if tap > 0 else -1
            if dlg:
                var st = self._head_button(lay, 0)
                self.sheet_buttons.append(st)
                var look = tool_look(self.skin, IC_ADD)
                look.ink = MUTED
                if self.ui.face(st, "動作", look, not busy):
                    add = 2
            elif not machine:
                self._break_button(self._head_button(lay, 0), self.sheet_at, lines[self.sheet_at], True)
            self.sheet_buttons.append(lay.rail_buttons[0])
            if tap >= 0 or add >= 0:
                self._commit_text_draft()
                if tap == 0:
                    self._sheet_show(SheetMode.list)
                elif machine and add == 0:
                    self._sheet_ask(cmd + "_insert " + String(state_insert_at(lines, self.sheet_at)) + " state " + next_state_name(lines, self.sheet_at))
                elif machine:
                    self.go_from = String()
                    self.go_to = String()
                    self._sheet_show(SheetMode.pick)
                else:
                    self.sheet_add = add
                    self._sheet_show(SheetMode.add)
            return
        if mode == SheetMode.pick:
            var names = List[String]()
            for st in machine_states(lines, self.sheet_at):
                if st != self.go_from:
                    names.append(st)
            var cw = (c.w - 3 * gap) / 4
            var pitch = 56 * k + gap
            var top = self.ui.begin_scroll(area, self.sheet_scroll, Float32((len(names) + 3) // 4) * pitch + 8 * k + under) + 8 * k
            for i in range(len(names)):
                var r = Rect(c.x + Float32(i % 4) * (cw + gap), top + Float32(i // 4) * pitch, cw, 56 * k)
                self.sheet_rows.append(r)
                if self.ui.face(r, names[i], button_look(self.skin, in_grid=True)):
                    self._sheet_tap(names[i], lines)
            self.ui.end_scroll()
        else:
            var ts = dialogue_templates(self.sheet_add) if dlg else sheet_templates(self.sheet_add != 1)
            var pitch = 56 * k
            var top = self.ui.begin_scroll(area, self.sheet_scroll, Float32(len(ts)) * pitch + under)
            for i in range(len(ts)):
                var r = Rect(area.x, top + Float32(i) * pitch, area.w, pitch)
                self.sheet_rows.append(r)
                var words = String()
                var note = String()
                if dlg:
                    var w = dialogue_words(ts[i])
                    words = w[0]
                    note = w[1]
                else:
                    words = template_name(ts[i])
                if self._row(r, words, row_look(self.skin, IC_LIST if dlg and self.sheet_add == 1 else line_icon(ts[i]), note)):
                    self._sheet_tap(ts[i], lines)
            self.ui.end_scroll()
        self.sheet_buttons.append(lay.rail_buttons[0])
        if tap == 0:
            self._sheet_show(SheetMode.event)
            self.go_from = String()
            self.go_to = String()
            self._log_click(cmd + " back")

    def _machine(mut self, lay: A2Layout, lines: List[String], span: Int, busy: Bool) raises:
        """A state machine's page: its states four to a row with a line for every transition, the tapped state's 刪除, then one
        row per transition. While playing the state it is in is green and the transition it took is lit for a moment."""
        var k = lay.k
        var c = lay.content
        var gap = 26 * k  # room for the lines between two states
        var bw = 56 * k
        var now = String()
        var flash: Optional[Int] = None  # the index of the `go` line among the machine's transitions
        if busy and self.ed.play_sheet_on:
            if case .some(mi) = self.ed.play_sheet.machine(machine_name(lines[self.sheet_at])):
                ref m = self.ed.play_sheet.machines[mi]
                now = m.state()
                if m.changed_tick >= 0 and self.ed.play_sheet.tick - 1 - m.changed_tick < FLASH_FRAMES:
                    flash = m.last_go
        var names = machine_states(lines, self.sheet_at)
        var n = len(names)
        var goes = span - 1 - n
        var cw = (c.w - 3 * gap) / 4
        var sp = 74 * k  # a row of states
        var gp = 56 * k  # a transition
        var rows_h = Float32((n + 3) // 4) * sp
        var sel = self.sheet_sel - self.sheet_at - 1  # the tapped state's index
        var extra = self._open_px(lines[self.sheet_sel]) + 8 * k if sel >= 0 and sel < n and not busy else Float32(0)
        var open = self.sheet_edit
        var more = self._open_px(lines[open]) if open > self.sheet_at + n and open < self.sheet_at + span else Float32(0)
        var wide = self._page(lay)
        var top = self.ui.begin_scroll(wide, self.sheet_scroll, 6 * k + rows_h + extra + (HEAD_DP * k if goes > 0 else 0) + Float32(goes) * gp + more + 64 * k + self._under(lay)) + 6 * k
        var cells = List[Rect]()
        for i in range(n):
            cells.append(Rect(c.x + Float32(i % 4) * (cw + gap), top + Float32(i // 4) * sp + 2 * k, cw, 56 * k))
        for pass_ in range(2):  # the lit transition over the others
            for g in range(goes):
                if (g == flash) != (pass_ == 1):
                    continue
                var w = lines[self.sheet_at + 1 + n + g].split()
                var a = -1
                var b = -1
                for i in range(n):
                    if len(w) > 2 and names[i] == String(w[1]):
                        a = i
                    if len(w) > 2 and names[i] == String(w[2]):
                        b = i
                if a >= 0 and b >= 0:
                    var ink = AMBER if g == flash else (BLUE if a == sel else Color(0.62, 0.63, 0.66, 1))
                    var back = False  # the way back of an earlier pair
                    for q in range(g):
                        var u = lines[self.sheet_at + 1 + n + q].split()
                        if len(u) > 2 and u[1] == w[2] and u[2] == w[1]:
                            back = True
                    self._link(cells[a], cells[b], ink, (Float32(3) if g == flash else Float32(1.6)) * k, back)
        for i in range(n):
            var at = self.sheet_at + 1 + i
            var look = card_look(self.skin, "起始" if i == 0 else String(), i == sel)
            look.pad = 12 * k
            if names[i] == now:
                look.edge = GREEN
                look.edge_px = 2 * k
                look.fill = NOW_FILL
                look.note = "現在"
                self.state_now_row = at
            var was = self.sheet_edit
            self._line_card(cells[i], at, lines[at], names[i], look, busy)
            if self.sheet_edit != was:
                self.sheet_sel = self.sheet_edit
        var y = top + rows_h
        if extra > 0:  # no title row above its parts here (the state's box is it): 8 dp of the band instead
            self.ui.list.fill(Rect(wide.x, y, wide.w, 8 * k), SURF3)
            self._line_open(Rect(c.x, y + 8 * k, c.w, extra - 8 * k), lines, self.sheet_at + 1 + sel, busy)
            y += extra
        if goes > 0:
            y = self._group(c, y, "轉換")
        for g in range(goes):
            var at = self.sheet_at + 1 + n + g
            var w = lines[at].split()
            var look = item_look(self.skin, go_when(self._named(lines[at])).replace(GAP, " "))
            if g == flash:
                look.fill = LIT_FILL
                self.state_flash_row = at
            self._line_card(Rect(wide.x, y, wide.w, gp), at, lines[at], (String(w[1]) + " → " + String(w[2])) if len(w) > 2 else lines[at], look, busy)
            y += gp
            if at == open and more > 0:
                self._line_open(Rect(c.x, y, c.w, more), lines, at, busy)
                y += more
        self._delete_block(Rect(c.x, y + 8 * k, c.w, 56 * k), "刪除狀態機", span, busy)
        self.ui.end_scroll()
        if n == 0:
            self.ui.text_in(Rect(c.x, c.y + 40 * k, c.w, 20 * k), "沒有狀態", TEXT_BODY * self.skin.t, MUTED, TextAlign.center)

    def _watch_line(self) -> String:
        """The watched variables with their values while playing, then where play last stopped on a breakpoint."""
        if not self.ed.playing or not self.ed.play_sheet_on:
            return String()
        var out = String()
        for w in self.ed.watches:
            if out.byte_length() > 0:
                out += " · "
            out += w + " " + String(self.ed.play_sheet.get(w))
        if self.ed.break_line >= 0:
            var lines = sheet_lines(self.ed.play_sheet_text if self.ed.replaying else self.ed.sheet_text)
            if out.byte_length() > 0:
                out += " · "
            out += "停在 " + (self._said(lines[self.ed.break_line]) if self.ed.break_line < len(lines) else String(self.ed.break_line)) + " 幀 " + String(self.ed.break_frame)
        return out^

    def _show_break(mut self):
        """On the 事件表 page, open the event or machine whose line play stopped on."""
        if self.page != Page.sheet or self.sheet_doc == LineDoc.dialogue or self.ed.replaying:
            return
        var lines = sheet_lines(self.ed.sheet_text)
        var at = self.ed.break_line
        while at >= 0 and at < len(lines) and not is_header(lines[at]):
            at -= 1
        if at >= 0 and at < len(lines):
            if self.sheet_at != at or self.sheet_mode != SheetMode.event:
                self.sheet_scroll = ScrollState()
            self.sheet_at = at
            self.sheet_mode = SheetMode.event

    def _break_on(self, line: String) -> Bool:
        for b in self.ed.breaks:
            if b == line:
                return True
        return False

    def _sheet_tap(mut self, key: String, lines: List[String]) raises:
        var cmd = self._doc_cmd()
        if self.sheet_mode == SheetMode.list and key.startswith("var "):  # not the condition `var score >= 1` of the 新增條件 list
            self._sheet_ask("sheet_watch " + String(key[byte=4:]))
            self._log_click("sheet watch " + String(key[byte=4:]))
            return
        if self.sheet_mode == SheetMode.list:
            self.sheet_at = Int(key)
            self._sheet_show(SheetMode.event)
            self._log_click(cmd + " open " + key)
        elif self.sheet_mode == SheetMode.pick:
            if self.go_from.byte_length() == 0:
                self.go_from = key.copy()
            else:
                self.go_to = key.copy()
                self.sheet_add = 3
                self.sheet_mode = SheetMode.add
            self._sheet_show(self.sheet_mode)
            self._log_click(cmd + " pick " + key)
        elif self.sheet_mode == SheetMode.add:
            var at = self.sheet_at + self._doc_span(lines, self.sheet_at)
            var text = key.copy()
            if self.sheet_doc == LineDoc.sheet and self.sheet_add == 3:
                text = "go " + self.go_from + " " + self.go_to + " when " + key
            elif self.sheet_doc == LineDoc.sheet:
                text = ("when " if self.sheet_add == 0 else "do ") + key
            self._sheet_ask(cmd + "_insert " + String(at) + " " + text)
            self._sheet_show(SheetMode.event)
            self._log_click(cmd + " add " + key)

    def _curve(mut self, lay: A2Layout) raises:
        """路徑: the control points as a top-down plot (x right, z down) with the spline through them. A finger on a point
        drags it (one undo step per drag); every move also has buttons: a tap on x, y or z chooses the value the bar
        changes; 新增點 puts a point after the chosen one, 刪除點 removes it. Geometry: editor/curve_view.mojo."""
        var k = lay.k
        if self.ui.face(lay.close, "", plain_look(self.skin, IC_CLOSE)):
            self.page = Page.tabs
            self.panel_open = False
            self.curve_drag = -1
            self._log_click("close")
            return
        var n = len(self.ed.curve)
        var pg = page_layout(lay.content, k, n == 0)
        pg.add = self._head_button(lay, 1)
        pg.remove = self._head_button(lay, 0)
        if self.curve_sel >= n:
            self.curve_sel = n - 1
        if n > 0 and self.curve_sel < 0:
            self.curve_sel = 0
        var sel = self.curve_sel
        var busy = self.ed.playing
        self._head(lay, "路徑", "試玩中" if busy else String(), 2, AMBER)
        if pg.fits:
            var plot = pg.plot
            self.ui.list.fill(plot, BG)
            if self.curve_drag < 0:
                self.curve_view = fit_view(self.ed.curve, plot)
            if n >= 2:
                var line = sample_curve(self.ed.curve, 48)
                var from_ = to_plot(self.curve_view, plot, line[0])
                for j in range(1, len(line)):
                    var s = to_plot(self.curve_view, plot, line[j])
                    self.ui.list.line(from_[0], from_[1], s[0], s[1], 2.5 * k, BLUE, line_image())
                    from_ = s
            for i in range(n):
                var s = to_plot(self.curve_view, plot, self.ed.curve[i])
                var on = i == sel
                var h = (POINT_DP if on else Float32(10)) * k / 2
                self.ui.list.image(Rect(s[0] - h - k, s[1] - h - k, 2 * h + 2 * k, 2 * h + 2 * k), DISC, INK if on else MUTED)
                self.ui.list.image(Rect(s[0] - h, s[1] - h, 2 * h, 2 * h), DISC, PRIMARY if on else SURF3)
                self.curve_dots.append(Rect(s[0] - h, s[1] - h, 2 * h, 2 * h))
                if on:
                    self.ui.text_in(Rect(s[0] - h, s[1] - h, 2 * h, 2 * h), String(i + 1), TEXT_SMALL * self.skin.t, INK, TextAlign.center, True)
                    continue
                var clear = True  # its number goes above it unless another point is that near
                for j in range(n):
                    var o = to_plot(self.curve_view, plot, self.ed.curve[j])
                    clear = clear and (j == i or abs(o[0] - s[0]) > 16 * k or abs(o[1] - s[1]) > 30 * k)
                if clear:
                    self.ui.text_in(Rect(s[0] - 12 * k, s[1] - 24 * k, 24 * k, 16 * k), String(i + 1), TEXT_SMALL * self.skin.t, MUTED, TextAlign.center)
            if n == 0:
                self.ui.text_in(plot, "沒有點", TEXT_BODY * self.skin.t, MUTED, TextAlign.center)
            else:
                self.ui.text_in(Rect(plot.x + 10 * k, plot.y + 6 * k, plot.w, 18 * k), "上視", TEXT_SMALL * self.skin.t, MUTED)
            var mx = min(max(self.ui.mx, plot.x), plot.x + plot.w)
            var my = min(max(self.ui.my, plot.y), plot.y + plot.h)
            if not busy and self.ui.pressed() and plot.contains(self.ui.mx, self.ui.my):
                var hit = nearest(self.ed.curve, self.curve_view, plot, self.ui.mx, self.ui.my, PICK_DP * k)
                if hit >= 0:
                    self.curve_sel = hit
                    sel = hit
                    self.curve_drag = hit
                    self.curve_drag_key += 1
                    self._log_click("curve_pick " + String(hit))
            if self.curve_drag >= 0 and self.curve_drag < n and self.ui.down and not busy:
                var w = to_world(self.curve_view, plot, mx, my)
                var y = self.ed.curve[self.curve_drag][1]
                self.ed.request(
                    "curve_move " + String(self.curve_drag) + " " + String(Float64(w[0])) + " " + String(Float64(y)) + " " + String(Float64(w[1]))
                    + " drag " + String(self.curve_drag_key),
                    self.curve_drag_key,
                )
            elif not self.ui.down:
                self.curve_drag = -1
        if self.ui.face(pg.add, "新增點", tool_look(self.skin, IC_ADD), not busy):
            var np = new_point(self.ed.curve, sel)
            self.ed.request("curve_add " + String(Float64(np[1][0])) + " " + String(Float64(np[1][1])) + " " + String(Float64(np[1][2])) + " " + String(np[0]))
            self.curve_sel = np[0]
            self._log_click("curve add")
        var gone = tool_look(self.skin, IC_DELETE)
        gone.ink = RED
        if self.ui.face(pg.remove, "刪除點", gone, not busy and sel >= 0):
            self.ed.request("curve_delete " + String(sel))
            self.curve_sel = min(sel, n - 2)
            self._log_click("curve delete")
        var none = Rect(0, 0, 0, 0)
        self.curve_rects = [pg.add, pg.remove, none, none, none, none, none, none, pg.plot]
        if n == 0:
            return
        for i in range(3):
            self.curve_rects[2 + i] = pg.cells[i]
            var look = cell_look(self.skin, axis_name(i))
            look.note_ink = axis_ink(i)
            if i == self.curve_axis:
                look.edge = BLUE
                look.edge_px = 2 * k
                look.fill = SURF3
            if self.ui.face(pg.cells[i], _fixed(Float64(self.ed.curve[sel][i])), look):
                self.curve_axis = i
                self._log_click("curve axis " + axis_name(i))
        var a = self.curve_axis
        var step = real_text(Float64(Int(Float64(step_metres(self.curve_step)) * 10 + 0.5)) / 10)
        var bar = self._bar(pg.bar, axis_name(a), _fixed(Float64(self.ed.curve[sel][a])), step, not busy, not busy, axis_ink(a))
        self.curve_rects[5] = bar[1]
        self.curve_rects[6] = bar[2]
        self.curve_rects[7] = bar[3]
        var way = bar[0]
        if way == 2:
            self.curve_step = (self.curve_step + 1) % STEP_COUNT
            self._log_click("curve step")
        elif way != 0:
            var q = nudged(self.ed.curve[sel], a, Real(way) * step_metres(self.curve_step))
            self.ed.request("curve_move " + String(sel) + " " + String(Float64(q[0])) + " " + String(Float64(q[1])) + " " + String(Float64(q[2])))
            self._log_click("curve plus" if way > 0 else "curve minus")

    def _help(mut self, lay: A2Layout) raises:
        """說明: what a finger does, what a key does, and which devices run the editor. Text only."""
        var k = lay.k
        self._head(lay, "說明")
        if self.ui.face(lay.close, "", plain_look(self.skin, IC_CLOSE)):
            self.page = Page.tabs
            self.panel_open = False
            self._log_click("close")
            return
        var c = lay.content
        var table = shortcut_table()
        var fingers = ["點一下", "選取", "單指拖曳", "旋轉視角", "雙指捏合", "縮放", "雙指拖曳", "平移", "長按", "選單"]  # as `gesture` does
        var devices = ["需要 WebGPU 和 wasm memory64", "iPhone、iPad：Safari 沒有 memory64", "Samsung Exynos：Chrome 沒有 WebGPU"]
        var y = self.ui.begin_scroll(self._page(lay), self.help_scroll, (3 * HEAD_DP + 2 * 6 + 3 * 24 + (Float32(len(fingers)) / 2 + Float32(len(table))) * 26) * k + self._under(lay))
        y = self._group(c, y, "觸控")
        for i in range(0, len(fingers), 2):
            self.ui.text_in(Rect(c.x + 2 * k, y, c.w * 0.42, 26 * k), fingers[i], TEXT_BODY * self.skin.t, INK)
            self.ui.text_in(Rect(c.x + c.w * 0.44, y, c.w * 0.55, 26 * k), fingers[i + 1], TEXT_BODY * self.skin.t, MUTED)
            y += 26 * k
        y = self._group(c, y + 6 * k, "鍵盤")
        for sc in table:
            self.ui.text_in(Rect(c.x + 2 * k, y, c.w * 0.42, 26 * k), sc.keys, TEXT_SMALL * self.skin.t, INK)
            self.ui.text_in(Rect(c.x + c.w * 0.44, y, c.w * 0.55, 26 * k), sc.what, TEXT_BODY * self.skin.t, MUTED)
            y += 26 * k
        y = self._group(c, y + 6 * k, "裝置")
        for t in devices:
            self.ui.text_in(Rect(c.x + 2 * k, y, c.w, 24 * k), t, TEXT_BODY * self.skin.t, INK)
            y += 24 * k
        self.ui.end_scroll()

    def _merge(mut self, lay: A2Layout) raises:
        """合併: one row per conflict with whose rows win, the scene's (目前) or the draft file's (草稿); a tap on the row takes
        the other. 全用目前 and 全用草稿 set every row (with more than one), 套用 puts the merge in."""
        var k = lay.k
        self._head(lay, "合併 · " + self.merge_name)
        if self.ui.face(lay.close, "", plain_look(self.skin, IC_CLOSE)):
            self.page = Page.tabs
            self.panel_open = False
            self.merge = Merged()
            self.merge_take = List[Bool]()
            self._log_click("close")
            return
        var c = lay.content
        var row = ROW_DP * k
        var foot = self._foot(lay)
        var page = self._over(lay, foot)
        var y = page.y
        var room = max(Int(page.h / row), 1)
        var names = ["目前", "草稿"]
        var n = len(self.merge.conflicts)
        var shown = 0
        var i = self.merge_top
        while i < n and shown < room:
            ref cf = self.merge.conflicts[i]
            var rr = Rect(page.x, y, page.w, row)
            self.merge_rects.append(rr)
            var label = cf.label.copy()
            var hit = self._row(rr, label, row_look(self.skin))
            var pw = 52 * k
            var both = Rect(rr.x + rr.w - 2 * pw - 10 * k, rr.y + 10 * k, 2 * pw, rr.h - 20 * k)
            self._track(both, 2)
            for j in range(2):
                var part = self._part(both, j, 2)
                var on = self.merge_take[i] == (j == 1)
                if on:
                    self.ui.list.fill(part, SURF3)
                self.ui.text_in(part, names[j], TEXT_BODY * self.skin.t, BLUE if on else INK, TextAlign.center, on)
            if hit:
                self.merge_take[i] = not self.merge_take[i]
                self._log_click("merge_swap " + String(i))
            y += row
            shown += 1
            i += 1
        var by = foot.y
        var bw = (c.w + 6 * k) / 4
        var none = Rect(0, 0, 0, 0)
        var ours_r = Rect(c.x, by, bw - 6 * k, row) if n > 1 else none
        var theirs_r = Rect(c.x + bw, by, bw - 6 * k, row) if n > 1 else none
        var next_r = Rect(c.x + 2 * bw, by, bw - 6 * k, row) if n > room else none
        var apply_r = Rect(c.x + 3 * bw, by, bw - 6 * k, row)
        self.merge_rects.append(apply_r)
        self.merge_rects.append(ours_r)
        self.merge_rects.append(theirs_r)
        self.merge_rects.append(next_r)
        if self.ui.face(apply_r, "套用", button_look(self.skin, None, True)):
            self._log_click("merge_apply")
            self.apply_merge()
            return
        if n > 1 and self.ui.face(ours_r, "全用目前", button_look(self.skin)):
            for j in range(n):
                self.merge_take[j] = False
            self._log_click("merge_all_ours")
        if n > 1 and self.ui.face(theirs_r, "全用草稿", button_look(self.skin)):
            for j in range(n):
                self.merge_take[j] = True
            self._log_click("merge_all_theirs")
        if n > room and self.ui.face(next_r, "下頁 " + String(self.merge_top // room + 1) + "/" + String((n + room - 1) // room), button_look(self.skin)):
            self.merge_top = self.merge_top + room if self.merge_top + room < n else 0
            self._log_click("merge_next")

    def _hit_list(mut self, k: Float32) raises:
        var r = self.popup
        self._menu_back(r)
        var row = ROW_DP * k
        var n = min(len(self.popup_hits), Int((r.h - 16 * k) / row))
        for i in range(n):
            var hit = self.popup_hits[i]
            var rec = body_record(self.ed.world, hit.handle)
            var rr = Rect(r.x + k, r.y + 8 * k + Float32(i) * row, r.w - 2 * k, row)
            if self.ui.face(rr, body_name(rec.kind, hit.handle), row_look(self.skin, body_icon(rec.kind), String(), i == 0)):
                self.ed.request("select " + String(hit.handle))
                self.panel_open = True
                self.tab = Tab.props
                self.page = Page.tabs
                self.close_popup()
                self._log_click("hit_list_pick " + String(hit.handle))
                return

    def console_commands(self) -> List[CommandSpec]:
        var out = List[CommandSpec]()
        for n in Standard.names():
            out.append(CommandSpec(n, "<args>", 0, MAX_ARGS))
        out.append(CommandSpec("undo", "", 0, 0))
        out.append(CommandSpec("redo", "", 0, 0))
        out.append(CommandSpec("save", "", 0, 0))
        return out^

    def run_command(mut self, line: ConsoleLine) raises -> String:
        var text = line.name
        for a in line.args:
            text += " " + a
        if not self.line(text):
            raise Error(self.ed.messages[len(self.ed.messages) - 1])
        return String()

    def scene(mut self) raises -> List[DrawItem]:
        var t0 = perf_counter_ns()
        var out = self._scene()
        var prev = (self.seg_at + HEAT_FRAMES - 1) % HEAT_FRAMES  # the frame `step_input` just closed
        self.seg_ms[prev * SEG_COUNT + SEG_SCENE] = Float64(perf_counter_ns() - t0) / 1e6
        return out^

    def _scene(mut self) raises -> List[DrawItem]:
        var out = List[DrawItem]()
        var picked = Set[Int64]()  # one lookup per body: a box selection can hold 10000
        for h in self.ed.selection:
            picked.add(h)
        var tint = SELECTED_MIX if len(self.ed.selection) <= FRAMES_MOST else SELECTED_MIX_MANY
        for hb in self.ed.world.bodies():
            if self.visibility(hb) == Visibility.hide:
                continue
            var rec = body_record(self.ed.world, hb)
            var color = STATIC_COLOR if rec.is_static else BODY_COLOR
            if hb in picked:
                color = color * (1 - tint) + SELECTED_COLOR * tint
            var kind = 1 if rec.kind == BODY_SPHERE else (2 if rec.kind == BODY_CAPSULE else 0)
            var size = rec.size
            var m = self.ed.materials.of_body(hb)
            if m < 0:
                out.append(DrawItem(kind, rec.pos, Float64(rec.rot.x), Float64(rec.rot.y), Float64(rec.rot.z), Float64(rec.rot.w), size, color))
                continue
            ref d = self.ed.materials.defs[m]  # step 6b: its draw material; a selected body keeps it, tinted
            var mc = Vec3(Real(d.r), Real(d.g), Real(d.b), 0.0)
            if hb in picked:
                mc = mc * (1 - tint) + SELECTED_COLOR * tint
            out.append(DrawItem(
                kind, rec.pos, Float64(rec.rot.x), Float64(rec.rot.y), Float64(rec.rot.z), Float64(rec.rot.w), size, mc,
                material=d.kind, layer=d.layer, roughness=Float32(d.roughness), metallic=Float32(d.metallic),
            ))
        return out^

    def camera(self) -> CameraPose:
        var yaw = Real(self.cam_yaw)
        var pitch = Real(self.cam_pitch)
        var back = Vec3(sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch), 0.0)
        var eye = self.cam_target + back * Real(self.cam_dist)
        return CameraPose(eye, look_rotation(self.cam_target - eye, Vec3(0.0, 1.0, 0.0, 0.0)), 0.9, Real(self.aspect), 0.1, 400.0)

    def cues(mut self) -> List[Int]:
        return List[Int]()

    def sounds(self, rate: Int) -> List[List[Float32]]:
        return List[List[Float32]]()

    def file_requests(mut self) -> List[FileRequest]:
        var out = self.file_out^
        self.file_out = List[FileRequest]()
        return out^

    def file_result(mut self, result: FileResult) raises:
        """The host's answer: an opened report plays, a picked asset is imported; a save is noted in the log, a cancel is not."""
        if result.kind == FILE_OPEN and (result.id == self.table_pick_id or result.id == self.schema_pick_id):
            self.table_file(result)
            return
        if result.kind == FILE_OPEN and result.id == self.import_id:
            self.import_id = -1
            if result.status == FILE_OK:
                self.import_picked(result.name, result.bytes.copy())
            elif result.status != FILE_CANCELLED:  # who cancels knows it: no notice
                self.say("匯入：打不開檔案（上限 64 MB）")
        elif result.kind == FILE_OPEN and result.id == self.open_id:
            self.open_id = -1
            if result.status == FILE_OK:
                self.load_report(result.name, result.bytes)
            elif result.status != FILE_CANCELLED:
                self.say("開啟 bug 回報：打不開檔案")
        elif result.kind == FILE_OPEN and result.id == self.draft_open_id:
            self.draft_open_id = -1
            if result.status == FILE_OK:
                self.merge_draft(result.name, result.bytes)
            elif result.status != FILE_CANCELLED:
                self.say("合併草稿：打不開檔案（上限 64 MB）")
        elif result.kind == FILE_SAVE and result.id == self.draft_save_id:
            self.draft_save_id = -1
            if result.status == FILE_OK:
                self.say("已匯出 " + result.name + ("：" + String(len(self.check_issues)) + " 個問題" if len(self.check_issues) > 0 else String()))
                var sent = self.draft_sent.copy()
                self.share_base(sent)
            elif result.status != FILE_CANCELLED:
                self.say("匯出草稿：寫入失敗")
            self.draft_sent = String()
        elif result.kind == FILE_SAVE:
            if result.status == FILE_OK:
                self.say("已匯出 " + result.name)
            elif result.status != FILE_CANCELLED:
                self.say("匯出：寫入失敗")

    def hud(self, width: Float32, height: Float32, frame_ms: Float32) raises -> DrawList:
        var out = DrawList()  # the controls as the last frame's `Ui` drew them (`_controls`)
        out.extend(self.drawn)
        return out^

    def take_export(mut self) -> String:
        """The scene `save` made, as `world.scene` (the shell offers it as a download)."""
        if self.journal.export.byte_length() == 0:
            return String()
        var out = String("world.scene\n") + self.journal.export
        self.journal.export = String()
        self._check_refresh()
        if len(self.check_issues) > 0:
            self.say("已儲存：" + String(len(self.check_issues)) + " 個問題")
        return out^

    def touch_report(self) -> String:
        """JSON: the gestures kept (`GESTURE_LOG`), their total, the camera they moved (yaw, pitch, distance, target), the
        fingers down and the touch events the recognizer refused. scripts/touch_check.py compares it across shells."""
        var t = self.cam_target
        var out = String('{"total":') + String(self.gesture_total) + String(',"fingers":') + String(self.gestures.fingers())
        out += String(',"refused":') + String(self.gestures.refused)
        out += String(',"cam":[') + String(self.cam_yaw) + "," + String(self.cam_pitch) + "," + String(self.cam_dist)
        out += "," + String(t[0]) + "," + String(t[1]) + "," + String(t[2]) + String('],"gestures":[')
        for i in range(len(self.gesture_log)):
            out += ("," if i > 0 else "") + _json(self.gesture_log[i])
        return out + "]}"

    def hash(self) -> UInt64:
        return self.ed.world.hash()

    def state(self) -> String:
        """JSON: the world hash (decimal), its body handles, the selection, play and undo state, the journal and the log."""
        var out = String('{"hash":"') + String(self.ed.world.hash()) + String('","tick":') + String(self.ed.world.tick)
        out += String(',"playing":') + ("true" if self.ed.playing else "false")
        out += String(',"can_undo":') + ("true" if self.ed.can_undo() else "false")
        out += String(',"can_redo":') + ("true" if self.ed.can_redo() else "false")
        out += String(',"bodies":[')
        var hs = self.ed.world.bodies()
        for i in range(len(hs)):
            out += ("," if i > 0 else "") + String(hs[i])
        out += String('],"selection":[')
        for i in range(len(self.ed.selection)):
            out += ("," if i > 0 else "") + String(self.ed.selection[i])
        out += String('],"journal":[')
        for i in range(len(self.journal.lines)):
            out += ("," if i > 0 else "") + _json(self.journal.lines[i])
        out += String('],"messages":[')
        for i in range(len(self.ed.messages)):
            out += ("," if i > 0 else "") + _json(self.ed.messages[i])
        out += String('],"refused":') + String(self.journal.refused)
        out += String(',"play_frame":') + String(self.ed.play_frame) + String(',"play_len":') + String(self.ed.play_len)
        out += String(',"touch":') + self.touch_report()
        out += String(',"ui":') + self.ui_report() + String("}")
        return out^

    def ui_report(self) -> String:
        """JSON: the window and its density, whether it is portrait, the panel and its tab, the rail button side and
        whether all six fit, the scene's share of the window, the tool and asset, left-hand mode, the strip, freeze, the
        filter, the clipboard, the open list or menu (`pop`, `Popup.code`), where each control is (`rects`, window pixels, so a
        check can tap them) and what the controls did."""
        var lay = self.layout.copy()
        var out = String('{"w":') + String(lay.width) + String(',"h":') + String(lay.height) + String(',"k":') + String(lay.k)
        var ins = self.env.insets
        out += String(',"insets":[') + String(ins.left) + "," + String(ins.top) + "," + String(ins.right) + "," + String(ins.bottom) + "]"
        out += String(',"portrait":') + ("true" if lay.portrait else "false")
        out += String(',"panel":') + ("true" if self.panel_open else "false") + String(',"tab":') + String(self.tab.code())
        out += String(',"target":') + String(lay.target) + String(',"fits":') + ("true" if lay.fits else "false")
        out += String(',"scene_share":') + String(lay.scene_share())
        out += String(',"tool":') + String(self.tool.code()) + String(',"asset":') + String(self.asset)
        out += String(',"mirror":') + ("true" if self.mirror else "false")
        out += String(',"strip":') + ("true" if lay.strip.w > 0 else "false")
        out += String(',"strip_hidden":') + ("true" if self.strip_hidden else "false")
        out += String(',"frozen":') + ("true" if self.frozen else "false")
        out += String(',"filter_open":') + ("true" if self.page == Page.filter else "false")
        out += String(',"heat_open":') + ("true" if self.page == Page.heat else "false") + String(',"heat_groups":') + String(self.heat_groups)
        out += String(',"help_open":') + ("true" if self.page == Page.help else "false") + String(',"merge_open":') + ("true" if self.page == Page.merge else "false") + String(',"graph_open":') + ("true" if self.page == Page.graph else "false") + String(',"sheet_open":') + ("true" if self.page == Page.sheet else "false") + String(',"table_open":') + ("true" if self.page == Page.table else "false") + String(',"check_open":') + ("true" if self.page == Page.check else "false") + String(',"checks":') + String(len(self.check_issues)) + String(',"check_errors":') + String(error_count(self.check_issues)) + String(',"table_mode":') + String(self.table_mode.code()) + String(',"tables":') + String(len(self.ed.tables)) + String(',"table_listed":') + String(len(self.table_order)) + String(',"table_bad":') + String(self.table_view.bad_cells) + String(',"table_entry":"') + self.table_entry + String('","table_sim_done":') + String(self.table_sim.done) + String(',"table_sim_p99":') + String(self.table_sim.percentile(0.99) if self.table_sim.finished() else -1) + String(',"table_sim_worst":') + String(self.table_sim.worst_run) + String(',"table_seq_fnv":"') + String(_fnv(self.table_seq)) + String('"') + String(',"table_pick":') + String(self.table_pick_id if self.table_pick_id >= 0 else self.schema_pick_id) + String(',"sheet_mode":') + String(self.sheet_mode.code()) + String(',"sheet_events":') + String(sheet_event_count(self.ed.sheet_text)) + String(',"sheet_lines":') + String(len(sheet_lines(self.ed.sheet_text))) + String(',"sheet_doc":') + String(self.sheet_doc.code()) + String(',"state_now_row":') + String(self.state_now_row) + String(',"state_flash_row":') + String(self.state_flash_row) + String(',"break_line":') + String(self.ed.break_line) + String(',"break_frame":') + String(self.ed.break_frame) + String(',"breaks":') + String(len(self.ed.breaks)) + String(',"watch_text":') + _json(self.watch_text) + String(',"dialogue_lines":') + String(len(sheet_lines(self.ed.dialogue_text))) + String(',"text_wants":') + ("true" if self.text_want_now.wants else "false") + String(',"graph_mode":') + String(self.graph_mode.code()) + String(',"graph_nodes":') + String(len(self.ed.graph.nodes)) + String(',"graph_edges":') + String(len(self.ed.graph.edges)) + String(',"curve_open":') + ("true" if self.page == Page.curve else "false") + String(',"curve_sel":') + String(self.curve_sel) + String(',"curve_points":') + String(len(self.ed.curve)) + String(',"merge_conflicts":') + String(len(self.merge.conflicts))
        out += String(',"edits":') + String(self.ed.edits) + String(',"saved_edits":') + String(self.saved_edits) + String(',"autosaves":') + String(self.autosaves)
        out += String(',"base_bytes":') + String(self.ed.base_text.byte_length()) + String(',"lineage":') + String(len(self.ed.lineage))
        out += String(',"filter":[')
        for i in range(FILTER_COUNT):
            out += ("," if i > 0 else "") + String(self.filter[i].code())
        out += String('],"step":') + String(self.nudge_step) + String(',"box":') + ("true" if self.box_on else "false")
        out += String(',"clipboard":') + String(self.clipboard) + String(',"pop":') + String(self.pop.code()) + String(',"menu":[')
        for i in range(len(self.menu_labels) if self.popup.w > 0 else 0):
            out += ("," if i > 0 else "") + "[" + _json(self.menu_labels[i]) + "," + _rect(self.menu_rects[i]) + "]"
        out += "]"
        out += String(',"replaying":') + ("true" if self.ed.replaying else "false") + String(',"marks":[')
        for i in range(len(self.ed.marks)):
            ref m = self.ed.marks[i]
            out += ("," if i > 0 else "") + "[" + String(m.frame) + "," + String(m.kind.code()) + "," + String(m.a) + "," + String(m.b) + "]"
        out += String('],"mark_at":') + String(self.mark_at) + String(',"report_same":') + String(self.ed.report_same)
        out += String(',"open_id":') + String(self.open_id) + String(',"import_id":') + String(self.import_id)
        out += String(',"asset_open":') + _json(self.asset_open) + String(',"assets":[')
        var arows = List[SceneField]()
        try:
            arows = scene_asset_rows(self.ed.asset_text)
        except:
            pass
        for i in range(len(arows)):
            var path = arows[i].text
            var ek = self.ed.shelf.entry(path)
            var si = self.ed.shelf.find(path)
            out += ("," if i > 0 else "") + String('{"name":') + _json(String(arows[i].path[byte = 6 :])) + String(',"path":') + _json(path)
            out += String(',"kind":') + String(asset_kind(path).code())
            if ek >= 0:
                ref e = self.ed.shelf.db.entries[ek]
                out += String(',"ok":') + ("true" if e.status == STATUS_OK else "false") + String(',"artifact":') + _json(e.artifact_hash)
                out += String(',"bytes":') + String(len(e.artifact)) + String(',"error":') + _json(e.error)
            if si >= 0:
                out += String(',"sha":') + _json(self.ed.shelf.sources[si].sha) + String(',"settings":') + _json(self.ed.shelf.sources[si].settings)
            out += "}"
        out += String('],"view":[')
        for i in range(len(self.aview.lines)):
            out += ("," if i > 0 else "") + _json(self.aview.lines[i])
        out += String('],"view_dots":') + String(len(self.aview.dots) // 3)
        out += String(',"popup":[')
        if self.popup.w > 0 and self.pop == Popup.hits:
            for i in range(len(self.popup_hits)):
                out += ("," if i > 0 else "") + String(self.popup_hits[i].handle)
        out += String('],"rects":{"rail":') + _rects(lay.rail_buttons) + String(',"top":') + _rects(lay.top)
        out += String(',"strip":') + _rects(lay.strip_buttons) + String(',"tabs":') + _rects(lay.tabs)
        out += String(',"close":') + _rect(lay.close) + String(',"panel":') + _rect(lay.panel)
        out += String(',"scene":') + _rect(lay.scene) + String(',"popup":') + _rect(self.popup)
        out += String(',"step":') + _rects(self.step_rects) + String(',"fields":') + _rects(self.field_rects)
        out += String(',"pins":') + _rects(self.pin_rects) + String(',"timeline":') + _rect(lay.timeline)
        out += String(',"status":') + _rect(lay.status) + String(',"heat":') + _rects(self.heat_rects)
        out += String(',"next_error":') + _rect(self.next_rect) + String(',"assets":') + _rects(self.asset_rects)
        out += String(',"asset_buttons":') + _rects(self.asset_buttons) + String(',"graph_rows":') + _rects(self.graph_rows) + String(',"graph_buttons":') + _rects(self.graph_buttons) + String(',"sheet_rows":') + _rects(self.sheet_rows) + String(',"sheet_buttons":') + _rects(self.sheet_buttons) + String(',"filter":') + _rects(self.filter_rects) + String(',"sheet_fields":') + _rects(self.field_cells) + String(',"line_buttons":') + _rects(self.line_buttons) + String(',"check_rows":') + _rects(self.check_rows) + String(',"check_buttons":') + _rects(self.check_buttons) + String(',"table_rows":') + _rects(self.table_rows) + String(',"table_buttons":') + _rects(self.table_buttons) + String(',"text":') + _rects(self.text_rects) + String(',"curve":') + _rects(self.curve_rects) + String(',"curve_dots":') + _rects(self.curve_dots) + String(',"material":') + _rects(self.mat_rects) + String(',"merge":') + _rects(self.merge_rects) + String('}')
        out += String(',"clicks":[')
        for i in range(len(self.clicks)):
            out += ("," if i > 0 else "") + _json(self.clicks[i])
        return out + "]}"
