"""Put a scene's text into a running editor (ludens-engine #10, editor step 7): the autosave coming back, a draft merged in.

`apply_scene_text(ed, text)` is what `ludens` `load` does for a file (editor/core_main.mojo), for an editor that is already
running: the world, the event sheet's and the assets' rows, the draw materials, the curve and the node graph all come from
`text`. The undo history is cleared (it names bodies of the old scene) and the selection keeps the handles that are alive.
`merge_scene_text(ed, text)` does it as one undo step instead (`Editor.scene_commit`, #487): undo brings the scene before it
back with its history.

Both parse everything first; a text with a bad row (or an editor that is playing or inside a transaction) is refused with
the reason and `ed` is as it was."""
from editor.graph import graph_from_text
from editor.materials import materials_from_text
from editor.names import names_from_text
from editor.reload import reload_scene, world_at_tick
from editor.scene_text import DIALOGUE_PREFIX, GRAPH_PREFIX, curve_from_text, numbered_rows, rows_to_lines, scene_asset_text, scene_sheet_from_text
from editor.state import Editor, SceneState
from editor.tables import tables_from_text


def scene_state(text: String, tick: Int) raises -> SceneState:
    """The scene in `text`, its world run to `tick`, with no history."""
    var out = SceneState(world_at_tick(text, tick))
    out.names = names_from_text(text, out.world.bodies())
    out.materials = materials_from_text(text, out.world.bodies())
    out.curve = curve_from_text(text)
    var graph_rows = numbered_rows(text, GRAPH_PREFIX)
    if len(graph_rows) > 0:
        try:
            out.graph = graph_from_text(rows_to_lines(graph_rows))
        except e:
            raise Error("graph rows: " + String(e))
    out.sheet_text = scene_sheet_from_text(text)
    out.dialogue_text = rows_to_lines(numbered_rows(text, DIALOGUE_PREFIX))
    out.asset_text = scene_asset_text(text)
    out.tables = tables_from_text(text)  # the bytes stay in the shelf if they were loaded; a table without them is listed as such
    return out^


def apply_scene_text(mut ed: Editor, text: String) raises:
    var s = scene_state(text, 0)
    reload_scene(ed, text)  # refuses while playing or inside a transaction, before anything changes
    swap(ed.sheet_text, s.sheet_text)
    swap(ed.dialogue_text, s.dialogue_text)
    swap(ed.asset_text, s.asset_text)
    swap(ed.tables, s.tables)
    ed.names_put(s.names.copy())
    swap(ed.materials, s.materials)
    swap(ed.curve, s.curve)
    swap(ed.graph, s.graph)


def merge_scene_text(mut ed: Editor, text: String) raises:
    """The base and the lineage stay as they are: the caller moves them, and undo puts the old ones back."""
    var s = scene_state(text, ed.world.tick)
    s.base_text = ed.base_text.copy()
    s.lineage = ed.lineage.copy()
    ed.scene_commit(s^)
