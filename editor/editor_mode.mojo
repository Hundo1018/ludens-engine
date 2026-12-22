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
from std.math import ceil
from editor.a2_layout import (
    A2Layout, HIT_NONE, HIT_TIMELINE, RAIL_COUNT, RAIL_MARQUEE, RAIL_BRUSH, RAIL_PLAY, RAIL_REDO, RAIL_SELECT, RAIL_UNDO, ROW_DP,
    STRIP_COUNT, TAB_ASSETS, TAB_COUNT, TAB_ENTITIES, TAB_PROPS, TARGET_DP, TOP_COUNT, TOP_FILTER, TOP_FREEZE, TOP_MAP, TOP_MORE,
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
    next_section_name, next_state_name, section_span, sheet_event_count, sheet_lines, sheet_machine_count, sheet_templates, state_insert_at,
    state_name,
)
from editor.graph_view import NONE_TEXT, next_node_id, node_label, param_keys, param_value, source_choices, source_text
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
from editor.checks import CHECK_ERROR, GO_ASSET, GO_DIALOGUE, GO_GRAPH, GO_SHEET, GO_TABLE, SceneIssue, error_count, scene_issues, table_views
from game.table import K_BOOL, K_ENUM, K_INT, K_LIST, K_REAL, real_text
from game.table import kind_name as table_kind_name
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
from ui.immediate import KEY_ENTER, KEY_NONE, Theme, Ui
from ui.scroll import ScrollState
from ui.scale import UiEnv

comptime STATIC_COLOR = Vec3(0.42, 0.44, 0.48, 0.0)
comptime BODY_COLOR = Vec3(0.30, 0.55, 0.85, 0.0)
comptime SELECTED_COLOR = Vec3(1.0, 0.58, 0.12, 0.0)
comptime MAX_ARGS = 64  # the most arguments a console line may carry (a graph node's settings)
comptime GESTURE_LOG = 256  # gestures kept for `state()`
comptime TURN_PER_PX = 0.008  # radians of orbit per pixel of one-finger drag
comptime PAN_PER_PX = 0.0015  # world units per pixel of two-finger movement, per unit of camera distance
comptime PITCH_LIMIT = 1.45
comptime DIST_MIN = 1.0
comptime DIST_MAX = 400.0
comptime TEXT_DP = Float32(15)  # the controls' text size, dp, before the player's text scale
comptime PANEL_COLOR = Color.rgb(0.11, 0.12, 0.14)
comptime RAIL_COLOR = Color.rgb(0.07, 0.08, 0.10)
comptime ASSET_IMPORT = 5  # the strip's last button
comptime POP_NONE = 0
comptime POP_HITS = 1  # the bodies under a long press
comptime POP_BODY = 2  # a body's menu
comptime POP_SPACE = 3  # empty space's menu
comptime POP_MORE = 4  # 更多
comptime POP_KEEP = 5  # after stop: keep the values play changed, or not
comptime POP_DRAFT = 6  # 更多 > 草稿…: save a draft, merge one, the autosave's state
comptime POP_PAGES = 7  # 更多 > 草稿與說明… > 編輯頁…: 曲線, 節點圖, 事件表, 對話, 資料表 (the editors that are pages of the panel)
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
    """The name a list shows for a body until entities have names (step 4): its kind and handle."""
    if kind == BODY_SPHERE:
        return "球 " + String(h)
    if kind == BODY_CAPSULE:
        return "膠囊 " + String(h)
    return "方塊 " + String(h)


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


