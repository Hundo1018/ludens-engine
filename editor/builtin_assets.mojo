"""The asset commands (ludens-engine #12, editor step 6a): import a source into the open scene, change its import
settings (what `ludens bake` re-imports), remove it. Each is one undo step; the importers and the artifact bytes are the
ones `ludens import` uses (editor/shelf.mojo).

    asset_import <path> <sha256>            the source at <path> with these bytes; adds the row asset.<name> = <path>
    asset_settings <path> [<key>=<value>...] its import settings (none: the importer's defaults)
    asset_remove <path>                     the source and every asset row that names it

The bytes are not in the line: the editor keeps them by SHA-256 (the page's file picker puts them there), and
`ludens-core script` / `cmd` / a session read `<scene directory>/<path>` first and check the SHA-256
(editor/asset_disk.mojo; this module reads no file, so the editor module links no file system)."""
from editor.ext import Command
from editor.state import Editor


struct AssetImport(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "asset_import"

    @staticmethod
    def source() -> String:
        return "editor.builtin_assets"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """See `Editor.asset_import` (editor/state.mojo)."""
        ed.asset_import(args)


struct AssetSettings(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "asset_settings"

    @staticmethod
    def source() -> String:
        return "editor.builtin_assets"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """See `Editor.asset_settings` (editor/state.mojo)."""
        ed.asset_settings(args)


struct AssetRemove(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "asset_remove"

    @staticmethod
    def source() -> String:
        return "editor.builtin_assets"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """See `Editor.asset_remove` (editor/state.mojo)."""
        ed.asset_remove(args)
