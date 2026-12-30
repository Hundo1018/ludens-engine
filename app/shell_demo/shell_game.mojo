"""The game the shell runs in the default build (`build/app.wasm`): the demo game. app/main.mojo names `ShellGame`;
scripts/build_wasm.sh puts this directory on the import path unless `LUDENS_SHELL_GAME` names another (the editor's is
editor/shell)."""
from game.demo_mode import DemoMode
from app.post import NoPost
from app.render3d import DefaultPasses
from app.render_pass import NoAux

comptime ShellGame = DemoMode
comptime ShellPasses = DefaultPasses
comptime ShellPost = NoPost
comptime ShellAux = NoAux
