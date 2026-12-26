"""What the page gets to draw 顯示與鎖定, 問題, 合併 and 說明 (editor/web/side.mjs). A press names the kind of body, the problem or
the conflict it is for, never its place in the list, so a tap on one that went away since does nothing."""
from editor.checks import SceneIssue, Severity
from editor.draft import Merged
from editor.json_out import json_text
from editor.lists import RowWindow
from editor.shortcuts import shortcut_table
from embed.world import EmbedWorld
from embed.scene_io import BODY_CAPSULE, BODY_SPHERE, body_record

comptime FILTER_COUNT = 5  # static, dynamic, box, sphere, capsule: a body is in one of the first two and in one of the others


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


def filter_id(i: Int) -> String:
    var ids = ["static", "dynamic", "box", "sphere", "capsule"]
    return ids[i]


def filter_label(i: Int) -> String:
    var labels = ["靜態", "動態", "方塊", "球", "膠囊"]
    return labels[i]


def vis_label(v: Visibility) -> String:
    match v:
        case .pick:
            return "可選"
        case .lock:
            return "鎖住"
        case .hide:
            return "隱藏"


def filter_json(world: EmbedWorld, filter: List[Visibility]) raises -> String:
    """A row for each kind of body: its id and name, how many there are, and whether they are locked or hidden."""
    var count = List[Int](length=FILTER_COUNT, fill=0)
    for h in world.bodies():
        var rec = body_record(world, h)
        count[0 if rec.is_static else 1] += 1
        count[3 if rec.kind == BODY_SPHERE else (4 if rec.kind == BODY_CAPSULE else 2)] += 1
    var out = String("[")
    for i in range(FILTER_COUNT):
        out += ("," if i > 0 else "") + String('["') + filter_id(i) + String('",') + json_text(filter_label(i)) + "," + String(count[i])
        out += "," + String(filter[i].code()) + "]"
    return out + "]"


def problems_json(issues: List[SceneIssue], window: RowWindow, opens: Int, made: Int) -> String:
    """The rows near those in view: what is wrong, 1 for an error, and what the row's button does ("": it has none). `made`:
    which look at the scene they are from; with a line of the event sheet gone, the next one may have its words."""
    var start = window.start(len(issues))
    var out = "{" + window.json(len(issues)) + ',"start":' + String(opens) + ',"made":' + String(made) + ',"rows":['
    for i in range(start, min(start + window.rows, len(issues))):
        ref s = issues[i]
        out += ("," if i > start else "") + String("[") + json_text(s.text) + "," + String(1 if s.severity == Severity.error else 0)
        out += "," + json_text(s.fix_label if s.fix.byte_length() > 0 else String()) + "]"
    return out + "]}"


def conflicts_json(merged: Merged, take: List[Bool], window: RowWindow, opens: Int) -> String:
    """The rows near those in view: what both changed, and 1 when the draft's is taken."""
    var n = len(merged.conflicts)
    var start = window.start(n)
    var out = "{" + window.json(n) + ',"start":' + String(opens) + ',"rows":['
    for i in range(start, min(start + window.rows, n)):
        out += ("," if i > start else "") + String("[") + json_text(merged.conflicts[i].label) + "," + String(1 if take[i] else 0) + "]"
    return out + "]}"


def help_json() -> String:
    """What a finger does, what a key does, and which devices run the editor: a name and lines of one or two texts each."""
    var fingers = ["點一下", "選取", "單指拖曳", "旋轉視角", "雙指捏合", "縮放", "雙指拖曳", "平移", "長按", "選單"]  # as `EditorMode.gesture` does
    var out = String('[["觸控",[')
    for i in range(0, len(fingers), 2):
        out += ("," if i > 0 else "") + String("[") + json_text(fingers[i]) + "," + json_text(fingers[i + 1]) + "]"
    out += String(']],["鍵盤",[')
    var first = True
    for key in shortcut_table():
        out += ("" if first else ",") + String("[") + json_text(key.keys) + "," + json_text(key.what) + "]"
        first = False
    return out + String(']],["裝置",[["需要 WebGPU 和 wasm memory64"],["iPhone、iPad：Safari 沒有 memory64"],["Samsung Exynos：Chrome 沒有 WebGPU"]]]]')