def _fixed(v: Float64) -> String:
    """`v` with two decimals (the panel's numbers)."""
    var n = Int(abs(v) * 100.0 + 0.5)
    var out = ("-" if v < 0 and n > 0 else "") + String(n // 100) + "."
    var f = n % 100
    return out + ("0" if f < 10 else "") + String(f)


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
comptime MAT_STEP = 0.1  # a tap on - or + changes a colour channel, roughness or metallic by this much


def _rect(r: Rect) -> String:
    return "[" + String(r.x) + "," + String(r.y) + "," + String(r.w) + "," + String(r.h) + "]"


def _rects(rs: List[Rect]) -> String:
    var out = String("[")
    for i in range(len(rs)):
        out += ("," if i > 0 else "") + _rect(rs[i])
    return out + "]"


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
    var list_top: Int  # the entity list's first visible row
    var pop: Int  # what `popup` holds: POP_*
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
    var step_rects: List[Rect]  # the three 步距 buttons as last drawn (window pixels)
    var field_rects: List[Rect]  # per field two: − and + (種類: 靜態 and 動態); an empty rect when not drawn
    var pin_rects: List[Rect]  # per field: its name, a tap pins it (種類 and mass cannot be: they are set before play)
    var drawn: DrawList  # the controls as the last `Ui` frame drew them
    var clicks: List[String]  # what the controls did, for state() (the last GESTURE_LOG)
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
        self.ui = Ui(Theme.dark())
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
        self.list_top = 0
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
        self.props_scroll = ScrollState()
        self.step_rects = List[Rect]()
        self.field_rects = List[Rect]()
        self.pin_rects = List[Rect]()
        self.drawn = DrawList()
        self.clicks = List[String]()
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
        self.table_rows = List[Rect]()
        self.table_buttons = List[Rect]()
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
        self.sheet_at = -1
        self.sheet_since = len(self.ed.messages)
        self.sheet_scroll = ScrollState()
        self.close_popup()
        self._log_click("sheet" if doc == DOC_SHEET else "dialogue")

    def fills_window(self) -> Bool:
        return True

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
        var strip = not self.panel_open and self.popup.w <= 0 and not self.strip_hidden
        self.layout = A2Layout(self.view_w, self.view_h, self.env.px_per_dp, self.env.insets, self.panel_open, strip, self.mirror, self.ed.playing)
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

    def _controls(mut self, s: PointerSample) raises:
        """One `Ui` frame of the controls with the pointer at `s`; what they do goes through `ed.request` like any line."""
        self.step_rects = List[Rect]()  # drawn again below when the 屬性 tab shows
        self.mat_rects = List[Rect]()
        self.graph_rows = List[Rect]()
        self.graph_buttons = List[Rect]()
        self.sheet_rows = List[Rect]()
        self.sheet_buttons = List[Rect]()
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
        self.ui.theme.font_size = TEXT_DP * k * max(self.env.text_scale, Float32(0.5))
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
        self.ui.list.fill(lay.rail, RAIL_COLOR)
        for i in range(RAIL_COUNT):
            var r = lay.rail_buttons[i]
            if r.w <= 0:
                continue
            var label = rail_label(i)
            var enabled = True
            if i == RAIL_UNDO:
                enabled = self.ed.can_undo() and not self.ed.playing
            elif i == RAIL_REDO:
                enabled = self.ed.can_redo() and not self.ed.playing
            elif i == RAIL_PLAY and self.ed.playing:
                label = "停止"
            if i == self.tool:
                self.ui.list.fill(Rect(r.x - 2 * k, r.y - 2 * k, r.w + 4 * k, r.h + 4 * k), self.ui.theme.accent)
            if self.ui.button(r, label, enabled):
                self._rail(i)
        self._check_refresh()
        var status = String(len(self.ed.world.bodies())) + " 個 · 選 " + String(len(self.ed.selection))
        if len(self.check_issues) > 0:  # the chip has room for one short line: the selection count gives way
            status = "檢查 " + String(len(self.check_issues)) + " · " + String(len(self.ed.world.bodies())) + " 個"
        var second = _fixed(self.frame_ms()) + " ms"
        if self.ed.playing:
            second = ("重播 " if self.ed.replaying else ("凍結 " if self.frozen else "試玩 ")) + second
        if lay.status.w > 0:
            var half = lay.status.h / 2
            if len(self.check_issues) > 0 and not self.ed.playing:
                self.ui.list.fill(Rect(lay.status.x, lay.status.y, 4 * k, lay.status.h), CHECK_COLOR if error_count(self.check_issues) > 0 else CHECK_WARN_COLOR)
            if self.ui.button(lay.status, ""):
                if (self.page == PG_HEAT or self.page == PG_CHECK) and self.panel_open:
                    self.page = PG_TABS
                    self._log_click("status close")
                elif len(self.check_issues) > 0 and not self.ed.playing:
                    self.open_checks()
                else:
                    self.page = PG_HEAT
                    self.panel_open = True
                    self._log_click("heat")
            self.ui.label(Rect(lay.status.x + 8 * k, lay.status.y + 2 * k, lay.status.w - 8 * k, half - 2 * k), status)
            self.ui.label(Rect(lay.status.x + 8 * k, lay.status.y + half, lay.status.w - 8 * k, half - 2 * k), second)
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
        if self.popup.w > 0:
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
            if i == TOP_STATUS or r.w <= 0:
                continue
            var on = (i == TOP_FILTER and self.panel_open and self.page == PG_FILTER) or (i == TOP_FREEZE and self.frozen) or (i == TOP_MORE and self.pop == POP_MORE)
            if on:
                self.ui.list.fill(Rect(r.x - 2 * k, r.y - 2 * k, r.w + 4 * k, r.h + 4 * k), self.ui.theme.accent)
            var enabled = i != TOP_MAP and (i != TOP_FREEZE or self.ed.playing)  # 地圖: a streamed world (not in the editor yet)
            if self.ui.button(r, top_label(i), enabled):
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
                        var w = min(MENU_W_DP * k, lay.width)
                        var x = r.x + r.w - w if not lay.mirror else r.x
                        x = min(max(x, Float32(0)), lay.width - w)
                        self.popup = Rect(x, r.y + r.h + 4 * k, w, min(Float32(5) * ROW_DP * k + 16 * k, lay.height - r.y - r.h - 4 * k))
                self._log_click("top " + top_label(i))

    def _strip(mut self, lay: A2Layout) raises:
        """The asset strip: a tap takes the brush with that asset; a second tap goes back to select."""
        var k = lay.k
        self.ui.list.fill(lay.strip, RAIL_COLOR)
        for i in range(STRIP_COUNT):
            var r = lay.strip_buttons[i]
            if r.w <= 0:
                continue
            if self.tool == RAIL_BRUSH and i == self.asset:
                self.ui.list.fill(Rect(r.x - 2 * k, r.y - 2 * k, r.w + 4 * k, r.h + 4 * k), self.ui.theme.accent)
            if self.ui.button(r, asset_label(i), i != ASSET_IMPORT or (self.import_id < 0 and not self.ed.playing)):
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
        self.ui.list.fill(tl, Color(0.0, 0.0, 0.0, 0.55))
        self.watch_text = self._watch_line()
        if self.watch_text.byte_length() > 0:
            var strip = Rect(tl.x, tl.y - 30 * k, tl.w, 26 * k)
            self.ui.list.fill(strip, Color(0.0, 0.0, 0.0, 0.55))
            self.ui.label(Rect(strip.x + 8 * k, strip.y, strip.w - 16 * k, strip.h), self.watch_text)
        var lw = 96 * k
        self.ui.label(Rect(tl.x + 8 * k, tl.y, lw - 8 * k, tl.h), "幀 " + String(self.ed.play_frame))
        var nw = Float32(0)
        self.next_rect = Rect(0, 0, 0, 0)
        if self.ed.replaying and len(self.ed.marks) > 0:
            nw = NEXT_W_DP * k
            self.next_rect = Rect(tl.x + tl.w - nw, tl.y, nw - 4 * k, tl.h)  # the full timeline height: 56 dp, like every target
            var at = String(self.mark_at + 1) if self.mark_at >= 0 else "-"
            if self.ui.button(self.next_rect, "下一個錯誤 " + at + "/" + String(len(self.ed.marks))):
                self._log_click("next_error")
                self.next_mark()
        var bar = Rect(tl.x + lw, tl.y + 8 * k, max(tl.w - lw - nw - 8 * k, Float32(0)), tl.h - 16 * k)
        var hi = Float32(max(self.ed.play_len, 1))
        var v = self.ui.slider(bar, Float32(self.ed.play_frame), 0, hi)
        if self.ed.break_line >= 0:  # the latest breakpoint stop
            var bx = bar.x + bar.w * Float32(self.ed.break_frame) / hi
            self.ui.list.fill(Rect(bx - 1 * k, bar.y, 2 * k, bar.h), BREAK_COLOR)
        for t in self.ed.play_tunes:
            var tx = bar.x + bar.w * Float32(t.frame) / hi
            self.ui.list.fill(Rect(tx - 1 * k, bar.y, 2 * k, bar.h), Color(1.0, 0.85, 0.2, 1.0))
        for m in self.ed.marks:  # error frames of a report: red, a quarantine darker
            var mx = bar.x + bar.w * Float32(m.frame) / hi
            var c = Color(0.65, 0.0, 0.0, 1.0) if m.kind == MARK_NAN else Color(1.0, 0.2, 0.2, 1.0)
            self.ui.list.fill(Rect(mx - 1.5 * k, bar.y - 4 * k, 3 * k, bar.h + 8 * k), c)
        if self.scrubbing:
            var f = Int(v + 0.5)
            if f != self.ed.play_frame:
                self.ed.request("seek " + String(f), self.scrub_key)

    def _menu(mut self, k: Float32) raises:
        """A body's menu, empty space's menu or 更多: one row per item."""
        var r = self.popup
        self.ui.list.fill(r, PANEL_COLOR)
        self.ui.list.stroke(r, self.ui.theme.border, 1)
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
        elif self.pop == POP_DRAFT:
            labels.append("存成草稿")
            enabled.append(not self.ed.playing and self.draft_save_id < 0)
            labels.append("合併草稿")
            enabled.append(not self.ed.playing and self.draft_open_id < 0)
            labels.append(self.autosave_status())
            enabled.append(False)
            labels.append("說明")
            enabled.append(True)
            labels.append("編輯頁…")
            enabled.append(True)
        elif self.pop == POP_PAGES:
            labels.append("曲線")
            enabled.append(True)
            labels.append("節點圖")
            enabled.append(True)
            labels.append("事件表")
            enabled.append(True)
            labels.append("對話")
            enabled.append(True)
            labels.append("資料表")
            enabled.append(True)
        else:
            labels.append("顯示素材條" if self.strip_hidden else "隱藏素材條")
            enabled.append(True)
            labels.append("工具列放右邊" if not self.mirror else "工具列放左邊")
            enabled.append(True)
            labels.append("草稿與說明…")
            enabled.append(True)
            labels.append("存成 bug 回報")
            enabled.append(self.ed.playing)
            labels.append("載入 bug 回報")
            enabled.append(not self.ed.playing and self.open_id < 0)
        for i in range(min(n, len(labels))):
            var rr = Rect(r.x + 8 * k, r.y + 8 * k + Float32(i) * row, r.w - 16 * k, row - 2 * k)
            if self.pop == POP_BODY and i == 0:
                self.ui.label(rr, labels[i])
                continue
            if self.ui.button(rr, labels[i], enabled[i]):
                self._menu_pick(labels[i])
                return

    def _menu_pick(mut self, label: String) raises:
        var kind = self.pop
        var was = self.popup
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
        elif label == "草稿與說明…":
            self.pop = POP_DRAFT
            self.popup = Rect(was.x, was.y, was.w, 5 * ROW_DP * self.layout.k + 16 * self.layout.k)
        elif label == "說明":
            self.open_help()
        elif label == "編輯頁…":
            self.pop = POP_PAGES
            self.popup = Rect(was.x, was.y, was.w, 5 * ROW_DP * self.layout.k + 32 * self.layout.k)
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
        for i in range(TAB_COUNT):
            var on = i == self.tab
            if on:
                self.ui.list.fill(Rect(lay.tabs[i].x, lay.tabs[i].y + lay.tabs[i].h - 3 * k, lay.tabs[i].w, 3 * k), self.ui.theme.accent)
            if self.ui.button(lay.tabs[i], tab_label(i), i == TAB_PROPS or i == TAB_ENTITIES or i == TAB_ASSETS):
                self.tab = i
                self._log_click("tab " + tab_label(i))
        if self.ui.button(lay.close, "關"):
            self.panel_open = False
            self._log_click("close")
        var c = lay.content
        var row = ROW_DP * k
        if self.tab == TAB_PROPS:
            if len(self.ed.selection) == 0:
                self.ui.label(Rect(c.x, c.y, c.w, row), "點場景裡的物體來選取；框選可一次選很多")
                return
            self._props(lay)
        elif self.tab == TAB_ASSETS:
            self._assets(lay)
        elif self.tab == TAB_ENTITIES:
            var hs = self.ed.world.bodies()
            var items = List[String]()
            var sel = -1
            var last = self.ed.selection[len(self.ed.selection) - 1] if len(self.ed.selection) > 0 else Int64(-1)
            for j in range(len(hs)):
                items.append(body_name(body_record(self.ed.world, hs[j]).kind, hs[j]))
                if hs[j] == last:
                    sel = j
            var picked = self.ui.list_box(c, items, sel, self.list_top, row)
            if picked >= 0 and picked != sel and picked < len(hs):
                if self.tool == RAIL_MARQUEE:
                    var hp = hs[picked]
                    self.ed.request(("deselect " if self.ed.is_selected(hp) else "select ") + String(hp) + ("" if self.ed.is_selected(hp) else " add"))
                else:
                    self.ed.request("select " + String(hs[picked]))
                self._log_click("list " + String(hs[picked]))

    def _props(mut self, lay: A2Layout) raises:
        """The selection's fields in groups, in a scroll area: a field is its value, or 不一 and the range."""
        var k = lay.k
        var c = lay.content
        var row = ROW_DP * k
        var n_sel = len(self.ed.selection)
        # one pass over the selection: every field's range, whether a body is static, whether friction is unset
        var lo = List[Float64]()
        var hi = List[Float64]()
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
        self.step_rects = List[Rect]()
        self.field_rects = List[Rect]()
        self.pin_rects = List[Rect]()
        for _ in range(2 * FIELD_COUNT):
            self.field_rects.append(Rect(0, 0, 0, 0))
        for _ in range(FIELD_COUNT):
            self.pin_rects.append(Rect(0, 0, 0, 0))
        var rows = 2 + FIELD_COUNT + 3 + 11  # 11: the 材質 group
        var top = self.ui.begin_scroll(c, self.props_scroll, Float32(rows) * row)
        var y = top
        var last = self.ed.selection[n_sel - 1]
        var title = body_name(body_record(self.ed.world, last).kind, last) if n_sel == 1 else "已選 " + String(n_sel) + " 個"
        if self.ed.playing:
            title += " · 試玩中改釘選的欄位"
        self.ui.label(Rect(c.x, y, c.w, row), title)
        y += row
        # the step of x, y, z and mass
        self.ui.label(Rect(c.x, y, 64 * k, row - 4 * k), "步距")
        var sw = (c.w - 64 * k) / 3
        for j in range(3):
            var v = 1.0 if j == 0 else (0.5 if j == 1 else 0.1)
            var r = Rect(c.x + 64 * k + Float32(j) * sw, y, sw - 4 * k, row - 4 * k)
            self.step_rects.append(r)
            if self.nudge_step == v:
                self.ui.list.fill(Rect(r.x - 2 * k, r.y - 2 * k, r.w + 4 * k, r.h + 4 * k), self.ui.theme.accent)
            if self.ui.button(r, _fixed(v)):
                self.nudge_step = v
        y += row
        var label_w = 88 * k
        var bw = TARGET_DP * k
        for i in range(FIELD_COUNT):
            var g = field_group(i)
            if g.byte_length() > 0:
                self.ui.label(Rect(c.x, y, c.w, row), "— " + g)
                y += row
            var rng = (lo[i], hi[i])
            var same = rng[0] == rng[1]
            var tunable = i != 3 and i != 4
            if tunable:  # a tap on the name pins the field: while playing, only pinned fields change
                var pr = Rect(c.x, y, label_w - 4 * k, row - 4 * k)
                self.pin_rects[i] = pr
                if self.pinned[i]:
                    self.ui.list.fill(Rect(pr.x - 2 * k, pr.y - 2 * k, pr.w + 4 * k, pr.h + 4 * k), self.ui.theme.accent)
                if self.ui.button(pr, ("釘 " if self.pinned[i] else "") + field_label(i)):
                    self.pinned[i] = not self.pinned[i]
                    self._log_click(("pin " if self.pinned[i] else "unpin ") + field_key(i))
            else:
                self.ui.label(Rect(c.x, y, label_w, row - 4 * k), field_label(i))
            var can = not self.ed.playing or (tunable and self.pinned[i])
            var vx = c.x + label_w
            if i == 3:  # 種類: 靜態 / 動態, neither marked when mixed
                var hw = (c.w - label_w) / 2
                for j in range(2):
                    var r = Rect(vx + Float32(j) * hw, y, hw - 4 * k, row - 4 * k)
                    self.field_rects[2 * i + j] = r
                    var on = same and ((j == 0) == (rng[0] == 1.0))
                    if on:
                        self.ui.list.fill(Rect(r.x - 2 * k, r.y - 2 * k, r.w + 4 * k, r.h + 4 * k), self.ui.theme.accent)
                    if self.ui.button(r, "靜態" if j == 0 else "動態", not self.ed.playing):
                        self.ed.request("set_body static " + ("1" if j == 0 else "0"))
                        self._log_click("set static " + ("1" if j == 0 else "0"))
                y += row
                continue
            if i == 4 and any_static:
                self.ui.label(Rect(vx, y, c.w - label_w, row - 4 * k), "含靜態物體，沒有質量")
                y += row
                continue
            var d = self.nudge_step if i <= 4 else 0.05
            var low_ok = rng[0] - d > field_low(i) + (1e-9 if i == 4 else -1e-9)
            var high_ok = rng[1] + d <= field_high(i) + 1e-9
            var vw = c.w - label_w - 2 * bw - 8 * k
            self.field_rects[2 * i] = Rect(vx, y, bw, bw)
            self.field_rects[2 * i + 1] = Rect(vx + bw + 8 * k + vw, y, bw, bw)
            if self.ui.button(Rect(vx, y, bw, bw), "-", low_ok and can):
                self.ed.request("nudge_body " + field_key(i) + " " + _fixed(-d))
                self._log_click("nudge " + field_key(i) + " -")
            var text = _fixed(rng[0]) if same else "不一 " + _fixed(rng[0]) + "–" + _fixed(rng[1])
            if i == 5 and unset_mu:
                text += " 預設"
            self.ui.label(Rect(vx + bw + 4 * k, y, vw, row - 4 * k), text)
            if self.ui.button(Rect(vx + bw + 8 * k + vw, y, bw, bw), "+", high_ok and can):
                self.ed.request("nudge_body " + field_key(i) + " " + _fixed(d))
                self._log_click("nudge " + field_key(i) + " +")
            y += row
        y = self._material_group(lay, y)
        self.ui.end_scroll()

    def _mat_button(mut self, r: Rect, idx: Int, label: String, enabled: Bool) raises -> Bool:
        self.mat_rects[idx] = r
        return self.ui.button(r, label, enabled)

    def _material_group(mut self, lay: A2Layout, y0: Float32) raises -> Float32:
        """The selection's draw material (step 6b): < name > steps through none and every material for all of the
        selection (one `body_material` line), 新增 makes a pbr material for it, and when the selection shares one
        material its kind, colour, roughness, metallic and texture layer, which every body using it shows."""
        var k = lay.k
        var c = lay.content
        var row = ROW_DP * k
        var bw = TARGET_DP * k
        var label_w = 88 * k
        var y = y0
        for _ in range(MAT_BUTTONS):
            self.mat_rects.append(Rect(0, 0, 0, 0))
        var can = not self.ed.playing
        # which material the selection has: one index, -1 none, -2 mixed
        var at = -3
        var handles = String(" selection")  # the journaled selection: a box selection does not fit one line of handles
        for h in self.ed.selection:
            if not self.ed.world.is_alive(h):
                continue
            var m = self.ed.materials.of_body(h)
            at = m if at == -3 or at == m else -2
        if at == -3:
            return y
        self.ui.label(Rect(c.x, y, c.w, row), "— 材質")
        y += row
        var n = len(self.ed.materials.defs)
        var name = "不一" if at == -2 else ("無" if at < 0 else self.ed.materials.defs[at].name)
        self.ui.label(Rect(c.x, y, label_w, row - 4 * k), "材質")
        var vx = c.x + label_w
        var vw = c.w - label_w - 2 * bw - 8 * k
        var cur = at if at >= -1 else -1
        if self._mat_button(Rect(vx, y, bw, bw), MAT_PREV, "<", can and (n > 0)):
            var to = cur - 1 if cur > -1 else n - 1
            self.ed.request("body_material " + ("none" if to < 0 else self.ed.materials.defs[to].name) + handles)
            self._log_click("material <")
        self.ui.label(Rect(vx + bw + 4 * k, y, vw, row - 4 * k), name)
        if self._mat_button(Rect(vx + bw + 8 * k + vw, y, bw, bw), MAT_NEXT, ">", can and (n > 0)):
            var to = cur + 1 if cur + 1 < n else -1
            self.ed.request("body_material " + ("none" if to < 0 else self.ed.materials.defs[to].name) + handles)
            self._log_click("material >")
        y += row
        var free = String("mat1")
        for j in range(1, MAX_MATERIALS + 2):
            free = "mat" + String(j)
            if self.ed.materials.find(free) < 0:
                break
        if self._mat_button(Rect(c.x, y, c.w - 4 * k, row - 4 * k), MAT_NEW, "新增材質 " + free, can and n < MAX_MATERIALS):
            self.ed.request("material_new " + free + " pbr" + handles)
            self._log_click("material new")
        y += row
        if at < 0:
            return y
        var d = self.ed.materials.defs[at].copy()
        var users = 0
        for e in self.ed.materials.uses.items():
            if e.value == d.name and self.ed.world.is_alive(e.key):
                users += 1
        self.ui.label(Rect(c.x, y, label_w, row - 4 * k), "種類")
        if self._mat_button(Rect(vx, y, c.w - label_w - 4 * k, row - 4 * k), MAT_KIND, kind_name(d.kind), can):
            self.ed.request("material_set " + d.name + " kind " + kind_name(next_kind(d.kind)))
            self._log_click("material kind")
        y += row
        var rgb = [d.r, d.g, d.b]
        var names = ["紅", "綠", "藍"]
        for ch in range(3):
            self.ui.label(Rect(c.x, y, label_w, row - 4 * k), names[ch])
            var v = rgb[ch]
            if self._mat_button(Rect(vx, y, bw, bw), MAT_COLOR_MINUS + 2 * ch, "-", can and v > 0.0):
                var w = rgb.copy()
                w[ch] = max(v - MAT_STEP, 0.0)
                self.ed.request("material_set " + d.name + " color " + _fixed(w[0]) + " " + _fixed(w[1]) + " " + _fixed(w[2]))
                self._log_click("material color -")
            self.ui.label(Rect(vx + bw + 4 * k, y, vw, row - 4 * k), _fixed(v))
            if self._mat_button(Rect(vx + bw + 8 * k + vw, y, bw, bw), MAT_COLOR_MINUS + 2 * ch + 1, "+", can and v < 1.0):
                var w = rgb.copy()
                w[ch] = min(v + MAT_STEP, 1.0)
                self.ed.request("material_set " + d.name + " color " + _fixed(w[0]) + " " + _fixed(w[1]) + " " + _fixed(w[2]))
                self._log_click("material color +")
            y += row
        var unit_fields = [("粗糙度", "roughness", d.roughness, MAT_ROUGH_MINUS), ("金屬", "metallic", d.metallic, MAT_METAL_MINUS)]
        for f in unit_fields:
            self.ui.label(Rect(c.x, y, label_w, row - 4 * k), f[0])
            if self._mat_button(Rect(vx, y, bw, bw), f[3], "-", can and f[2] > 0.0):
                self.ed.request("material_set " + d.name + " " + f[1] + " " + _fixed(max(f[2] - MAT_STEP, 0.0)))
                self._log_click("material " + f[1] + " -")
            self.ui.label(Rect(vx + bw + 4 * k, y, vw, row - 4 * k), _fixed(f[2]))
            if self._mat_button(Rect(vx + bw + 8 * k + vw, y, bw, bw), f[3] + 1, "+", can and f[2] < 1.0):
                self.ed.request("material_set " + d.name + " " + f[1] + " " + _fixed(min(f[2] + MAT_STEP, 1.0)))
                self._log_click("material " + f[1] + " +")
            y += row
        self.ui.label(Rect(c.x, y, label_w, row - 4 * k), "貼圖層")
        if self._mat_button(Rect(vx, y, bw, bw), MAT_LAYER_MINUS, "-", can and d.layer > 0):
            self.ed.request("material_set " + d.name + " layer " + String(d.layer - 1))
            self._log_click("material layer -")
        self.ui.label(Rect(vx + bw + 4 * k, y, vw, row - 4 * k), String(d.layer))
        if self._mat_button(Rect(vx + bw + 8 * k + vw, y, bw, bw), MAT_LAYER_MINUS + 1, "+", can and d.layer < MAX_LAYER):
            self.ed.request("material_set " + d.name + " layer " + String(d.layer + 1))
            self._log_click("material layer +")
        y += row
        self.ui.label(Rect(c.x, y, c.w / 2, row - 4 * k), String(users) + " 個物體共用")
        if self._mat_button(Rect(c.x + c.w / 2, y, c.w / 2 - 4 * k, row - 4 * k), MAT_DELETE, "刪除材質", can):
            self.ed.request("material_delete " + d.name)
            self._log_click("material delete")
        y += row
        return y

    def _filter(mut self, lay: A2Layout) raises:
        """The filter in the panel: per kind 可選, 鎖住 or 隱藏 (view state, not journaled)."""
        var k = lay.k
        var t0 = lay.tabs[0]
        var last = lay.tabs[TAB_COUNT - 1]
        self.ui.label(Rect(min(t0.x, last.x), t0.y, abs(last.x - t0.x) + last.w, t0.h), "篩選器：哪些點得到、看得到")
        if self.ui.button(lay.close, "關"):
            self.panel_open = False
            self._log_click("close")
        var c = lay.content
        var row = ROW_DP * k
        var name_w = min(Float32(64) * k, c.w / 4)
        var bw = (c.w - name_w) / 3
        var changed = False
        for i in range(FILTER_COUNT):
            var y = c.y + Float32(i) * row
            if y + row > c.y + c.h + Float32(0.001):
                break
            self.ui.label(Rect(c.x, y, name_w, row - 4 * k), filter_label(i))
            for v in range(3):
                var r = Rect(c.x + name_w + Float32(v) * bw, y, bw - 4 * k, row - 4 * k)
                if self.filter[i] == v:
                    self.ui.list.fill(Rect(r.x - 2 * k, r.y - 2 * k, r.w + 4 * k, r.h + 4 * k), self.ui.theme.accent)
                if self.ui.button(r, vis_label(v)):
                    self.filter[i] = v
                    changed = True
                    self._log_click("filter " + filter_label(i) + " " + vis_label(v))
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
        if self.ui.button(ib, "匯入", self.import_id < 0 and not self.ed.playing):
            self.pick_asset()
            self._log_click("assets 匯入")
        var summary = String(len(rows)) + " 個：網格 " + String(counts[0]) + "、音效 " + String(counts[1]) + "、快取 " + String(counts[2])
        if failed > 0:
            summary += "、失敗 " + String(failed)
        self.ui.label(Rect(ib.x + ib.w + 8 * k, c.y, c.w - ib.w - 8 * k, row - 4 * k), summary)
        var area = Rect(c.x, c.y + row, c.w, c.h - row)
        if len(rows) == 0:
            self.ui.label(Rect(area.x, area.y, area.w, row), "還沒有素材：匯入 glTF、WAV、MP3、FLAC 或模擬快取")
            return
        var top = self.ui.begin_scroll(area, self.asset_scroll, Float32(len(rows)) * row)
        for i in range(len(rows)):
            var y = top + Float32(i) * row
            if y + row < area.y or y > area.y + area.h:
                continue
            var path = rows[i].text
            var ek = self.ed.shelf.entry(path)
            var state = String("來源不在這台裝置")
            if ek >= 0:
                ref e = self.ed.shelf.db.entries[ek]
                state = size_text(len(e.artifact)) if e.status == STATUS_OK else String("失敗")
            var r = Rect(area.x, y, area.w, row - 4 * k)
            self.asset_rects.append(r)
            if self.ui.button(r, String(rows[i].path[byte = 6 :]) + " · " + asset_kind_label(path) + " · " + state):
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
        var bw = 2 * TARGET_DP * k
        var back = Rect(c.x, c.y, bw, row - 4 * k)
        self.asset_buttons.append(back)
        if self.ui.button(back, "返回"):
            self.asset_open = String()
            self.asset_scroll = ScrollState()
            self._log_click("asset_back")
            return
        var rm = Rect(c.x + c.w - bw, c.y, bw, row - 4 * k)
        self.asset_buttons.append(rm)
        if self.ui.button(rm, "移除", not self.ed.playing):
            self.ed.request("asset_remove " + path)
            self.asset_open = String()
            self.asset_scroll = ScrollState()
            self._log_click("asset_remove " + path)
            return
        self.ui.label(Rect(back.x + bw + 8 * k, c.y, c.w - 2 * bw - 16 * k, row - 4 * k), path)
        if ek < 0 or si < 0:
            self.ui.label(Rect(c.x, c.y + row, c.w, row), "來源不在這台裝置：用 匯入 再選一次這個檔案")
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
        var area = Rect(c.x, c.y + row, c.w, c.h - row)
        var y = self.ui.begin_scroll(area, self.asset_scroll, content_h)
        for i in range(len(self.aview.lines)):
            self.ui.label(Rect(c.x, y, c.w, line_h * Float32(wraps[i])), self.aview.lines[i])
            y += line_h * Float32(wraps[i])
        if mesh:
            var col = _lmesh_u32(self.ed.shelf.db.entries[ek].artifact, 24)
            var tris = _lmesh_u32(self.ed.shelf.db.entries[ek].artifact, 12)
            var budget = _setting_int(settings, "simplify_tris", -1)
            var angle = _setting_int(settings, "active_angle_deg", 5)
            var tb = TARGET_DP * k
            var lw = 104 * k
            var vw = c.w - lw - 2 * tb - 8 * k
            # the collision triangle budget: halve or double what the mesh has now; doubling past the draw mesh drops it
            self.ui.label(Rect(c.x, y, lw, row - 4 * k), "碰撞三角形")
            var minus = Rect(c.x + lw, y, tb, tb)
            var plus = Rect(c.x + lw + tb + 8 * k + vw, y, tb, tb)
            self.asset_buttons.append(minus)
            self.asset_buttons.append(plus)
            if self.ui.button(minus, "-", col > 4 and not self.ed.playing):
                self.ed.request(_settings_line(path, settings, max(4, col // 2), angle))
                self._log_click("asset_tris -")
            self.ui.label(Rect(c.x + lw + tb + 4 * k, y, vw, row - 4 * k), String(col) + ("（上限 " + String(budget) + "）" if budget > 0 else "（不簡化）"))
            if self.ui.button(plus, "+", budget > 0 and not self.ed.playing):
                self.ed.request(_settings_line(path, settings, -1 if col * 2 >= tris else col * 2, angle))
                self._log_click("asset_tris +")
            y += row
            self.ui.label(Rect(c.x, y, lw, row - 4 * k), "活動邊角度")
            var am = Rect(c.x + lw, y, tb, tb)
            var ap = Rect(c.x + lw + tb + 8 * k + vw, y, tb, tb)
            self.asset_buttons.append(am)
            self.asset_buttons.append(ap)
            if self.ui.button(am, "-", angle > 0 and not self.ed.playing):
                self.ed.request(_settings_line(path, settings, budget, max(0, angle - 5)))
                self._log_click("asset_angle -")
            self.ui.label(Rect(c.x + lw + tb + 4 * k, y, vw, row - 4 * k), String(angle) + " 度")
            if self.ui.button(ap, "+", angle < 180 and not self.ed.playing):
                self.ed.request(_settings_line(path, settings, budget, min(180, angle + 5)))
                self._log_click("asset_angle +")
            y += row
        if n_set > 0:
            var dr = Rect(c.x, y, 2 * TARGET_DP * k, row - 4 * k)
            self.asset_buttons.append(dr)
            if self.ui.button(dr, "預設", settings.byte_length() > 0 and not self.ed.playing):
                self.ed.request("asset_settings " + path)
                self._log_click("asset_defaults")
            if settings.byte_length() > 0:
                self.ui.label(Rect(dr.x + dr.w + 8 * k, y, c.w - dr.w - 8 * k, row - 4 * k), settings.replace("\n", "；"))
            y += row
        if len(self.aview.dots) > 0:
            self._dots(Rect(c.x, y + 8 * k, c.w, dots_h), k)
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
            self.ui.list.fill(box, Color(0.08, 0.09, 0.11, 1.0))
            var ax = 0
            var ay = 2 if v == 0 else 1
            var span = max(max(hi[ax] - lo[ax], hi[ay] - lo[ay]), 1e-9)
            for i in range(n):
                var fx = (d[3 * i + ax] - lo[ax]) / span
                var fy = (d[3 * i + ay] - lo[ay]) / span
                var px = box.x + Float32(fx) * (side - dot)
                var py = box.y + (side - dot) - Float32(fy) * (side - dot)
                self.ui.list.fill(Rect(px, py, dot, dot), Color(0.45, 0.78, 1.0, 1.0))
            self.ui.label(Rect(box.x, box.y, side, 20 * k), "上視" if v == 0 else "前視")

    def _heat(mut self, lay: A2Layout) raises:
        """熱點: each segment's measured ms (mean of the last HEAT_FRAMES frames), then the groups of touching bodies
        with the most contact points; a group's ms is the physics ms split by contact points (an estimate). A tap on a
        group selects its bodies and turns the camera to them."""
        var k = lay.k
        var t0 = lay.tabs[0]
        var last = lay.tabs[TAB_COUNT - 1]
        var total = self.frame_ms()
        self.ui.label(Rect(min(t0.x, last.x), t0.y, abs(last.x - t0.x) + last.w, t0.h), "這一幀 " + _fixed(total) + " ms（" + String(HEAT_FRAMES) + " 幀平均）")
        if self.ui.button(lay.close, "關"):
            self.panel_open = False
            self.page = PG_TABS
            self._log_click("close")
        var c = lay.content
        var row = ROW_DP * k
        var y = c.y
        var top = Float64(0.000001)
        for i in range(SEG_COUNT):
            top = max(top, self.seg_mean(i))
        var col = c.w / 2
        for i in range(SEG_COUNT):  # two to a line
            var ms = self.seg_mean(i)
            var x = c.x + col * Float32(i % 2)
            var yy = y + row * 0.75 * Float32(i // 2)
            self.ui.label(Rect(x, yy, col - 4 * k, row * 0.6), seg_label(i) + "  " + _fixed(ms) + " ms")
            self.ui.list.fill(Rect(x, yy + row * 0.62, (col - 8 * k) * Float32(ms / top), 3 * k), Color(1.0, 0.58, 0.12, 1.0))
        y += row * 1.5
        var physics = self.physics_ms()
        var report = heat_report(self.ed.world)
        self.heat_groups = report.count
        if report.count == 0:
            self.ui.label(Rect(c.x, y, c.w, row), "沒有互相接觸的動態物體" if self.ed.playing else "試玩時才有物理接觸")
            return
        var how = "物理停著，用最後 " + String(self.phys_frames) + " 幀的 " + _fixed(physics) + " ms 估計" if (self.frozen or self.scrubbing) else "毫秒是估計"
        self.ui.label(Rect(c.x, y, c.w, row * 0.6), String(report.count) + " 群相連的物體，依接觸點排序；" + how)
        y += row * 0.7
        for i in range(len(report.groups)):
            if y + row > c.y + c.h + Float32(0.001):
                break
            ref g = report.groups[i]
            var ms = physics * Float64(g.points) / Float64(max(report.points, 1))
            var first = body_name(body_record(self.ed.world, g.bodies[0]).kind, g.bodies[0])
            var name = first if len(g.bodies) == 1 else first + " 等 " + String(len(g.bodies)) + " 個"
            self.heat_rects.append(Rect(c.x, y, c.w, row - 4 * k))
            if self.ui.button(Rect(c.x, y, c.w, row - 4 * k), String(i + 1) + ". " + name + " · 接觸點 " + String(g.points) + " · 約 " + _fixed(ms) + " ms"):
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
        var t0 = lay.tabs[0]
        var last = lay.tabs[TAB_COUNT - 1]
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
            head = "節點 " + node_label(g, gt, self.graph_sel)
        elif self.graph_mode == GM_KIND:
            head = "加哪一種節點"
        elif self.graph_mode == GM_TYPE:
            head = "圖的類型"
        else:
            head = String(self.graph_sel) + "." + self.graph_port + " 接到"
        if busy:
            head = "試玩中不能改圖"
        self.ui.label(Rect(min(t0.x, last.x), t0.y, abs(last.x - t0.x) + last.w, t0.h), "節點圖")
        if self.ui.button(lay.close, "關"):
            self.page = PG_TABS
            self.panel_open = False
            self._log_click("close")
            return
        var c = lay.content
        var gap = 6 * k
        var bh = 56 * k
        self.ui.label(Rect(c.x, c.y, c.w, 26 * k), head)
        var area = Rect(c.x, c.y + 26 * k + gap, c.w, max(c.h - 26 * k - bh - 2 * gap, Float32(0)))
        var row = (ROW_DP + 4) * k  # 56 dp targets, 4 dp apart
        var labels = List[String]()
        var keys = List[String]()  # what a tap on the row means: a node id, a kind, a type, `src.port`, or `-`
        var shown = List[String]()  # the first line of problems after the node rows
        if self.graph_mode == GM_LIST:
            for n in g.nodes:
                labels.append(node_label(g, gt, n.id))
                keys.append(String(n.id))
        elif self.graph_mode == GM_NODE:
            var i = g.node_index(self.graph_sel)
            var kd = gt.find(g.nodes[i].kind)
            if kd >= 0:
                for p in gt.kinds[kd].inputs:
                    labels.append(p.name + " ← " + source_text(g, self.graph_sel, p.name))
                    keys.append("in " + p.name)
            for key in param_keys(g, gt, self.graph_sel):
                var v = param_value(g, self.graph_sel, key)
                labels.append(key + " = " + (v if v.byte_length() > 0 else String("未設")))
                keys.append("param " + key)
        elif self.graph_mode == GM_KIND:
            for kd in gt.kinds:
                labels.append(kd.name)
                keys.append(kd.name)
        elif self.graph_mode == GM_TYPE:
            for tn in StandardGraphs.names():
                labels.append(tn)
                keys.append(tn)
        else:
            labels.append(String(NONE_TEXT) + " 不接")
            keys.append(String("-"))
            for sc in source_choices(g, gt, self.graph_sel, self.graph_port):
                labels.append(sc.text)
                keys.append(String(sc.node) + "." + sc.port)
        if self.graph_mode == GM_LIST:
            for i in range(min(len(problems), 6)):
                shown.append(problems[i])
        var content_h = Float32(len(labels)) * row + Float32(len(shown)) * 24 * k
        var top = self.ui.begin_scroll(area, self.graph_scroll, content_h)
        var half = (c.w - gap) / 2
        for i in range(len(labels)):
            var r = Rect(c.x, top + Float32(i) * row, c.w, row - 4 * k)
            var numeric = False
            var cur = Float64(0)
            if self.graph_mode == GM_NODE and keys[i].startswith("param "):
                var tk = String(keys[i][byte=6:])
                var nk = g.nodes[g.node_index(self.graph_sel)].kind
                if gt.is_text_param(nk, tk):
                    self._graph_text_row(g, r, tk, busy, k)
                    continue
                var pv = param_value(g, self.graph_sel, String(keys[i][byte=6:]))
                try:
                    cur = Float64(pv)
                    numeric = pv.byte_length() > 0
                except:
                    numeric = False
            if numeric:  # a number: the label, then - and +
                var bw = max(56 * k, Float32(0))
                self.graph_rows.append(Rect(r.x, r.y, r.w - 2 * bw - 2 * gap, r.h))
                self.ui.label(Rect(r.x, r.y, r.w - 2 * bw - 2 * gap, r.h), labels[i])
                var minus = Rect(r.x + r.w - 2 * bw - gap, r.y, bw, r.h)
                var plus = Rect(r.x + r.w - bw, r.y, bw, r.h)
                self.graph_buttons.append(minus)
                self.graph_buttons.append(plus)
                var pk = String(keys[i][byte=6:])
                if self.ui.button(minus, "-", not busy):
                    self.ed.request("graph_set " + String(self.graph_sel) + " " + pk + " " + String(_round2(cur - 0.1)))
                    self._log_click("graph param minus")
                if self.ui.button(plus, "+", not busy):
                    self.ed.request("graph_set " + String(self.graph_sel) + " " + pk + " " + String(_round2(cur + 0.1)))
                    self._log_click("graph param plus")
                continue
            self.graph_rows.append(r)
            var enabled = not busy
            if self.graph_mode == GM_NODE and keys[i].startswith("param "):
                enabled = not busy  # unset: a tap sets 0 so - and + show up
            if self.ui.button(r, labels[i], enabled):
                self._graph_tap(keys[i], g)
        for i in range(len(shown)):
            self.ui.label(Rect(c.x, top + Float32(len(labels)) * row + Float32(i) * 24 * k, c.w, 24 * k), shown[i])
        self.ui.end_scroll()
        # the bottom row
        var by = c.y + c.h - bh
        if self.graph_mode == GM_LIST:
            var add = Rect(c.x, by, half, bh)
            var ty = Rect(c.x + half + gap, by, half, bh)
            self.graph_buttons.append(add)
            self.graph_buttons.append(ty)
            if self.ui.button(add, "加節點", typed and not busy):
                self.graph_mode = GM_KIND
                self.graph_scroll = ScrollState()
                self._log_click("graph add_open")
            if self.ui.button(ty, "類型" if typed else "選類型", not busy):
                self.graph_mode = GM_TYPE
                self.graph_scroll = ScrollState()
                self._log_click("graph type_open")
        elif self.graph_mode == GM_NODE:
            var back = Rect(c.x, by, half, bh)
            var rm = Rect(c.x + half + gap, by, half, bh)
            self.graph_buttons.append(back)
            self.graph_buttons.append(rm)
            if self.ui.button(back, "返回"):
                self.graph_mode = GM_LIST
                self.graph_scroll = ScrollState()
                self._log_click("graph back")
            if self.ui.button(rm, "刪除節點", not busy):
                self.ed.request("graph_remove " + String(self.graph_sel))
                self.graph_mode = GM_LIST
                self.graph_scroll = ScrollState()
                self._log_click("graph remove")
        else:
            var back = Rect(c.x, by, c.w, bh)
            self.graph_buttons.append(back)
            if self.ui.button(back, "返回"):
                self.graph_mode = GM_NODE if self.graph_mode == GM_SOURCE else GM_LIST
                self.graph_scroll = ScrollState()
                self._log_click("graph back")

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
        self.ui.label(Rect(r.x, r.y, half, r.h), key)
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
        var t0 = lay.tabs[0]
        var last = lay.tabs[TAB_COUNT - 1]
        var errs = error_count(self.check_issues)
        var head = "檢查：" + String(errs) + " 個錯誤"
        if len(self.check_issues) > errs:
            head += "、" + String(len(self.check_issues) - errs) + " 個注意"
        self.ui.label(Rect(min(t0.x, last.x), t0.y, abs(last.x - t0.x) + last.w, t0.h), head)
        if self.ui.button(lay.close, "關"):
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
            self.ui.list.fill(Rect(r.x, r.y, 4 * k, r.h), CHECK_COLOR if s.severity == CHECK_ERROR else CHECK_WARN_COLOR)
            if self.ui.button(r, _clip(("錯誤 " if s.severity == CHECK_ERROR else "注意 ") + s.text, 64 if has_fix else 76)):
                go = i
            if has_fix:
                var fr = Rect(c.x + c.w - fix_w, y, fix_w, row - gap)
                self.check_buttons.append(fr)
                if self.ui.button(fr, "修正", not self.ed.playing):
                    fix = i
        self.ui.end_scroll()
        var heat = Rect(c.x, by, c.w, bh)
        self.check_buttons.append(heat)
        if self.ui.button(heat, "熱點（這一幀 " + _fixed(self.frame_ms()) + " ms）"):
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
        var t0 = lay.tabs[0]
        var last = lay.tabs[TAB_COUNT - 1]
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
        var head = String()  # in the tab row: a landscape phone has 320 dp of panel height, every row of it is a table row
        if mode == TM_LIST:
            head = "資料表 · " + String(len(self.ed.tables)) + " 個"
        elif mode == TM_SIM or mode == TM_SEQ:
            head = "模擬 " + self.table_entry + " 掉落 · 權重 " + view.schema.fields[self.table_field].name
        elif mode == TM_GRID:
            head = view.name + " · " + String(len(self.table_order)) + "/" + String(len(view.ids)) + " 列 · " + String(view.bad_cells) + " 格有問題"
        else:
            head = view.name + "." + self.table_entry + "." + view.schema.fields[self.table_field].name
        if busy:
            head = "試玩中不能改資料表"
        elif self.table_view_error.byte_length() > 0 and mode != TM_LIST:
            head = self.table_view_error
        elif len(self.ed.messages) > self.table_since and self.ed.messages[len(self.ed.messages) - 1].startswith("table_"):
            head = self.ed.messages[len(self.ed.messages) - 1]
        self.ui.label(Rect(min(t0.x, last.x), t0.y, abs(last.x - t0.x) + last.w, t0.h), head)
        if self.ui.button(lay.close, "關"):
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
                var text = t.name + " · "
                if i == self.table_sel and self.table_view_error.byte_length() == 0:
                    text += String(len(view.ids)) + " 列 " + String(view.fields()) + " 欄 · " + String(view.bad_cells) + " 格有問題"
                elif self.ed.shelf.blob_index(t.table_sha) < 0 or self.ed.shelf.blob_index(t.schema_sha) < 0:
                    text += "未載入"
                else:
                    text += t.table_path
                text += " · " + String(len(t.keys)) + " 格已改"
                self.table_rows.append(r)
                if self.ui.button(r, text):
                    self.table_sel = i
                    self.table_mode = TM_GRID
                    self.table_sort = -1
                    self.table_col = 0
                    self.table_query = String()
                    self.table_bad_only = False
                    self.table_scroll = ScrollState()
                    self._log_click("table " + t.name)
            self.ui.end_scroll()
            var q = (c.w - gap) / 2
            var open = Rect(c.x, by, q, bh)
            self.table_buttons.append(open)
            var label = "選 " + self._picked_schema() if self.table_picked.byte_length() > 0 else String("開資料表")
            if self.ui.button(open, label, not busy and self.table_pick_id < 0 and self.schema_pick_id < 0):
                self.pick_table()
                self._log_click("table pick")
            var close = Rect(c.x + q + gap, by, q, bh)
            self.table_buttons.append(close)
            if self.ui.button(close, "關掉選的", not busy and self.table_sel >= 0):
                self._table_ask("table_close " + self.ed.tables[self.table_sel].name)
                self.table_sel = -1
                self._log_click("table close")
            return
        if mode == TM_GRID:
            # one row: the search field over the id column, then the two column heads
            var idw = c.w * 0.34
            var cw = (c.w - idw - 2 * gap) / 2
            var sr = Rect(c.x, y0, idw, bh)
            self.text_rects.append(sr)
            self.table_rows.append(sr)
            var typed = self.ui.text_field(sr, self.table_query, True)
            self.text_row_drawn = True
            if typed != self.table_query:
                self.table_query = typed
                self.table_scroll = ScrollState()
            if self.table_query.byte_length() == 0:
                self.ui.label(Rect(sr.x + 10 * k, sr.y, sr.w - 10 * k, sr.h), "搜尋")
            var hy = y0
            if self.table_col > max(nf - 2, 0):
                self.table_col = max(nf - 2, 0)
            for j in range(2):
                var f = self.table_col + j
                var hr = Rect(c.x + idw + gap + Float32(j) * (cw + gap), hy, cw, bh)
                self.table_buttons.append(hr)
                if f >= nf:
                    continue
                var name = view.schema.fields[f].name
                if self.table_sort == f:
                    name += " 大到小" if self.table_desc else " 小到大"  # the font has no arrows
                if self.ui.button(hr, name):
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
            var area = Rect(c.x, ay, c.w, max(by - gap - ay, Float32(0)))
            var n = len(self.table_order)
            var pct_sum = 0.0  # 看成 %: the column's sum over every entry (not only the listed ones)
            if self.table_pct_field >= self.table_col and self.table_pct_field < self.table_col + 2 and self.table_pct_field < nf:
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
                self.ui.label(idr, ("! " if bad else "") + view.ids[e])
                for j in range(2):
                    var f = self.table_col + j
                    if f >= nf:
                        continue
                    var cr = Rect(c.x + idw + gap + Float32(j) * (cw + gap), y, cw, row - 4 * k)
                    var cell = view.cell(e, f)
                    self.table_rows.append(cr)
                    var shown_text = cell.text
                    if f == self.table_pct_field and cell.has_num and cell.error.byte_length() == 0 and pct_sum > 0:
                        shown_text += " · " + _pct(cell.num / pct_sum)
                    if self.ui.button(cr, shown_text):
                        self._commit_text_draft()
                        self.table_entry = view.ids[e]
                        self.table_field = f
                        self.table_mode = TM_CELL
                        self._log_click("table cell " + view.ids[e] + "." + view.schema.fields[f].name)
                    self._table_mark(cr, cell, k)
            self.ui.end_scroll()
            var names = List[String]()
            names.append("< 欄")
            names.append("欄 >")
            names.append("全部" if self.table_bad_only else "只看問題")
            names.append("匯出")
            names.append("返回")
            var nb = len(names)
            var q = (c.w - Float32(nb - 1) * gap) / Float32(nb)
            for b in range(nb):
                var r = Rect(c.x + Float32(b) * (q + gap), by, q, bh)
                self.table_buttons.append(r)
                var on = True
                if b == 0:
                    on = self.table_col > 0
                elif b == 1:
                    on = self.table_col + 2 < nf
                elif b == 3:
                    on = self.table_view_error.byte_length() == 0
                if self.ui.button(r, names[b], on):
                    if b == 0:
                        self.table_col = max(self.table_col - 2, 0)
                    elif b == 1:
                        self.table_col = min(self.table_col + 2, max(nf - 2, 0))
                    elif b == 2:
                        self.table_bad_only = not self.table_bad_only
                        self.table_scroll = ScrollState()
                    elif b == 3:
                        self.export_table()
                    else:
                        self.table_mode = TM_LIST
                        self.table_scroll = ScrollState()
                    self._log_click("table " + names[b])
            return
        if mode == TM_SIM or mode == TM_SEQ:
            self._table_sim_page(lay, view, mode)
            return
        # TM_CELL
        var e = view.entry(self.table_entry)
        var f = self.table_field
        var fd = view.schema.fields[f].copy()
        var cell = view.cell(e, f)
        var kind = table_kind_name(fd.kind)
        if fd.kind == K_LIST:
            kind += " of " + table_kind_name(fd.of_kind)
        if fd.has_min or fd.has_max:
            kind += " · " + (real_text(fd.lo) if fd.has_min else String("…")) + " 到 " + (real_text(fd.hi) if fd.has_max else String("…"))
        if fd.optional:
            kind += " · 可為 none"
        self.ui.label(Rect(c.x, y0, c.w, 26 * k), kind + (" · 已改" if cell.edited else String()))
        var ey = y0 + 26 * k
        if cell.error.byte_length() > 0:
            var er = Rect(c.x, ey, c.w, 26 * k)
            self.ui.list.fill(er, TABLE_ERROR)
            self.ui.label(er, cell.error)
            ey += 26 * k
        var fr = Rect(c.x, ey + gap, c.w, bh)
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
            quick.append("-")
            sends.append(String(Int(lo)) if fd.kind == K_INT else real_text(lo))
            quick.append("+")
            sends.append(String(Int(hi)) if fd.kind == K_INT else real_text(hi))
        if fd.optional:
            quick.append("none")
            sends.append("none")
        if fd.kind == K_INT or fd.kind == K_REAL:  # the column as a whole (not a value: no command)
            quick.append("不看 %" if self.table_pct_field == f else "看成 %")
            sends.append("#pct")
        if fd.kind == K_INT:
            quick.append("模擬掉落")
            sends.append("#sim")
        var qy = fr.y + bh + gap
        var area = Rect(c.x, qy, c.w, max(by - gap - qy, Float32(0)))
        var per = 2 if len(quick) <= 2 else 3
        var qw = (c.w - Float32(per - 1) * gap) / Float32(per)
        var rows_n = (len(quick) + per - 1) // per
        var top = self.ui.begin_scroll(area, self.table_scroll, Float32(rows_n) * row)
        for i in range(len(quick)):
            var r = Rect(c.x + Float32(i % per) * (qw + gap), top + Float32(i // per) * row, qw, row - 4 * k)
            self.table_buttons.append(r)
            var view_only = sends[i].startswith("#")
            if self.ui.button(r, quick[i], view_only or (not busy and sends[i] != cell.text)):
                if sends[i] == "#pct":
                    self.table_pct_field = -1 if self.table_pct_field == f else f
                elif sends[i] == "#sim":
                    self.table_mode = TM_SIM
                    self.table_scroll = ScrollState()
                else:
                    self._table_ask("table_set " + view.name + " " + self.table_entry + " " + fd.name + " " + sends[i])
                self._log_click("table quick " + quick[i])
        self.ui.end_scroll()
        var q = (c.w - gap) / 2
        var back = Rect(c.x, by, q, bh)
        self.table_buttons.append(back)
        if self.ui.button(back, "還原", not busy and cell.edited):
            var base = self._table_base_text(self.table_entry, f)
            if base[1]:
                self._table_ask("table_set " + view.name + " " + self.table_entry + " " + fd.name + " " + base[0])
            else:
                self.say("還原：檔案裡的值不合法，用復原")
            self._log_click("table restore")
        var ret = Rect(c.x + q + gap, by, q, bh)
        self.table_buttons.append(ret)
        if self.ui.button(ret, "返回"):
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
        var by = c.y + c.h - bh
        var e = view.entry(self.table_entry)
        var wv = self._sim_weights(view)
        var weights = wv[0].copy()
        var key = self.table_view_key + "/" + String(self.table_field) + "/" + self.table_entry + "/" + String(self.table_sim_runs)
        if self.table_sim.runs > 0 and key != self.table_sim_key:
            self.table_sim = LootSim()  # the table or the choice changed: the numbers are stale
        if mode == TM_SEQ:
            var labels = List[String]()
            for i in range(len(self.table_seq)):
                labels.append("第 " + String(i + 1) + " 次：" + view.ids[self.table_seq[i]] + (" ← 掉了" if self.table_seq[i] == e else String()))
            var area = Rect(c.x, c.y, c.w, max(by - gap - c.y, Float32(0)))
            var top = self.ui.begin_scroll(area, self.table_scroll, Float32(len(labels)) * row)
            var first = max(Int((area.y - top) / row) - 1, 0)
            var stop = min(len(labels), first + Int(area.h / row) + 3)
            for i in range(first, stop):
                var r = Rect(c.x, top + Float32(i) * row, c.w, row - 4 * k)
                self.table_rows.append(r)
                self.ui.label(r, labels[i])
            self.ui.end_scroll()
            var back = Rect(c.x, by, c.w, bh)
            self.table_buttons.append(back)
            if self.ui.button(back, "返回"):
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
        self.ui.label(Rect(c.x, c.y, c.w, 26 * k), line)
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
        for i in range(3):
            var r = Rect(c.x + Float32(i) * (q + gap), y, q, bh)
            self.table_buttons.append(r)
            var label = ("* " if counts[i] == self.table_sim_runs else String()) + names[i]
            if self.ui.button(r, label):
                self.table_sim_runs = counts[i]
                self._log_click("table sim runs " + String(counts[i]))
        var run = Rect(c.x + 3 * (q + gap), y, q, bh)
        self.table_buttons.append(run)
        var can = len(weights) > 0 and weights[e] > 0
        if self.ui.button(run, "執行", can and (self.table_sim.runs == 0 or self.table_sim.finished())):
            self.table_sim = loot_sim_start(weights, e, self.table_sim_runs, SIM_SEED)
            self.table_sim_ms = 0
            self.table_sim_key = self.table_view_key + "/" + String(self.table_field) + "/" + self.table_entry + "/" + String(self.table_sim_runs)
            self._log_click("table sim run")
        y += bh + gap
        if self.table_sim.runs > 0 and not self.table_sim.finished():
            var t0 = perf_counter_ns()
            self.table_sim.step(SIM_FRAME_DRAWS)
            self.table_sim_ms += Float64(perf_counter_ns() - t0) / 1e6
            self.ui.label(Rect(c.x, y, c.w, 26 * k), "模擬中 " + String(self.table_sim.done) + " / " + String(self.table_sim.runs))
        elif self.table_sim.runs > 0:
            # the worst 1 % first, as the one button; the rest as 26 dp lines: a 390 dp landscape panel has room for both
            var s = self.table_sim.copy()
            var wr = Rect(c.x, y, c.w, bh)
            self.table_rows.append(wr)
            if self.ui.button(wr, "最差 1 %：" + _kills_text(s.percentile(0.99)) + "（看這一次）", s.worst_run >= 0):
                self.table_seq = loot_sequence(weights, SIM_SEED, s.worst_run, s.kills[s.worst_run])
                self.table_mode = TM_SEQ
                self.table_scroll = ScrollState()
                self._log_click("table sim worst")
            var lines = List[String]()
            lines.append("一半的人 " + _kills_text(s.percentile(0.5)) + " 內 · 90 % 的人 " + _kills_text(s.percentile(0.9)) + " 內")
            lines.append("平均 " + real_text(Float64(Int(s.mean * 10 + 0.5)) / 10) + " 次 · " + String(s.runs) + " 次模擬 · " + real_text(Float64(Int(self.table_sim_ms * 10 + 0.5)) / 10) + " ms")
            if s.capped > 0:
                lines.append(String(s.capped) + " 次超過 " + String(SIM_CAP) + " 次還沒掉")
            var ly = y + bh + gap
            for i in range(len(lines)):
                var lr = Rect(c.x, ly + Float32(i) * 26 * k, c.w, 26 * k)
                self.table_rows.append(lr)
                self.ui.label(lr, lines[i])
        var back = Rect(c.x, by, c.w, bh)
        self.table_buttons.append(back)
        if self.ui.button(back, "返回"):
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
        self.ed.request(line)

    def _doc_cmd(self) -> String:
        return String("sheet") if self.sheet_doc == DOC_SHEET else String("dialogue")

    def _doc_head(self, line: String) -> Bool:
        return is_header(line) if self.sheet_doc == DOC_SHEET else is_section(line)

    def _doc_span(self, lines: List[String], at: Int) -> Int:
        return event_span(lines, at) if self.sheet_doc == DOC_SHEET else section_span(lines, at)

    def _sheet(mut self, lay: A2Layout) raises:
        """事件表 and 對話: a text of lines as lists, no drag anywhere. The event sheet (game/eventsheet.mojo) is events of
        `when` / `do` lines; the dialogue (game/dialogue_text.mojo) is `=== sections` of lines, `*` choices and `->` / `~`
        steps. 列表: one row per event or section; its page: the head line and each line after it as a text field (Enter or
        a tap elsewhere sends one `<sheet|dialogue>_replace`) with a 56 dp x (`_delete`); the add buttons list lines that
        parse (`_insert` at the end of the event or section). A refused edit (the text no longer parses) leaves the text
        and the history as they were, and the page shows why. Lines: editor/sheet_edit.mojo; commands:
        editor/builtin_sheet.mojo, editor/builtin_dialogue.mojo."""
        var k = lay.k
        var t0 = lay.tabs[0]
        var last = lay.tabs[TAB_COUNT - 1]
        var dlg = self.sheet_doc == DOC_DIALOGUE
        var cmd = self._doc_cmd()
        var lines = sheet_lines(self.ed.dialogue_text if dlg else self.ed.sheet_text)
        var busy = self.ed.playing
        self.state_now_row = -1
        self.state_flash_row = -1
        self.break_rows = List[Int]()
        self.break_buttons = List[Rect]()
        if self.sheet_mode != SM_LIST and (self.sheet_at < 0 or self.sheet_at >= len(lines) or not self._doc_head(lines[self.sheet_at])):
            self.sheet_mode = SM_LIST  # the event or section went away (an undo)
        var mode = self.sheet_mode  # a tap changes self.sheet_mode: the rows after it still belong to this frame's page
        var heads = 0
        for l in lines:
            if self._doc_head(l):
                heads += 1
        var head = String()
        if self.sheet_mode == SM_LIST:
            head = String(heads) + (" 個區段 · " if dlg else " 個事件 · ") + String(len(lines)) + " 行"
        elif self.sheet_mode == SM_EVENT:
            head = lines[self.sheet_at]
        elif self.sheet_mode == SM_PICK:
            head = "轉換從哪個狀態" if self.go_from.byte_length() == 0 else "從 " + self.go_from + " 到哪個狀態"
        else:
            head = "加哪一行" if self.sheet_add != 3 else "什麼時候從 " + self.go_from + " 到 " + self.go_to
        if busy:
            head = "試玩中不能改對話" if dlg else "試玩中不能改事件表"
        elif len(self.ed.messages) > self.sheet_since and self.ed.messages[len(self.ed.messages) - 1].startswith(cmd + "_"):
            head = self.ed.messages[len(self.ed.messages) - 1]
        self.ui.label(Rect(min(t0.x, last.x), t0.y, abs(last.x - t0.x) + last.w, t0.h), "對話" if dlg else "事件表")
        if self.ui.button(lay.close, "關"):
            self._commit_text_draft()
            self.page = PG_TABS
            self.panel_open = False
            self._log_click("close")
            return
        var c = lay.content
        var gap = 6 * k
        var bh = 56 * k
        self.ui.label(Rect(c.x, c.y, c.w, 26 * k), head)
        var area = Rect(c.x, c.y + 26 * k + gap, c.w, max(c.h - 26 * k - bh - 2 * gap, Float32(0)))
        var row = (ROW_DP + 4) * k
        var labels = List[String]()
        var keys = List[String]()  # a line index (SM_LIST: the head, SM_EVENT: the line) or a template text (SM_ADD)
        var span = 0
        if mode == SM_LIST:
            for i in range(len(lines)):
                if self._doc_head(lines[i]):
                    var n = self._doc_span(lines, i)
                    var a = 0  # conditions / choices
                    var b = 0  # actions / lines
                    for j in range(i + 1, i + n):
                        if dlg:
                            if lines[j].startswith("*"):
                                a += 1
                            elif not lines[j].startswith("->") and not lines[j].startswith("~"):
                                b += 1
                        elif lines[j].startswith("when "):
                            a += 1
                        else:
                            b += 1
                    if dlg:
                        labels.append(lines[i] + " · " + String(b) + " 台詞 " + String(a) + " 選項")
                    elif is_machine(lines[i]):
                        var ns = len(machine_states(lines, i))
                        var label = lines[i] + " · " + String(ns) + " 狀態 " + String(n - 1 - ns) + " 轉換"
                        if busy and self.ed.play_sheet_on:
                            var mi = self.ed.play_sheet.machine(machine_name(lines[i]))
                            if mi >= 0:
                                label = lines[i] + " · 目前 " + self.ed.play_sheet.machines[mi].state()
                        labels.append(label)
                    else:
                        labels.append(lines[i] + " · " + String(a) + " 條件 " + String(b) + " 動作")
                    keys.append(String(i))
            if busy and not dlg and self.ed.play_sheet_on:  # while playing: every variable, a tap watches it
                for vi in range(len(self.ed.play_sheet.var_names)):
                    var vn = self.ed.play_sheet.var_names[vi]
                    var watched = False
                    for w in self.ed.watches:
                        watched = watched or w == vn
                    labels.append("變數 " + vn + " = " + String(self.ed.play_sheet.var_values[vi]) + (" · 看著" if watched else " · 點一下看著"))
                    keys.append("var " + vn)
        elif mode == SM_EVENT:
            span = self._doc_span(lines, self.sheet_at)
            for i in range(self.sheet_at, self.sheet_at + span):
                labels.append(lines[i])
                keys.append(String(i))
        elif mode == SM_PICK:
            for st in machine_states(lines, self.sheet_at):
                if st != self.go_from:
                    labels.append(("從 " if self.go_from.byte_length() == 0 else self.go_from + " 到 ") + st)
                    keys.append(st)
        else:
            var ts = dialogue_templates(self.sheet_add) if dlg else sheet_templates(self.sheet_add != 1)
            for t in ts:
                labels.append(("go " + self.go_from + " " + self.go_to + " when " + t) if self.sheet_add == 3 else t)
                keys.append(t)
        # while playing, a machine's page marks the state it is in and, for a moment, the transition it took
        var now_state = String()
        var flash_go = -1  # the index of the `go` line among the machine's transitions
        var go_seen = 0
        if busy and not dlg and mode == SM_EVENT and is_machine(lines[self.sheet_at]) and self.ed.play_sheet_on:
            var mi = self.ed.play_sheet.machine(machine_name(lines[self.sheet_at]))
            if mi >= 0:
                now_state = self.ed.play_sheet.machines[mi].state()
                var ago = self.ed.play_sheet.tick - 1 - self.ed.play_sheet.machines[mi].changed_tick
                if self.ed.play_sheet.machines[mi].changed_tick >= 0 and ago < FLASH_FRAMES:
                    flash_go = self.ed.play_sheet.machines[mi].last_go
        var top = self.ui.begin_scroll(area, self.sheet_scroll, Float32(len(labels)) * row)
        for i in range(len(labels)):
            var r = Rect(c.x, top + Float32(i) * row, c.w, row - 4 * k)
            if mode == SM_EVENT:
                var at = Int(keys[i])
                if now_state.byte_length() > 0 and state_name(lines[at]) == now_state:
                    self.ui.list.fill(Rect(r.x - 4 * k, r.y - 2 * k, r.w + 8 * k, r.h + 4 * k), STATE_NOW_COLOR)
                    self.state_now_row = at
                if lines[at].startswith("go "):
                    if go_seen == flash_go:
                        self.ui.list.fill(Rect(r.x - 4 * k, r.y - 2 * k, r.w + 8 * k, r.h + 4 * k), STATE_FLASH_COLOR)
                        self.state_flash_row = at
                    go_seen += 1
                var id = cmd + " " + String(at)
                var shown = self.text_draft if self.text_draft_key == id else labels[i]
                var bw = 56 * k
                var can_break = not dlg and (lines[at].startswith("event ") or lines[at].startswith("go "))
                if can_break and self._break_on(lines[at]):
                    self.ui.list.fill(Rect(r.x - 4 * k, r.y - 2 * k, 4 * k, r.h + 4 * k), BREAK_COLOR)
                    self.break_rows.append(at)
                var right = (bw + gap if at != self.sheet_at else Float32(0)) + (bw + gap if can_break else Float32(0))
                var field = Rect(r.x, r.y, r.w - right, r.h)
                if can_break:  # 停: a breakpoint on this line, set or cleared while playing too
                    var stop = Rect(r.x + r.w - right, r.y, bw, r.h)
                    self.break_buttons.append(stop)
                    self.sheet_buttons.append(stop)
                    if self.ui.button(stop, "[停]" if self._break_on(lines[at]) else "停"):
                        self._commit_text_draft()
                        self._sheet_ask("sheet_break " + String(at))
                        self._log_click("sheet break " + String(at))
                self.sheet_rows.append(field)
                self.text_rects.append(field)
                var next = self.ui.text_field(field, shown, not busy)
                self.text_row_drawn = True
                if next != shown:
                    self.text_draft = next
                    self.text_draft_key = id
                if self.text_draft_key == id:
                    var elsewhere = self.ui.pressed() and not field.contains(self.ui.mx, self.ui.my)
                    if self.ui.key == KEY_ENTER or elsewhere or not self.ui.wants_text():
                        self._commit_text_draft()
                        self.ui.focus = -1
                if at != self.sheet_at:
                    var x = Rect(r.x + r.w - bw, r.y, bw, r.h)
                    self.sheet_buttons.append(x)
                    if self.ui.button(x, "x", not busy):
                        if not dlg and state_name(lines[at]).byte_length() > 0:
                            self._sheet_ask("sheet_state_delete " + String(at))  # with the transitions from and to it
                        else:
                            self._sheet_ask(cmd + "_delete " + String(at))
                        self._log_click(cmd + " line delete")
                continue
            self.sheet_rows.append(r)
            if self.ui.button(r, labels[i], not busy or keys[i].startswith("var ")):
                self._sheet_tap(keys[i], lines)
        self.ui.end_scroll()
        var by = c.y + c.h - bh
        if mode == SM_LIST:
            var nb = 1 if dlg else 2
            var q = (c.w - Float32(nb - 1) * gap) / Float32(nb)
            for b in range(nb):
                var add = Rect(c.x + Float32(b) * (q + gap), by, q, bh)
                self.sheet_buttons.append(add)
                if self.ui.button(add, "加區段" if dlg else ("加事件" if b == 0 else "加狀態機"), not busy):
                    var line = ("=== " + next_section_name(lines)) if dlg else ("event " + String(next_event_id(lines)))
                    if b == 1:
                        line = "machine " + next_machine_name(lines)
                    self._sheet_ask(cmd + "_insert " + String(len(lines)) + " " + line)
                    self.sheet_at = len(lines)
                    self.sheet_mode = SM_EVENT
                    self.sheet_scroll = ScrollState()
                    self._log_click(cmd + (" add head" if b == 0 else " add machine"))
        elif mode == SM_EVENT:
            var names = List[String]()
            if dlg:
                names.append("加台詞")
                names.append("加選項")
                names.append("加步驟")
                names.append("刪區段")
            elif is_machine(lines[self.sheet_at]):
                names.append("加狀態")
                names.append("加轉換")
                names.append("刪狀態機")
            else:
                names.append("加條件")
                names.append("加動作")
                names.append("刪事件")
            names.append("返回")
            var machine = not dlg and is_machine(lines[self.sheet_at])
            var nb = len(names)
            var q = (c.w - Float32(nb - 1) * gap) / Float32(nb)
            for b in range(nb):
                var r = Rect(c.x + Float32(b) * (q + gap), by, q, bh)
                self.sheet_buttons.append(r)
                if self.ui.button(r, names[b], b == nb - 1 or not busy):
                    self._commit_text_draft()
                    if machine and b == 0:
                        var st = next_state_name(lines, self.sheet_at)
                        self._sheet_ask(cmd + "_insert " + String(state_insert_at(lines, self.sheet_at)) + " state " + st)
                    elif machine and b == 1:
                        self.go_from = String()
                        self.go_to = String()
                        self.sheet_mode = SM_PICK
                        self.sheet_scroll = ScrollState()
                    elif b < nb - 2:
                        self.sheet_add = b
                        self.sheet_mode = SM_ADD
                        self.sheet_scroll = ScrollState()
                    elif b == nb - 2:
                        self._sheet_ask(cmd + "_delete " + String(self.sheet_at) + " " + String(span))
                        self.sheet_mode = SM_LIST
                        self.sheet_scroll = ScrollState()
                    else:
                        self.sheet_mode = SM_LIST
                        self.sheet_scroll = ScrollState()
                    self._log_click(cmd + " " + names[b])
        else:
            var back = Rect(c.x, by, c.w, bh)
            self.sheet_buttons.append(back)
            if self.ui.button(back, "返回"):
                self.sheet_mode = SM_EVENT
                self.go_from = String()
                self.go_to = String()
                self.sheet_scroll = ScrollState()
                self._log_click(cmd + " back")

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
            out += "停在 " + (lines[self.ed.break_line] if self.ed.break_line < len(lines) else String(self.ed.break_line)) + " 幀 " + String(self.ed.break_frame)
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
        if key.startswith("var "):
            self._sheet_ask("sheet_watch " + String(key[byte=4:]))
            self._log_click("sheet watch " + String(key[byte=4:]))
            return
        if self.sheet_mode == SM_LIST:
            self.sheet_at = Int(key)
            self.sheet_mode = SM_EVENT
            self.sheet_scroll = ScrollState()
            self._log_click(cmd + " open " + key)
        elif self.sheet_mode == SM_PICK:
            if self.go_from.byte_length() == 0:
                self.go_from = key.copy()
            else:
                self.go_to = key.copy()
                self.sheet_add = 3
                self.sheet_mode = SM_ADD
            self.sheet_scroll = ScrollState()
            self._log_click(cmd + " pick " + key)
        elif self.sheet_mode == SM_ADD:
            var at = self.sheet_at + self._doc_span(lines, self.sheet_at)
            var text = key.copy()
            if self.sheet_doc == DOC_SHEET and self.sheet_add == 3:
                text = "go " + self.go_from + " " + self.go_to + " when " + key
            elif self.sheet_doc == DOC_SHEET:
                text = ("when " if self.sheet_add == 0 else "do ") + key
            self._sheet_ask(cmd + "_insert " + String(at) + " " + text)
            self.sheet_mode = SM_EVENT
            self.sheet_scroll = ScrollState()
            self._log_click(cmd + " add " + key)

    def _curve(mut self, lay: A2Layout) raises:
        """曲線: the control points as a top-down plot (x right, z down) with the spline through them. A finger on a point
        drags it (one undo step per drag); every move also has buttons: 前一點 / 後一點 choose, 軸 and 步 choose the axis
        and size, - and + nudge, 加點 puts a point after the chosen one, 刪除 removes it. Geometry: editor/curve_view.mojo."""
        var k = lay.k
        var t0 = lay.tabs[0]
        var last = lay.tabs[TAB_COUNT - 1]
        self.ui.label(Rect(min(t0.x, last.x), t0.y, abs(last.x - t0.x) + last.w, t0.h), "曲線")
        if self.ui.button(lay.close, "關"):
            self.page = PG_TABS
            self.panel_open = False
            self.curve_drag = -1
            self._log_click("close")
            return
        var pg = page_layout(lay.content, k)
        var n = len(self.ed.curve)
        if self.curve_sel >= n:
            self.curve_sel = n - 1
        if n > 0 and self.curve_sel < 0:
            self.curve_sel = 0
        var sel = self.curve_sel
        var busy = self.ed.playing
        var head = String(n) + " 點" if sel < 0 else "點 " + String(sel + 1) + "/" + String(n)
        if sel >= 0:
            var p = self.ed.curve[sel]
            head += "  x " + _fixed(Float64(p[0])) + " y " + _fixed(Float64(p[1])) + " z " + _fixed(Float64(p[2]))
        if busy:
            head = "試玩中不能改曲線"
        self.ui.label(pg.label, head)
        if pg.fits:
            var plot = pg.plot
            self.ui.list.fill(plot, Color(0.09, 0.10, 0.13, 1.0))
            self.ui.list.stroke(plot, self.ui.theme.border, 1)
            if self.curve_drag < 0:
                self.curve_view = fit_view(self.ed.curve, plot)
            if n >= 2:
                var line = sample_curve(self.ed.curve, 48)
                for q in line:
                    var s = to_plot(self.curve_view, plot, q)
                    self.ui.list.fill(Rect(s[0] - 1.5 * k, s[1] - 1.5 * k, 3 * k, 3 * k), Color(0.55, 0.75, 1.0, 1.0))
            for i in range(n):
                var s = to_plot(self.curve_view, plot, self.ed.curve[i])
                var h = POINT_DP * k / 2
                var on = i == sel
                self.ui.list.fill(Rect(s[0] - h, s[1] - h, 2 * h, 2 * h), self.ui.theme.accent if on else Color(0.30, 0.34, 0.44, 1.0))
                self.curve_dots.append(Rect(s[0] - h, s[1] - h, 2 * h, 2 * h))
                self.ui.label(Rect(s[0] - h, s[1] - h, 2 * h, 2 * h), String(i + 1))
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
        var rects = List[Rect]()
        if n > 1 and self.ui.button(pg.prev, "前一點"):
            self.curve_sel = (sel + n - 1) % n
            self._log_click("curve prev")
        if n > 1 and self.ui.button(pg.next, "後一點"):
            self.curve_sel = (sel + 1) % n
            self._log_click("curve next")
        if n < 2:  # draw the two disabled so the page keeps its shape
            _ = self.ui.button(pg.prev, "前一點", False)
            _ = self.ui.button(pg.next, "後一點", False)
        if self.ui.button(pg.add, "加點", not busy):
            var np = new_point(self.ed.curve, sel)
            self.ed.request("curve_add " + String(Float64(np[1][0])) + " " + String(Float64(np[1][1])) + " " + String(Float64(np[1][2])) + " " + String(np[0]))
            self.curve_sel = np[0]
            self._log_click("curve add")
        if self.ui.button(pg.remove, "刪除", not busy and sel >= 0):
            self.ed.request("curve_delete " + String(sel))
            self.curve_sel = min(sel, n - 2)
            self._log_click("curve delete")
        if self.ui.button(pg.axis, "軸 " + axis_name(self.curve_axis)):
            self.curve_axis = (self.curve_axis + 1) % 3
            self._log_click("curve axis")
        var can = not busy and sel >= 0
        var d = step_metres(self.curve_step)
        if self.ui.button(pg.minus, "-", can):
            var q = nudged(self.ed.curve[sel], self.curve_axis, -d)
            self.ed.request("curve_move " + String(sel) + " " + String(Float64(q[0])) + " " + String(Float64(q[1])) + " " + String(Float64(q[2])))
            self._log_click("curve minus")
        if self.ui.button(pg.plus, "+", can):
            var q = nudged(self.ed.curve[sel], self.curve_axis, d)
            self.ed.request("curve_move " + String(sel) + " " + String(Float64(q[0])) + " " + String(Float64(q[1])) + " " + String(Float64(q[2])))
            self._log_click("curve plus")
        if self.ui.button(pg.step, "步 " + _fixed(Float64(d))):
            self.curve_step = (self.curve_step + 1) % STEP_COUNT
            self._log_click("curve step")
        rects.append(pg.prev)
        rects.append(pg.next)
        rects.append(pg.add)
        rects.append(pg.remove)
        rects.append(pg.axis)
        rects.append(pg.minus)
        rects.append(pg.plus)
        rects.append(pg.step)
        rects.append(pg.plot)
        self.curve_rects = rects^

    def _help(mut self, lay: A2Layout) raises:
        """說明: what a finger does, what a key does, and which devices run the editor. Text only."""
        var k = lay.k
        var t0 = lay.tabs[0]
        var last = lay.tabs[TAB_COUNT - 1]
        self.ui.label(Rect(min(t0.x, last.x), t0.y, abs(last.x - t0.x) + last.w, t0.h), "說明")
        if self.ui.button(lay.close, "關"):
            self.page = PG_TABS
            self.panel_open = False
            self._log_click("close")
            return
        var c = lay.content
        var line = 22 * k
        var y = c.y
        var rows = List[String]()
        rows.append("手指：單指點選或拖曳；雙指轉視角、縮放、平移；")
        rows.append("長按物體或空處開選單。")
        rows.append("鍵盤（電腦）：")
        for sc in shortcut_table():
            rows.append(sc.keys + "　" + sc.what)
        rows.append("裝置：要 WebGPU 與 wasm memory64。")
        rows.append("iPhone、iPad 的 Safari 沒有 memory64；")
        rows.append("Samsung Exynos 機型的 Chrome 沒有 WebGPU。")
        rows.append("這些請用電腦；草稿用 更多 > 草稿… 存成檔搬過去。")
        for t in rows:
            if y + line > c.y + c.h:
                break
            self.ui.label(Rect(c.x, y, c.w, line), t)
            y += line

    def _merge(mut self, lay: A2Layout) raises:
        """合併: one row per conflict, a tap swaps whose rows win; 套用 puts the merge in."""
        var k = lay.k
        var t0 = lay.tabs[0]
        var last = lay.tabs[TAB_COUNT - 1]
        self.ui.label(Rect(min(t0.x, last.x), t0.y, abs(last.x - t0.x) + last.w, t0.h), "合併 " + self.merge_name + "：" + String(len(self.merge.conflicts)) + " 個衝突")
        if self.ui.button(lay.close, "關"):
            self.page = PG_TABS
            self.panel_open = False
            self.merge = Merged()
            self.merge_take = List[Bool]()
            self._log_click("close")
            return
        var c = lay.content
        var row = ROW_DP * k
        self.ui.label(Rect(c.x, c.y, c.w, row * 0.6), "點一列換邊：我的＝這裡的列，對方的＝草稿的列")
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
            if self.ui.button(rr, cf.label + " · " + String(len(cf.paths)) + " 列 · 用" + side):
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
        if self.ui.button(apply_r, "套用"):
            self._log_click("merge_apply")
            self.apply_merge()
            return
        if self.ui.button(ours_r, "全用我的"):
            for j in range(n):
                self.merge_take[j] = False
            self._log_click("merge_all_ours")
        if self.ui.button(theirs_r, "全用對方的"):
            for j in range(n):
                self.merge_take[j] = True
            self._log_click("merge_all_theirs")
        if self.ui.button(next_r, "下一頁 " + String(self.merge_top // max(room, 1) + 1) + "/" + String((n + room - 1) // max(room, 1)), n > room):
            self.merge_top = self.merge_top + room if self.merge_top + room < n else 0
            self._log_click("merge_next")

    def _hit_list(mut self, k: Float32) raises:
        var r = self.popup
        self.ui.list.fill(r, PANEL_COLOR)
        self.ui.list.stroke(r, self.ui.theme.border, 1)
        var row = ROW_DP * k
        var n = min(len(self.popup_hits), Int((r.h - 16 * k) / row))
        for i in range(n):
            var hit = self.popup_hits[i]
            var rec = body_record(self.ed.world, hit.handle)
            var rr = Rect(r.x + 8 * k, r.y + 8 * k + Float32(i) * row, r.w - 16 * k, row - 2 * k)
            if self.ui.button(rr, body_name(rec.kind, hit.handle) + " · " + _fixed(Float64(hit.t)) + " m"):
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
            var color = SELECTED_COLOR if hb in picked else (STATIC_COLOR if rec.is_static else BODY_COLOR)
            var kind = 1 if rec.kind == BODY_SPHERE else 0
            var size = rec.size
            if rec.kind == BODY_CAPSULE:  # drawn as its bounding box until the renderer has capsules
                size = Vec3(rec.size[0], rec.size[1] + rec.size[0], rec.size[0], 0.0)
            var m = self.ed.materials.of_body(hb)
            if m < 0:
                out.append(DrawItem(kind, rec.pos, Float64(rec.rot.x), Float64(rec.rot.y), Float64(rec.rot.z), Float64(rec.rot.w), size, color))
                continue
            ref d = self.ed.materials.defs[m]  # step 6b: its draw material; a selected body keeps it, tinted
            var mc = Vec3(Real(d.r), Real(d.g), Real(d.b), 0.0)
            if hb in picked:
                mc = mc * 0.5 + SELECTED_COLOR * 0.5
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
        out += String(',"clipboard":') + String(self.clipboard) + String(',"pop":') + String(self.pop)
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
        out += String(',"asset_buttons":') + _rects(self.asset_buttons) + String(',"graph_rows":') + _rects(self.graph_rows) + String(',"graph_buttons":') + _rects(self.graph_buttons) + String(',"sheet_rows":') + _rects(self.sheet_rows) + String(',"sheet_buttons":') + _rects(self.sheet_buttons) + String(',"check_rows":') + _rects(self.check_rows) + String(',"check_buttons":') + _rects(self.check_buttons) + String(',"table_rows":') + _rects(self.table_rows) + String(',"table_buttons":') + _rects(self.table_buttons) + String(',"text":') + _rects(self.text_rects) + String(',"curve":') + _rects(self.curve_rects) + String(',"curve_dots":') + _rects(self.curve_dots) + String(',"material":') + _rects(self.mat_rects) + String(',"merge":') + _rects(self.merge_rects) + String('}')
        out += String(',"clicks":[')
        for i in range(len(self.clicks)):
            out += ("," if i > 0 else "") + _json(self.clicks[i])
        return out + "]}"
