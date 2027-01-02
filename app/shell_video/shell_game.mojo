"""The shell around the video example (app/shell_video/video_mode.mojo): the default passes.
`LUDENS_SHELL_GAME=app/shell_video bash scripts/build_wasm.sh build/video.wasm`; scripts/video_scene.py runs it."""
from app.post import NoPost
from app.render3d import DefaultPasses
from app.render_pass import NoAux
from app.shell_video.video_mode import VideoMode

comptime ShellGame = VideoMode
comptime ShellPasses = DefaultPasses
comptime ShellPost = NoPost
comptime ShellAux = NoAux
