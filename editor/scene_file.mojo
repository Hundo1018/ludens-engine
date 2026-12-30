"""A scene as the text `ludens` reads and writes: the world's rows (`embed.scene_io`), then the editor's own rows (event
sheet, assets, curve, node graph; editor/scene_text.mojo). `ludens-core` writes it to a file (editor/core_main.mojo
`save`); the editor module hands it to the shell as a download (the `save` line, editor/journal.mojo, #10)."""
from editor.graph import graph_to_text
from editor.scene_text import DIALOGUE_PREFIX, GRAPH_PREFIX, curve_to_rows, lines_to_rows, scene_asset_rows, scene_rows_to_text, sheet_to_rows
from editor.state import Editor
from editor.tables import tables_to_rows
from embed.scene_io import export_scene, scene_to_fields
from embed.world import fnv1a


def scene_text_of(ed: Editor) raises -> String:
    var rows = scene_to_fields(export_scene(ed.world))
    for r in sheet_to_rows(ed.sheet_text):  # the scene's event sheet goes back out as authored
        rows.append(r.copy())
    for r in lines_to_rows(ed.dialogue_text, DIALOGUE_PREFIX):  # the dialogue (step 10c-2)
        rows.append(r.copy())
    for r in scene_asset_rows(ed.asset_text):  # and the assets it names
        rows.append(r.copy())
    for r in ed.names.rows(ed.world.bodies()):  # names and groups
        rows.append(r.copy())
    for r in ed.materials.rows(ed.world.bodies()):  # draw materials (step 6b)
        rows.append(r.copy())
    # the data tables and their edited cells (step 14a); while playing, as they were before it: `keep_tuned` keeps a change
    for r in tables_to_rows(ed.play_tables if ed.playing and not ed.replaying else ed.tables):
        rows.append(r.copy())
    for r in curve_to_rows(ed.curve):
        rows.append(r.copy())
    if len(ed.graph.nodes) > 0 or ed.graph.type_name.byte_length() > 0:
        for r in lines_to_rows(graph_to_text(ed.graph), GRAPH_PREFIX):
            rows.append(r.copy())
    return scene_rows_to_text(rows)


def scene_hash(ed: Editor) raises -> UInt64:
    """FNV-1a of `scene_text_of`: the authored scene. Undo compares with this, not with the world hash: undoing an add
    frees the body's slot but keeps its generation (so the handle is not reused), which `EmbedWorld.save` and so the
    world hash carry, while the scene text, every body, joint and editor row, is back as it was."""
    var t = scene_text_of(ed)
    var b = List[UInt8](capacity=t.byte_length())
    for c in t.as_bytes():
        b.append(c)
    return fnv1a(b)
