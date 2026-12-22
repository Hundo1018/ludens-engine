"""Put a scene's text into a running editor (ludens-engine #10, editor step 7): the autosave coming back, a draft merged in.

`apply_scene_text(ed, text)` is what `ludens` `load` does for a file (editor/core_main.mojo), for an editor that is already
running: the world, the event sheet's and the assets' rows, the draw materials, the curve and the node graph all come from
`text`. Everything is parsed first; a text with a bad row (or an editor that is playing or inside a transaction) is
refused with the reason and `ed` is as it was. The undo history is cleared (it names bodies of the old scene) and the
selection keeps the handles that are alive."""
from editor.graph import Graph, graph_from_text
from editor.materials import materials_from_text
from editor.reload import reload_scene, world_from_text
from editor.scene_text import DIALOGUE_PREFIX, GRAPH_PREFIX, curve_from_text, numbered_rows, rows_to_lines, scene_asset_text, scene_sheet_from_text
from editor.state import Editor
from editor.tables import tables_from_text


def apply_scene_text(mut ed: Editor, text: String) raises:
    var w = world_from_text(text)
    var materials = materials_from_text(text, w.bodies())
    var curve = curve_from_text(text)
    var graph = Graph(String("graph"))
    var graph_rows = numbered_rows(text, GRAPH_PREFIX)
    if len(graph_rows) > 0:
        try:
            graph = graph_from_text(rows_to_lines(graph_rows))
        except e:
            raise Error("graph rows: " + String(e))
    var sheet = scene_sheet_from_text(text)
    var dialogue = rows_to_lines(numbered_rows(text, DIALOGUE_PREFIX))
    var assets = scene_asset_text(text)
    var tables = tables_from_text(text)
    reload_scene(ed, text)  # refuses while playing or inside a transaction, before anything changes
    ed.sheet_text = sheet^
    ed.dialogue_text = dialogue^
    ed.asset_text = assets^
    ed.tables = tables^  # the bytes stay in the shelf if they were loaded; a table without them is listed as such
    ed.materials = materials^
    ed.curve = curve^
    ed.graph = graph^
