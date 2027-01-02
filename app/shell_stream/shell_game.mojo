"""The shell around the streaming example (app/shell_stream/stream_mode.mojo): the default passes.
`LUDENS_SHELL_GAME=app/shell_stream bash scripts/build_wasm.sh build/stream.wasm`; scripts/stream_scene.py runs it."""
from app.post import NoPost
from app.render3d import DefaultPasses
from app.render_pass import NoAux
from app.shell_stream.stream_mode import StreamMode

comptime ShellGame = StreamMode
comptime ShellPasses = DefaultPasses
comptime ShellPost = NoPost
comptime ShellAux = NoAux
