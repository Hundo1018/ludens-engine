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
  rail (選取, 畫筆, 框選, 復原, 重做, 試玩), the status chip and the panel (屬性, 實體 and three tabs of later steps) for the
  window's size, pixel density and safe area. A finger that goes down on a control drives the controls (ui/immediate.mojo,
  one `Ui` frame per press or release, so a tap inside one frame still clicks); any other finger drives the camera.
  A tap in the scene selects the nearest body under it (editor/pick.mojo) with `select <h>` and opens the panel on 屬性,
  or clears the selection on empty space; a long press with two or more bodies under it lists them near to far, and a
  row selects that one. In portrait the editor shows only "請轉成橫向". Every edit is still a command line through the
  journal.
- Step 3b: the top row (篩選 opens the filter in the panel: per kind 可選, 鎖住 (shown, not picked) or 隱藏; 凍結 pauses
  play; 地圖 waits for a streamed world; the status chip; 更多), the asset strip at the right edge (方塊, 球, 膠囊, 平台,
  柱子; 匯入 comes with step 6): a tap on an asset takes the brush with it and a tap in the scene places one where the
  finger's ray meets the first pickable body or the ground (`add_box` / `add_sphere` / `add_capsule`), a second tap on
  the asset goes back to select; a long press on a body opens the nearest one's menu (複製, 貼上 as `duplicate_body`, 刪除,
  and 手指下 N 個 when the ray passes through more: the list near to far), on empty space 貼上 and 放 <asset>; 更多 hides the strip and mirrors the screen for the left
  hand (`A2Layout.mirror`).
- Step 4: 框選 is a tool: a one-finger drag in the scene draws a box and selects every pickable body whose center is
  inside it (`select_many`, split into lines of at most 4096 bytes), and a tap adds a body to the selection or takes it
  out (`select <h> add`, `deselect <h>`); two fingers still zoom and pan. The 屬性 tab shows the selection's fields in
  groups (變換, 剛體, 物理材質), each with - and + (`nudge_body`: every body keeps its own value plus the step) and the
  value, or 不一 and the range when the bodies differ; 靜態 / 動態 is `set_body static`. Every edit is one line and one
  undo step for the whole selection.
- Step 5c, bug reports of a play (editor/report.mojo): 更多 has 存成 bug 回報 (while playing: the play so far as a
  `.ludensbug` file, through the host's save dialog, `file_requests`) and 載入 bug 回報 (the host's open dialog; the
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
  change is `asset_settings`, a re-import like `ludens bake`), 預設 and 移除 (`asset_remove`)."""
from std.collections import Set
from std.math import ceil, sqrt
from editor.a2_layout import (
    A2Layout, BOARD_W_DP, HIT_NONE, HIT_POPUP, HIT_RAIL, HIT_TIMELINE, RAIL_COUNT, RAIL_MARQUEE, RAIL_BRUSH, RAIL_PLAY, RAIL_REDO, RAIL_SELECT, RAIL_UNDO, ROW_DP,
    STRIP_COUNT, PANEL_W_DP, SHEET_W_DP, TAB_ASSETS, TAB_CHANGES, TAB_COUNT, TAB_ENTITIES, TAB_PROPS, TARGET_DP, TOP_COUNT, TOP_FILTER, TOP_FREEZE, TOP_MAP, TOP_MORE,
    TOP_STATUS,
)
from editor.asset_view import AssetView, asset_view, size_text, view_key
from editor.assets import STATUS_OK
from editor.builtin import body_field
from editor.scene_text import SceneField, scene_asset_rows
from editor.shelf import KIND_MESH, asset_kind, asset_kind_label, check_asset_path, import_extensions
from editor.command import Standard, StandardGraphs
from editor.sheet_edit import (
    dialogue_templates, event_span, is_header, is_machine, is_section, machine_name, machine_states, next_event_id, next_machine_name,
    next_section_name, next_state_name, section_name, section_span, sheet_event_count, sheet_lines, sheet_machine_count, sheet_templates, state_insert_at,
    state_name,
)
from editor.graph_view import NONE_TEXT, board_cells, kind_label, next_node_id, node_title, port_label, param_keys, param_value, problem_words, source_choices, source_text, type_label
from editor.curve import sample_curve
from editor.graph import Graph, GraphType
from editor.curve_view import (
    AXIS_X, AXIS_Y, AXIS_Z, PICK_DP, POINT_DP, PlotView, STEP_COUNT, axis_name, fit_view, nearest, new_point, nudged, page_layout,
    step_metres, to_plot, to_world,
)
from editor.pick import Hit, hits_along
from editor.demo_scene import demo
from editor.shortcuts import (
    EDITOR_ACTIONS, SC_BRUSH, SC_COPY, SC_DELETE, SC_ESCAPE, SC_HELP, SC_MARQUEE, SC_PASTE, SC_PLAY, SC_REDO, SC_SELECT, SC_UNDO, shortcut_table,
    shortcuts_of, text_key_of,
)
from editor.draft import DRAFT_SUFFIX, Merged, draft_file, draft_payload, lineage_add, lineage_has, merge_scenes, read_draft, read_payload, resolve, text_hash
from editor.scene_apply import apply_scene_text
from editor.scene_file import scene_text_of
from editor.hotspot import heat_report
from editor.journal import Journal, MAX_MESSAGES
from editor.report import REPORT_SUFFIX, make_report, replay_load
from editor.materials import MAX_LAYER, MAX_MATERIALS, kind_name, next_kind
from editor.state import Editor, KeptValue, MARK_NAN
from editor.table_edit import TableCell, TableView, apply_overrides, table_order, table_view
from editor.table_sim import LootSim, SIM_CAP, loot_sequence, loot_sim_start
from editor.checks import CHECK_ERROR, GO_ASSET, GO_DIALOGUE, GO_GRAPH, GO_SHEET, GO_TABLE, SceneIssue, error_count, group_issues, scene_issues, table_reason, table_views
from game.table import K_BOOL, K_ENUM, K_INT, K_LIST, K_REAL, real_text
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
from ui.gesture import (
    DOUBLE_TAP, DRAG, DRAG_END, DRAG_START, GestureEvent, GestureRecognizer, LONG_PRESS, PINCH, PINCH_END, PINCH_START, TAP,
    TOUCH_CANCEL, TOUCH_DOWN, TOUCH_MOVE, TOUCH_UP,
)
from editor.icons import DISC, editor_atlas, icon_id, line_image
from editor.line_fields import FK_BODY, FK_NAME, FK_OP, FK_STATE, LineField, line_fields, next_op, with_field
from editor.sheet_words import dialogue_words, event_name, event_note, event_title, go_when, line_icon, line_words, op_text, template_words
from editor.icon_lines import (
    IC_ADD, IC_BOX, IC_BRUSH, IC_BUG, IC_CAPSULE, IC_CHECK, IC_CHEVLEFT, IC_CHEVRIGHT, IC_CLOCK, IC_CLOSE, IC_COMMENT, IC_CURVE,
    IC_DELETE, IC_DICE, IC_DUP, IC_EVENT, IC_EYE, IC_EYEOFF, IC_FILTER, IC_GRAPH, IC_HELP, IC_IMAGE, IC_IMPORT, IC_LAYERS, IC_LINK, IC_LIST, IC_LOCK, IC_MAP,
    IC_MARQUEE, IC_MINUS, IC_MORE, IC_OPEN, IC_PASTE, IC_PAUSE, IC_PILLAR, IC_PIN, IC_PLATFORM, IC_PLAY, IC_REDO, IC_SAVE, IC_SEARCH, IC_SELECT, IC_SETTINGS, IC_SLIDERS,
    IC_SPHERE, IC_STATE, IC_STOP, IC_SWAP, IC_TABLE, IC_THROUGH, IC_UNDO, IC_WARN, IC_EXPORT, IC_TYPE,
)
from editor.skin import (
    AMBER, BG, BLUE, GREEN, GLASS, INK, LINE2, MUTED, PRIMARY, RED, STOP, SURF, SURF2, SURF3, Skin, TEXT_BODY, TEXT_SMALL, TEXT_TITLE, TEXT_TOOL, TEXT_VALUE, button_look, card_look,
    cell_look, editor_theme, glass_look, plain_look, row_look, segment_look, tool_look,
)
from game.sprite_atlas import SpriteAtlas
from ui.immediate import ALIGN_CENTER, ALIGN_LEFT, ALIGN_RIGHT, KEY_ENTER, KEY_NONE, Look, Theme, Ui
from ui.sdf_font import FontMetrics
from ui.scroll import ScrollState
from ui.scale import UiEnv

comptime STATIC_COLOR = Vec3(0.42, 0.44, 0.48, 0.0)
comptime BODY_COLOR = Vec3(0.30, 0.55, 0.85, 0.0)
comptime SELECTED_COLOR = Vec3(0.55, 0.75, 1.0, 0.0)  # mixed into a selected body's colour, SELECTED_MIX of it
comptime SELECTED_MIX = Real(0.22)  # its own colour stays readable; the white frame or dot says it is selected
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
comptime HEAD_DP = Float32(24)  # a group's heading
comptime TOAST_FRAMES = 210  # how long the newest message shows over the scene
comptime ASSET_IMPORT = 5  # the strip's last button
comptime POP_NONE = 0
comptime POP_HITS = 1  # the bodies under a long press
comptime POP_BODY = 2  # a body's menu
comptime POP_SPACE = 3  # empty space's menu
comptime POP_MORE = 4  # 更多
comptime POP_KEEP = 5  # after stop: keep the values play changed, or not
comptime PG_TABS = 0  # the panel shows its tabs (屬性, 實體, 素材, ...); every other page replaces them
comptime PG_FILTER = 1  # the filter
comptime PG_HEAT = 2  # the hotspots
comptime PG_MERGE = 3  # the conflicts of a draft being merged (step 7)
comptime PG_HELP = 4  # 說明: touch, desktop shortcuts, which devices run the editor (step 9)
comptime PG_CURVE = 5  # the curve page (step 10a, editor/curve_view.mojo)
comptime PG_GRAPH = 6  # the node graph page (step 10b, editor/graph_view.mojo)
comptime PG_SHEET = 7  # the page of lines: event sheet or dialogue (step 10c, editor/sheet_edit.mojo)
comptime PG_TABLE = 8  # 資料表: the data tables (step 14a, editor/table_edit.mojo)
comptime PG_CHECK = 9  # 檢查: the scene's problems (step 14c, editor/checks.mojo), from the status chip
comptime TM_LIST = 0  # the 資料表 page: the open tables
comptime TM_GRID = 1  # one table: search, sort, a column pair at a time
comptime TM_CELL = 2  # one cell: its value, kind and range, its error
comptime TM_SIM = 3  # a cell's column as drop weights: how many kills the cell's entry takes (step 14b, T37)
comptime TM_SEQ = 4  # one simulated run, drop by drop
comptime SIM_SEED = 1  # the simulation's seed: the same table gives the same numbers on every device
comptime SIM_FRAME_DRAWS = 100000  # draws per frame (about 9 ms native with asserts): a long simulation runs over frames instead of stopping the page
comptime TABLE_ERROR = Color(0.85, 0.2, 0.2, 0.45)  # a cell `ludens check` refuses
comptime TABLE_EDITED = Color(1.0, 0.58, 0.12, 1.0)  # an edited cell: a bar on its left
comptime CHECK_COLOR = Color(0.9, 0.25, 0.2, 1.0)  # an error on the 檢查 page and the status chip
comptime STATE_NOW_COLOR = Color(0.3, 0.8, 0.45, 1.0)  # while playing: the state a machine is in (step 12b, T30)
comptime STATE_FLASH_COLOR = Color(0.95, 0.85, 0.3, 1.0)  # the transition it took, for FLASH_FRAMES frames
comptime FLASH_FRAMES = 30
comptime BREAK_COLOR = Color(0.85, 0.3, 0.25, 1.0)  # a line with a breakpoint (step 12c)
comptime CHECK_WARN_COLOR = Color(0.95, 0.7, 0.15, 1.0)  # a warning
comptime NOW_FILL = Color(0.13, 0.25, 0.17, 1.0)  # a card that is running: the state now, a lit transition
comptime GM_LIST = 0  # the node graph page: every node, one row each
comptime GM_NODE = 1  # one node: its inputs and parameters
comptime GM_KIND = 2  # which kind of node to add
comptime GM_SOURCE = 3  # which output feeds the input being wired
comptime GM_TYPE = 4  # which graph type the graph is
comptime SM_LIST = 0  # the event sheet page: every event, one row each
comptime SM_EVENT = 1  # one event: its lines, each a text field
comptime SM_ADD = 2  # which condition or action line to add
comptime SM_PICK = 3  # a new transition of a state machine: pick its from state, then its to state (T30)
comptime DOC_SHEET = 0  # the page edits the event sheet (`sheet_*` commands)
comptime DOC_DIALOGUE = 1  # the page edits the dialogue (`dialogue_*` commands)

# step 7: the autosave waits for a pause in the edits (frames of 1/60 s), but at most this long while they go on
comptime AUTOSAVE_IDLE = 30
comptime AUTOSAVE_MAX = 600
comptime AUTOSAVE_BYTES = 4 * 1024 * 1024 - 64  # the save store's limit for one payload (platform/save_store.mojo DEFAULT_MAX_PAYLOAD)
comptime FILTER_COUNT = 5  # 靜態, 動態, 方塊, 球, 膠囊
comptime VIS_PICK = 0
comptime VIS_LOCK = 1  # shown, not picked
comptime VIS_HIDE = 2  # neither
comptime MENU_W_DP = Float32(300)
comptime MORE_W_DP = Float32(560)  # 更多: three columns
comptime MORE_H_DP = Float32(316)
comptime NEXT_W_DP = Float32(150)  # 下一個錯誤 at the timeline's right end, while a report plays
comptime LINE_MAX = 4000  # bytes of one select_many line (the journal takes 4096)
comptime FIELD_COUNT = 10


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
        return "重力倍數"
    if i == 8:
        return "線性阻尼"
    return "角阻尼"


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
    return [IC_SLIDERS, IC_LIST, IC_IMAGE, IC_SWAP, IC_LAYERS][i]


def top_icon(i: Int) -> Int:
    return [IC_FILTER, IC_PAUSE, IC_MAP, IC_CLOCK, IC_MORE][i]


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


def _mat_name(a: Int) -> String:
    var names = ["紅", "綠", "藍", "粗糙度", "金屬", "貼圖層"]
    return String(names[a - ADJ_RED])


def menu_icon(label: String) -> Int:
    """The icon of a menu row, by its label."""
    var names = ["複製", "貼上", "刪除", "從這裡試玩", "捨棄", "存成草稿", "合併草稿", "說明", "編輯頁…", "曲線", "節點圖", "事件表", "對話", "資料表",
                 "草稿與說明…", "存成 bug 回報", "載入 bug 回報", "隱藏素材條", "顯示素材條", "工具列放右邊", "工具列放左邊"]
    var icons = [IC_DUP, IC_PASTE, IC_DELETE, IC_PLAY, IC_CLOSE, IC_SAVE, IC_OPEN, IC_HELP, IC_GRAPH, IC_CURVE, IC_GRAPH, IC_EVENT, IC_COMMENT, IC_TABLE,
                 IC_OPEN, IC_BUG, IC_IMPORT, IC_EYEOFF, IC_EYE, IC_SWAP, IC_SWAP]
    for i in range(len(names)):
        if names[i] == label:
            return icons[i]
    if label.startswith("手指下"):
        return IC_THROUGH
    if label.startswith("保留"):
        return IC_CHECK
    if label.startswith("自動存"):
        return IC_CLOCK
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
        return "篩選"
    if i == TOP_FREEZE:
        return "凍結"
    if i == TOP_MAP:
        return "地圖"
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


def vis_label(v: Int) -> String:
    if v == VIS_LOCK:
        return "鎖住"
    if v == VIS_HIDE:
        return "隱藏"
    return "可選"


def tab_label(i: Int) -> String:
    if i == TAB_PROPS:
        return "屬性"
    if i == TAB_ENTITIES:
        return "實體"
    if i == 2:
        return "素材"
    if i == 3:
        return "變更"
    return "圖層"


def _lmesh_u32(b: List[UInt8], o: Int) -> Int:
    if o + 4 > len(b):
        return 0
    return Int(b[o]) | (Int(b[o + 1]) << 8) | (Int(b[o + 2]) << 16) | (Int(b[o + 3]) << 24)


def _setting_int(settings: String, key: String, default: Int) -> Int:
    """A whole-number setting from `key = value` lines (the ones the 素材 page itself writes), or `default`."""
    for l in settings.split("\n"):
        var eq = l.find("=")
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
        var eq = l.find("=")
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


def _gesture_name(kind: Int) -> String:
    if kind == TAP:
        return "tap"
    if kind == LONG_PRESS:
        return "long_press"
    if kind == DRAG_START:
        return "drag_start"
    if kind == DRAG:
        return "drag"
    if kind == DRAG_END:
        return "drag_end"
    if kind == PINCH_START:
        return "pinch_start"
    if kind == PINCH:
        return "pinch"
    if kind == PINCH_END:
        return "pinch_end"
    if kind == DOUBLE_TAP:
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


def _kind_word(kind: Int) -> String:
    """A table field's kind as the page names it."""
    if kind == K_INT:
        return "整數"
    if kind == K_REAL:
        return "小數"
    if kind == K_BOOL:
        return "是或否"
    if kind == K_ENUM:
        return "選一個"
    if kind == K_LIST:
        return "清單"
    return "文字"


def _unquoted(text: String) -> String:
    """A quoted string of a table without its quotes, for showing."""
    if text.byte_length() >= 2 and text.startswith('"') and text.endswith('"'):
        return String(text[byte = 1 : text.byte_length() - 1])
    return text


def _shown(v: Float64) -> Float32:
    """A linear colour channel as the screen shows it (gamma 2.2), for a swatch among the controls' colours."""
    return Float32(max(v, 0.0) ** (1.0 / 2.2))


