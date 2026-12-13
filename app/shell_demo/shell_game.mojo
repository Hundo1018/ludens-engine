"""The game the shell runs in the default build (`build/app.wasm`): the demo game. app/main.mojo names `ShellGame`;
scripts/build_wasm.sh puts this directory on the import path unless `LUDENS_SHELL_GAME` names another (the editor's is
editor/shell)."""
from game.demo_mode import DemoMode

comptime ShellGame = DemoMode
