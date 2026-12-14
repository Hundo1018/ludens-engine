"""The game the shell runs in the editor build (`build/editor.wasm`, scripts/build_wasm.sh `LUDENS_SHELL_GAME=editor/shell`):
the editor module (editor/editor_mode.mojo). app/main.mojo names `ShellGame`; the build's `-I` decides which file it is."""
from editor.editor_mode import EditorMode

comptime ShellGame = EditorMode