def _fixed1(v: Real) -> String:
    """`v` with one decimal, for a note."""
    var n = Int(abs(Float64(v)) * 10 + 0.5)
    return ("-" if v < 0 and n > 0 else "") + String(n // 10) + "." + String(n % 10)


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
    return String(StringSlice(unsafe_from_utf8=Span(out)))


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
        return "畫面清單"
    return "介面"



def _pct(x: Float64) -> String:
    """A share as a percentage with one decimal (0.0275 -> `2.8 %`)."""
    return real_text(Float64(Int(x * 1000 + 0.5)) / 10) + " %"


def _clip(text: String, most: Int) -> String:
    """At most `most` half-width columns (a CJK character takes two, ASCII one), the rest as `...`: a 56 dp row holds two
    lines of the panel's text."""
    var out = String()
    var n = 0
    for cp in text.codepoints():
        var w = 1 if Int(cp) < 0x1100 else 2
        if n + w > most:
            return out + "..."
        out += String(cp)
        n += w
    return out^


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
    var tab: Int
    var tool: Int  # RAIL_SELECT (the only tool of this step)
    var ui_finger: Int  # the finger driving the controls, -1 = none
    var ui_x: Float32
    var ui_y: Float32
    var popup: Rect  # the hit list, w = 0: closed
    var popup_hits: List[Hit]
    var list_scroll: ScrollState  # the entity list
    var help_scroll: ScrollState
    var pop: Int  # what `popup` holds: POP_*
    var menu_rects: List[Rect]  # the open menu's items as last drawn, and their labels
    var menu_labels: List[String]
    var menu_body: Int64  # POP_BODY: the body
    var menu_x: Float32  # where the long press was (paste and place go there)
    var menu_y: Float32
    var clipboard: Int64  # the body 複製 took, -1 none
    var asset: Int  # the strip's asset the brush places
    var strip_hidden: Bool
    var mirror: Bool  # left-hand mode
    var frozen: Bool  # play paused (凍結)
    var page: Int  # what the panel shows: PG_TABS or one page (PG_*); one at a time
    var filter: List[Int]  # FILTER_COUNT, VIS_*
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
    var check_rows: List[Rect]  # the 檢查 page's rows as last drawn
    var check_buttons: List[Rect]  # its 修正 buttons and 熱點, as last drawn
    var check_scroll: ScrollState
    var heat_groups: Int  # groups the hotspots last showed (rows may be fewer)
    var file_out: List[FileRequest]  # dialogs to ask the host for (file_requests hands them over)
    var file_id: Int  # the last request's id
    var open_id: Int  # the 載入 bug 回報 request waiting for its file, -1 none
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
    var graph_mode: Int  # GM_LIST ...
    var graph_sel: Int  # the node the page is on (GM_NODE, GM_SOURCE), -1 none
    var graph_port: String  # the input being wired (GM_SOURCE)
    var graph_scroll: ScrollState
    var graph_rows: List[Rect]  # the rows as last drawn (some may be scrolled out of view)
    var graph_buttons: List[Rect]  # the bottom buttons and a row's - and + as last drawn
    var sheet_mode: Int  # SM_LIST ...
    var sheet_doc: Int  # which text the page edits: DOC_SHEET (事件表) or DOC_DIALOGUE (對話)
    var sheet_add: Int  # what SM_ADD lists: 0 conditions / lines, 1 actions / choices, 2 steps (dialogue), 3 a `go` line's condition
    var view_key: Int  # page and sub-page drawn last frame (`_panel`): a change drops the stale focus
    var state_now_row: Int  # while playing, the sheet line marked as the state a machine is in (-1 = none this frame)
    var state_flash_row: Int  # and the `go` line marked as the transition it just took
    var break_seen: Int  # Editor.break_hits when play last froze on a breakpoint
    var break_rows: List[Int]  # the sheet lines drawn with a breakpoint mark this frame
    var break_buttons: List[Rect]  # the 停 buttons of this frame, in row order
    var watch_text: String  # the strip above the timeline: watched variables and the latest stop
    var go_from: String  # SM_PICK and the `go` SM_ADD: the chosen from state ("" while picking it) and to state
    var go_to: String
    var sheet_at: Int  # the header line of the event the page is on (SM_EVENT, SM_ADD)
    var sheet_scroll: ScrollState
    var sheet_rows: List[Rect]
    var sheet_buttons: List[Rect]
    var filter_rects: List[Rect]  # 鎖住 and 隱藏 of each kind, as last drawn
    var graph_param: String  # the node's number that - and + change
    var ent_query: String  # what 實體 lists: a part of the name or number
    var ent_find: Bool  # 實體 was just opened: scroll to the selected body
    var sheet_field: Int  # the part of the open line that is a text field (editor/line_fields.mojo), -1 none
    var field_cells: List[Rect]  # the open line's parts as last drawn, then its buttons in `line_buttons`: 中斷點 (a transition), 刪除
    var line_buttons: List[Rect]
    var sheet_edit: Int  # the line shown as a text field, -1 none: a tap on a line opens it
    var sheet_focus: Bool  # the field was just opened: it takes the keyboard
    var sheet_sel: Int  # SM_EVENT of a machine: the state last tapped (its 刪除 row), -1 none
    var rail_hit: Int  # on a page whose rail has its own buttons: the one tapped in this frame, -1 none
    var sheet_since: Int  # len(ed.messages) when the page last asked for an edit: a newer `sheet_` message says it was refused
    var table_mode: Int  # TM_LIST, TM_GRID, TM_CELL
    var table_sel: Int  # the table (index in ed.tables) TM_GRID and TM_CELL show
    var table_query: String  # the search text (view state: not a command)
    var table_bad_only: Bool  # 只看問題: only the entries with a cell `ludens check` refuses
    var table_sort: Int  # the field the rows are sorted by, -1 the file's order
    var table_desc: Bool
    var table_col: Int  # the first of the two value columns shown
    var table_entry: String  # TM_CELL: the cell
    var table_field: Int
    var table_scroll: ScrollState
    var table_rows: List[Rect]  # the cells (TM_GRID) or the tables (TM_LIST) as last drawn
    var table_buttons: List[Rect]  # the column heads, then the bottom buttons (TM_GRID); the value buttons, then the bottom ones (TM_CELL)
    var table_since: Int  # len(ed.messages) when the page last asked: a newer `table_` message says why it was refused
    var table_view: TableView  # the parse of the table the page shows, for `table_view_key`
    var table_view_key: String
    var table_view_error: String  # the table's files are not loaded, or did not parse
    var table_order: List[Int]  # the entries listed, for `table_order_key`
    var table_order_key: String
    var table_pick_id: Int  # 開資料表: the .table request waiting, -1 none
    var schema_pick_id: Int  # then the .schema request
    var table_picked: String  # the picked table's path and SHA-256 (`data/<name>.table <sha>`), until its schema comes
    var table_wait: Int  # a `table_open` was asked with this many tables open: the page shows the new one when it runs
    var table_pct_field: Int  # 看成 %: this column's numbers are also shown as a share of the column's sum, -1 none
    var table_sim_runs: Int  # 1000, 10000 or 100000
    var table_sim: LootSim  # the last run of 執行 (runs 0: none yet)
    var table_sim_key: String  # what it was run on: table, field, entry and the table's state
    var table_sim_ms: Float64
    var table_seq: List[Int]  # TM_SEQ: the entries a run dropped
    var text_typed: List[Int]  # code points committed since the last frame (`text_input`), given to the first `Ui` frame
    var text_preedit: String  # the IME's composition
    var text_cursor: Int
    var text_key: Int  # the editing key (KEY_BACKSPACE ...) of this frame, given to the first `Ui` frame
    var text_want_now: TextWant  # what the last frame's focused text field asked of the host
    var text_draft: String  # a text parameter being typed: nothing is sent to the journal until Enter or the field loses focus
    var text_draft_key: String  # which one: "<node id> <key>", empty when none
    var text_rects: List[Rect]  # the text fields as last drawn (a test taps them)
    var text_row_drawn: Bool  # a text parameter row was drawn this frame: when none was, a draft is sent
    var curve_dots: List[Rect]  # the control points as drawn, one square each
    var curve_rects: List[Rect]  # the page's buttons as last drawn: prev, next, add, remove, axis, minus, plus, step; then the plot
    var merge: Merged
    var merge_take: List[Bool]  # per conflict: True = the draft's rows, False = ours
    var merge_theirs: String  # the draft's scene text
    var merge_lineage: List[UInt64]  # the draft's lineage
    var merge_name: String
    var merge_top: Int  # the first conflict row shown
    var merge_rects: List[Rect]  # the conflict rows, then 套用, 全部用我的, 全部用對方的, 下一頁, as last drawn
    var draft_open_id: Int  # the 合併草稿 request waiting for its file, -1 none
    var draft_save_id: Int  # the 存成草稿 request waiting for its answer, -1 none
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
        self.tab = TAB_PROPS
        self.tool = RAIL_SELECT
        self.ui_finger = -1
        self.ui_x = -1
        self.ui_y = -1
        self.popup = Rect(0, 0, 0, 0)
        self.popup_hits = List[Hit]()
        self.list_scroll = ScrollState()
        self.help_scroll = ScrollState()
        self.pop = POP_NONE
        self.menu_body = -1
        self.menu_x = 0
        self.menu_y = 0
        self.clipboard = -1
        self.asset = 0
        self.strip_hidden = False
        self.mirror = False
        self.frozen = False
        self.page = PG_TABS
        self.filter = List[Int]()
        for _ in range(FILTER_COUNT):
            self.filter.append(VIS_PICK)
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
        self.page = PG_TABS
        self.curve_sel = -1
        self.curve_drag = -1
        self.curve_drag_key = 0
        self.curve_axis = AXIS_X
        self.curve_step = 1
        self.curve_view = PlotView(0, 0, 1)
        self.curve_rects = List[Rect]()
        self.curve_dots = List[Rect]()
        self.graph_mode = GM_LIST
        self.graph_sel = -1
        self.graph_port = String()
        self.graph_scroll = ScrollState()
        self.graph_rows = List[Rect]()
        self.graph_buttons = List[Rect]()
        self.sheet_mode = SM_LIST
        self.sheet_edit = -1
        self.sheet_field = -1
        self.sheet_sel = -1
        self.sheet_at = -1
        self.sheet_doc = DOC_SHEET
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
        self.table_mode = TM_LIST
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
        self.text_key = KEY_NONE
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
        return String(len(self.ed.world.bodies())) + " 個物體"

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
                self.say("場景有 " + String(len(self.pending) // 1024) + " KiB，超過自動存的 " + String(AUTOSAVE_BYTES // 1024) + " KiB；請用 更多 > 草稿… > 存成草稿")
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
        self.say("已還原上次的場景（" + String(len(self.ed.world.bodies())) + " 個物體）")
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
            if sc == SC_SELECT:
                self._rail(RAIL_SELECT)
            elif sc == SC_BRUSH:
                self._rail(RAIL_BRUSH)
            elif sc == SC_MARQUEE:
                self._rail(RAIL_MARQUEE)
            elif sc == SC_UNDO:
                if self.ed.can_undo() and not self.ed.playing:
                    self._rail(RAIL_UNDO)
            elif sc == SC_REDO:
                if self.ed.can_redo() and not self.ed.playing:
                    self._rail(RAIL_REDO)
            elif sc == SC_PLAY:
                self._rail(RAIL_PLAY)
            elif sc == SC_DELETE:
                if not self.ed.playing and len(self.ed.selection) > 0:
                    self.ed.request("delete_body selection")
                    self._log_click("key delete " + String(len(self.ed.selection)))
            elif sc == SC_COPY:
                for h in self.ed.selection:
                    if self.ed.world.is_alive(h):
                        self.clipboard = h
                        self._log_click("key copy " + String(h))
                        break
            elif sc == SC_PASTE:
                if not self.ed.playing:
                    try:
                        self.paste(self.layout.scene.x + self.layout.scene.w / 2, self.layout.scene.y + self.layout.scene.h / 2)
                    except e:
                        self.say("貼上：" + String(e))
            elif sc == SC_ESCAPE:
                if self.pop != POP_NONE:
                    self.close_popup()
                elif self.panel_open:
                    self.panel_open = False
                    self.page = PG_TABS
                else:
                    self.ed.request("deselect")
                self._log_click("key escape")
            elif sc == SC_HELP:
                self.open_help()

    def open_help(mut self):
        """說明: touch, the keys, and which devices run the editor. A second call closes it."""
        if self.page == PG_HELP and self.panel_open:
            self.page = PG_TABS
            self.panel_open = False
            return
        self.panel_open = True
        self.page = PG_HELP
        self.close_popup()
        self._log_click("help")

    def open_curve(mut self):
        """曲線: the curve page (step 10a). A second call closes it."""
        if self.page == PG_CURVE and self.panel_open:
            self.page = PG_TABS
            self.panel_open = False
            self.curve_drag = -1
            return
        self.panel_open = True
        self.page = PG_CURVE
        self.curve_drag = -1
        self.close_popup()
        self._log_click("curve")

    def open_graph(mut self):
        """節點圖: the node graph page (step 10b). A second call closes it."""
        if self.page == PG_GRAPH and self.panel_open:
            self.page = PG_TABS
            self.panel_open = False
            return
        self.panel_open = True
        self.page = PG_GRAPH
        self.graph_mode = GM_LIST
        self.graph_sel = -1
        self.graph_scroll = ScrollState()
        self.close_popup()
        self._log_click("graph")

    def open_sheet(mut self, doc: Int = DOC_SHEET):
        """事件表 (DOC_SHEET) or 對話 (DOC_DIALOGUE): the page of lines (step 10c). A second call for the same text closes it."""
        if self.page == PG_SHEET and self.panel_open and self.sheet_doc == doc:
            self.page = PG_TABS
            self.panel_open = False
            return
        self.panel_open = True
        self.page = PG_SHEET
        self.sheet_doc = doc
        self.sheet_mode = SM_LIST
        self.sheet_edit = -1
        self.sheet_field = -1
        self.sheet_sel = -1
        self.sheet_at = -1
        self.sheet_since = len(self.ed.messages)
        self.sheet_scroll = ScrollState()
        self.close_popup()
        self._log_click("sheet" if doc == DOC_SHEET else "dialogue")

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

    def visibility(self, h: Int64) raises -> Int:
        """VIS_* of a body under the filter: the strictest of its kind's and its static or dynamic setting."""
        var rec = body_record(self.ed.world, h)
        var v = self.filter[0] if rec.is_static else self.filter[1]
        var kv = self.filter[3] if rec.kind == BODY_SPHERE else (self.filter[4] if rec.kind == BODY_CAPSULE else self.filter[2])
        return max(v, kv)

    def hits_at(self, x: Float32, y: Float32) raises -> List[Hit]:
        """The pickable bodies under window pixel (x, y), nearest first (bodies the filter locks or hides are left out)."""
        var all = hits_along(self.ed.world, self.view().unproject(Real(x), Real(y), Real(self.view_w), Real(self.view_h)))
        var out = List[Hit]()
        for hit in all:
            if self.visibility(hit.handle) == VIS_PICK:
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
        self.pop = POP_NONE

    def open_menu(mut self, kind: Int, x: Float32, y: Float32, rows: Int):
        self.pop = kind
        self.menu_x = x
        self.menu_y = y
        self.popup = self.layout.popup_at(x, y, rows, MENU_W_DP)

    def tap_scene(mut self, x: Float32, y: Float32, long: Bool) raises:
        """A tap (or a long press) on the scene at window pixel (x, y). Select: the nearest pickable body under it is
        selected and the panel opens on 屬性, empty space clears the selection. Brush: the asset is placed there. A long
        press over a body opens the nearest one's menu (with 手指下 N 個 when the ray passes through more, which lists
        them near to far), over nothing empty space's menu."""
        if self.view_w <= 0 or self.view_h <= 0:
            return
        var hits = self.hits_at(x, y)
        if long:
            if len(hits) >= 1:
                self.menu_body = hits[0].handle
                var n = len(hits)
                self.popup_hits = hits^
                self.open_menu(POP_BODY, x, y, 6 if n >= 2 else 5)
                self._log_click("menu " + String(self.menu_body))
            else:
                self.open_menu(POP_SPACE, x, y, 3)
                self._log_click("menu space")
            return
        if self.tool == RAIL_BRUSH:
            self.place(self.asset, x, y)
            return
        if self.tool == RAIL_MARQUEE:  # a tap adds a body to the selection or takes it out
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
        self.tab = TAB_PROPS
        self.page = PG_TABS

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
        """存成草稿: the scene, the scene it was last shared at and the lineage, as a file; the host asks where it goes. The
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
            self.say("存成草稿：" + String(e))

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
                self.say(name + "：和這個場景找不到共同的起點，兩邊不同的列都算衝突")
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
                self.page = PG_MERGE
                self.say(name + "：" + String(len(self.merge.conflicts)) + " 個衝突，選好再按套用")
        except e:
            self.say(name + "：" + String(e))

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
        var theirs_n = 0
        for t in self.merge_take:
            if t:
                theirs_n += 1
        self.say("合併完成：對方的 " + String(self.merge.from_theirs) + " 列、自己的 " + String(self.merge.kept_ours) + " 列，" + String(len(self.merge.conflicts)) + " 個衝突（" + String(theirs_n) + " 個用對方的）；復原紀錄已清空")
        self.page = PG_TABS
        self.merge_theirs = String()
        self.merge = Merged()
        self.merge_take = List[Bool]()
        self.prune_selection_now()

    def prune_selection_now(mut self):
        self.ed.prune_selection()

    def autosave_status(self) -> String:
        if self.autosave_big:
            return "場景太大，不自動存"
        if self.ed.edits == self.saved_edits:
            return "自動存：已是最新"
        return "自動存：" + String(self.ed.edits - self.saved_edits) + " 個改動等一下存"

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
        self.page = PG_TABS
        self.tab = TAB_ASSETS
        self.asset_open = path
        self.asset_scroll = ScrollState()

    def save_report(mut self) raises:
        """存成 bug 回報: the play so far as a file; the host asks where it goes."""
        var data = make_report(self.ed)
        self.file_id += 1
        var name = String("editor-play-") + String(self.ed.play_frame) + REPORT_SUFFIX
        self.report_save_id = self.file_id
        self.file_out.append(FileRequest.save(self.file_id, name, data^))

    def open_report(mut self):
        """載入 bug 回報: ask the host for a file; `file_result` plays it."""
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
            self.say(name + ": " + String(e))
            return
        self.frozen = True
        self.mark_at = -1
        var same = "雜湊相同" if self.ed.report_same == 1 else "雜湊不同"
        self.say(name + "：" + String(self.ed.report_frames) + " 幀，" + String(len(self.ed.marks)) + " 個錯誤，" + same)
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
        self.page = PG_TABS
        self.tab = TAB_PROPS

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
                self.open_menu(POP_KEEP, pr.x + pr.w / 2, pr.y + pr.h / 2, 2)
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
            if self.visibility(hb) != VIS_PICK:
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
            self.tab = TAB_PROPS
            self.page = PG_TABS

    def gesture(mut self, g: GestureEvent) raises:
        """What a recognized gesture does now: orbit, zoom and pan the camera, select with a tap, list with a long press;
        every gesture is logged."""
        if g.kind == TAP:
            self.tap_scene(g.x, g.y, False)
        elif g.kind == LONG_PRESS:
            self.tap_scene(g.x, g.y, True)
        elif self.tool == RAIL_MARQUEE and (g.kind == DRAG_START or g.kind == DRAG or g.kind == DRAG_END):
            if g.kind == DRAG_START:
                self.box_on = True
                self.box_x0 = g.x
                self.box_y0 = g.y
                self.box_x1 = g.x
                self.box_y1 = g.y
            elif g.kind == DRAG:
                self.box_x1 = g.x
                self.box_y1 = g.y
            elif self.box_on:
                self.box_on = False
                self.box_select(min(self.box_x0, self.box_x1), min(self.box_y0, self.box_y1), abs(self.box_x1 - self.box_x0), abs(self.box_y1 - self.box_y0))
        elif g.kind == DRAG:
            self.cam_yaw -= Float64(g.dx) * TURN_PER_PX
            self.cam_pitch = min(max(self.cam_pitch + Float64(g.dy) * TURN_PER_PX, -PITCH_LIMIT), PITCH_LIMIT)
        elif g.kind == PINCH_START:
            self.pinch_dist = self.cam_dist
        elif g.kind == PINCH:
            if g.scale > 0:
                self.cam_dist = min(max(self.pinch_dist / Float64(g.scale), DIST_MIN), DIST_MAX)
            var yaw = Real(self.cam_yaw)
            var right = Vec3(cos(yaw), 0.0, -sin(yaw), 0.0)
            var k = Real(self.cam_dist * PAN_PER_PX)
            self.cam_target = self.cam_target - right * (Real(g.dx) * k) + Vec3(0.0, 1.0, 0.0, 0.0) * (Real(g.dy) * k)
        var text = _gesture_name(g.kind) + " " + String(g.x) + " " + String(g.y)
        if g.kind == DRAG or g.kind == PINCH:
            text += " " + String(g.dx) + " " + String(g.dy)
        if g.kind == PINCH:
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
                var up = e.phase == TOUCH_UP or e.phase == TOUCH_CANCEL
                samples.append(PointerSample(e.x, e.y, not up, e.phase == TOUCH_CANCEL))
                self.ui_x = e.x
                self.ui_y = e.y
                if up:
                    self.ui_finger = -1
                    self.scrubbing = False
                continue
            if e.phase == TOUCH_DOWN:
                if self.popup.w > 0 and not self.popup.contains(e.x, e.y):
                    self.close_popup()  # a finger anywhere else closes the list or menu
                var on = self.layout.hit(e.x, e.y, self.popup)
                if on != HIT_POPUP and on != HIT_RAIL + RAIL_PLAY and self.ed.playing and self.layout.rail.contains(e.x, e.y) and len(self._page_rail()) == 0:
                    on = HIT_NONE  # the scene shows there while playing
                if self.ui_finger < 0 and on != HIT_NONE:
                    if on == HIT_TIMELINE:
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
                samples.append(PointerSample(Float32(p.x), Float32(p.y), p.down, False))
                if p.down and not self.mouse_was_down and self.layout.hit(Float32(p.x), Float32(p.y), self.popup) == HIT_TIMELINE:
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
                self.frozen = True  # 凍結: a tap on it runs on from the next frame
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
        up to FRAMES_MOST of them; when there are more, a white dot on each, and one disc with a number for those close together. Both have a dark edge, so they show on any
        background."""
        var k = lay.k
        var view = self.view()
        var w = Real(lay.width)
        var h = Real(lay.height)
        var dark = Color(0, 0, 0, 0.7)
        var frames = len(self.ed.selection) <= FRAMES_MOST
        var cell = 40 * k  # bodies in one square of the window share a mark: a disc with their number
        var spots = Dict[Int, Tuple[Float32, Float32, Int]]()  # square -> (sum of x, sum of y, bodies)
        for hb in self.ed.selection:
            if not self.ed.world.is_alive(hb):
                continue
            var rec = body_record(self.ed.world, hb)
            if not frames:
                var p = view.screen(rec.pos, w, h)
                if p[2]:
                    var key = Int(Float32(p[0]) / cell) * 4096 + Int(Float32(p[1]) / cell)
                    var had = spots.get(key, (Float32(0), Float32(0), 0))
                    spots[key] = (had[0] + Float32(p[0]), had[1] + Float32(p[1]), had[2] + 1)
                continue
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
        for spot in spots.values():
            var n = spot[2]
            var x = spot[0] / Float32(n)
            var y = spot[1] / Float32(n)
            var d = (Float32(8) if n == 1 else (Float32(20) if n < 100 else Float32(26))) * k
            self.ui.list.image(Rect(x - d / 2 - 1.5 * k, y - d / 2 - 1.5 * k, d + 3 * k, d + 3 * k), DISC, dark if n == 1 else INK)
            self.ui.list.image(Rect(x - d / 2, y - d / 2, d, d), DISC, INK if n == 1 else BG)
            if n > 1:
                self.ui.text_in(Rect(x - d / 2, y - d / 2, d, d), String(n), TEXT_TOOL * self.skin.t, INK, ALIGN_CENTER, True)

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
        self.ui.use_skin(DISC, k)
        self.ui.scroll_slop = 8 * k
        self.ui.theme.font_size = TEXT_DP * self.skin.t
        self.ui.compose(self.text_preedit, self.text_cursor)
        self.ui.begin_frame_typed(s.x, s.y, s.down, self.text_key, self.text_typed)
        self.text_typed = List[Int]()  # a second `_controls` in the same step must not type it again
        self.text_key = KEY_NONE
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
        if not bare:
            self.ui.list.fill(lay.rail, RAIL_COLOR)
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
            var look = tool_look(self.skin, icon, i == self.tool, i == RAIL_PLAY)
            if i == RAIL_PLAY and self.ed.playing:
                look.fill = STOP
            if self.ui.face(r, label, look, enabled):
                self._rail(i)
        self._check_refresh()
        var issues = len(self.check_issues) if not self.ed.playing else 0
        var ms = String(Int(self.frame_ms() * 10 + 0.5) // 10) + "." + String(Int(self.frame_ms() * 10 + 0.5) % 10) + " ms"
        var status = ms + (" · 已存" if self.ed.edits == self.saved_edits else " · 未存")
        if self.ed.playing:
            status = ("重播 " if self.ed.replaying else ("凍結 " if self.frozen else "試玩 ")) + ms
        elif issues > 0:
            status = "檢查 " + String(issues)
        if lay.status.w > 0:
            var chip = glass_look(self.skin, IC_WARN if issues > 0 else IC_CLOCK, self.panel_open and (self.page == PG_HEAT or self.page == PG_CHECK))
            chip.icon_px = 18 * k
            chip.icon = icon_id(IC_WARN if issues > 0 else IC_CLOCK, chip.icon_px)
            if issues > 0:
                chip.ink = RED if error_count(self.check_issues) > 0 else AMBER
            if self.ui.face(lay.status, status, chip):
                if (self.page == PG_HEAT or self.page == PG_CHECK) and self.panel_open:
                    self.page = PG_TABS
                    self._log_click("status close")
                elif len(self.check_issues) > 0 and not self.ed.playing:
                    self.open_checks()
                else:
                    self.page = PG_HEAT
                    self.panel_open = True
                    self._log_click("heat")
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
            if self.pop == POP_HITS:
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
        """Under the top row: the newest message for a while, and what the scene holds or what the tool does."""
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
        var y = lay.safe.y + (6 + 56 + 6) * k
        if w < 80 * k:
            return
        if self.toast_left > 0:
            self.toast_left -= 1
            var r = Rect(x, y, min(w, self.ui.text_width(self.toast) + 60 * k), 40 * k)
            self.ui.list.round_fill(r, 12 * k, INK, DISC)
            var ipx = 18 * k
            self.ui.list.image(Rect(r.x + 12 * k, r.y + (r.h - ipx) / 2, ipx, ipx), icon_id(IC_CHECK if not ("：" in self.toast or ": " in self.toast) else IC_WARN, ipx), BG)
            self.ui.text_in(Rect(r.x + 38 * k, r.y, r.w - 50 * k, r.h), self.toast, TEXT_BODY * self.skin.t, BG)
            y += 46 * k
        var text = String(len(self.ed.world.bodies())) + " 個實體"
        if len(self.ed.selection) > 0:
            text += "　選取 " + String(len(self.ed.selection)) + " 個"
        if self.ed.playing:
            text = "試玩中　" + text
        elif self.tool == RAIL_BRUSH:
            text = "畫筆：點場景放「" + asset_label(self.asset) + "」"
        elif self.tool == RAIL_MARQUEE:
            text = "框選：拖一個框，或點一下加入、移出" + ("（已選 " + String(len(self.ed.selection)) + "）" if len(self.ed.selection) > 0 else "")
        self._pill(x, y, w, text)

    def _pill(mut self, x: Float32, y: Float32, most: Float32, text: String):
        """A small dark label over the scene."""
        var k = self.skin.k
        var size = TEXT_SMALL * self.skin.t
        var r = Rect(x, y, min(self.ui.text_width(text) * size / self.ui.theme.font_size + 18 * k, most), 24 * k)
        self.ui.list.round_fill(r, 8 * k, GLASS, DISC)
        self.ui.text_in(Rect(r.x + 8 * k, r.y, r.w - 14 * k, r.h), text, size, INK)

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
            self.ui.text_in(r, title, TEXT_TITLE * self.skin.t, INK, 0, True)
            return
        self.ui.text_in(Rect(r.x, r.y + 5 * k, r.w, 24 * k), title, TEXT_TITLE * self.skin.t, INK, 0, True)
        self.ui.text_in(Rect(r.x, r.y + 31 * k, r.w, 18 * k), sub, TEXT_SMALL * self.skin.t, sub_ink)

    def _panel_dp(self) -> Float32:
        """How wide the panel is: the pages that show cards or a board take more than the tabs."""
        if self.page == PG_GRAPH:
            return BOARD_W_DP
        if self.page == PG_TABLE:  # a grid and the simulation take the window beside the rail
            return Float32(4096) if self.table_mode == TM_GRID or self.table_mode == TM_SIM else SHEET_W_DP
        if self.page != PG_SHEET:
            return PANEL_W_DP
        if self.sheet_doc == DOC_SHEET and self.sheet_mode != SM_LIST:
            var lines = sheet_lines(self.ed.sheet_text)
            if self.sheet_at >= 0 and self.sheet_at < len(lines) and is_machine(lines[self.sheet_at]):
                return BOARD_W_DP
        return SHEET_W_DP

    def _page_rail(self) -> List[RailItem]:
        """The first three rail buttons while a page of its own is open: back, and what the page adds. Empty: the tools."""
        var out = List[RailItem]()
        if not self.panel_open or (self.page != PG_SHEET and self.page != PG_GRAPH and self.page != PG_TABLE):
            return out^
        if self.page == PG_TABLE:
            out.append(RailItem("場景" if self.table_mode == TM_LIST else "返回", IC_CHEVLEFT, True))
            return out^
        var can = not self.ed.playing
        if not can:  # nothing can be added: the top row may have no room for 凍結 beside a wide page, so it is here
            var top = self.graph_mode == GM_LIST if self.page == PG_GRAPH else self.sheet_mode == SM_LIST
            out.append(RailItem("場景" if top else "返回", IC_CHEVLEFT, True))
            out.append(RailItem("繼續" if self.frozen else "暫停", IC_PLAY if self.frozen else IC_PAUSE, True))
            return out^
        if self.page == PG_GRAPH:
            out.append(RailItem("場景" if self.graph_mode == GM_LIST else "返回", IC_CHEVLEFT, True))
            if self.graph_mode == GM_LIST:
                out.append(RailItem("加節點", IC_ADD, can and self.ed.graph.type_name.byte_length() > 0))
            return out^
        var dlg = self.sheet_doc == DOC_DIALOGUE
        if self.sheet_mode == SM_LIST:
            out.append(RailItem("場景", IC_CHEVLEFT, True))
            out.append(RailItem("加區段" if dlg else "加事件", IC_ADD, can))
            if not dlg:
                out.append(RailItem("加狀態機", IC_STATE, can))
        elif self.sheet_mode == SM_EVENT:
            out.append(RailItem("對話" if dlg else "事件表", IC_CHEVLEFT, True))
            var lines = sheet_lines(self.ed.dialogue_text if dlg else self.ed.sheet_text)
            var machine = not dlg and self.sheet_at >= 0 and self.sheet_at < len(lines) and is_machine(lines[self.sheet_at])
            out.append(RailItem("加台詞" if dlg else ("加狀態" if machine else "加條件"), IC_ADD, can))
            out.append(RailItem("加選項" if dlg else ("加轉換" if machine else "加動作"), IC_LIST if dlg else (IC_SWAP if machine else IC_PLAY), can))
        else:
            out.append(RailItem("返回", IC_CHEVLEFT, True))
        return out^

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
        """`line` with its body references (`@3`, the fourth body) as the names the lists show."""
        if line.find("@") < 0:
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
                        out += body_name(body_record(self.ed.world, hs[i]).kind, hs[i]).replace(" ", "")
                    else:
                        out += "已刪掉的物體"
                    continue
                except:
                    pass
            out += w
        return out^

    def _two_lines(mut self, r: Rect, text: String):
        """Body text on one line, or on two when it is longer, the second cut with …."""
        var size = Float32(13) * self.skin.t
        var scale = size / self.ui.theme.font_size
        if self.ui.text_width(text) * scale <= r.w:
            self.ui.text_in(r, text, size, INK)
            return
        var cut = self.ui.cut(text, size, r.w)
        var first = String(cut[byte = : cut.byte_length() - 3])  # without its …
        var space = first.rfind(" ")
        if space > first.byte_length() * 2 // 3:  # not in the middle of a word
            first = String(cut[byte = : space + 1])
        var lh = size * 1.4
        var y = r.y + r.h / 2 - lh
        self.ui.text_in(Rect(r.x, y, r.w * 1.05, lh), first, size, INK)
        self.ui.text_in(Rect(r.x, y + lh, r.w, lh), String(text[byte = first.byte_length() :]), size, INK)

    def _group(mut self, r: Rect, text: String):
        """A group's heading."""
        self.ui.text_in(Rect(r.x + 2 * self.skin.k, r.y, r.w, r.h), text, TEXT_SMALL * self.skin.t, MUTED, 0, True)

    def _track(mut self, a: Rect, b: Rect):
        """The dark track behind a segmented control that runs from `a` to `b`."""
        var o = 2 * self.skin.k
        var x0 = min(a.x, b.x)
        self.ui.list.round_fill(Rect(x0 - o, a.y - o, max(a.x + a.w, b.x + b.w) - x0 + 2 * o, a.h + 2 * o), 12 * self.skin.k, BG, DISC)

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
            self.tool = RAIL_SELECT
        elif i == RAIL_BRUSH:
            self.tool = RAIL_BRUSH
        elif i == RAIL_MARQUEE:
            self.tool = RAIL_SELECT if self.tool == RAIL_MARQUEE else RAIL_MARQUEE
        self._log_click("rail " + rail_label(i))

    def _top(mut self, lay: A2Layout) raises:
        """篩選, 凍結, 地圖, 更多 (the status chip is drawn with the rail)."""
        var k = lay.k
        for i in range(TOP_COUNT):
            var r = lay.top[i]
            if i == TOP_STATUS or i == TOP_MAP or r.w <= 0:  # 地圖: a streamed world (not in the editor yet)
                continue
            var on = (i == TOP_FILTER and self.panel_open and self.page == PG_FILTER) or (i == TOP_FREEZE and self.frozen) or (i == TOP_MORE and self.pop == POP_MORE)
            var enabled = i != TOP_FREEZE or self.ed.playing
            if self.ui.face(r, "", glass_look(self.skin, IC_PLAY if i == TOP_FREEZE and self.frozen else top_icon(i), on), enabled):
                if i == TOP_FILTER:
                    if self.panel_open and self.page == PG_FILTER:
                        self.panel_open = False
                    else:
                        self.panel_open = True
                        self.page = PG_FILTER
                elif i == TOP_FREEZE:
                    self.frozen = not self.frozen
                elif i == TOP_MORE:
                    if self.pop == POP_MORE:
                        self.close_popup()
                    else:
                        self.pop = POP_MORE
                        var w = min(MORE_W_DP * k, lay.safe.w - 16 * k)
                        var x = min(max(lay.rail.x + lay.rail.w + 8 * k, lay.safe.x + 8 * k), lay.safe.x + lay.safe.w - w - 8 * k)
                        self.popup = Rect(x, r.y + r.h + 4 * k, w, min(MORE_H_DP * k, lay.height - r.y - r.h - 6 * k))
                self._log_click("top " + top_label(i))

    def _strip(mut self, lay: A2Layout) raises:
        """The asset strip: a tap takes the brush with that asset; a second tap goes back to select."""
        var k = lay.k
        self.ui.list.fill(lay.strip, RAIL_COLOR)
        for i in range(STRIP_COUNT):
            var r = lay.strip_buttons[i]
            if r.w <= 0:
                continue
            var look = tool_look(self.skin, asset_icon(i), self.tool == RAIL_BRUSH and i == self.asset)
            if look.fill.a == 0:
                look.fill = SURF2
            if self.ui.face(r, asset_label(i), look, i != ASSET_IMPORT or (self.import_id < 0 and not self.ed.playing)):
                if i == ASSET_IMPORT:
                    self.pick_asset()
                    self._log_click("asset 匯入")
                    continue
                if self.tool == RAIL_BRUSH and i == self.asset:
                    self.tool = RAIL_SELECT
                else:
                    self.asset = i
                    self.tool = RAIL_BRUSH
                self._log_click("asset " + asset_label(i))

    def _timeline(mut self, lay: A2Layout) raises:
        """While playing: the frames played so far along the scene's bottom; a drag on it seeks (one `seek` line per
        drag, play holds while the finger is on it); marks where play changed a field (yellow) and, for a report, its error
        frames (red) with 下一個錯誤 at the right end."""
        var k = lay.k
        var tl = lay.timeline
        self.ui.list.round_fill(tl, 14 * k, GLASS, DISC)
        self.watch_text = self._watch_line()
        if self.watch_text.byte_length() > 0:
            var strip = Rect(tl.x, tl.y - 30 * k, tl.w, 26 * k)
            self.ui.list.round_fill(strip, 8 * k, GLASS, DISC)
            self.ui.label(Rect(strip.x + 8 * k, strip.y, strip.w - 16 * k, strip.h), self.watch_text)
        var lw = 96 * k
        self.ui.text_in(Rect(tl.x + 14 * k, tl.y + 9 * k, lw - 14 * k, 20 * k), "第 " + String(self.ed.play_frame) + " 幀", TEXT_BODY * self.skin.t, INK, 0, True)
        self.ui.text_in(Rect(tl.x + 14 * k, tl.y + 29 * k, lw - 14 * k, 18 * k), _fixed1(Float32(self.ed.play_frame) / 60) + " 秒", TEXT_SMALL * self.skin.t, MUTED)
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
            var c = Color(0.65, 0.0, 0.0, 1.0) if m.kind == MARK_NAN else Color(1.0, 0.2, 0.2, 1.0)
            self.ui.list.fill(Rect(mx - 1.5 * k, bar.y - 4 * k, 3 * k, bar.h + 8 * k), c)
        if self.scrubbing:
            var f = Int(v + 0.5)
            if f != self.ed.play_frame:
                self.ed.request("seek " + String(f), self.scrub_key)

    def _menu_back(mut self, r: Rect, title: String):
        """A menu's plate, reaching up for a title where the window has room above the rows."""
        var k = self.skin.k
        var b = r
        var th = 30 * k
        var titled = title.byte_length() > 0 and r.y - th > 0
        if titled:
            b = Rect(r.x, r.y - th, r.w, r.h + th)
        self.ui.list.round_fill(Rect(b.x - 6 * k, b.y - 3 * k, b.w + 12 * k, b.h + 14 * k), 20 * k, Color(0, 0, 0, 0.18), DISC)
        self.ui.list.round_fill(Rect(b.x - 2 * k, b.y, b.w + 4 * k, b.h + 5 * k), 16 * k, Color(0, 0, 0, 0.28), DISC)
        self.ui.list.round_fill(b, 14 * k, LINE2, DISC)
        self.ui.list.round_fill(Rect(b.x + k, b.y + k, b.w - 2 * k, b.h - 2 * k), 13 * k, SURF, DISC)
        if titled:
            self.ui.text_in(Rect(b.x + 14 * k, b.y + 6 * k, b.w - 28 * k, th - 6 * k), title, TEXT_SMALL * self.skin.t, MUTED)

    def _menu(mut self, k: Float32) raises:
        """A body's menu, empty space's menu or 更多: one row per item."""
        var r = self.popup
        self.menu_rects = List[Rect]()
        self.menu_labels = List[String]()
        if self.pop == POP_MORE:
            self._more(k)
            return
        self._menu_back(r, "手指下有 " + String(len(self.popup_hits)) + " 個實體，選一個" if self.pop == POP_HITS else String())
        var row = ROW_DP * k
        var n = Int((r.h - 16 * k) / row)
        var labels = List[String]()
        var enabled = List[Bool]()
        var can_paste = self.clipboard >= 0 and self.ed.world.is_alive(self.clipboard)
        if self.pop == POP_BODY:
            if not self.ed.world.is_alive(self.menu_body):
                self.close_popup()
                return
            var rec = body_record(self.ed.world, self.menu_body)
            labels.append(body_name(rec.kind, self.menu_body) + " · " + _fixed(Float64(rec.pos[0])) + ", " + _fixed(Float64(rec.pos[1])) + ", " + _fixed(Float64(rec.pos[2])))
            enabled.append(False)
            for t in ["複製", "貼上", "刪除"]:
                labels.append(t)
            enabled.append(True)
            enabled.append(can_paste)
            enabled.append(not self.ed.playing)
            if len(self.popup_hits) >= 2:
                labels.append("手指下 " + String(len(self.popup_hits)) + " 個")
                enabled.append(True)
            labels.append("從這裡試玩")
            enabled.append(not self.ed.playing)
        elif self.pop == POP_SPACE:
            labels.append("貼上")
            enabled.append(can_paste)
            labels.append("放" + asset_label(self.asset))
            enabled.append(not self.ed.playing)
            labels.append("從這裡試玩")
            enabled.append(not self.ed.playing and self.place_point(self.menu_x, self.menu_y)[0])
        elif self.pop == POP_KEEP:
            labels.append("保留試玩中改的 " + String(len(self.ed.kept)) + " 個值")
            enabled.append(len(self.ed.kept) > 0)
            labels.append("捨棄")
            enabled.append(True)
        for i in range(min(n, len(labels))):
            var rr = Rect(r.x + 8 * k, r.y + 8 * k + Float32(i) * row, r.w - 16 * k, row - 2 * k)
            if self.pop == POP_BODY and i == 0:
                var at = labels[i].find(" · ")
                var name = String(labels[i][byte=:at]) if at >= 0 else labels[i]
                self.ui.text_in(Rect(rr.x + 14 * k, rr.y, rr.w * 0.5, rr.h), name, TEXT_TITLE * self.skin.t, INK, 0, True)
                if at >= 0:
                    self.ui.text_in(Rect(rr.x + rr.w * 0.4, rr.y, rr.w * 0.6 - 14 * k, rr.h), String(labels[i][byte = at + 4 :]), TEXT_SMALL * self.skin.t, MUTED, ALIGN_RIGHT)
                continue
            self.menu_rects.append(rr)
            self.menu_labels.append(labels[i])
            if self.ui.face(rr, labels[i], row_look(self.skin, menu_icon(labels[i])), enabled[i]):
                self._menu_pick(labels[i])
                return

    def _more(mut self, k: Float32) raises:
        """更多: three columns under their headings, one level: the pages that edit, the files, the view."""
        var r = self.popup
        self._menu_back(r, String())
        var cols = ["編輯頁", "檔案", "畫面"]
        var items = List[List[String]]()
        items.append(["事件表", "對話", "資料表", "節點圖", "曲線"])
        items.append(["存成草稿", "合併草稿", "存成 bug 回報", "載入 bug 回報"])
        items.append([String("顯示素材條" if self.strip_hidden else "隱藏素材條"), String("工具列放左邊" if self.mirror else "工具列放右邊"), String("說明")])
        var idle = not self.ed.playing
        var cw = (r.w - 16 * k) / 3
        var row = min(ROW_DP * k, (r.h - 34 * k) / 5)
        for c in range(3):
            var x = r.x + 8 * k + Float32(c) * cw
            self.ui.text_in(Rect(x + 14 * k, r.y + 6 * k, cw - 16 * k, 22 * k), cols[c], TEXT_SMALL * self.skin.t, MUTED, 0, True)
            if c > 0:
                self.ui.list.fill(Rect(x - max(k, Float32(1)) / 2, r.y + 14 * k, max(k, Float32(1)), r.h - 28 * k), LINE2)
            for i in range(len(items[c])):
                var label = items[c][i].copy()
                var can = True
                if label == "存成草稿":
                    can = idle and self.draft_save_id < 0
                elif label == "合併草稿":
                    can = idle and self.draft_open_id < 0
                elif label == "存成 bug 回報":
                    can = not idle
                elif label == "載入 bug 回報":
                    can = idle and self.open_id < 0
                var rr = Rect(x + 4 * k, r.y + 28 * k + Float32(i) * row, cw - 8 * k, row - 2 * k)
                self.menu_rects.append(rr)
                self.menu_labels.append(label)
                if self.ui.face(rr, label, row_look(self.skin, menu_icon(label)), can):
                    self._menu_pick(label)
                    return
        self.ui.text_in(Rect(r.x + 8 * k + cw + 18 * k, r.y + 28 * k + 4 * row, cw * 2 - 26 * k, row), self.autosave_status(), TEXT_SMALL * self.skin.t, MUTED)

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
            if kind == POP_BODY and self.ed.world.is_alive(self.menu_body):
                self.play_from(body_record(self.ed.world, self.menu_body).pos)
            else:
                var pp = self.place_point(self.menu_x, self.menu_y)
                if pp[0]:
                    self.play_from(pp[1])
        elif label.startswith("保留試玩中改的"):
            self.ed.request("keep_tuned")
        elif label == "捨棄":
            self.ed.kept = List[KeptValue]()
        elif label.startswith("手指下"):
            self.pop = POP_HITS
            self.popup = self.layout.popup_at(self.menu_x, self.menu_y, len(self.popup_hits))
            self._log_click("hit_list " + String(len(self.popup_hits)))
        elif kind == POP_SPACE:
            self.place(self.asset, self.menu_x, self.menu_y)
        elif label == "隱藏素材條" or label == "顯示素材條":
            self.strip_hidden = not self.strip_hidden
        elif label == "工具列放右邊" or label == "工具列放左邊":
            self.mirror = not self.mirror
        elif label == "說明":
            self.open_help()
        elif label == "曲線":
            self.open_curve()
        elif label == "節點圖":
            self.open_graph()
        elif label == "事件表":
            self.open_sheet(DOC_SHEET)
        elif label == "對話":
            self.open_sheet(DOC_DIALOGUE)
        elif label == "資料表":
            self.open_table()
        elif label == "存成草稿":
            self.save_draft()
        elif label == "合併草稿":
            self.open_draft()
        elif label == "存成 bug 回報":
            try:
                self.save_report()
            except e:
                self.say("存成 bug 回報: " + String(e))
        elif label == "載入 bug 回報":
            self.open_report()

    def _panel(mut self, lay: A2Layout) raises:
        var k = lay.k
        self.ui.list.fill(lay.panel, PANEL_COLOR)
        # widget ids are positions in a frame: after a tap changes the page, the id that had focus belongs to another widget,
        # and a text field there would take the keyboard (and Ctrl+Z) without being touched
        var view = self.page * 1000 + self.sheet_mode * 100 + self.graph_mode * 10 + self.table_mode
        if view != self.view_key:
            self.view_key = view
            self.ui.focus = -1
        if self.page == PG_HELP:
            self._help(lay)
            return
        if self.page == PG_CURVE:
            self._curve(lay)
            return
        if self.page == PG_GRAPH:
            self._graph(lay)
            return
        if self.page == PG_SHEET:
            self._sheet(lay)
            return
        if self.page == PG_TABLE:
            self._table(lay)
            return
        if self.page == PG_FILTER:
            self._filter(lay)
            return
        if self.page == PG_HEAT:
            self._heat(lay)
            return
        if self.page == PG_CHECK:
            self._checks(lay)
            return
        if self.page == PG_MERGE:
            self._merge(lay)
            return
        for i in range(TAB_CHANGES):  # 變更 and 圖層 come with their steps
            var on = i == self.tab
            var look = tool_look(self.skin, tab_icon(i), on)
            if not on:
                look.ink = MUTED
            if self.ui.face(lay.tabs[i], tab_label(i), look):
                self.tab = i
                self.ent_find = True
                self._log_click("tab " + tab_label(i))
        if self.ui.face(lay.close, "", plain_look(self.skin, IC_CLOSE)):
            self.panel_open = False
            self._log_click("close")
        var c = lay.content
        var row = ROW_DP * k
        if self.tab == TAB_PROPS:
            if len(self.ed.selection) == 0:
                self.ui.label(Rect(c.x, c.y, c.w, row), "點場景裡的物體來選取；框選可一次選很多")
                return
            if not self._page_props():  # else the page draws it (page_panel)
                self._props(lay)
        elif self.tab == TAB_ASSETS:
            self._assets(lay)
        elif self.tab == TAB_ENTITIES:
            var field = Rect(c.x, c.y, c.w, 44 * k)
            self.text_rects.append(field)
            var was = self.ent_query.copy()
            self.ent_query = self.ui.text_field(field, was)
            if self.ent_query != was:
                self.list_scroll = ScrollState()
            if self.ent_query.byte_length() == 0:
                self.ui.list.image(Rect(field.x + 12 * k, field.y + 13 * k, 18 * k, 18 * k), icon_id(IC_SEARCH, 18 * k), MUTED)
                self.ui.text_in(Rect(field.x + 38 * k, field.y, field.w - 44 * k, field.h), "形狀或編號，例如 球、396", TEXT_BODY * self.skin.t, MUTED)
            var hs = List[Int64]()
            for h in self.ed.world.bodies():
                if self.ent_query.byte_length() == 0 or body_name(body_record(self.ed.world, h).kind, h).find(String(self.ent_query.strip())) >= 0:
                    hs.append(h)
            var area = Rect(c.x, c.y + 50 * k, c.w, c.h - 50 * k)
            if self.ent_find:  # the selected body is in view when the list opens
                self.ent_find = False
                for j in range(len(hs)):
                    if len(self.ed.selection) > 0 and hs[j] == self.ed.selection[len(self.ed.selection) - 1]:
                        self.list_scroll.pos = max(min(Float32(j) * row - row, Float32(len(hs)) * row - area.h), Float32(0))
            if len(hs) == 0:
                self.ui.text_in(Rect(c.x, area.y + 20 * k, c.w, 24 * k), "沒有符合的物體", TEXT_BODY * self.skin.t, MUTED, ALIGN_CENTER)
            var top = self.ui.begin_scroll(area, self.list_scroll, Float32(len(hs)) * row)
            for j in range(len(hs)):
                var r = Rect(c.x, top + Float32(j) * row, c.w, row - 4 * k)
                if r.y > area.y + area.h or r.y + r.h < area.y:
                    self.ui.counter += 1  # out of view: the rows after it keep their ids
                    continue
                var h = hs[j]
                var rec = body_record(self.ed.world, h)
                var on = self.ed.is_selected(h)
                var note = String("靜態" if rec.is_static else "動態")
                if h in self.ed.materials.uses:
                    note += " · 材質 " + self.ed.materials.uses[h]
                if self.ui.face(r, body_name(rec.kind, h), row_look(self.skin, body_icon(rec.kind), note, on)):
                    if self.tool == RAIL_MARQUEE:
                        self.ed.request(("deselect " if on else "select ") + String(h) + ("" if on else " add"))
                    elif not on or len(self.ed.selection) > 1:
                        self.ed.request("select " + String(h))
                    self._log_click("list " + String(h))
            self.ui.end_scroll()

    def _props(mut self, lay: A2Layout) raises:
        """The selection's values as cells, three to a row: x y z in one row, then 種類 and mass, the physics material and the
        draw material. A tap on a cell chooses it (blue border). One bar under them changes the chosen value: -, the step,
        +. So the page has one - and one +, not a pair per value. While playing a tap also pins the value: only pinned ones
        change."""
        var k = lay.k
        var c = lay.content
        var row = (ROW_DP + 4) * k  # 56 dp targets, 4 dp apart
        var n_sel = len(self.ed.selection)
        var lo = List[Float64]()
        var hi = List[Float64]()
        var flags = self._field_ranges(lo, hi)
        var any_static = flags[0]
        var unset_mu = flags[1]
        self.step_rects = List[Rect]()
        self.field_rects = List[Rect](length=2 * FIELD_COUNT, fill=Rect(0, 0, 0, 0))
        self.pin_rects = List[Rect](length=ADJ_COUNT, fill=Rect(0, 0, 0, 0))
        self.mat_rects = List[Rect](length=MAT_BUTTONS, fill=Rect(0, 0, 0, 0))
        var has_material = self._selected_material() >= 0
        if (self.adjust >= ADJ_RED and not has_material) or (self.adjust == 4 and any_static):
            self.adjust = 0  # that value went away with the selection
        var bar_h = 64 * k
        var area = Rect(c.x, c.y, c.w, max(c.h - bar_h, Float32(0)))
        var content = 44 * k + 4 * row + 2 * HEAD_DP * k + ((3 * row) if has_material else row) + row
        var y = self.ui.begin_scroll(area, self.props_scroll, content)
        var last = self.ed.selection[n_sel - 1]
        var title = body_name(body_record(self.ed.world, last).kind, last) if n_sel == 1 else "已選 " + String(n_sel) + " 個"
        var what = String("靜態") if any_static else String("動態")
        if n_sel > 1:
            what = "套用到全部"
        var picked = field_label(self.adjust) if self.adjust < FIELD_COUNT else _mat_name(self.adjust)
        what += "　·　正在改" + (" " if self.adjust < 3 else "") + picked
        if n_sel > 1 and self.adjust < FIELD_COUNT and lo[self.adjust] != hi[self.adjust]:
            what = picked + " 從 " + _fixed(lo[self.adjust]) + " 到 " + _fixed(hi[self.adjust]) + "，每個都一起加減"
        if self.ed.playing:
            what = "試玩中：點一格把它釘住，才能改"
        self.ui.text_in(Rect(c.x + 2 * k, y, c.w - 4 * k, 22 * k), title, TEXT_TITLE * self.skin.t, INK, 0, True)
        self.ui.text_in(Rect(c.x + 2 * k, y + 22 * k, c.w - 4 * k, 18 * k), what, TEXT_SMALL * self.skin.t, MUTED)
        y += 44 * k
        var gap = 6 * k
        var cw = (c.w - 2 * gap) / 3
        var h = row - 4 * k
        # x y z | 種類, mass | friction, elasticity, gravity | linear and angular damping
        for i in range(FIELD_COUNT):
            var col = i if i < 3 else (0 if i == 3 else (2 if i == 4 else (i - 5) % 3))
            if col == 0 and i > 0:
                y += row
            if i == 5:
                self._group(Rect(c.x, y, c.w, HEAD_DP * k), field_group(i))
                y += HEAD_DP * k
            var same = lo[i] == hi[i]
            var cell = Rect(c.x + Float32(col) * (cw + gap), y, cw, h)
            if i == 3:  # 種類: 靜態 / 動態, neither marked when mixed
                var both = Rect(c.x, y, 2 * cw + gap, h)
                self._track(Rect(c.x, y, cw, h), both)
                for j in range(2):
                    var r = Rect(c.x + Float32(j) * (cw + gap), y, cw, h)
                    self.field_rects[2 * i + j] = r
                    var on = same and ((j == 0) == (lo[i] == 1.0))
                    if self.ui.face(r, "靜態" if j == 0 else "動態", segment_look(self.skin, on), not self.ed.playing):
                        self.ed.request("set_body static " + ("1" if j == 0 else "0"))
                        self._log_click("set static " + ("1" if j == 0 else "0"))
                continue
            if i == 4 and any_static and not (lo[3] == hi[3]):
                var look = cell_look(self.skin, field_label(i))
                look.ink = MUTED
                _ = self.ui.face(cell, "部分是靜態", look, False)
                continue
            if i == 4 and any_static:
                self.ui.list.round_fill(cell, 10 * k, SURF2, DISC)
                self.ui.text_in(cell, "靜態沒有質量", TEXT_SMALL * self.skin.t, MUTED, ALIGN_CENTER)
                continue
            var text = _fixed(lo[i]) if same else String("不一")
            var caption = field_label(i) + ("（預設）" if i == 5 and unset_mu else String())
            self._value_cell(cell, i, caption, text, not same, i != 4 and self.pinned[i])
        y += row
        y = self._material_group(lay, y)
        self.ui.end_scroll()
        self._adjust_bar(Rect(c.x, c.y + c.h - bar_h, c.w, bar_h), lo, hi)

    def _field_ranges(self, mut lo: List[Float64], mut hi: List[Float64]) raises -> Tuple[Bool, Bool]:
        """One pass over the selection: every field's range into `lo` and `hi`, whether a body is static, whether every
        friction is unset (it then reads as the world's default)."""
        for _ in range(FIELD_COUNT):
            lo.append(1e300)
            hi.append(-1e300)
        var any_static = False
        var unset_mu = True
        var mu0 = Float64(self.ed.world.cfg.default_friction)
        for h in self.ed.selection:
            if not self.ed.world.is_alive(h):
                continue
            var rec = body_record(self.ed.world, h)
            any_static = any_static or rec.is_static
            for i in range(FIELD_COUNT):
                var v = body_field(rec, field_key(i))
                if i == 5:
                    if v >= 0:
                        unset_mu = False
                    else:
                        v = mu0
                lo[i] = min(lo[i], v)
                hi[i] = max(hi[i], v)
        return (any_static, unset_mu)

    def _page_props(self) -> Bool:
        """The 屬性 tab is up with something selected and nothing drawn over it: the page may draw its content."""
        return self.page_panel_on and self.panel_open and self.page == PG_TABS and self.tab == TAB_PROPS and self.pop == POP_NONE and len(self.ed.selection) > 0 and self.layout.panel.w > 0

    def page_panel(mut self, on: Bool) raises -> String:
        """The 屬性 tab's content for a page that draws it in HTML (editor/web/panel.mjs): where it goes in window pixels, the
        selection's fields with their ranges and limits, and its material. "" while the tab is not up."""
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
        var flags = self._field_ranges(lo, hi)
        var out = String('{"rect":') + _rect(self.layout.content) + String(',"k":') + String(self.layout.k) + String(',"text":') + String(self.env.text_scale)
        out += String(',"count":') + String(n) + String(',"title":') + _json(body_name(body_record(self.ed.world, last).kind, last))
        out += String(',"playing":') + ("true" if self.ed.playing else "false") + String(',"static":') + ("true" if flags[0] else "false")
        out += String(',"unset_friction":') + ("true" if flags[1] else "false") + String(',"fields":[')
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
            out += String(',"users":') + String(users) + String(',"kind":"') + kind_name(d.kind) + String('","next_kind":"') + kind_name(next_kind(d.kind))
            out += String('","values":[') + String(d.r) + "," + String(d.g) + "," + String(d.b) + "," + String(d.roughness) + "," + String(d.metallic) + "," + String(d.layer) + "]"
        return out + "}}"

    def _value_cell(mut self, r: Rect, which: Int, caption: String, text: String, mixed: Bool, pinned: Bool) raises:
        """One value: its name over it. A tap chooses it for the bar; while playing it also pins it, and a tap on the chosen
        one lets it go."""
        self.pin_rects[which] = r
        var k = self.skin.k
        var look = cell_look(self.skin, caption, mixed)
        if self.adjust == which:
            look.edge = BLUE
            look.edge_px = 2 * k
            look.fill = SURF3
        if pinned:
            look.note_ink = BLUE
        if self.ui.face(r, text, look):
            var chosen = self.adjust == which
            self.adjust = which
            if self.ed.playing and which < FIELD_COUNT and which != 4:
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

    def _adjust_bar(mut self, r: Rect, lo: List[Float64], hi: List[Float64]) raises:
        """The one - and + of the page, with the step between them, for the chosen value (named above them)."""
        var k = self.skin.k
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
        self.ui.list.fill(Rect(r.x, r.y, r.w, max(k, Float32(1))), LINE2)
        var bw = TARGET_DP * k
        var y = r.y + r.h - bw
        var minus = Rect(r.x, y, bw, bw)
        var plus = Rect(r.x + r.w - bw, y, bw, bw)
        var clamps = a >= FIELD_COUNT  # a material value stops at its end; a body field's last step must fit whole
        var low_ok = low > least + 1e-9 if clamps else low - step >= least - 1e-9
        var high_ok = high < most - 1e-9 if clamps else high + step <= most + 1e-9
        var way = 0
        if self.ui.face(minus, "", button_look(self.skin, IC_MINUS), can and low_ok):
            way = -1
        var mid = Rect(r.x + bw + 8 * k, y, r.w - 2 * bw - 16 * k, bw)
        if a == ADJ_LAYER:
            self._track(mid, mid)
            self.ui.text_in(mid, "±1", TEXT_BODY * self.skin.t, MUTED, ALIGN_CENTER)
        else:
            var sw = mid.w / 3
            self._track(Rect(mid.x, y, sw, bw), mid)
            for j in range(3):
                var sr = Rect(mid.x + Float32(j) * sw, y, sw, bw)
                self.step_rects.append(sr)
                if self.ui.face(sr, "±" + real_text(steps[j]), segment_look(self.skin, step == steps[j])):
                    if coarse:
                        self.nudge_step = steps[j]
                    else:
                        self.fine_step = steps[j]
        if self.ui.face(plus, "", button_look(self.skin, IC_ADD), can and high_ok):
            way = 1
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
        return self.ui.face(r, label, button_look(self.skin, icon), enabled)

    def _material_group(mut self, lay: A2Layout, y0: Float32) raises -> Float32:
        """The selection's draw material (step 6b): < name > steps through none and every material for all of the
        selection (one `body_material` line), 新增 makes a pbr material for it, and when the selection shares one
        material its kind, colour, roughness, metallic and texture layer, which every body using it shows."""
        var k = lay.k
        var c = lay.content
        var row = ROW_DP * k
        var bw = TARGET_DP * k
        var y = y0
        var can = not self.ed.playing
        # which material the selection has: one index, -1 none, -2 mixed
        var at = self._selected_material()
        var handles = String(" selection")  # the journaled selection: a box selection does not fit one line of handles
        if at == -3:
            return y
        self._group(Rect(c.x, y, c.w, HEAD_DP * k), "材質")
        y += HEAD_DP * k
        var n = len(self.ed.materials.defs)
        var name = "不一" if at == -2 else ("無" if at < 0 else self.ed.materials.defs[at].name)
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
        if self.ui.face(ends[0], "", button_look(self.skin, IC_CHEVLEFT), can and n > 0):
            var to = cur - 1 if cur > -1 else n - 1
            self.ed.request("body_material " + ("none" if to < 0 else self.ed.materials.defs[to].name) + handles)
            self._log_click("material <")
        var cell = Rect(line.x + bw + 6 * k, y, line.w - 2 * bw - 12 * k, bw)
        _ = self.ui.face(cell, name, cell_look(self.skin, "使用的材質" + ("（" + String(users) + " 個物體共用）" if users > 1 else String()), at == -2))
        if at >= 0:  # its colour
            ref m = self.ed.materials.defs[at]
            var dot = Rect(cell.x + cell.w - 40 * k, y + 14 * k, 28 * k, 28 * k)
            self.ui.list.round_fill(Rect(dot.x - k, dot.y - k, dot.w + 2 * k, dot.h + 2 * k), 9 * k, MUTED, DISC)
            self.ui.list.round_fill(dot, 8 * k, Color(_shown(m.r), _shown(m.g), _shown(m.b), 1), DISC)
        if self.ui.face(ends[1], "", button_look(self.skin, IC_CHEVRIGHT), can and n > 0):
            var to = cur + 1 if cur + 1 < n else -1
            self.ed.request("body_material " + ("none" if to < 0 else self.ed.materials.defs[to].name) + handles)
            self._log_click("material >")
        y += row
        var free = String("mat1")
        for j in range(1, MAX_MATERIALS + 2):
            free = "mat" + String(j)
            if self.ed.materials.find(free) < 0:
                break
        var gap = 6 * k
        var cw = (c.w - 2 * gap) / 3
        var wide = c.w if at < 0 else cw
        if self._mat_button(Rect(c.x, y, wide, row - 4 * k), MAT_NEW, "新增材質 " + free if at < 0 else "新增", can and n < MAX_MATERIALS, IC_ADD):
            self.ed.request("material_new " + free + " pbr" + handles)
            self._log_click("material new")
        if at < 0:
            return y + row
        var d = self.ed.materials.defs[at].copy()
        if self._mat_button(Rect(c.x + cw + gap, y, cw, row - 4 * k), MAT_KIND, kind_name(d.kind), can, IC_SWAP):
            self.ed.request("material_set " + d.name + " kind " + kind_name(next_kind(d.kind)))
            self._log_click("material kind")
        if self._mat_button(Rect(c.x + 2 * (cw + gap), y, cw, row - 4 * k), MAT_DELETE, "刪除", can, IC_DELETE):
            self.ed.request("material_delete " + d.name)
            self._log_click("material delete")
        y += row
        var names = ["紅", "綠", "藍", "粗糙度", "金屬", "貼圖層"]
        var values = [_fixed(d.r), _fixed(d.g), _fixed(d.b), _fixed(d.roughness), _fixed(d.metallic), String(d.layer)]
        for i in range(6):
            var cell = Rect(c.x + Float32(i % 3) * (cw + gap), y + Float32(i // 3) * row, cw, row - 4 * k)
            self._value_cell(cell, ADJ_RED + i, names[i], values[i], False, False)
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
        self._head(lay, "篩選", "鎖住：看得到但點不到　隱藏：不畫出來")
        if self.ui.face(lay.close, "", plain_look(self.skin, IC_CLOSE)):
            self.panel_open = False
            self._log_click("close")
        var c = lay.content
        var row = ROW_DP * k
        var bw = 56 * k
        var gap = 8 * k
        var changed = False
        var count = List[Int](length=FILTER_COUNT, fill=0)
        for h in self.ed.world.bodies():
            var rec = body_record(self.ed.world, h)
            count[0 if rec.is_static else 1] += 1
            count[3 if rec.kind == BODY_SPHERE else (4 if rec.kind == BODY_CAPSULE else 2)] += 1
        var y = c.y
        for i in range(FILTER_COUNT):
            if i == 0 or i == 2:
                self._group(Rect(c.x, y, c.w, 20 * k), "會不會動" if i == 0 else "形狀")
                if i == 0:
                    for j in range(2):
                        self.ui.text_in(Rect(c.x + c.w - Float32(2 - j) * (bw + gap) + gap, y, bw, 20 * k), vis_label(VIS_LOCK if j == 0 else VIS_HIDE), TEXT_SMALL * self.skin.t, MUTED, ALIGN_CENTER)
                y += 22 * k
            self.ui.text_in(Rect(c.x + 2 * k, y, c.w, 48 * k), filter_label(i), TEXT_VALUE * self.skin.t, INK, 0, True)
            self.ui.text_in(Rect(c.x + 56 * k, y + k, c.w, 48 * k), String(count[i]) + " 個", TEXT_SMALL * self.skin.t, MUTED)
            for j in range(2):  # neither: the kind is seen and picked
                var v = VIS_LOCK if j == 0 else VIS_HIDE
                var on = self.filter[i] == v
                var r = Rect(c.x + c.w - Float32(2 - j) * (bw + gap) + gap, y, bw, 48 * k)
                self.filter_rects.append(r)
                var look = button_look(self.skin, IC_LOCK if j == 0 else IC_EYEOFF, on)
                if self.ui.face(r, "", look):
                    self.filter[i] = VIS_PICK if on else v
                    changed = True
                    self._log_click("filter " + filter_label(i) + " " + vis_label(self.filter[i]))
            y += 54 * k
        if changed:  # the selected bodies the filter now locks or hides are let go; the others stay selected
            var kept = String("select_many")
            var dropped = 0
            for h in self.ed.selection:
                if self.ed.world.is_alive(h) and self.visibility(h) != VIS_PICK:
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
            counts[asset_kind(r.text)] += 1
            var ek = self.ed.shelf.entry(r.text)
            if ek < 0 or self.ed.shelf.db.entries[ek].status != STATUS_OK:
                failed += 1
        var ib = Rect(c.x, c.y, 2 * TARGET_DP * k, row - 4 * k)
        self.asset_buttons.append(ib)
        if self.ui.face(ib, "匯入", button_look(self.skin, IC_IMPORT, len(rows) == 0), self.import_id < 0 and not self.ed.playing):
            self.pick_asset()
            self._log_click("assets 匯入")
        var summary = "網格 " + String(counts[0]) + "、音效 " + String(counts[1]) + "、快取 " + String(counts[2])
        if failed > 0:
            summary += "、失敗 " + String(failed)
        if len(rows) > 0:
            self.ui.text_in(Rect(ib.x + ib.w + 12 * k, c.y + 6 * k, c.w - ib.w - 12 * k, 22 * k), String(len(rows)) + " 個素材", TEXT_BODY * self.skin.t, INK, 0, True)
            self.ui.text_in(Rect(ib.x + ib.w + 12 * k, c.y + 28 * k, c.w - ib.w - 12 * k, 18 * k), summary, TEXT_SMALL * self.skin.t, AMBER if failed > 0 else MUTED)
        var area = Rect(c.x, c.y + row, c.w, c.h - row)
        if len(rows) == 0:
            var mid = area.y + area.h * 0.3
            self.ui.text_in(Rect(area.x, mid, area.w, 26 * k), "還沒有素材", TEXT_TITLE * self.skin.t, INK, ALIGN_CENTER, True)
            self.ui.text_in(Rect(area.x, mid + 30 * k, area.w, 22 * k), "可以匯入 3D 模型（.glb）和", TEXT_BODY * self.skin.t, MUTED, ALIGN_CENTER)
            self.ui.text_in(Rect(area.x, mid + 52 * k, area.w, 22 * k), "音效（.wav、.mp3、.flac）", TEXT_BODY * self.skin.t, MUTED, ALIGN_CENTER)
            return
        var order = List[Int]()  # the rows by kind, each kind under its heading
        for kd in range(4):
            for i in range(len(rows)):
                if asset_kind(rows[i].text) == kd:
                    order.append(i)
        var kinds = 0
        for n in counts:
            kinds += 1 if n > 0 else 0
        var y = self.ui.begin_scroll(area, self.asset_scroll, Float32(len(rows)) * row + Float32(kinds) * 28 * k)
        var before = -1
        for i in order:
            var path = rows[i].text
            var kd = asset_kind(path)
            if kd != before:
                before = kd
                self.ui.text_in(Rect(area.x + 4 * k, y, area.w, 28 * k), asset_kind_label(path), TEXT_SMALL * self.skin.t, BLUE, 0, True)
                y += 28 * k
            var ek = self.ed.shelf.entry(path)
            var state = String("來源不在這台裝置")
            if ek >= 0:
                ref e = self.ed.shelf.db.entries[ek]
                state = size_text(len(e.artifact)) if e.status == STATUS_OK else String("失敗")
            var r = Rect(area.x, y, area.w, row - 4 * k)
            y += row
            if r.y > area.y + area.h or r.y + r.h < area.y:
                self.ui.counter += 1  # out of view: the rows after it keep their ids
                continue
            self.asset_rects.append(r)
            var look = row_look(self.skin, IC_BOX if kd == KIND_MESH else (IC_PLAY if kd == 1 else IC_TABLE), state)
            if ek >= 0 and self.ed.shelf.db.entries[ek].status != STATUS_OK:
                look.note_ink = RED
            if self.ui.face(r, String(rows[i].path[byte = 6 :]), look):
                self.asset_open = path
                self.asset_scroll = ScrollState()
                self._log_click("asset_open " + path)
        self.ui.end_scroll()

    def _asset_page(mut self, lay: A2Layout) raises:
        """One asset: 返回, 移除; what bake / preview say about it; a mesh's settings; its points from above and the front."""
        var k = lay.k
        var c = lay.content
        var row = ROW_DP * k
        var path = self.asset_open
        var ek = self.ed.shelf.entry(path)
        var si = self.ed.shelf.find(path)
        var bw = TARGET_DP * k
        var back = Rect(c.x, c.y, bw, row - 4 * k)
        self.asset_buttons.append(back)
        if self.ui.face(back, "", plain_look(self.skin, IC_CHEVLEFT)):
            self.asset_open = String()
            self.asset_scroll = ScrollState()
            self._log_click("asset_back")
            return
        var rm = Rect(c.x + c.w - bw, c.y, bw, row - 4 * k)
        self.asset_buttons.append(rm)
        if self._icon_button(rm, IC_DELETE, RED, not self.ed.playing):
            self.ed.request("asset_remove " + path)
            self.asset_open = String()
            self.asset_scroll = ScrollState()
            self._log_click("asset_remove " + path)
            return
        var slash = path.rfind("/")
        self.ui.text_in(Rect(c.x + bw + 4 * k, c.y, c.w - 2 * bw - 8 * k, row - 4 * k), String(path[byte = slash + 1 :]), TEXT_TITLE * self.skin.t, INK, 0, True)
        var c0 = c.y
        if ek < 0 or si < 0:
            self.ui.label(Rect(c.x, c0 + row, c.w, row), "來源不在這台裝置：用 匯入 再選一次這個檔案")
            return
        var settings = self.ed.shelf.sources[si].settings
        if self.aview.key != view_key(self.ed.shelf.db.entries[ek], settings):  # made once per artifact and settings
            var b = self.ed.shelf.blob_index(self.ed.shelf.sources[si].sha)
            self.aview = asset_view(self.ed.shelf.db.entries[ek], self.ed.shelf.blobs[b].data, settings)
        var line_h = row * 0.5
        var mesh = asset_kind(path) == KIND_MESH and self.ed.shelf.db.entries[ek].status == STATUS_OK
        var n_set = 3 if mesh else (1 if settings.byte_length() > 0 else 0)
        var dots_h = min(c.w * 0.5, Float32(160) * k)
        var wraps = List[Int]()  # a long line (an importer's error, a cache's summary) wraps: give it the lines it takes
        var text_lines = 0
        for l in self.aview.lines:
            var n = max(1, Int(ceil(self.ui.text_width(l) * 1.1 / max(c.w - 4 * k, Float32(1)))))
            wraps.append(n)
            text_lines += n
        var content_h = Float32(text_lines) * line_h + Float32(n_set) * row + (dots_h + 8 * k if len(self.aview.dots) > 0 else Float32(0))
        var area = Rect(c.x, c0 + row, c.w, c.h - row)
        var y = self.ui.begin_scroll(area, self.asset_scroll, content_h)
        if len(self.aview.dots) > 0:  # what it looks like comes first
            self._dots(Rect(c.x, y, c.w, dots_h), k)
            y += dots_h + 8 * k
        if mesh:
            var col = _lmesh_u32(self.ed.shelf.db.entries[ek].artifact, 24)
            var tris = _lmesh_u32(self.ed.shelf.db.entries[ek].artifact, 12)
            var budget = _setting_int(settings, "simplify_tris", -1)
            var angle = _setting_int(settings, "active_angle_deg", 5)
            # two values and one pair of buttons for the chosen one
            var half = (c.w - 6 * k) / 2
            var can = not self.ed.playing
            for f in range(2):
                var cr = Rect(c.x + Float32(f) * (half + 6 * k), y, half, row - 4 * k)
                self.asset_buttons.append(cr)
                var look = cell_look(self.skin, ("碰撞三角形" + ("（上限 " + String(budget) + "）" if budget > 0 else "（不簡化）")) if f == 0 else "活動邊角度")
                if self.asset_adjust == f:
                    look.edge = BLUE
                    look.edge_px = 2 * k
                    look.fill = SURF3
                if self.ui.face(cr, String(col) if f == 0 else String(angle) + " 度", look):
                    self.asset_adjust = f
                    self._log_click("asset_value " + String(f))
            y += row
            # the collision triangle budget: halve or double what the mesh has now; doubling past the draw mesh drops it
            var edge = self.asset_adjust == 1
            var less = Rect(c.x, y, half, row - 4 * k)
            var more = Rect(c.x + half + 6 * k, y, half, row - 4 * k)
            self.asset_buttons.append(less)
            self.asset_buttons.append(more)
            var way = 0
            if self.ui.face(less, "5 度" if edge else "減半", button_look(self.skin, IC_MINUS), can and (angle > 0 if edge else col > 4)):
                way = -1
            if self.ui.face(more, "5 度" if edge else "加倍", button_look(self.skin, IC_ADD), can and (angle < 180 if edge else budget > 0)):
                way = 1
            if way != 0 and edge:
                self.ed.request(_settings_line(path, settings, budget, min(180, max(0, angle + 5 * way))))
                self._log_click("asset_angle " + ("-" if way < 0 else "+"))
            elif way != 0:
                self.ed.request(_settings_line(path, settings, max(4, col // 2) if way < 0 else (-1 if col * 2 >= tris else col * 2), angle))
                self._log_click("asset_tris " + ("-" if way < 0 else "+"))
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

    def _dots(mut self, r: Rect, k: Float32):
        """The view's points from above (x, z) on the left and from the front (x, y) on the right, each fitted to its square."""
        var d = self.aview.dots.copy()
        var n = len(d) // 3
        var lo = List[Float64](length=3, fill=1e300)
        var hi = List[Float64](length=3, fill=-1e300)
        for i in range(n):
            for a in range(3):
                lo[a] = min(lo[a], d[3 * i + a])
                hi[a] = max(hi[a], d[3 * i + a])
        var side = min(r.h, r.w / 2 - 8 * k)
        var dot = 2 * k
        for v in range(2):
            var box = Rect(r.x + Float32(v) * (r.w / 2), r.y, side, side)
            self.ui.list.round_fill(box, 10 * k, BG, DISC)
            var ax = 0
            var ay = 2 if v == 0 else 1
            var wide = hi[ax] - lo[ax]
            var tall = hi[ay] - lo[ay]
            var span = max(max(wide, tall), 1e-9)
            var room = side - 34 * k  # the points stay 12 dp off the sides and under the caption
            for i in range(n):
                var fx = (d[3 * i + ax] - lo[ax] + (span - wide) / 2) / span  # the shorter side is centred
                var fy = (d[3 * i + ay] - lo[ay] + (span - tall) / 2) / span
                var px = box.x + 17 * k + Float32(fx) * room - dot / 2
                var py = box.y + side - 10 * k - Float32(fy) * room - dot / 2
                self.ui.list.image(Rect(px, py, dot * 1.4, dot * 1.4), DISC, BLUE)
            self.ui.text_in(Rect(box.x + 10 * k, box.y + 4 * k, side, 20 * k), "上視" if v == 0 else "前視", TEXT_SMALL * self.skin.t, MUTED)

    def _heat(mut self, lay: A2Layout) raises:
        """熱點: each segment's measured ms (mean of the last HEAT_FRAMES frames), then the groups of touching bodies
        with the most contact points; a group's ms is the physics ms split by contact points (an estimate). A tap on a
        group selects its bodies and turns the camera to them."""
        var k = lay.k
        var total = self.frame_ms()
        self._head(lay, "這一幀 " + _fixed(total) + " ms", String(HEAT_FRAMES) + " 幀的平均，單位毫秒")
        if self.ui.face(lay.close, "", plain_look(self.skin, IC_CLOSE)):
            self.panel_open = False
            self.page = PG_TABS
            self._log_click("close")
        var c = lay.content
        var row = ROW_DP * k
        var y = c.y
        var says = String()
        for i in range(SEG_COUNT):
            says += ("　" if i > 0 else "") + seg_label(i) + " " + _fixed(self.seg_mean(i))
        self.ui.text_in(Rect(c.x + 2 * k, y, c.w - 4 * k, 24 * k), says, TEXT_SMALL * self.skin.t, INK)
        y += 28 * k
        var physics = self.physics_ms()
        var report = heat_report(self.ed.world)
        self.heat_groups = report.count
        if report.count == 0:
            self.ui.label(Rect(c.x, y, c.w, row), "沒有互相接觸的動態物體" if self.ed.playing else "試玩時才有物理接觸")
            return
        var how = "物理停著，用最後 " + String(self.phys_frames) + " 幀的 " + _fixed(physics) + " ms 估計" if (self.frozen or self.scrubbing) else "毫秒是估計"
        self.ui.text_in(Rect(c.x + 2 * k, y, c.w, row * 0.6), "堆在一起的物體共 " + String(report.count) + " 堆，接觸越多越慢；" + how, TEXT_SMALL * self.skin.t, MUTED)
        y += row * 0.7
        for i in range(len(report.groups)):
            if y + row > c.y + c.h + Float32(0.001):
                break
            ref g = report.groups[i]
            var ms = physics * Float64(g.points) / Float64(max(report.points, 1))
            var first = body_name(body_record(self.ed.world, g.bodies[0]).kind, g.bodies[0])
            var name = first if len(g.bodies) == 1 else first + " 等 " + String(len(g.bodies)) + " 個"
            self.heat_rects.append(Rect(c.x, y, c.w, row - 4 * k))
            var hit = self.ui.face(Rect(c.x, y, c.w, row - 4 * k), String(i + 1) + ". " + name, row_look(self.skin, -1, String(g.points) + " 個接觸點　約 " + _fixed(ms) + " ms", self._all_selected(g.bodies)))
            self.ui.list.round_fill(Rect(c.x + 14 * k, y + row - 12 * k, max((c.w - 28 * k) * Float32(g.points) / Float32(max(report.groups[0].points, 1)), 3 * k), 3 * k), 1.5 * k, AMBER, DISC)
            if hit:
                self.request_selection(g.bodies)
                self.cam_target = g.center
                self._log_click("heat_pick " + String(i))
            y += row

    def _graph(mut self, lay: A2Layout) raises:
        """節點圖: a graph as lists (editor/graph_view.mojo). 列表: one row per node; a node's page: its inputs (a tap lists
        the outputs that may feed it) and its parameters (- and + for numbers); 加節點 lists the kinds of the graph's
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
        if self.graph_mode != GM_LIST and self.graph_mode != GM_TYPE and self.graph_mode != GM_KIND and g.node_index(self.graph_sel) < 0:
            self.graph_mode = GM_LIST  # the node went away (an undo)
        if (self.graph_mode == GM_KIND or self.graph_mode == GM_SOURCE) and not typed:
            self.graph_mode = GM_LIST
        var head = String()
        var problems = List[String]()
        if typed:
            problems = StandardGraphs.problems(g)
        if self.graph_mode == GM_LIST:
            head = g.name + " · " + (g.type_name if typed else String("沒有類型")) + " · " + String(len(g.nodes)) + " 節點 · " + String(len(problems)) + " 問題"
        elif self.graph_mode == GM_NODE:
            head = String()
        elif self.graph_mode == GM_KIND:
            head = "加哪一種節點"
        elif self.graph_mode == GM_TYPE:
            head = "圖的類型"
        else:
            head = String(self.graph_sel) + "." + self.graph_port + " 接到"
        if busy:
            head = "試玩中不能改圖"
        var tap = self.rail_hit
        var mode = self.graph_mode  # a tap changes self.graph_mode: what follows still belongs to this frame's page
        var title = "節點圖 · " + g.name
        if mode == GM_NODE:
            title = node_title(g, self.graph_sel)
            head = "點輸入選來源，點參數改數值"
        elif mode == GM_KIND or mode == GM_TYPE:
            title = head
            head = "點一種加進來" if mode == GM_KIND else "類型決定能加哪些節點"
        elif mode == GM_SOURCE:
            title = node_title(g, self.graph_sel) + " 的" + port_label(self.graph_port) + "接到"
            head = "點一個輸出"
        else:
            head = (type_label(g.type_name) + " · " if typed else String()) + String(len(g.nodes)) + " 個節點 · " + String(len(problems)) + " 個問題"
        if busy:
            head = "試玩中不能改圖"
        var head_btns = 1 if (mode == GM_LIST and typed) or mode == GM_NODE else 0
        self._head(lay, title, head, head_btns, AMBER if busy or (mode == GM_LIST and len(problems) > 0) else MUTED)
        if self.ui.face(lay.close, "", plain_look(self.skin, IC_CLOSE)):
            self.page = PG_TABS
            self.panel_open = False
            self._log_click("close")
            return
        var c = lay.content
        var gap = 6 * k
        var bh = 56 * k
        var area = c
        var row = (ROW_DP + 4) * k  # 56 dp targets, 4 dp apart
        var labels = List[String]()
        var keys = List[String]()  # what a tap on the row means: a node id, a kind, a type, `src.port`, or `-`
        var shown = List[String]()  # the first line of problems after the node rows
        if self.graph_mode == GM_LIST:
            for n in g.nodes:
                labels.append(node_title(g, n.id))
                keys.append(String(n.id))
        elif self.graph_mode == GM_NODE:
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
        elif self.graph_mode == GM_KIND:
            for kd in gt.kinds:
                labels.append(kind_label(kd.name))
                keys.append(kd.name)
        elif self.graph_mode == GM_TYPE:
            for tn in StandardGraphs.names():
                labels.append(type_label(tn))
                keys.append(tn)
        else:
            labels.append(String(NONE_TEXT) + " 不接")
            keys.append(String("-"))
            for sc in source_choices(g, gt, self.graph_sel, self.graph_port):
                labels.append(sc.text)
                keys.append(String(sc.node) + "." + sc.port)
        if mode == GM_LIST:
            for i in range(min(len(problems), 6)):
                shown.append(problem_words(g, problems[i]))
            if typed:
                self._graph_board(g, gt, area, shown, busy)
            else:
                self.ui.text_in(Rect(area.x, area.y, area.w, 40 * k), "先選這張圖的類型，才能加節點", TEXT_BODY * self.skin.t, MUTED)
        else:
            var nums = List[String]()  # the node's numeric parameters: one of them is chosen, one - and + change it
            if mode == GM_NODE:
                for key in keys:
                    if key.startswith("param "):
                        var pk = String(key[byte=6:])
                        if not gt.is_text_param(g.nodes[g.node_index(self.graph_sel)].kind, pk) and _is_number(param_value(g, self.graph_sel, pk)):
                            nums.append(pk)
                if len(nums) > 0 and not (self.graph_param in nums):
                    self.graph_param = nums[0].copy()
            if len(nums) > 0:
                area = Rect(c.x, c.y, c.w, c.h - bh - gap)
                var bar = Rect(c.x, c.y + c.h - bh, c.w, bh)
                var ends = self._stepper_rects(bar)
                self.graph_buttons.append(ends[0])
                self.graph_buttons.append(ends[1])
                var way = 0
                if self.ui.face(ends[0], "", button_look(self.skin, IC_MINUS), not busy):
                    way = -1
                self.ui.text_in(Rect(bar.x + bh, bar.y, bar.w - 2 * bh, bh), "正在改 " + port_label(self.graph_param) + "，一次 0.1", TEXT_BODY * self.skin.t, MUTED, ALIGN_CENTER)
                if self.ui.face(ends[1], "", button_look(self.skin, IC_ADD), not busy):
                    way = 1
                if way != 0:
                    var cur = Float64(param_value(g, self.graph_sel, self.graph_param))
                    self.ed.request("graph_set " + String(self.graph_sel) + " " + self.graph_param + " " + String(_round2(cur + 0.1 * Float64(way))))
                    self._log_click("graph param " + ("plus" if way > 0 else "minus"))
            var top = self.ui.begin_scroll(area, self.graph_scroll, Float32(len(labels)) * row)
            for i in range(len(labels)):
                var r = Rect(c.x, top + Float32(i) * row, c.w, row - 4 * k)
                var parts = labels[i].split("\n")
                if mode == GM_NODE and keys[i].startswith("param "):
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
                    hit = self.ui.face(r, labels[i], row_look(self.skin, IC_LINK if mode == GM_SOURCE else IC_GRAPH), not busy)
                if hit:
                    self._graph_tap(keys[i], g)
            self.ui.end_scroll()
        # what adds and removes: the rail and the top row
        var back = lay.rail_buttons[0]
        if mode == GM_LIST:
            var ty = self._head_button(lay, 0) if typed else Rect(c.x, c.y + 44 * k, c.w, bh)
            self.graph_buttons.append(lay.rail_buttons[1])
            self.graph_buttons.append(ty)
            if tap == 1 and typed and not busy:
                self.graph_mode = GM_KIND
                self.graph_scroll = ScrollState()
                self._log_click("graph add_open")
            if self.ui.face(ty, "類型" if typed else "選類型", tool_look(self.skin, IC_TYPE) if typed else button_look(self.skin, IC_TYPE, True), not busy):
                self.graph_mode = GM_TYPE
                self.graph_scroll = ScrollState()
                self._log_click("graph type_open")
            if tap == 0:
                self.page = PG_TABS
                self.panel_open = False
                self._log_click("close")
            return
        self.graph_buttons.append(back)
        if mode == GM_NODE:
            var rm = self._head_button(lay, 0)
            self.graph_buttons.append(rm)
            if self.ui.face(rm, "刪除", tool_look(self.skin, IC_DELETE), not busy):
                self.ed.request("graph_remove " + String(self.graph_sel))
                self.graph_mode = GM_LIST
                self.graph_scroll = ScrollState()
                self._log_click("graph remove")
        if tap == 0:
            self.graph_mode = GM_NODE if mode == GM_SOURCE else GM_LIST
            self.graph_scroll = ScrollState()
            self._log_click("graph back")

    def _graph_source(self, g: Graph, port: String) -> String:
        """What feeds the chosen node's input, by the node's name."""
        for e in g.edges:
            if e.dst == self.graph_sel and e.dst_port == port:
                return node_title(g, e.src)
        return "沒接"

    def _graph_board(mut self, g: Graph, gt: GraphType, area: Rect, problems: List[String], busy: Bool) raises:
        """The nodes as cards, each right of what feeds it (`board_cells`), with a wire per edge from the source's right edge
        to the input's dot at the left edge; a tap on a card opens the node. `graph_rows` is in the order of the nodes."""
        var k = self.skin.k
        var cells = board_cells(g)
        var rows = 0
        for q in cells:
            rows = max(rows, q[1] + 1)
        var gx = 22 * k
        var cw = (area.w - 3 * gx - 12 * k) / 4
        var ch = 74 * k
        var pitch = ch + 12 * k
        var top = self.ui.begin_scroll(area, self.graph_scroll, Float32(rows) * pitch + Float32(len(problems)) * 24 * k + 8 * k)
        var rects = List[Rect]()
        for q in cells:
            rects.append(Rect(area.x + 6 * k + Float32(q[0]) * (cw + gx), top + Float32(q[1]) * pitch, cw, ch))
        for i in range(len(g.nodes)):
            ref n = g.nodes[i]
            var r = rects[i]
            self.graph_rows.append(r)
            var look = card_look(self.skin, String(), n.id == self.graph_sel)
            if self.ui.face(r, "", look):
                self._graph_tap(String(n.id), g)
            var name = param_value(g, n.id, "name")
            var small = TEXT_SMALL * self.skin.t
            self.ui.text_in(Rect(r.x + 12 * k, r.y + 14 * k, r.w - 20 * k, 20 * k), kind_label(n.kind), 13 * self.skin.t, INK, 0, True)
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
            self.ui.text_in(Rect(r.x + 12 * k, r.y + 38 * k, r.w - 20 * k, 18 * k), sub, small, BLUE, ALIGN_RIGHT if has_in else 0)
            var used = kd >= 0 and len(gt.kinds[kd].outputs) == 0  # the output node feeds nothing by design
            for e in g.edges:
                used = used or e.src == n.id
            if not used:
                self.ui.text_in(Rect(r.x + 12 * k, r.y + 54 * k, r.w - 20 * k, 16 * k), "沒有接", small, AMBER)
            if kd >= 0:  # each input's name beside the dot its wire ends in
                var np = len(gt.kinds[kd].inputs)
                for j in range(np):
                    var py = r.y + _port_y(j, np) * k
                    self.ui.text_in(Rect(r.x + 12 * k, py - 9 * k, r.w - 20 * k, 18 * k), port_label(gt.kinds[kd].inputs[j].name), small, MUTED)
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
        for i in range(len(problems)):
            self.ui.text_in(Rect(area.x + 6 * k, top + Float32(rows) * pitch + Float32(i) * 24 * k, area.w - 12 * k, 24 * k), problems[i], TEXT_SMALL * self.skin.t, AMBER)
        self.ui.end_scroll()

    def _graph_tap(mut self, key: String, g: Graph) raises:
        """A row of the graph page was tapped: `key` says which (see `_graph`)."""
        if self.graph_mode == GM_LIST:
            self.graph_sel = Int(key)
            self.graph_mode = GM_NODE
            self.graph_scroll = ScrollState()
            self._log_click("graph node " + key)
        elif self.graph_mode == GM_NODE:
            if key.startswith("in "):
                self.graph_port = String(key[byte=3:])
                self.graph_mode = GM_SOURCE
                self.graph_scroll = ScrollState()
                self._log_click("graph input " + self.graph_port)
            else:
                self.ed.request("graph_set " + String(self.graph_sel) + " " + String(key[byte=6:]) + " 0")
                self._log_click("graph param set")
        elif self.graph_mode == GM_KIND:
            var id = next_node_id(g)
            self.ed.request("graph_add " + String(id) + " " + key)
            self.graph_sel = id
            self.graph_mode = GM_NODE
            self.graph_scroll = ScrollState()
            self._log_click("graph add " + key)
        elif self.graph_mode == GM_TYPE:
            self.ed.request("graph_type " + key)
            self.graph_mode = GM_LIST
            self.graph_scroll = ScrollState()
            self._log_click("graph type " + key)
        else:
            var target = String(self.graph_sel) + "." + self.graph_port
            if key == "-":
                if source_text(g, self.graph_sel, self.graph_port) != String(NONE_TEXT):
                    self.ed.request("graph_disconnect " + target)
            else:
                self.ed.request("graph_wire " + key + " " + target)
            self.graph_mode = GM_NODE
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
            if self.ui.key == KEY_ENTER or elsewhere or not self.ui.wants_text():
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
                var doc = DOC_SHEET if String(parts[0]) == "sheet" else DOC_DIALOGUE
                var lines = sheet_lines(self.ed.sheet_text if doc == DOC_SHEET else self.ed.dialogue_text)
                var at = Int(String(parts[1]))
                var text = String(self.text_draft.strip())
                if at >= 0 and at < len(lines) and text != lines[at] and text.byte_length() > 0:
                    var old = state_name(lines[at]) if doc == DOC_SHEET else String()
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
            self.check_issues.append(SceneIssue.at(CHECK_ERROR, 0, "檢查沒有跑完：" + String(e)))
        self.check_issues = group_issues(self.check_issues)
        self.check_ms = Float64(perf_counter_ns() - t0) / 1e6

    def open_checks(mut self):
        """檢查: the page of the scene's problems (step 14c, T38), from the status chip. A tap on a row opens where the
        problem is; 修正 runs the row's fix as one command (one undo step)."""
        self.panel_open = True
        self.page = PG_CHECK
        self.check_scroll = ScrollState()
        self.close_popup()
        self._log_click("checks")

    def _check_go(mut self, i: Int) raises:
        """Open the page where problem i is: the event sheet or dialogue at the event or section holding the line, the
        node graph, a table's cell, the asset list."""
        var s = self.check_issues[i].copy()
        if s.go == GO_SHEET or s.go == GO_DIALOGUE:
            var doc = DOC_SHEET if s.go == GO_SHEET else DOC_DIALOGUE
            self.open_sheet(doc)
            var lines = sheet_lines(self.ed.sheet_text if doc == DOC_SHEET else self.ed.dialogue_text)
            var at = s.line if doc == DOC_SHEET else s.line - 1  # the dialogue's lines are counted from 1
            at = min(at, len(lines) - 1)
            while at > 0 and not (is_header(lines[at]) if doc == DOC_SHEET else is_section(lines[at])):
                at -= 1
            if at >= 0 and at < len(lines):
                self.sheet_at = at
                self.sheet_mode = SM_EVENT
        elif s.go == GO_GRAPH:
            if self.page != PG_GRAPH:
                self.open_graph()
        elif s.go == GO_TABLE and s.table >= 0 and s.table < len(self.ed.tables):
            if self.page != PG_TABLE:
                self.open_table()
            self.table_sel = s.table
            self.table_mode = TM_GRID
            self._table_refresh()
            var f = self.table_view.schema.find(s.field) if s.field.byte_length() > 0 else -1
            if f >= 0 and self.table_view.entry(s.entry) >= 0:
                self.table_entry = s.entry
                self.table_field = f
                self.table_mode = TM_CELL
        elif s.go == GO_ASSET:
            self.page = PG_TABS
            self.tab = TAB_ASSETS
            self.panel_open = True
        self._log_click("check go " + String(i))

    def _checks(mut self, lay: A2Layout) raises:
        var k = lay.k
        var errs = error_count(self.check_issues)
        self._head(lay, "檢查 " + String(len(self.check_issues)) + " 項", String(errs) + " 個錯誤 · " + String(len(self.check_issues) - errs) + " 個注意　點一列跳到問題的地方")
        if self.ui.face(lay.close, "", plain_look(self.skin, IC_CLOSE)):
            self.panel_open = False
            self.page = PG_TABS
            self._log_click("close")
        var c = lay.content
        var row = ROW_DP * k
        var gap = 4 * k
        var bh = TARGET_DP * k
        var by = c.y + c.h - bh
        var fix_w = 96 * k
        var view = Rect(c.x, c.y, c.w, by - gap - c.y)
        var total = Float32(len(self.check_issues)) * row
        var top = self.ui.begin_scroll(view, self.check_scroll, total)
        var lo = max(0, Int((view.y - top) / row) - 1)
        var hi = min(len(self.check_issues), lo + Int(view.h / row) + 3)
        var go = -1
        var fix = -1
        for i in range(lo, hi):
            ref s = self.check_issues[i]
            var y = top + Float32(i) * row
            var has_fix = s.fix.byte_length() > 0
            var r = Rect(c.x, y, c.w - (fix_w + gap if has_fix else 0), row - gap)
            self.check_rows.append(r)
            var ink = RED if s.severity == CHECK_ERROR else AMBER
            var ipx = 20 * k
            var said = s.text.copy()
            var hit = self.ui.face(r, "", row_look(self.skin))
            self.ui.list.image(Rect(r.x + 10 * k, r.y + (r.h - ipx) / 2, ipx, ipx), icon_id(IC_WARN, ipx), ink)
            self._two_lines(Rect(r.x + 40 * k, r.y, r.w - 46 * k, r.h), said)
            if hit:
                go = i
            if has_fix:
                var fr = Rect(c.x + c.w - fix_w, y, fix_w, row - gap)
                self.check_buttons.append(fr)
                if self.ui.face(fr, "修正", button_look(self.skin, IC_CHECK, True), not self.ed.playing):
                    fix = i
        self.ui.end_scroll()
        var heat = Rect(c.x, by, c.w, bh)
        self.check_buttons.append(heat)
        if self.ui.face(heat, "熱點　這一幀 " + _fixed(self.frame_ms()) + " ms", button_look(self.skin, IC_CLOCK)):
            self.page = PG_HEAT
            self._log_click("heat")
        if fix >= 0:
            self.ed.request(self.check_issues[fix].fix)
            self.say(self.check_issues[fix].fix_label + "：" + self.check_issues[fix].text)
            self._log_click("check fix " + String(fix))
        elif go >= 0:
            self._check_go(go)

    def open_table(mut self):
        """資料表: the page of data tables (step 14a, T35 / T36). A second call closes it."""
        if self.page == PG_TABLE and self.panel_open:
            self.page = PG_TABS
            self.panel_open = False
            return
        self.panel_open = True
        self.page = PG_TABLE
        self.table_mode = TM_LIST if self.table_sel < 0 or self.table_sel >= len(self.ed.tables) else self.table_mode
        if self.table_mode == TM_CELL:
            self.table_mode = TM_GRID
        self.table_since = len(self.ed.messages)
        self.table_scroll = ScrollState()
        self.close_popup()
        self._log_click("table")

    def pick_table(mut self):
        """開資料表: ask the host for a `.table` file; once one is picked the same button asks for its `.schema`. Two taps,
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
                self.say("沒有開資料表")
                return
            if not result.name.endswith(".table"):
                self.say("開資料表：" + result.name + " 不是 .table 檔")
                return
            var sha = self.ed.shelf.put_blob(result.bytes.copy())
            self.table_picked = "data/" + result.name + " " + sha
            self.say("再點「選 " + self._picked_schema() + "」")
            return
        self.schema_pick_id = -1
        var picked = self.table_picked.copy()
        self.table_picked = String()
        if result.status != FILE_OK or picked.byte_length() == 0:
            self.say("沒有開資料表")
            return
        if not result.name.endswith(".schema"):
            self.say("開資料表：" + result.name + " 不是 .schema 檔")
            return
        var sha = self.ed.shelf.put_blob(result.bytes.copy())
        self.table_wait = len(self.ed.tables)
        self._table_ask("table_open data/" + result.name + " " + sha + " " + picked)
        self._log_click("table open")

    def _picked_schema(self) -> String:
        """The `.schema` the picked `.table` needs: `data/weapons.table <sha>` -> `weapons.schema`."""
        var sp = self.table_picked.find(" ")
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
        """What the file says for one cell, and whether that value is legal (還原 sends it back)."""
        var txt = self.ed.table_texts(self.table_sel)
        var base = table_view(self.ed.tables[self.table_sel].name, txt[0], txt[1], List[String](), List[String]())
        var e = base.entry(entry)
        if e < 0 or field < 0 or field >= base.fields():
            return (String(), False)
        var c = base.cell(e, field)
        return (c.text, c.error.byte_length() == 0)

    def _table_mark(mut self, r: Rect, c: TableCell, k: Float32):
        if c.error.byte_length() > 0:
            self.ui.list.fill(r, TABLE_ERROR)
        if c.edited:
            self.ui.list.fill(Rect(r.x, r.y, 4 * k, r.h), TABLE_EDITED)

    def _table(mut self, lay: A2Layout) raises:
        """資料表: the game's data tables (docs/data-tables.md) as lists, no drag (step 14a). 列表: one row per open table
        (entries, fields, problems, edited cells) and 開資料表 (a `.table`, then its `.schema`). A table: a search field, two
        value columns at a time (< 欄, 欄 >) whose heads sort (小到大, 大到小, off), only the visible rows drawn, a red cell where
        `ludens check` refuses it, an orange bar on an edited one, 只看問題, 匯出 (the `.table` with the edits written in). A
        cell: its kind, range and error, a text field (Enter sends one `table_set`), the words of an enumeration, true /
        false, - / + for numbers, 還原 (back to the file's value). Commands: editor/builtin_table.mojo; the model:
        editor/table_edit.mojo."""
        var k = lay.k
        var busy = self.ed.playing
        if self.table_wait >= 0:
            if len(self.ed.tables) > self.table_wait:  # the table_open ran: show the new table
                self.table_sel = len(self.ed.tables) - 1
                self.table_mode = TM_GRID
                self.table_sort = -1
                self.table_col = 0
                self.table_query = String()
                self.table_bad_only = False
                self.table_scroll = ScrollState()
                self.table_wait = -1
                self.toast_left = 0  # 再點「選 …」 is done
            elif len(self.ed.messages) > self.table_since and self.ed.messages[len(self.ed.messages) - 1].startswith("table_open"):
                self.table_wait = -1  # refused, or it replaced a table of the same name
        if self.table_sel >= len(self.ed.tables):
            self.table_sel = -1  # closed, or an undo took it away
        if self.table_mode != TM_LIST and self.table_sel < 0:
            self.table_mode = TM_LIST
        self._table_refresh()
        var view = self.table_view.copy()
        if self.table_mode >= TM_CELL and (view.entry(self.table_entry) < 0 or self.table_field >= view.fields()):
            self.table_mode = TM_GRID  # the entry went away
        var mode = self.table_mode  # a tap changes self.table_mode: the rows after it still belong to this frame's page
        var nf = view.fields()
        var tap = self.rail_hit
        var head = String()
        var sub = String()
        var warn = False
        if mode == TM_LIST:
            head = "資料表"
            sub = String(len(self.ed.tables)) + " 個表"
        elif mode == TM_SIM or mode == TM_SEQ:
            head = "模擬掉落 · " + _entry_name(view, view.entry(self.table_entry))
            sub = "用 " + view.schema.fields[self.table_field].name + " 欄當權重" if mode == TM_SIM else "最倒楣的那一次：第 " + String(len(self.table_seq)) + " 次才掉到"
        elif mode == TM_GRID:
            head = view.name
            sub = ("列出 " + String(len(self.table_order)) + " 列，共 " if len(self.table_order) != len(view.ids) else String()) + String(len(view.ids)) + " 列"
        else:
            head = self.table_entry + " · " + view.schema.fields[self.table_field].name
            sub = "資料表 " + view.name
        if busy:
            sub = "試玩中不能改"
            warn = True
        elif self.table_view_error.byte_length() > 0 and mode != TM_LIST:
            sub = self.table_view_error
            warn = True
        elif len(self.ed.messages) > self.table_since and self.ed.messages[len(self.ed.messages) - 1].startswith("table_"):
            sub = self.ed.messages[len(self.ed.messages) - 1]
            warn = True
        self._head(lay, head, sub, 4 if mode == TM_GRID else 0, AMBER if warn else MUTED)
        if self.ui.face(lay.close, "", plain_look(self.skin, IC_CLOSE)):
            self._commit_text_draft()
            self.page = PG_TABS
            self.panel_open = False
            self._log_click("close")
            return
        var c = lay.content
        var gap = 6 * k
        var bh = 56 * k
        var row = (ROW_DP + 4) * k
        var y0 = c.y
        var by = c.y + c.h - bh
        if mode == TM_LIST:
            var area = Rect(c.x, y0, c.w, max(by - gap - y0, Float32(0)))
            var top = self.ui.begin_scroll(area, self.table_scroll, Float32(len(self.ed.tables)) * row)
            for i in range(len(self.ed.tables)):
                var r = Rect(c.x, top + Float32(i) * row, c.w, row - 4 * k)
                var t = self.ed.tables[i].copy()
                var text = String()
                if i == self.table_sel and self.table_view_error.byte_length() == 0:
                    text += String(len(view.ids)) + " 列　" + String(view.bad_cells) + " 個問題"
                elif self.ed.shelf.blob_index(t.table_sha) < 0 or self.ed.shelf.blob_index(t.schema_sha) < 0:
                    text += "未載入"
                else:
                    text += t.table_path
                if len(t.keys) > 0:
                    text += "　改了 " + String(len(t.keys)) + " 格"
                self.table_rows.append(r)
                if self.ui.face(r, t.name, row_look(self.skin, IC_TABLE, text, i == self.table_sel)):
                    self.table_sel = i
                    self.table_mode = TM_GRID
                    self.table_sort = -1
                    self.table_col = 0
                    self.table_query = String()
                    self.table_bad_only = False
                    self.table_scroll = ScrollState()
                    self._log_click("table " + t.name)
            self.ui.end_scroll()
            var none = len(self.ed.tables) == 0
            if none:
                self.ui.text_in(Rect(area.x, area.y + area.h * 0.3, area.w, 26 * k), "還沒有開資料表", TEXT_TITLE * self.skin.t, INK, ALIGN_CENTER, True)
                self.ui.text_in(Rect(area.x, area.y + area.h * 0.3 + 30 * k, area.w, 22 * k), "武器、敵人的數值都放在資料表裡。要選兩個檔：", TEXT_BODY * self.skin.t, MUTED, ALIGN_CENTER)
                self.ui.text_in(Rect(area.x, area.y + area.h * 0.3 + 54 * k, area.w, 22 * k), "先選資料（.table），再選欄位說明（.schema）", TEXT_BODY * self.skin.t, MUTED, ALIGN_CENTER)
            var q = c.w if none else (c.w - gap) / 2
            var open = Rect(c.x, by, q, bh)
            self.table_buttons.append(open)
            var label = "再選 " + self._picked_schema() if self.table_picked.byte_length() > 0 else String("開資料表")
            if self.ui.face(open, label, button_look(self.skin, IC_OPEN, len(self.ed.tables) == 0), not busy and self.table_pick_id < 0 and self.schema_pick_id < 0):
                self.pick_table()
                self._log_click("table pick")
            var close = Rect(c.x + q + gap, by, q if not none else 0, bh)
            self.table_buttons.append(close)
            if not none and self.ui.face(close, "關掉選的", button_look(self.skin, IC_CLOSE), not busy and self.table_sel >= 0):
                self._table_ask("table_close " + self.ed.tables[self.table_sel].name)
                self.table_sel = -1
                self._log_click("table close")
            if tap == 0:
                self.page = PG_TABS
                self.panel_open = False
                self._log_click("close")
            return
        if mode == TM_GRID:
            # one row: the search field over the id column, then as many column heads as fit 116 dp each, at least two
            var idw = min(c.w * 0.34, 190 * k)
            var cols = max(min(Int((c.w - idw) / (116 * k + gap)), nf), 2)
            var cw = (c.w - idw - Float32(cols) * gap) / Float32(cols)
            var sr = Rect(c.x, y0, idw, bh)
            self.text_rects.append(sr)
            self.table_rows.append(sr)
            var typed = self.ui.text_field(sr, self.table_query, True)
            self.text_row_drawn = True
            if typed != self.table_query:
                self.table_query = typed
                self.table_scroll = ScrollState()
            if self.table_query.byte_length() == 0:
                self.ui.list.image(Rect(sr.x + 12 * k, sr.y + 19 * k, 18 * k, 18 * k), icon_id(IC_SEARCH, 18 * k), MUTED)
                self.ui.text_in(Rect(sr.x + 38 * k, sr.y, sr.w - 44 * k, sr.h), "搜尋", TEXT_BODY * self.skin.t, MUTED)
            var hy = y0
            if self.table_col > max(nf - cols, 0):
                self.table_col = max(nf - cols, 0)
            for j in range(cols):
                var f = self.table_col + j
                var hr = Rect(c.x + idw + gap + Float32(j) * (cw + gap), hy, cw, bh)
                self.table_buttons.append(hr)
                if f >= nf:
                    continue
                var name = view.schema.fields[f].name
                var hl = cell_look(self.skin, "依大到小" if self.table_sort == f and self.table_desc else ("依小到大" if self.table_sort == f else _kind_word(view.schema.fields[f].kind)))
                hl.size = TEXT_BODY * self.skin.t
                if self.table_sort == f:
                    hl.note_ink = BLUE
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
            var ay = hy + bh + gap
            var area = Rect(c.x, ay, c.w, max(c.y + c.h - ay, Float32(0)))
            var n = len(self.table_order)
            var pct_sum = 0.0  # 看成 %: the column's sum over every entry (not only the listed ones)
            if self.table_pct_field >= self.table_col and self.table_pct_field < self.table_col + cols and self.table_pct_field < nf:
                for e2 in range(len(view.ids)):
                    var c2 = view.cell(e2, self.table_pct_field)
                    if c2.has_num and c2.error.byte_length() == 0:
                        pct_sum += c2.num
            var top = self.ui.begin_scroll(area, self.table_scroll, Float32(n) * row)
            var first = max(Int((area.y - top) / row) - 1, 0)
            var stop = min(n, first + Int(area.h / row) + 3)
            for i in range(first, stop):
                var e = self.table_order[i]
                var y = top + Float32(i) * row
                var idr = Rect(c.x, y, idw, row - 4 * k)
                var bad = False
                for f in range(nf):
                    if view.cell(e, f).error.byte_length() > 0:
                        bad = True
                        break
                if bad:
                    self.ui.list.image(Rect(idr.x + 2 * k, idr.y + 19 * k, 16 * k, 16 * k), icon_id(IC_WARN, 16 * k), RED)
                self.ui.text_in(Rect(idr.x + 24 * k, idr.y, idr.w - 26 * k, idr.h), view.ids[e], TEXT_BODY * self.skin.t, INK, 0, True)
                for j in range(cols):
                    var f = self.table_col + j
                    if f >= nf:
                        continue
                    var cr = Rect(c.x + idw + gap + Float32(j) * (cw + gap), y, cw, row - 4 * k)
                    var cell = view.cell(e, f)
                    self.table_rows.append(cr)
                    var shown_text = _unquoted(cell.text)
                    if f == self.table_pct_field and cell.has_num and cell.error.byte_length() == 0 and pct_sum > 0:
                        shown_text += " · " + _pct(cell.num / pct_sum)
                    var bl = button_look(self.skin)
                    if cell.error.byte_length() > 0:
                        bl.edge = RED
                        bl.edge_px = 1.5 * k
                        bl.ink = RED
                    elif cell.edited:
                        bl.ink = AMBER
                    if self.ui.face(cr, shown_text, bl):
                        self._commit_text_draft()
                        self.table_entry = view.ids[e]
                        self.table_field = f
                        self.table_mode = TM_CELL
                        self._log_click("table cell " + view.ids[e] + "." + view.schema.fields[f].name)
            self.ui.end_scroll()
            var names = ["前面欄", "後面欄", "問題 " + String(view.bad_cells), "匯出"]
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
                    self._log_click("table " + names[b])
            self.table_buttons.append(lay.rail_buttons[0])
            if tap == 0:
                self.table_mode = TM_LIST
                self.table_scroll = ScrollState()
                self._log_click("table back")
            return
        if mode == TM_SIM or mode == TM_SEQ:
            self._table_sim_page(lay, view, mode)
            return
        # TM_CELL
        var e = view.entry(self.table_entry)
        var f = self.table_field
        var fd = view.schema.fields[f].copy()
        var cell = view.cell(e, f)
        var kind = _kind_word(fd.kind)
        if fd.kind == K_LIST:
            kind += "，每項是" + _kind_word(fd.of_kind)
        if fd.has_min or fd.has_max:
            kind += " · " + (real_text(fd.lo) if fd.has_min else String("")) + (" 到 " if fd.has_min and fd.has_max else String()) + (real_text(fd.hi) if fd.has_max else String()) + (" 以上" if not fd.has_max else (" 以下" if not fd.has_min else String()))
        if fd.optional:
            kind += " · 可以空著"
        self.ui.text_in(Rect(c.x + 2 * k, y0, c.w, 26 * k), kind + (" · 已改" if cell.edited else String()), TEXT_SMALL * self.skin.t, AMBER if cell.edited else MUTED)
        var ey = y0 + 26 * k
        if cell.error.byte_length() > 0:
            var er = Rect(c.x, ey, c.w, 26 * k)
            self.ui.list.image(Rect(er.x + 2 * k, er.y + 5 * k, 16 * k, 16 * k), icon_id(IC_WARN, 16 * k), RED)
            self.ui.text_in(Rect(er.x + 24 * k, er.y, er.w - 24 * k, er.h), table_reason(cell.error), TEXT_SMALL * self.skin.t, RED)
            ey += 26 * k
        var stepped = (fd.kind == K_INT or fd.kind == K_REAL) and cell.has_num  # - and + at the two ends of the field
        var fr = Rect(c.x + (bh + gap if stepped else 0), ey + gap, c.w - (2 * (bh + gap) if stepped else 0), bh)
        var id = "table " + self.table_entry + " " + fd.name
        var shown = self.text_draft if self.text_draft_key == id else cell.text
        self.text_rects.append(fr)
        self.table_rows.append(fr)
        var list_kind = fd.kind == K_LIST
        var next = self.ui.text_field(fr, shown, not busy and not list_kind)
        self.text_row_drawn = True
        if next != shown:
            self.text_draft = next
            self.text_draft_key = id
        if self.text_draft_key == id:
            var elsewhere = self.ui.pressed() and not fr.contains(self.ui.mx, self.ui.my)
            if self.ui.key == KEY_ENTER or elsewhere or not self.ui.wants_text():
                self._commit_text_draft()
                self.ui.focus = -1
        # quick values: the words, true / false, - / +
        var quick = List[String]()
        var sends = List[String]()
        var fix_label = String()
        var fix_text = String()
        if fd.kind == K_ENUM:
            for w in fd.values:
                quick.append(w)
                sends.append(w)
        elif fd.kind == K_BOOL:
            quick.append("true")
            sends.append("true")
            quick.append("false")
            sends.append("false")
        elif (fd.kind == K_INT or fd.kind == K_REAL) and cell.has_num:
            var step = 1.0 if fd.kind == K_INT or abs(cell.num) >= 10 else 0.1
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
                fix_text = String(Int(near)) if fd.kind == K_INT else real_text(near)
            quick.append("-")
            sends.append(String(Int(lo)) if fd.kind == K_INT else real_text(lo))
            quick.append("+")
            sends.append(String(Int(hi)) if fd.kind == K_INT else real_text(hi))
        if fd.optional:
            quick.append("空著")
            sends.append("none")
        if fix_label.byte_length() > 0:
            quick.append(fix_label)
            sends.append(fix_text)
        if fd.kind == K_INT or fd.kind == K_REAL:  # the column as a whole (not a value: no command)
            quick.append("不看 %" if self.table_pct_field == f else "看成 %")
            sends.append("#pct")
        if fd.kind == K_INT:
            quick.append("模擬掉落")
            sends.append("#sim")
        var ends = 0
        if stepped:
            ends = 2
        var qy = fr.y + bh + gap
        var area = Rect(c.x, qy, c.w, max(by - gap - qy, Float32(0)))
        var per = 2 if len(quick) - ends <= 2 else 3
        var qw = (c.w - Float32(per - 1) * gap) / Float32(per)
        var rows_n = (len(quick) - ends + per - 1) // per
        var top = area.y
        for i in range(len(quick)):
            if i == ends:
                top = self.ui.begin_scroll(area, self.table_scroll, Float32(rows_n) * row)
            var at = i - ends
            var r = Rect(c.x + Float32(at % per) * (qw + gap), top + Float32(at // per) * row, qw, row - 4 * k)
            if i < ends:
                r = Rect(c.x if i == 0 else c.x + c.w - bh, fr.y, bh, bh)
            self.table_buttons.append(r)
            var view_only = sends[i].startswith("#")
            var icon = IC_MINUS if quick[i] == "-" else (IC_ADD if quick[i] == "+" else (IC_DICE if sends[i] == "#sim" else -1))
            if self.ui.face(r, String() if icon == IC_MINUS or icon == IC_ADD else quick[i], button_look(self.skin, icon, (sends[i] == cell.text and i >= ends) or quick[i] == fix_label), view_only or not busy):
                if sends[i] == "#pct":
                    self.table_pct_field = -1 if self.table_pct_field == f else f
                elif sends[i] == "#sim":
                    self.table_mode = TM_SIM
                    self.table_scroll = ScrollState()
                elif sends[i] != cell.text:
                    self._table_ask("table_set " + view.name + " " + self.table_entry + " " + fd.name + " " + sends[i])
                self._log_click("table quick " + quick[i])
        if len(quick) > ends:
            self.ui.end_scroll()
        var q = (c.w - gap) / 2
        var back = Rect(c.x, by, q, bh)
        self.table_buttons.append(back)
        if self.ui.face(back, "回到檔案的值", button_look(self.skin, IC_UNDO), not busy and cell.edited):
            var base = self._table_base_text(self.table_entry, f)
            if base[1]:
                self._table_ask("table_set " + view.name + " " + self.table_entry + " " + fd.name + " " + base[0])
            else:
                self.say("檔案裡的值不合法，請用復原")
            self._log_click("table restore")
        var ret = Rect(c.x + q + gap, by, q, bh)
        self.table_buttons.append(ret)
        if self.ui.face(ret, "完成", button_look(self.skin, IC_CHECK, True)) or tap == 0:
            self._commit_text_draft()
            self.table_mode = TM_GRID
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

    def _table_sim_page(mut self, lay: A2Layout, view: TableView, mode: Int) raises:
        """模擬掉落 (step 14b, T37): the cell's column read as drop weights, the cell's entry as the drop; 1000, 1 萬 or 10 萬
        runs of kills until it drops, rolled as ludens-core `LootTable.roll` rolls (editor/table_sim.mojo), from a fixed
        seed. The page lists the chance of one kill, the mean, the median, 90 % and the worst 1 % (99 %); 最差 1 % shows
        that run drop by drop. A view: nothing is changed or journaled."""
        var k = lay.k
        var c = lay.content
        var gap = 6 * k
        var bh = 56 * k
        var row = (ROW_DP + 4) * k
        var by = c.y + c.h + gap
        var tap = self.rail_hit
        var e = view.entry(self.table_entry)
        var wv = self._sim_weights(view)
        var weights = wv[0].copy()
        var key = self.table_view_key + "/" + String(self.table_field) + "/" + self.table_entry + "/" + String(self.table_sim_runs)
        if self.table_sim.runs > 0 and key != self.table_sim_key:
            self.table_sim = LootSim()  # the table or the choice changed: the numbers are stale
        if mode == TM_SEQ:
            var per = 4  # a grid: the whole run in a few screens
            var cw = (c.w - Float32(per - 1) * gap) / Float32(per)
            var ph = 40 * k
            var n = len(self.table_seq)
            var area = Rect(c.x, c.y, c.w, max(by - gap - c.y, Float32(0)))
            var top = self.ui.begin_scroll(area, self.table_scroll, Float32((n + per - 1) // per) * ph)
            var first = max(Int((area.y - top) / ph) - 1, 0) * per
            var stop = min(n, first + (Int(area.h / ph) + 3) * per)
            for i in range(first, stop):
                var r = Rect(c.x + Float32(i % per) * (cw + gap), top + Float32(i // per) * ph, cw, ph - 4 * k)
                self.table_rows.append(r)
                var got = self.table_seq[i] == e
                if got:
                    self.ui.list.round_fill(r, 8 * k, NOW_FILL, DISC)
                self.ui.text_in(Rect(r.x + 10 * k, r.y, r.w * 0.4, r.h), String(i + 1), TEXT_SMALL * self.skin.t, MUTED)
                self.ui.text_in(Rect(r.x + r.w * 0.3, r.y, r.w * 0.7 - 10 * k, r.h), _entry_name(view, self.table_seq[i]), TEXT_BODY * self.skin.t, GREEN if got else INK, ALIGN_RIGHT, got)
            self.ui.end_scroll()
            self.table_buttons.append(lay.rail_buttons[0])
            if tap == 0:
                self.table_mode = TM_SIM
                self.table_scroll = ScrollState()
                self._log_click("table seq back")
            return
        var total = 0
        for w in weights:
            total += w
        var line = String()
        if len(weights) == 0:
            line = wv[1]
        elif weights[e] == 0 or total == 0:
            line = self.table_entry + " 的權重是 0：不會掉"
        else:
            line = "每次 " + _pct(Float64(weights[e]) / Float64(total)) + "（" + String(weights[e]) + " / " + String(total) + "）"
        self.ui.text_in(Rect(c.x + 2 * k, c.y, c.w, 26 * k), line, TEXT_BODY * self.skin.t, INK, 0, True)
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
        self._track(Rect(c.x, y, q, bh), Rect(c.x, y, 3 * q + 2 * gap, bh))
        for i in range(3):
            var r = Rect(c.x + Float32(i) * (q + gap), y, q, bh)
            self.table_buttons.append(r)
            var sl = segment_look(self.skin, counts[i] == self.table_sim_runs)
            if counts[i] == self.table_sim_runs:  # chosen, and not the blue of 執行 beside it
                sl.fill = SURF3
                sl.ink = INK
            if self.ui.face(r, names[i], sl):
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
            var wl = cell_look(self.skin, "最倒楣的 1 % 要打（點開看過程）")
            wl.edge = AMBER
            wl.edge_px = 1.5 * k
            if self.ui.face(wr, _kills_text(s.percentile(0.99)) + "以上", wl, s.worst_run >= 0):
                self.table_seq = loot_sequence(weights, SIM_SEED, s.worst_run, s.kills[s.worst_run])
                self.table_mode = TM_SEQ
                self.table_scroll = ScrollState()
                self._log_click("table sim worst")
            var caps = ["一半的人在這之內", "90 % 的人在這之內", "平均"]
            var vals = [_kills_text(s.percentile(0.5)), _kills_text(s.percentile(0.9)), real_text(Float64(Int(s.mean * 10 + 0.5)) / 10) + " 次"]
            var lh = min(48 * k, (left.h - bh) / 4)
            var ly = y + bh + gap
            for i in range(3):
                var lr = Rect(left.x, ly + Float32(i) * lh, left.w, lh)
                self.table_rows.append(lr)
                self.ui.text_in(Rect(lr.x + 2 * k, lr.y, lr.w * 0.62, lr.h), caps[i], TEXT_BODY * self.skin.t, MUTED)
                self.ui.text_in(Rect(lr.x + lr.w * 0.6, lr.y, lr.w * 0.4 - 4 * k, lr.h), vals[i], TEXT_VALUE * self.skin.t, INK, ALIGN_RIGHT, True)
            var foot = String(s.runs) + " 次模擬"
            if s.capped > 0:
                foot = String(s.capped) + " 次超過 " + String(SIM_CAP) + " 次還沒掉"
            self.ui.text_in(Rect(left.x + 2 * k, ly + 3 * lh, left.w, 24 * k), foot, TEXT_SMALL * self.skin.t, AMBER if s.capped > 0 else MUTED)
            # how many of the runs took how many kills, up to the worst 1 %; what is past it is the last, amber bar
            var plot = Rect(left.x + left.w + 16 * k, y, c.w - left.w - 16 * k, left.h)
            self.ui.list.round_fill(plot, 10 * k, BG, DISC)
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
            self.ui.text_in(Rect(plot.x + 12 * k, plot.y + 6 * k, plot.w - 24 * k, 20 * k), "要打幾次才掉到　柱子越高＝越多人", small, MUTED)
            self.ui.text_in(Rect(plot.x + 12 * k, base + 3 * k, plot.w / 2, 20 * k), "0 次", small, MUTED)
            self.ui.text_in(Rect(plot.x + plot.w / 2, base + 3 * k, plot.w / 2 - 12 * k, 20 * k), String(span) + " 次以上", small, AMBER, ALIGN_RIGHT)
        self.table_buttons.append(lay.rail_buttons[0])
        if tap == 0:
            self.table_mode = TM_CELL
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
        return String("sheet") if self.sheet_doc == DOC_SHEET else String("dialogue")

    def _doc_head(self, line: String) -> Bool:
        return is_header(line) if self.sheet_doc == DOC_SHEET else is_section(line)

    def _doc_span(self, lines: List[String], at: Int) -> Int:
        return event_span(lines, at) if self.sheet_doc == DOC_SHEET else section_span(lines, at)

    def _doc_line(mut self, r: Rect, at: Int, line: String, words: String, look: Look, busy: Bool) raises:
        """One line of the text: what it says as a card; a tap turns it into a text field with the line itself. Enter, or a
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
        self.ui.list.round_fill(Rect(r.x - 2 * self.skin.k, r.y - 2 * self.skin.k, r.w + 4 * self.skin.k, r.h + 4 * self.skin.k), 12 * self.skin.k, BLUE, DISC)
        var next = self.ui.text_field(r, shown, True)
        self.text_row_drawn = True
        if next != shown:
            self.text_draft = next
            self.text_draft_key = id
        var elsewhere = self.ui.pressed() and not r.contains(self.ui.mx, self.ui.my)
        if self.ui.key == KEY_ENTER or elsewhere or not self.ui.wants_text():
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
        if fs[j].kind == FK_NAME:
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
        if f.kind == FK_OP:
            self._field_set(cmd, at, j, next_op(cur))
        elif f.kind == FK_STATE:
            for h in range(len(lines)):
                if is_machine(lines[h]) and machine_name(lines[h]) == f.of:
                    var names = machine_states(lines, h)
                    for i in range(len(names)):
                        if names[i] == cur:
                            self._field_set(cmd, at, j, names[(i + 1) % len(names)])
                            break
                    break
        elif f.kind == FK_BODY:
            var hs = self.ed.world.bodies()
            var i = -1
            if len(self.ed.selection) == 1:
                for b in range(len(hs)):
                    if hs[b] == self.ed.selection[0]:
                        i = b
            if i >= 0:
                self._field_set(cmd, at, j, "@" + String(i))
            else:
                self.toast = "先回場景點選一個物體，再回來點這一格，就會換成它"
                self.toast_left = TOAST_FRAMES
        else:
            self.sheet_field = j
            self.sheet_focus = True
            self._log_click(cmd + " edit " + String(at) + " " + String(j))

    def _open_px(self, line: String) -> Float32:
        """How much taller a line is while it is open: its parts four to a row, then its buttons."""
        var n = 0 if self.ed.playing else len(line_fields(line))
        return (Float32((n + 3) // 4) * 62 + 64) * self.skin.k

    def _line_card(mut self, r: Rect, at: Int, line: String, words: String, look: Look, busy: Bool) raises:
        """A line as a card. A tap opens it: its parts become cells and its buttons show; another tap closes it."""
        self.sheet_rows.append(r)
        var on = self.sheet_edit == at
        var l = look.copy()
        if on:
            l.edge = BLUE
            l.edge_px = 2 * self.skin.k
        if self.ui.face(r, words, l, not busy or line.startswith("go ")):
            self._commit_text_draft()
            self.sheet_edit = -1 if on else at
            self.sheet_field = -1
            self._log_click(self._doc_cmd() + (" close " if on else " open line ") + String(at))
        if line.startswith("go ") and self._break_on(line):
            self.break_rows.append(at)
            var d = 12 * self.skin.k
            self.ui.list.image(Rect(r.x + r.w - d - 14 * self.skin.k, r.y + (r.h - d) / 2, d, d), DISC, RED)

    def _line_open(mut self, r: Rect, lines: List[String], at: Int, busy: Bool, no_delete: Bool = False) raises:
        """Under an open card: its parts, then 中斷點 (a transition) and 刪除這一行."""
        var k = self.skin.k
        var cmd = self._doc_cmd()
        var line = lines[at].copy()
        var y = r.y
        if not busy:
            var fs = line_fields(line, self._machine_of(lines, at) if cmd == "sheet" else String())
            var n = len(fs)
            for j in range(n):
                var row = j // 4
                var in_row = min(n - row * 4, 4)
                var w = (r.w + 6 * k) / Float32(in_row)
                var x = r.x + Float32(j % 4) * w
                var cw = w - 6 * k
                if cmd == "dialogue" and n == 2:  # who speaks is short, the line is long
                    var a = r.w * 0.28
                    x = r.x if j == 0 else r.x + a + 6 * k
                    cw = a if j == 0 else r.w - a - 6 * k
                var cell = Rect(x, y + Float32(row) * 62 * k, cw, 56 * k)
                self.field_cells.append(cell)
                var text = fs[j].text(line)
                if self.sheet_field == j:
                    if self.sheet_focus:
                        self.sheet_focus = False
                        self.ui.focus = self.ui.counter  # the field below
                        self.ui.caret = text.byte_length()  # cut to the text's end by the field
                    var id = cmd + " " + String(at) + " " + String(j)
                    var shown = self.text_draft if self.text_draft_key == id else text
                    self.ui.list.round_fill(Rect(cell.x - 2 * k, cell.y - 2 * k, cell.w + 4 * k, cell.h + 4 * k), 12 * k, BLUE, DISC)
                    self.text_rects.append(cell)
                    var next = self.ui.text_field(cell, shown, True)
                    self.text_row_drawn = True
                    if next != shown:
                        self.text_draft = next
                        self.text_draft_key = id
                    var elsewhere = self.ui.pressed() and not cell.contains(self.ui.mx, self.ui.my)
                    if self.ui.key == KEY_ENTER or elsewhere or not self.ui.wants_text():
                        if self.text_draft_key == id:
                            self._commit_text_draft()
                        self.sheet_field = -1
                        self.ui.focus = -1
                    continue
                var says = self._named(text)
                if fs[j].kind == FK_OP:
                    says = op_text(text)
                if text.byte_length() == 0:
                    says = "不限" if j == 1 else "沒有"
                var look = cell_look(self.skin, fs[j].label)
                if text.byte_length() == 0:
                    look.ink = MUTED
                if self.ui.face(cell, says, look):
                    self._field_tap(lines, at, j, fs[j])
            y += Float32((n + 3) // 4) * 62 * k
        var bw = min(170 * k, (r.w - 8 * k) / 2)
        var x = r.x
        if line.startswith("go "):
            var b = Rect(x, y, bw, 52 * k)
            var on = self._break_on(line)
            self.break_buttons.append(b)
            var look = button_look(self.skin, IC_PAUSE)
            look.icon = DISC
            look.icon_px = 14 * k
            if self.ui.face(b, "拿掉中斷點" if on else "在這裡停", look):
                self._sheet_ask("sheet_break " + String(at))
                self._log_click("sheet break " + String(at))
            x += bw + 8 * k
        if not busy and not no_delete:
            var b = Rect(x, y, bw, 52 * k)
            self.line_buttons.append(b)
            var look = button_look(self.skin, IC_DELETE)
            look.ink = RED
            var state = line.startswith("state ")
            if self.ui.face(b, "刪除這個狀態" if state else "刪除這一行", look):
                self._commit_text_draft()
                self._sheet_ask(("sheet_state_delete " if state else cmd + "_delete ") + String(at))
                self.sheet_edit = -1
                self._log_click(cmd + (" state delete" if state else " line delete"))

    def _delete_block(mut self, r: Rect, label: String, span: Int, busy: Bool) raises:
        """The last row of an event, a machine or a section: delete all of it."""
        self.sheet_buttons.append(r)
        var look = row_look(self.skin, IC_DELETE)
        look.ink = RED
        if self.ui.face(r, label, look, not busy):
            self._commit_text_draft()
            self._sheet_ask(self._doc_cmd() + "_delete " + String(self.sheet_at) + " " + String(span))
            self._sheet_show(SM_LIST)
            self._log_click(self._doc_cmd() + " delete block")

    def _sheet_show(mut self, mode: Int):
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
            hit = self.ui.face(r, "在這裡停", look)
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
        """事件表 and 對話: a text of lines as cards that say it in words (editor/sheet_words.mojo), no drag anywhere. The event
        sheet (game/eventsheet.mojo) is events of `when` / `do` lines and state machines; the dialogue
        (game/dialogue_text.mojo) is `=== sections` of lines, `*` choices and `->` / `~` steps.

        The list: one card per event, machine or section. Its page: one card per line; a machine's states are a board with a
        line for every transition, then the transitions. A tap on a card opens the line itself as a text field
        (`_doc_line`), 刪除 is at the end of a row, 中斷點 before it. The rail's first three buttons are the page's: back,
        and what can be added (`_page_rail`); they list lines that parse (`_insert` at the end of the block). A refused edit
        (the text no longer parses) leaves the text and the history as they were, and the line under the title says why.
        Lines: editor/sheet_edit.mojo; commands: editor/builtin_sheet.mojo, editor/builtin_dialogue.mojo.

        A tap on a line opens it (`_line_open`): its parts as cells (`field_cells`) and its 刪除 (`line_buttons`).
        `sheet_buttons` holds 刪除 of the whole block (the list's last row), then what adds (rail, top row), back (rail)."""
        var k = lay.k
        var tap = self.rail_hit
        var dlg = self.sheet_doc == DOC_DIALOGUE
        var cmd = self._doc_cmd()
        var lines = sheet_lines(self.ed.dialogue_text if dlg else self.ed.sheet_text)
        var busy = self.ed.playing
        self.state_now_row = -1
        self.state_flash_row = -1
        self.break_rows = List[Int]()
        self.break_buttons = List[Rect]()
        if self.sheet_mode != SM_LIST and (self.sheet_at < 0 or self.sheet_at >= len(lines) or not self._doc_head(lines[self.sheet_at])):
            self._sheet_show(SM_LIST)  # the event or section went away (an undo)
            tap = -1
        var mode = self.sheet_mode  # a tap changes self.sheet_mode: the rows after it still belong to this frame's page
        var machine = mode != SM_LIST and not dlg and is_machine(lines[self.sheet_at])
        var span = self._doc_span(lines, self.sheet_at) if mode != SM_LIST else 0
        # the top row
        var title = String("對話") if dlg else String("事件表")
        var sub = String()
        if mode == SM_LIST:
            var events = 0
            var machines = 0
            for l in lines:
                if self._doc_head(l):
                    if is_machine(l):
                        machines += 1
                    else:
                        events += 1
            sub = String(events) + (" 個區段 · " + String(len(lines)) + " 行" if dlg else " 個事件 · " + String(machines) + " 個狀態機")
        elif mode == SM_EVENT:
            var first = 0
            var second = 0
            for j in range(self.sheet_at + 1, self.sheet_at + span):
                if (lines[j].startswith("*") if dlg else (lines[j].startswith("when ") or lines[j].startswith("state "))):
                    first += 1
                else:
                    second += 1
            if dlg:
                title = "對話 · " + section_name(lines[self.sheet_at])
                sub = String(second) + " 行 · " + String(first) + " 個選項"
            elif machine:
                title = line_words(lines[self.sheet_at])
                sub = String(first) + " 狀態 · " + String(second) + " 轉換"
            else:
                title = event_name(lines[self.sheet_at])
                sub = String(first) + " 個條件 · " + String(second) + " 個動作"
            sub += "　點一行打開"
        elif mode == SM_PICK:
            title = "從哪個狀態轉" if self.go_from.byte_length() == 0 else "從 " + self.go_from + " 轉到"
            sub = "加轉換"
        elif self.sheet_add == 3:
            title = self.go_from + " → " + self.go_to
            sub = "什麼時候轉"
        else:
            title = ("加台詞" if self.sheet_add == 0 else ("加選項" if self.sheet_add == 1 else "加步驟")) if dlg else ("加條件" if self.sheet_add == 0 else "加動作")
            sub = "點一個加進來，再點它改內容"
        var sub_ink = MUTED
        if busy:
            sub = "試玩中不能改"
            sub_ink = AMBER
        elif len(self.ed.messages) > self.sheet_since and self.ed.messages[len(self.ed.messages) - 1].startswith(cmd + "_"):
            sub = self.ed.messages[len(self.ed.messages) - 1]
            sub_ink = AMBER
        var head_buttons = 0
        if mode == SM_EVENT:
            head_buttons = 0 if machine else 1
        if self.ui.face(lay.close, "", plain_look(self.skin, IC_CLOSE)) or (mode == SM_LIST and tap == 0):
            self._commit_text_draft()
            self.page = PG_TABS
            self.panel_open = False
            self._log_click("close")
            return
        if mode != SM_EVENT:
            self._head(lay, title, sub, 0, sub_ink)
        else:
            var look = plain_look(self.skin)
            look.align = ALIGN_LEFT
            look.under = True
            look.bold = True
            look.size = TEXT_TITLE * self.skin.t
            look.note = sub
            look.note_ink = sub_ink
            look.pad = 0.5
            self._doc_line(self._head_title(lay, head_buttons), self.sheet_at, lines[self.sheet_at], title, look, busy)
        var c = lay.content
        var bw = 56 * k
        var gap = 8 * k
        var area = Rect(c.x, c.y, c.w, c.h)
        if mode == SM_LIST:
            var pitch = 66 * k
            var at = List[Int]()
            for i in range(len(lines)):
                if self._doc_head(lines[i]):
                    at.append(i)
            var vars = len(self.ed.play_sheet.var_names) if busy and not dlg and self.ed.play_sheet_on else 0
            if len(at) + vars == 0:
                self.ui.text_in(Rect(c.x, c.y + 40 * k, c.w, 24 * k), "還沒有" + ("對話" if dlg else "事件"), TEXT_TITLE * self.skin.t, INK, ALIGN_CENTER, True)
                self.ui.text_in(Rect(c.x, c.y + 70 * k, c.w, 20 * k), "按左邊的「加區段」開始寫" if dlg else "按左邊的「加事件」：當什麼發生，就做什麼", TEXT_BODY * self.skin.t, MUTED, ALIGN_CENTER)
            var top = self.ui.begin_scroll(area, self.sheet_scroll, Float32(len(at) + vars) * pitch)
            for i in range(len(at) + vars):
                var r = Rect(c.x, top + Float32(i) * pitch, c.w, pitch - gap)
                self.sheet_rows.append(r)
                if r.y > area.y + area.h or r.y + r.h < area.y:
                    self.ui.counter += 1  # out of view: not worded, but the cards after it keep their ids
                    continue
                if i >= len(at):  # while playing: every variable, a tap watches it
                    var vn = self.ed.play_sheet.var_names[i - len(at)]
                    var watched = False
                    for w in self.ed.watches:
                        watched = watched or w == vn
                    var look = row_look(self.skin, IC_EYE if watched else IC_SLIDERS, String(self.ed.play_sheet.var_values[i - len(at)]), watched)
                    look.note_size = TEXT_BODY * self.skin.t
                    if self.ui.face(r, "變數 " + vn, look):
                        self._sheet_tap("var " + vn, lines)
                    continue
                var n = self._doc_span(lines, at[i])
                var block = List[String]()
                for j in range(at[i], at[i] + n):
                    block.append(lines[j] if dlg else self._named(lines[j]))
                var name = String()
                var note = String()
                var lit = False
                if dlg:
                    var sect = section_name(block[0]) if is_section(block[0]) else String("開頭")
                    var choices = 0
                    for j in range(1, n):
                        if block[j].startswith("*"):
                            choices += 1
                        elif name.byte_length() == 0 and block[j].find(":") > 0:
                            name = dialogue_words(block[j])[0]
                    if name.byte_length() == 0:
                        name = dialogue_words(block[1])[0] if n > 1 else String("還沒有台詞")
                    note = sect + "　" + String(n - 1 - choices) + " 行" + (" · " + String(choices) + " 個選項" if choices > 0 else String())
                elif is_machine(block[0]):
                    var states = machine_states(lines, at[i])
                    name = line_words(block[0])
                    note = String(len(states)) + " 狀態 " + String(n - 1 - len(states)) + " 轉換"
                    if busy and self.ed.play_sheet_on:
                        var mi = self.ed.play_sheet.machine(machine_name(block[0]))
                        if mi >= 0:
                            note = "目前 " + self.ed.play_sheet.machines[mi].state()
                            lit = True
                else:
                    name = event_title(block)
                    note = "事件 " + String(block[0].split()[1]) + "：" + event_note(block)
                var look = card_look(self.skin, note)
                if lit:
                    look.edge = GREEN
                    look.fill = NOW_FILL
                if self.ui.face(r, name, look):
                    self._sheet_tap(String(at[i]), lines)
                for j in range(at[i], at[i] + n):  # a breakpoint inside: a red dot
                    if self._break_on(lines[j]):
                        var d = 12 * k
                        self.ui.list.image(Rect(r.x + r.w - d - 14 * k, r.y + (r.h - d) / 2, d, d), DISC, RED)
                        break
            self.ui.end_scroll()
            for b in range(1 if dlg else 2):
                self.sheet_buttons.append(lay.rail_buttons[b + 1])
            if tap > 0:
                var line = ("=== " + next_section_name(lines)) if dlg else ("event " + String(next_event_id(lines)))
                if tap == 2:
                    line = "machine " + next_machine_name(lines)
                self._sheet_ask(cmd + "_insert " + String(len(lines)) + " " + line)
                self.sheet_at = len(lines)
                self._sheet_show(SM_EVENT)
                self._log_click(cmd + (" add head" if tap == 1 else " add machine"))
            return
        if mode == SM_EVENT:
            if machine:
                self._machine(lay, lines, span, busy)
            else:
                var pitch = 64 * k
                var open = self.sheet_edit
                var more = self._open_px(lines[open]) if open > self.sheet_at and open < self.sheet_at + span else Float32(0)
                var top = self.ui.begin_scroll(area, self.sheet_scroll, Float32(span - 1) * pitch + more + 72 * k)
                var y = top
                if span == 1:
                    self.ui.text_in(Rect(c.x, y + 6 * k, c.w, 44 * k), "用左邊的按鈕加第一行" + ("台詞" if dlg else "條件或動作"), TEXT_BODY * self.skin.t, MUTED, ALIGN_CENTER)
                    y += pitch
                for i in range(1, span):
                    var at = self.sheet_at + i
                    var inset = 24 * k if (lines[at].startswith("*") if dlg else lines[at].startswith("do ")) else Float32(0)
                    var words = String()
                    var look: Look
                    if dlg:
                        var w = dialogue_words(lines[at])
                        words = w[0]
                        look = card_look(self.skin, w[1])
                        look.bold = not lines[at].startswith("*")
                    else:
                        words = line_words(self._named(lines[at]))
                        look = card_look(self.skin)
                        look.icon_px = 20 * k
                        look.icon = icon_id(line_icon(lines[at]), look.icon_px)
                        look.bold = lines[at].startswith("when ")
                    self._line_card(Rect(c.x + inset, y, c.w - inset, pitch - gap), at, lines[at], words, look, busy)
                    y += pitch
                    if at == open and more > 0:
                        self._line_open(Rect(c.x + inset, y, c.w - inset, more), lines, at, busy)
                        y += more
                self._delete_block(Rect(c.x, y + 8 * k, c.w, 56 * k), "刪除整個區段" if dlg else "刪除整個事件", span, busy)
                self.ui.end_scroll()
            self.sheet_buttons.append(lay.rail_buttons[1])
            self.sheet_buttons.append(lay.rail_buttons[2])
            var add = tap - 1 if tap > 0 else -1
            if dlg:
                var st = self._head_button(lay, 0)
                self.sheet_buttons.append(st)
                var look = tool_look(self.skin, IC_ADD)
                look.ink = MUTED
                if self.ui.face(st, "加接續", look, not busy):
                    add = 2
            elif not machine:
                self._break_button(self._head_button(lay, 0), self.sheet_at, lines[self.sheet_at], True)
            self.sheet_buttons.append(lay.rail_buttons[0])
            if tap >= 0 or add >= 0:
                self._commit_text_draft()
                if tap == 0:
                    self._sheet_show(SM_LIST)
                elif machine and add == 0:
                    self._sheet_ask(cmd + "_insert " + String(state_insert_at(lines, self.sheet_at)) + " state " + next_state_name(lines, self.sheet_at))
                elif machine:
                    self.go_from = String()
                    self.go_to = String()
                    self._sheet_show(SM_PICK)
                else:
                    self.sheet_add = add
                    self._sheet_show(SM_ADD)
            return
        if mode == SM_PICK:
            var names = List[String]()
            for st in machine_states(lines, self.sheet_at):
                if st != self.go_from:
                    names.append(st)
            var cw = (c.w - 3 * gap) / 4
            var pitch = 64 * k
            var top = self.ui.begin_scroll(area, self.sheet_scroll, Float32((len(names) + 3) // 4) * pitch)
            for i in range(len(names)):
                var r = Rect(c.x + Float32(i % 4) * (cw + gap), top + Float32(i // 4) * pitch, cw, pitch - gap)
                self.sheet_rows.append(r)
                if self.ui.face(r, names[i], card_look(self.skin)):
                    self._sheet_tap(names[i], lines)
            self.ui.end_scroll()
        else:
            var ts = dialogue_templates(self.sheet_add) if dlg else sheet_templates(self.sheet_add != 1)
            var pitch = 60 * k
            var top = self.ui.begin_scroll(area, self.sheet_scroll, Float32(len(ts)) * pitch)
            for i in range(len(ts)):
                var r = Rect(c.x, top + Float32(i) * pitch, c.w, pitch - 4 * k)
                self.sheet_rows.append(r)
                var words = String()
                var icon = IC_COMMENT
                var note = ts[i].copy()
                if dlg:
                    var w = dialogue_words(ts[i])
                    words = w[0]
                    note = w[1]
                    icon = IC_LIST if self.sheet_add == 1 else line_icon(ts[i])
                else:
                    var w = template_words(("do " if self.sheet_add == 1 else "when ") + self._named(ts[i]))
                    words = w[0]
                    note = w[1]
                    icon = line_icon(ts[i])
                var look = row_look(self.skin, icon, note)
                look.fill = SURF2
                if self.ui.face(r, words, look):
                    self._sheet_tap(ts[i], lines)
            self.ui.end_scroll()
        self.sheet_buttons.append(lay.rail_buttons[0])
        if tap == 0:
            self._sheet_show(SM_EVENT)
            self.go_from = String()
            self.go_to = String()
            self._log_click(cmd + " back")

    def _machine(mut self, lay: A2Layout, lines: List[String], span: Int, busy: Bool) raises:
        """A state machine's page: its states four to a row with a line for every transition, the tapped state's 刪除, then one
        card per transition. While playing the state it is in is green and the transition it took is lit for a moment."""
        var k = lay.k
        var c = lay.content
        var gap = 26 * k  # room for the lines between two states
        var bw = 56 * k
        var now = String()
        var flash = -1  # the index of the `go` line among the machine's transitions
        if busy and self.ed.play_sheet_on:
            var mi = self.ed.play_sheet.machine(machine_name(lines[self.sheet_at]))
            if mi >= 0:
                ref m = self.ed.play_sheet.machines[mi]
                now = m.state()
                if m.changed_tick >= 0 and self.ed.play_sheet.tick - 1 - m.changed_tick < FLASH_FRAMES:
                    flash = m.last_go
        var names = machine_states(lines, self.sheet_at)
        var n = len(names)
        var goes = span - 1 - n
        var cw = (c.w - 3 * gap) / 4
        var sp = 74 * k  # a row of states
        var gp = 64 * k  # a transition
        var rows_h = Float32((n + 3) // 4) * sp
        var sel = self.sheet_sel - self.sheet_at - 1  # the tapped state's index
        var extra = self._open_px(lines[self.sheet_sel]) if sel >= 0 and sel < n and not busy else Float32(0)
        var open = self.sheet_edit
        var more = self._open_px(lines[open]) if open > self.sheet_at + n and open < self.sheet_at + span else Float32(0)
        var top = self.ui.begin_scroll(c, self.sheet_scroll, rows_h + extra + (26 * k if goes > 0 else 0) + Float32(goes) * gp + more + 72 * k)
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
            var look = card_look(self.skin, "開始" if i == 0 else String(), i == sel)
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
        if extra > 0:
            self._line_open(Rect(c.x, y, c.w, extra), lines, self.sheet_at + 1 + sel, busy)
            y += extra
        if goes > 0:
            self._group(Rect(c.x, y, c.w, 22 * k), "轉換")
            y += 26 * k
        for g in range(goes):
            var at = self.sheet_at + 1 + n + g
            var w = lines[at].split()
            var look = card_look(self.skin, go_when(self._named(lines[at])))
            if g == flash:
                look.edge = AMBER
                look.edge_px = 2 * k
                self.state_flash_row = at
            self._line_card(Rect(c.x, y, c.w, gp - 8 * k), at, lines[at], (String(w[1]) + " → " + String(w[2])) if len(w) > 2 else lines[at], look, busy)
            y += gp
            if at == open and more > 0:
                self._line_open(Rect(c.x, y, c.w, more), lines, at, busy)
                y += more
        self._delete_block(Rect(c.x, y + 8 * k, c.w, 56 * k), "刪除整個狀態機", span, busy)
        self.ui.end_scroll()
        if n == 0:
            self.ui.text_in(Rect(c.x, c.y + 40 * k, c.w, 20 * k), "左邊加第一個狀態；第一個就是開始的狀態", TEXT_BODY * self.skin.t, MUTED, ALIGN_CENTER)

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
            out += "停在 " + (line_words(self._named(lines[self.ed.break_line])) if self.ed.break_line < len(lines) else String(self.ed.break_line)) + " 幀 " + String(self.ed.break_frame)
        return out^

    def _show_break(mut self):
        """On the 事件表 page, open the event or machine whose line play stopped on."""
        if self.page != PG_SHEET or self.sheet_doc == DOC_DIALOGUE or self.ed.replaying:
            return
        var lines = sheet_lines(self.ed.sheet_text)
        var at = self.ed.break_line
        while at >= 0 and at < len(lines) and not is_header(lines[at]):
            at -= 1
        if at >= 0 and at < len(lines):
            if self.sheet_at != at or self.sheet_mode != SM_EVENT:
                self.sheet_scroll = ScrollState()
            self.sheet_at = at
            self.sheet_mode = SM_EVENT

    def _break_on(self, line: String) -> Bool:
        for b in self.ed.breaks:
            if b == line:
                return True
        return False

    def _sheet_tap(mut self, key: String, lines: List[String]) raises:
        var cmd = self._doc_cmd()
        if self.sheet_mode == SM_LIST and key.startswith("var "):  # not the condition `var score >= 1` of the 加條件 list
            self._sheet_ask("sheet_watch " + String(key[byte=4:]))
            self._log_click("sheet watch " + String(key[byte=4:]))
            return
        if self.sheet_mode == SM_LIST:
            self.sheet_at = Int(key)
            self._sheet_show(SM_EVENT)
            self._log_click(cmd + " open " + key)
        elif self.sheet_mode == SM_PICK:
            if self.go_from.byte_length() == 0:
                self.go_from = key.copy()
            else:
                self.go_to = key.copy()
                self.sheet_add = 3
                self.sheet_mode = SM_ADD
            self._sheet_show(self.sheet_mode)
            self._log_click(cmd + " pick " + key)
        elif self.sheet_mode == SM_ADD:
            var at = self.sheet_at + self._doc_span(lines, self.sheet_at)
            var text = key.copy()
            if self.sheet_doc == DOC_SHEET and self.sheet_add == 3:
                text = "go " + self.go_from + " " + self.go_to + " when " + key
            elif self.sheet_doc == DOC_SHEET:
                text = ("when " if self.sheet_add == 0 else "do ") + key
            self._sheet_ask(cmd + "_insert " + String(at) + " " + text)
            self._sheet_show(SM_EVENT)
            self._log_click(cmd + " add " + key)

    def _curve(mut self, lay: A2Layout) raises:
        """曲線: the control points as a top-down plot (x right, z down) with the spline through them. A finger on a point
        drags it (one undo step per drag); every move also has buttons: a tap on x, y or z chooses the value the one - and + change,
        with the step between them; 加點 puts a point after the chosen one, 刪除 removes it. Geometry: editor/curve_view.mojo."""
        var k = lay.k
        if self.ui.face(lay.close, "", plain_look(self.skin, IC_CLOSE)):
            self.page = PG_TABS
            self.panel_open = False
            self.curve_drag = -1
            self._log_click("close")
            return
        var pg = page_layout(lay.content, k)
        pg.add = self._head_button(lay, 1)
        pg.remove = self._head_button(lay, 0)
        var n = len(self.ed.curve)
        if self.curve_sel >= n:
            self.curve_sel = n - 1
        if n > 0 and self.curve_sel < 0:
            self.curve_sel = 0
        var sel = self.curve_sel
        var busy = self.ed.playing
        var head = String("還沒有點，按加點") if n == 0 else "第 " + String(sel + 1) + " 點，共 " + String(n) + " 點"
        if busy:
            head = "試玩中不能改曲線"
        self._head(lay, "曲線", head, 2, AMBER if busy else MUTED)
        if pg.fits:
            var plot = pg.plot
            self.ui.list.round_fill(plot, 10 * k, BG, DISC)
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
                    self.ui.text_in(Rect(s[0] - h, s[1] - h, 2 * h, 2 * h), String(i + 1), TEXT_SMALL * self.skin.t, INK, ALIGN_CENTER, True)
                    continue
                var clear = True  # its number goes above it unless another point is that near
                for j in range(n):
                    var o = to_plot(self.curve_view, plot, self.ed.curve[j])
                    clear = clear and (j == i or abs(o[0] - s[0]) > 16 * k or abs(o[1] - s[1]) > 30 * k)
                if clear:
                    self.ui.text_in(Rect(s[0] - 12 * k, s[1] - 24 * k, 24 * k, 16 * k), String(i + 1), TEXT_SMALL * self.skin.t, MUTED, ALIGN_CENTER)
            self.ui.text_in(Rect(plot.x + 10 * k, plot.y + 6 * k, plot.w, 18 * k), "從上方看", TEXT_SMALL * self.skin.t, MUTED)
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
        if self.ui.face(pg.add, "加點", tool_look(self.skin, IC_ADD), not busy):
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
        for i in range(3):
            var look = cell_look(self.skin, axis_name(i))
            if i == self.curve_axis:
                look.edge = BLUE
                look.edge_px = 2 * k
                look.fill = SURF3
            if self.ui.face(pg.cells[i], _fixed(Float64(self.ed.curve[sel][i])) if sel >= 0 else "–", look):
                self.curve_axis = i
                self._log_click("curve axis " + axis_name(i))
        var can = not busy and sel >= 0
        var way = 0
        if self.ui.face(pg.minus, "", button_look(self.skin, IC_MINUS), can):
            way = -1
        self._track(pg.steps[0], Rect(pg.steps[0].x, pg.steps[0].y, 3 * pg.steps[0].w, pg.steps[0].h))
        for i in range(STEP_COUNT):
            if self.ui.face(pg.steps[i], "±" + real_text(Float64(Int(Float64(step_metres(i)) * 10 + 0.5)) / 10), segment_look(self.skin, i == self.curve_step)):
                self.curve_step = i
                self._log_click("curve step")
        if self.ui.face(pg.plus, "", button_look(self.skin, IC_ADD), can):
            way = 1
        if way != 0:
            var q = nudged(self.ed.curve[sel], self.curve_axis, Real(way) * step_metres(self.curve_step))
            self.ed.request("curve_move " + String(sel) + " " + String(Float64(q[0])) + " " + String(Float64(q[1])) + " " + String(Float64(q[2])))
            self._log_click("curve plus" if way > 0 else "curve minus")
        self.curve_rects = [pg.add, pg.remove, pg.cells[0], pg.cells[1], pg.cells[2], pg.minus, pg.plus, pg.steps[0], pg.steps[1], pg.steps[2], pg.plot]

    def _help(mut self, lay: A2Layout) raises:
        """說明: what a finger does, what a key does, and which devices run the editor. Text only."""
        var k = lay.k
        self._head(lay, "說明")
        if self.ui.face(lay.close, "", plain_look(self.skin, IC_CLOSE)):
            self.page = PG_TABS
            self.panel_open = False
            self._log_click("close")
            return
        var c = lay.content
        var table = shortcut_table()
        var top = self.ui.begin_scroll(c, self.help_scroll, (3 * 32 + 2 * 12 + 5 * 24 + (4 + Float32(len(table))) * 26) * k)
        var y = top
        var fingers = ["單指點", "選取", "單指拖曳", "移動選取的東西", "雙指", "轉視角、縮放、平移", "長按", "開選單"]
        var devices = ["要有 WebGPU 和 wasm memory64", "iPhone、iPad 的 Safari 沒有 memory64", "Samsung Exynos 手機的 Chrome 沒有 WebGPU", "這些裝置請改用電腦", "草稿從「更多」裡存成檔案帶過去"]
        self._group(Rect(c.x, y, c.w, 28 * k), "手指")
        y += 32 * k
        for i in range(0, len(fingers), 2):
            self.ui.text_in(Rect(c.x + 2 * k, y, c.w * 0.42, 26 * k), fingers[i], TEXT_BODY * self.skin.t, BLUE)
            self.ui.text_in(Rect(c.x + c.w * 0.44, y, c.w * 0.55, 26 * k), fingers[i + 1], TEXT_BODY * self.skin.t, INK)
            y += 26 * k
        y += 12 * k
        self._group(Rect(c.x, y, c.w, 28 * k), "鍵盤")
        y += 32 * k
        for sc in table:
            self.ui.text_in(Rect(c.x + 2 * k, y, c.w * 0.42, 26 * k), sc.keys, TEXT_SMALL * self.skin.t, BLUE)
            self.ui.text_in(Rect(c.x + c.w * 0.44, y, c.w * 0.55, 26 * k), sc.what, TEXT_BODY * self.skin.t, INK)
            y += 26 * k
        y += 12 * k
        self._group(Rect(c.x, y, c.w, 28 * k), "裝置")
        y += 32 * k
        for t in devices:
            self.ui.text_in(Rect(c.x + 2 * k, y, c.w, 24 * k), t, TEXT_BODY * self.skin.t, INK)
            y += 24 * k
        self.ui.end_scroll()

    def _merge(mut self, lay: A2Layout) raises:
        """合併: one row per conflict, a tap swaps whose rows win; 套用 puts the merge in."""
        var k = lay.k
        self._head(lay, "合併 " + self.merge_name, String(len(self.merge.conflicts)) + " 個衝突", 0, AMBER)
        if self.ui.face(lay.close, "", plain_look(self.skin, IC_CLOSE)):
            self.page = PG_TABS
            self.panel_open = False
            self.merge = Merged()
            self.merge_take = List[Bool]()
            self._log_click("close")
            return
        var c = lay.content
        var row = ROW_DP * k
        self.ui.text_in(Rect(c.x + 2 * k, c.y, c.w, row * 0.6), "點一列換邊。我的：現在的場景；對方的：草稿檔", TEXT_SMALL * self.skin.t, MUTED)
        var y = c.y + row * 0.7
        var room = max(Int((c.h - row * 0.7 - row) / row), 1)
        var n = len(self.merge.conflicts)
        var shown = 0
        var i = self.merge_top
        while i < n and shown < room:
            ref cf = self.merge.conflicts[i]
            var rr = Rect(c.x, y, c.w, row - 4 * k)
            self.merge_rects.append(rr)
            var side = "對方的" if self.merge_take[i] else "我的"
            var look = row_look(self.skin, IC_SWAP, "用" + side, self.merge_take[i])
            look.note_ink = AMBER if self.merge_take[i] else BLUE
            if self.ui.face(rr, cf.label + "　" + String(len(cf.paths)) + " 項", look):
                self.merge_take[i] = not self.merge_take[i]
                self._log_click("merge_swap " + String(i))
            y += row
            shown += 1
            i += 1
        var by = c.y + c.h - row
        var bw = c.w / 4
        var apply_r = Rect(c.x, by, bw - 4 * k, row - 4 * k)
        var ours_r = Rect(c.x + bw, by, bw - 4 * k, row - 4 * k)
        var theirs_r = Rect(c.x + 2 * bw, by, bw - 4 * k, row - 4 * k)
        var next_r = Rect(c.x + 3 * bw, by, bw - 4 * k, row - 4 * k)
        self.merge_rects.append(apply_r)
        self.merge_rects.append(ours_r)
        self.merge_rects.append(theirs_r)
        self.merge_rects.append(next_r)
        if self.ui.face(apply_r, "套用", button_look(self.skin, -1, True)):
            self._log_click("merge_apply")
            self.apply_merge()
            return
        if self.ui.face(ours_r, "全用我的", button_look(self.skin)):
            for j in range(n):
                self.merge_take[j] = False
            self._log_click("merge_all_ours")
        if self.ui.face(theirs_r, "全用對方", button_look(self.skin)):
            for j in range(n):
                self.merge_take[j] = True
            self._log_click("merge_all_theirs")
        if self.ui.face(next_r, "下頁 " + String(self.merge_top // max(room, 1) + 1) + "/" + String((n + room - 1) // max(room, 1)), button_look(self.skin), n > room):
            self.merge_top = self.merge_top + room if self.merge_top + room < n else 0
            self._log_click("merge_next")

    def _hit_list(mut self, k: Float32) raises:
        var r = self.popup
        self._menu_back(r, "手指下有 " + String(len(self.popup_hits)) + " 個實體，選一個" if self.pop == POP_HITS else String())
        var row = ROW_DP * k
        var n = min(len(self.popup_hits), Int((r.h - 16 * k) / row))
        for i in range(n):
            var hit = self.popup_hits[i]
            var rec = body_record(self.ed.world, hit.handle)
            var rr = Rect(r.x + 8 * k, r.y + 8 * k + Float32(i) * row, r.w - 16 * k, row - 2 * k)
            if self.ui.face(rr, body_name(rec.kind, hit.handle), row_look(self.skin, body_icon(rec.kind), ("靜態" if rec.is_static else "動態") + " · " + _fixed(Float64(hit.t)) + " m", i == 0)):
                self.ed.request("select " + String(hit.handle))
                self.panel_open = True
                self.tab = TAB_PROPS
                self.page = PG_TABS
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
        for hb in self.ed.world.bodies():
            if self.visibility(hb) == VIS_HIDE:
                continue
            var rec = body_record(self.ed.world, hb)
            var color = STATIC_COLOR if rec.is_static else BODY_COLOR
            if hb in picked:
                color = color * (1 - SELECTED_MIX) + SELECTED_COLOR * SELECTED_MIX
            var kind = 1 if rec.kind == BODY_SPHERE else (2 if rec.kind == BODY_CAPSULE else 0)
            var size = rec.size
            var m = self.ed.materials.of_body(hb)
            if m < 0:
                out.append(DrawItem(kind, rec.pos, Float64(rec.rot.x), Float64(rec.rot.y), Float64(rec.rot.z), Float64(rec.rot.w), size, color))
                continue
            ref d = self.ed.materials.defs[m]  # step 6b: its draw material; a selected body keeps it, tinted
            var mc = Vec3(Real(d.r), Real(d.g), Real(d.b), 0.0)
            if hb in picked:
                mc = mc * (1 - SELECTED_MIX) + SELECTED_COLOR * SELECTED_MIX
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
        """The host's answer: an opened report plays, a picked asset is imported; a save or a cancel is noted in the log."""
        if result.kind == FILE_OPEN and (result.id == self.table_pick_id or result.id == self.schema_pick_id):
            self.table_file(result)
            return
        if result.kind == FILE_OPEN and result.id == self.import_id:
            self.import_id = -1
            if result.status == FILE_OK:
                self.import_picked(result.name, result.bytes.copy())
            elif result.status == FILE_CANCELLED:
                self.say("匯入：取消")
            else:
                self.say("匯入：沒有開啟（" + String(result.status) + "，檔案上限 64 MB）")
        elif result.kind == FILE_OPEN and result.id == self.open_id:
            self.open_id = -1
            if result.status == FILE_OK:
                self.load_report(result.name, result.bytes)
            elif result.status == FILE_CANCELLED:
                self.say("載入 bug 回報：取消")
            else:
                self.say("載入 bug 回報：沒有開啟（" + String(result.status) + "）")
        elif result.kind == FILE_OPEN and result.id == self.draft_open_id:
            self.draft_open_id = -1
            if result.status == FILE_OK:
                self.merge_draft(result.name, result.bytes)
            elif result.status == FILE_CANCELLED:
                self.say("合併草稿：取消")
            else:
                self.say("合併草稿：沒有開啟（" + String(result.status) + "，檔案上限 64 MB）")
        elif result.kind == FILE_SAVE and result.id == self.draft_save_id:
            self.draft_save_id = -1
            if result.status == FILE_OK:
                self.say("已存成草稿 " + result.name)
                if len(self.check_issues) > 0:
                    self.say("草稿裡有 " + String(len(self.check_issues)) + " 個問題：點狀態列的「檢查」")
                var sent = self.draft_sent.copy()
                self.share_base(sent)
            elif result.status == FILE_CANCELLED:
                self.say("存成草稿：取消")
            else:
                self.say("存成草稿：沒有存（" + String(result.status) + "）")
            self.draft_sent = String()
        elif result.kind == FILE_SAVE:
            if result.status == FILE_OK:
                self.say("已存成 " + result.name)
            elif result.status == FILE_CANCELLED:
                self.say("存成 bug 回報：取消")
            else:
                self.say("存成 bug 回報：沒有存（" + String(result.status) + "）")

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
            self.say("已存，但有 " + String(len(self.check_issues)) + " 個問題：點狀態列的「檢查」")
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
        filter, the clipboard, the open list or menu (`pop`, POP_*), where each control is (`rects`, window pixels, so a
        check can tap them) and what the controls did."""
        var lay = self.layout.copy()
        var out = String('{"w":') + String(lay.width) + String(',"h":') + String(lay.height) + String(',"k":') + String(lay.k)
        var ins = self.env.insets
        out += String(',"insets":[') + String(ins.left) + "," + String(ins.top) + "," + String(ins.right) + "," + String(ins.bottom) + "]"
        out += String(',"portrait":') + ("true" if lay.portrait else "false")
        out += String(',"panel":') + ("true" if self.panel_open else "false") + String(',"tab":') + String(self.tab)
        out += String(',"target":') + String(lay.target) + String(',"fits":') + ("true" if lay.fits else "false")
        out += String(',"scene_share":') + String(lay.scene_share())
        out += String(',"tool":') + String(self.tool) + String(',"asset":') + String(self.asset)
        out += String(',"mirror":') + ("true" if self.mirror else "false")
        out += String(',"strip":') + ("true" if lay.strip.w > 0 else "false")
        out += String(',"strip_hidden":') + ("true" if self.strip_hidden else "false")
        out += String(',"frozen":') + ("true" if self.frozen else "false")
        out += String(',"filter_open":') + ("true" if self.page == PG_FILTER else "false")
        out += String(',"heat_open":') + ("true" if self.page == PG_HEAT else "false") + String(',"heat_groups":') + String(self.heat_groups)
        out += String(',"help_open":') + ("true" if self.page == PG_HELP else "false") + String(',"merge_open":') + ("true" if self.page == PG_MERGE else "false") + String(',"graph_open":') + ("true" if self.page == PG_GRAPH else "false") + String(',"sheet_open":') + ("true" if self.page == PG_SHEET else "false") + String(',"table_open":') + ("true" if self.page == PG_TABLE else "false") + String(',"check_open":') + ("true" if self.page == PG_CHECK else "false") + String(',"checks":') + String(len(self.check_issues)) + String(',"check_errors":') + String(error_count(self.check_issues)) + String(',"table_mode":') + String(self.table_mode) + String(',"tables":') + String(len(self.ed.tables)) + String(',"table_listed":') + String(len(self.table_order)) + String(',"table_bad":') + String(self.table_view.bad_cells) + String(',"table_entry":"') + self.table_entry + String('","table_sim_done":') + String(self.table_sim.done) + String(',"table_sim_p99":') + String(self.table_sim.percentile(0.99) if self.table_sim.finished() else -1) + String(',"table_sim_worst":') + String(self.table_sim.worst_run) + String(',"table_seq_fnv":"') + String(_fnv(self.table_seq)) + String('"') + String(',"table_pick":') + String(self.table_pick_id if self.table_pick_id >= 0 else self.schema_pick_id) + String(',"sheet_mode":') + String(self.sheet_mode) + String(',"sheet_events":') + String(sheet_event_count(self.ed.sheet_text)) + String(',"sheet_lines":') + String(len(sheet_lines(self.ed.sheet_text))) + String(',"sheet_doc":') + String(self.sheet_doc) + String(',"state_now_row":') + String(self.state_now_row) + String(',"state_flash_row":') + String(self.state_flash_row) + String(',"break_line":') + String(self.ed.break_line) + String(',"break_frame":') + String(self.ed.break_frame) + String(',"breaks":') + String(len(self.ed.breaks)) + String(',"watch_text":') + _json(self.watch_text) + String(',"dialogue_lines":') + String(len(sheet_lines(self.ed.dialogue_text))) + String(',"text_wants":') + ("true" if self.text_want_now.wants else "false") + String(',"graph_mode":') + String(self.graph_mode) + String(',"graph_nodes":') + String(len(self.ed.graph.nodes)) + String(',"graph_edges":') + String(len(self.ed.graph.edges)) + String(',"curve_open":') + ("true" if self.page == PG_CURVE else "false") + String(',"curve_sel":') + String(self.curve_sel) + String(',"curve_points":') + String(len(self.ed.curve)) + String(',"merge_conflicts":') + String(len(self.merge.conflicts))
        out += String(',"edits":') + String(self.ed.edits) + String(',"saved_edits":') + String(self.saved_edits) + String(',"autosaves":') + String(self.autosaves)
        out += String(',"base_bytes":') + String(self.ed.base_text.byte_length()) + String(',"lineage":') + String(len(self.ed.lineage))
        out += String(',"filter":[')
        for i in range(FILTER_COUNT):
            out += ("," if i > 0 else "") + String(self.filter[i])
        out += String('],"step":') + String(self.nudge_step) + String(',"box":') + ("true" if self.box_on else "false")
        out += String(',"clipboard":') + String(self.clipboard) + String(',"pop":') + String(self.pop) + String(',"menu":[')
        for i in range(len(self.menu_labels) if self.popup.w > 0 else 0):
            out += ("," if i > 0 else "") + "[" + _json(self.menu_labels[i]) + "," + _rect(self.menu_rects[i]) + "]"
        out += "]"
        out += String(',"replaying":') + ("true" if self.ed.replaying else "false") + String(',"marks":[')
        for i in range(len(self.ed.marks)):
            ref m = self.ed.marks[i]
            out += ("," if i > 0 else "") + "[" + String(m.frame) + "," + String(m.kind) + "," + String(m.a) + "," + String(m.b) + "]"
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
            out += String(',"kind":') + String(asset_kind(path))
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
        if self.popup.w > 0 and self.pop == POP_HITS:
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
