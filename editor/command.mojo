"""Editor command layer (ludens-engine #6, E1; registration #18).

Every editing operation is a command: a name plus text arguments. Text is the one canonical form. The CLI
passes argv as it is and the GUI formats its typed values to text, so both reach the same parser and the same
code, and a GUI action can be replayed from a script.

A command that changes the world runs inside an undo transaction (engine 17.43), so it can be undone and redone.

Commands are registered through `editor.ext`; `Standard` is the registry of this repository's built-ins. A build that
links plugins declares its own `Registry[...]` listing them after the built-ins."""
from editor.builtin import MoveBody, Play, Tick, Stop, Seek, Select, Deselect, SelectMany, RotateBody, AddBox, AddSphere, AddCapsule, DuplicateBody, DeleteBody, ResizeBody, SetBody, NudgeBody, KeepTuned, MoveSelection, TurnSelection, ScaleSelection, PullSide
from editor.builtin_assets import AssetImport, AssetRemove, AssetSettings
from editor.builtin_material import BodyMaterial, MaterialDelete, MaterialNew, MaterialSet
from editor.builtin_names import GroupSelection, NameSelection, SelectGroup, Ungroup
from editor.builtin_curve import CurveAdd, CurveMove, CurveDelete
from editor.builtin_anim_graph import AnimationGraph
from editor.builtin_graph import GraphAdd, GraphSet, GraphConnect, GraphDisconnect, GraphRemove, GraphTypeCmd, GraphWire
from editor.builtin_dialogue import DialogueDelete, DialogueInsert, DialogueReplace, DialogueSectionDelete, DialogueSectionRename
from editor.builtin_sheet import SheetBreak, SheetDelete, SheetInsert, SheetMachineRename, SheetReplace, SheetStateDelete, SheetStateRename, SheetWatch
from editor.builtin_table import TableAdd, TableClose, TableOpen, TableRemove, TableSet
from editor.ext import GraphTypeRegistry, Registry
from editor.state import Editor

comptime Standard = Registry[
    MoveBody, Play, Tick, Stop, Seek, Select, Deselect, SelectMany, RotateBody, AddBox, AddSphere, AddCapsule, DuplicateBody,
    DeleteBody, ResizeBody, SetBody, NudgeBody, KeepTuned, MoveSelection, TurnSelection, ScaleSelection, PullSide,
    CurveAdd, CurveMove, CurveDelete,
    GraphAdd, GraphSet, GraphConnect, GraphWire, GraphDisconnect, GraphRemove, GraphTypeCmd, SheetInsert, SheetReplace, SheetDelete, SheetMachineRename, SheetStateRename, SheetStateDelete, SheetBreak, SheetWatch,
    DialogueInsert, DialogueReplace, DialogueDelete, DialogueSectionRename, DialogueSectionDelete,
    AssetImport, AssetSettings, AssetRemove,
    MaterialNew, MaterialSet, MaterialDelete, BodyMaterial,
    TableOpen, TableSet, TableAdd, TableRemove, TableClose,
    NameSelection, GroupSelection, SelectGroup, Ungroup,
]
"""Every built-in command (editor/builtin*.mojo), the set `ludens cmd` / `script` / `gui-move` dispatch into."""

comptime StandardGraphs = GraphTypeRegistry[AnimationGraph]
"""Every built-in graph type, the set `ludens check` validates a scene's graph against."""
