"""Editor command layer (ludens-engine #6, E1; registration #18).

Every editing operation is a command: a name plus text arguments. Text is the one canonical form. The CLI
passes argv as it is and the GUI formats its typed values to text, so both reach the same parser and the same
code, and a GUI action can be replayed from a script.

A command that changes the world runs inside an undo transaction (engine 17.43), so it can be undone and redone.

Commands are registered through `editor.ext`; `Standard` is the registry of this repository's built-ins. A build that
links plugins declares its own `Registry[...]` listing them after the built-ins."""
from editor.builtin import MoveBody, Play, Tick, Stop, Seek, Select, Deselect, RotateBody, AddBox, AddSphere, DeleteBody, ResizeBody
from editor.builtin_curve import CurveAdd, CurveMove, CurveDelete
from editor.builtin_anim_graph import AnimationGraph
from editor.builtin_material import MaterialNew, MaterialSet, MaterialDelete, BodyMaterial
from editor.builtin_tiles import TilesNew, TilePaint, TileErase, TileFill, TerrainPaint, TileShape
from editor.builtin_tile_panels import TileCanvas, TileTools
from editor.builtin_graph import GraphAdd, GraphSet, GraphConnect, GraphDisconnect, GraphRemove, GraphTypeCmd
from editor.builtin_panels import Toolbar, SceneTree, Inspector, LogPanel, Timeline, Viewport
from editor.ext import GraphTypeRegistry, PanelRegistry, Registry
from editor.state import Editor

comptime Standard = Registry[
    MoveBody, Play, Tick, Stop, Seek, Select, Deselect, RotateBody, AddBox, AddSphere, DeleteBody, ResizeBody,
    CurveAdd, CurveMove, CurveDelete,
    GraphAdd, GraphSet, GraphConnect, GraphDisconnect, GraphRemove, GraphTypeCmd,
    MaterialNew, MaterialSet, MaterialDelete, BodyMaterial,
    TilesNew, TilePaint, TileErase, TileFill, TerrainPaint, TileShape,
]
"""Every built-in command (editor/builtin*.mojo), the set `ludens cmd` / `script` / `gui-move` dispatch into."""

comptime StandardGraphs = GraphTypeRegistry[AnimationGraph]
"""Every built-in graph type, the set `ludens check` validates a scene's graph against."""

comptime StandardPanels = PanelRegistry[Toolbar, SceneTree, Inspector, LogPanel, Timeline, Viewport, TileCanvas, TileTools]
"""Every built-in panel of the editor GUI (#10), the set editor/gui.mojo lays out and draws."""
