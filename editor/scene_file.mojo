"""A scene as the text `ludens` reads and writes: the world's rows (`embed.scene_io`), then the editor's own rows (event
sheet, assets, materials, tile map, curve, node graph; editor/scene_text.mojo). `ludens-core` writes it to a file (editor/core_main.mojo
`save`); the editor GUI hands it to the shell as a download (Save in the toolbar, #10)."""
from editor.graph import graph_to_text
from editor.scene_text import GRAPH_PREFIX, curve_to_rows, lines_to_rows, scene_asset_rows, scene_rows_to_text, sheet_to_rows
from editor.state import Editor
from embed.scene_io import export_scene, scene_to_fields


def scene_text_of(ed: Editor) raises -> String:
    var rows = scene_to_fields(export_scene(ed.world))
    for r in sheet_to_rows(ed.sheet_text):  # the scene's event sheet goes back out as authored
        rows.append(r.copy())
    for r in scene_asset_rows(ed.asset_text):  # and the assets it names
        rows.append(r.copy())
    for r in ed.materials.rows(ed.world.bodies()):
        rows.append(r.copy())
    for r in ed.tiles.rows_out():
        rows.append(r.copy())
    for r in curve_to_rows(ed.curve):
        rows.append(r.copy())
    if len(ed.graph.nodes) > 0 or ed.graph.type_name.byte_length() > 0:
        for r in lines_to_rows(graph_to_text(ed.graph), GRAPH_PREFIX):
            rows.append(r.copy())
    return scene_rows_to_text(rows)
