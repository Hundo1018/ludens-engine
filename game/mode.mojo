"""The seam between a game and the host that runs it: what a game must provide each frame, as a compile-time trait.

A host (`app/`) is generic over a `GameMode` (`app/main.mojo` `AppOf[M, P]`), so the call to the game is resolved when the
program is built and nothing is looked up at run time. A game conforms by wrapping its state in a struct that implements
these methods; see `game/demo_mode.mojo`. The game's own rules never import this file."""
from game.asset_files import AssetRequest, AssetResult
from game.console import CommandSpec, ConsoleLine
from game.cue import SoundCue
from game.files import FileRequest, FileResult
from game.text import TextWant
from game.game_input import GameInput
from game.intent import Intent
from game.services import ServiceRequest, ServiceResult, ServiceStatus
from game.draw_item import DrawItem
from game.lines import DebugWhat, LineList
from game.lmesh import LMesh
from game.look import Look
from game.scene2d import Scene2D
from game.sound_out import SoundOut
from game.video_out import VideoOut
from game.sprite_atlas import SpriteAtlas
from game.telemetry_out import TelemetryOut
from procedural.camera_math import CameraPose
from ui.draw import DrawList
from ui.scale import UiEnv
from ui.sdf_font import FontMetrics


@fieldwise_init
struct FrameCounters(Copyable, ImplicitlyCopyable, Movable):
    """What a game reports about the work of its latest step, for the frame counters (app/frame_stats.mojo, docs/frame-budgets.md)."""
    var particles: Int  # live particles
    var bodies: Int  # physics bodies in the world
    var ai_agents: Int  # AI agents updated in the step

    def __init__(out self):
        self.particles = 0
        self.bodies = 0
        self.ai_agents = 0


trait GameMode(Movable, Deinitable):
    @staticmethod
    def create() raises -> Self:
        """The game at its start; the host calls this when the game is first selected."""
        ...

    def on_suspend(mut self, reason: Int) -> Bool:
        """The page or app is going to the background (`reason` 1: hidden, 2: being unloaded or put in the back-forward cache;
        app/main.mojo `app_suspend`) and may not come back. Return True to have the host write `save_state` to the autosave slot
        now (only when `save_version` > 0). The default does nothing and asks for no save."""
        return False

    def on_resume(mut self, hidden_ms: Float64):
        """Back in the foreground after `hidden_ms` of wall time. The default does nothing."""
        pass

    def actions_text(self) -> String:
        """The game's action map as text (docs/input.md: `action attack button`, `bind attack key:KeyJ`, ...). The host builds
        its controls from it when the game starts, and `step_input` reads these names. "" (the default) means the demo
        game's map (game/data/demo.actions: `move`, `look`, `jump`, `pause`, `restart`)."""
        return String()

    def touch_input(self) -> Bool:
        """True: the shells send every finger to the game (`GameInput.touches`, game/touch.mojo) and show no on-screen pad;
        the game recognizes its own gestures (ui/gesture.mojo `GestureRecognizer.touch`). False (the default): touches
        drive the on-screen pad, which the game reads as keys and a look."""
        return False

    def step_input(mut self, mut input: GameInput, frame_dt: Float64) raises:
        """Advance by one frame of wall time, reading any action of `actions_text` by name, the pointer and the time of each
        press (game/game_input.mojo). `input.take(name)` consumes a buffered press and `input.push_context` / `pop_context` change
        the input context; the host applies both after the step. The host calls this one; the default passes `input.intent` to `step`, so a game that
        implements only `step` runs as before."""
        self.step(input.intent, frame_dt)

    def step(mut self, intent: Intent, frame_dt: Float64) raises:
        """Advance by one frame of wall time (the game decides how many fixed ticks that is), reading the demo's `Intent`.
        A game that runs on the engine's loop (`tick_dt` > 0) implements it as
        `game.loop.run_frame(self, intent, frame_dt)`; the host then calls the methods below instead (game/loop.mojo
        `FrameLoop`). A game implements this or `step_input`; the default refuses, so a game that implements neither fails on its first frame."""
        raise Error("GameMode: implement step or step_input")

    def tick_dt(self) -> Float64:
        """The fixed step, in seconds, the engine's loop (game/loop.mojo `FrameLoop`) runs this game at. 0 (the default)
        means the game runs its own ticks inside `step`: the host calls `step` once a frame and draws the latest state."""
        return 0.0

    def begin_frame(mut self, intent: Intent, frame_dt: Float64) raises -> Bool:
        """Once per display frame before its ticks: what does not wait for a tick (a camera turn, the pause key). False =
        the game is paused this frame: no ticks run, `end_frame` is not called and the clock does not move."""
        return True

    def ticks_due(mut self, frame_dt: Float64) raises -> Int:
        """For a game that keeps its own clock (a world whose saved state holds the accumulator, `EmbedWorld.ticks_due`):
        add `frame_dt` and return the ticks to run now. -1 (the default) lets the loop's own accumulator decide."""
        return -1

    def tick_alpha(self) -> Float64:
        """With its own clock: the leftover fraction of a tick after `ticks_due` (accumulator / step), for interpolation."""
        return 1.0

    def fixed_tick(mut self, intent: Intent) raises:
        """One fixed tick. `intent` holds the latest axes and every key that went down since the previous tick."""
        pass

    def fixed_tick_input(mut self, mut input: GameInput) raises:
        """One fixed tick reading the game's own actions by name (#209): `input` is the frame's `GameInput` through
        game/game_loop.mojo `InputLatch`, so an action's `pressed` / `released` edge from a frame that ran no tick reaches
        the next tick, and only that one; `take` and `push_context` / `pop_context` work as in `step_input`. The default
        passes `input.intent` to `fixed_tick`, so a game that implements only `fixed_tick` runs as before."""
        self.fixed_tick(input.intent)

    def end_frame(mut self, frame_dt: Float64) raises:
        """Once per display frame after its ticks (not while paused)."""
        pass

    def snapped(mut self) -> Bool:
        """True once after the scene jumped (a restart, a load, a teleport): the loop does not interpolate across it. The
        default never snaps."""
        return False

    def scene(mut self) raises -> List[DrawItem]:
        """Everything to draw this frame, in world space."""
        ...

    def camera(self) -> CameraPose:
        ...

    def cues(mut self) -> List[Int]:
        """Sound cues raised since the last call; a game with no sound returns an empty list."""
        ...

    def sounds(self, rate: Int) -> List[List[Float32]]:
        """The game's sound clips as interleaved stereo samples at `rate` Hz; `cues()` numbers them from 1 (clip i is
        cue i + 1). The host registers them once. A game with no sound returns an empty list."""
        ...

    def positioned_cues(mut self) -> List[SoundCue]:
        """Sound cues with a position raised since the last call (a jump at the ball, an impact at a contact point). They
        play through the mixer's spatializers, heard from the camera; `cues()` stays for sounds with no place. The
        default returns none."""
        return List[SoundCue]()

    def haptics(mut self) -> List[List[Int]]:
        """Vibrations raised since the last call, each `[ms, strength, ms, strength, ...]` with a strength of 0 to 255 per
        step (0 = off; platform/haptics.mojo `vibrate_wave`, at most 32 steps of at most 5000 ms). The host plays one with
        its strength where the motor can vary it (Android), as on / off steps where it cannot (the web), and as a rumble
        of the first gamepad where there is no vibration motor. The default raises none."""
        return List[List[Int]]()

    def service_requests(mut self) -> List[ServiceRequest]:
        """Store, subscription, ad, Play Games and review requests made since the last call (game/services.mojo: a game
        holds a `Services` and returns its `take()`). The host sends them after `step`. The default makes none."""
        return List[ServiceRequest]()

    def service_results(mut self, status: ServiceStatus, results: List[ServiceResult]):
        """Called every frame before `step`: which services the platform has (`Availability` per service; Availability.unsupported
        until the game's first request to it) and the answers that arrived, each with its request's id (0: a purchase
        nobody asked for right now). The default ignores them."""
        pass

    def cue_names(self) -> List[String]:
        """The audio event each cue plays, by cue number - 1 (cue 1 plays `cue_names()[0]`): for a game whose events have
        names of their own (`step`, `hit`) and whose clips are files the host loads (app_load_audio, the pack) rather
        than `sounds()`. An empty name, or a cue past the list, plays the event `cueN`. The default is empty."""
        return List[String]()

    def audio_events(self) -> String:
        """The game's audio events as text (app/audio_event.mojo: clips, pitch and volume ranges, priority, limit). Clip names
        are `cue1`, `cue2`, ... for the clips of `sounds()`; an event named `cueN` is what cue N plays, unless `cue_names()`
        names another. The default is empty: the host then makes one spatial event per cue."""
        return String()

    def sound(mut self, mut out: SoundOut) raises:
        """Music, streams, bus levels, ducking and reverb (game/sound_out.mojo), asked after each `step` beside `cues`. What it
        asks for lasts until it asks for something else. The default asks for nothing: the host's own levels stay."""
        pass

    def video(mut self, mut out: VideoOut) raises:
        """Videos to play, over the whole screen or on screens in the world (game/video_out.mojo), asked after each `step` beside
        `sound`. What the ticks read must not depend on them. The default shows none."""
        pass

    def look(mut self, mut out: Look) raises:
        """Lights, sky, shadows, post-processing numbers, textures and particles of this frame (game/look.mojo), called once
        per drawn frame before `scene`, in photo mode too, where the game stands still. The light lists arrive empty and
        everything else as it was left. Like `scene2d` it must not change what the ticks read. The default leaves the
        renderer as it is."""
        pass

    def wants_asset(self, name: String) -> Bool:
        """Whether the game reads the packed file `name` (`<asset name>.<kind>`: `wall.ltexture`, `level.bin`) itself. Asked for
        every file of `assets/index.txt` that is not a mesh or a sound, before it is downloaded. The default wants none."""
        return False

    def on_asset(mut self, name: String, data: List[UInt8]) raises:
        """A file `wants_asset` said yes to, whole. It can arrive after the first frames. Raise when it does not parse: the
        error is logged and the game goes on without it. The default ignores it."""
        pass

    def on_listed(mut self, name: String, size: Int) raises:
        """A packed file `wants_asset` said no to, `size` bytes long: nothing is loaded, and the game may ask for it while it
        runs (`asset_requests`). Called once per file, in `assets/index.txt` order. The default ignores it."""
        pass

    def asset_requests(mut self) -> List[AssetRequest]:
        """The packed files to read in the background, asked after each `step` (game/asset_files.mojo; game/streaming.mojo
        `StreamSet.plan_files` decides which). The default asks for none."""
        return List[AssetRequest]()

    def asset_result(mut self, var result: AssetResult) raises:
        """A file `asset_requests` asked for, before a later frame's `step`. When it arrives depends on the machine: what the
        ticks compute must not depend on it. The default ignores it."""
        pass

    def transition(mut self, reduce_motion: Bool) -> SIMD[DType.float32, 8]:
        """This frame's full-screen transition (game/transition.mojo): `return self.tr.uniforms(reduce_motion)` for a game
        that keeps a `Transition`. Drawn only when the host's pipeline has `TransitionPost` (app/transition_post.mojo). The
        default is no transition."""
        return SIMD[DType.float32, 8](0.0)

    def sprite_atlases(self) raises -> List[SpriteAtlas]:
        """The game's 2D atlases (game/sprite_atlas.mojo); the host uploads them once, when it builds the renderer, and
        `Sprite.atlas` indexes this list. Drawn only by a pass list with `SpritePass` (game/scene2d.mojo). The default, a
        game without 2D, is empty."""
        return List[SpriteAtlas]()

    def on_mesh(mut self, name: String, mesh_id: Int, mesh: LMesh) raises:
        """A packed mesh arrived (#12): `name` is its asset name in the scene (`asset.<name> = ...`, `assets/index.txt`),
        `mesh_id` what a `DrawItem` draws it with (`DrawItem(..., mesh_id=id)`), and `mesh` the `.lmesh` as read
        (game/lmesh.mojo): its `col_pos` / `col_idx` are the baked collision mesh for the game's physics world. The shell
        calls it once per mesh, in `assets/index.txt` order, after the game exists (a mesh handed over earlier is replayed
        when the game is made). The default ignores it, so the mesh is registered but not drawn."""
        pass

    def hud_images(self) raises -> List[SpriteAtlas]:
        """The atlas whose frames the HUD's `DrawList.image` / `nine_slice` and `Ui.image` / `image_button` /
        `progress_bar` draw (#210): image id = frame index, `atlas.frame_index("icon_coin")`. At most one atlas; the
        host uploads it once, when it builds the HUD (`app/ui_images.mojo`). The default, empty, is a HUD without
        images, which draws exactly as before."""
        return List[SpriteAtlas]()

    def scene2d(mut self, mut s: Scene2D) raises:
        """Fill the frame's 2D scene: sprites, meshes, maps, layers, lights, camera (game/scene2d.mojo). Called once per
        drawn frame after the ticks, with `s.sprites` and `s.meshes` emptied. The default draws nothing."""
        pass

    def lines(mut self, mut out: LineList, debug: DebugWhat) raises:
        """Line segments in the world, drawn over the scene (game/lines.mojo): called once per drawn frame after `scene2d`,
        with `out` empty. `debug` is what the console's `debug` command asked to see; `draw_world` (game/debug_draw.mojo)
        draws a physics world by it. It must not change what the game's ticks read: a run is the same with the debug
        drawing on. The default draws nothing."""
        pass

    def hud(self, width: Float32, height: Float32, frame_ms: Float32) raises -> DrawList:
        """The 2D overlay in pixels, origin top-left."""
        ...

    def fills_window(self) -> Bool:
        """True: the shell gives the game a canvas the size of the window at the screen's pixel density and resizes it
        when the window turns or changes size (`app_fills_window`; the web shell, Android already fills the screen).
        `UiEnv.px_per_dp` then says how many pixels a dp is. The default, False, keeps the shell's own canvas size."""
        return False

    def set_ui_env(mut self, env: UiEnv):
        """The host's safe-area insets, text scale, locale index and pseudo-localization flag (ui/scale.mojo `UiEnv`),
        called every frame before the step and before `hud_key`. A game that lays out its HUD from them folds `env.key()` into its `hud_key`.
        The default ignores them."""
        pass

    def set_font_metrics(mut self, metrics: FontMetrics):
        """The glyph advances of the font the host draws text with (ui/sdf_font.mojo), once when it has loaded one: a game
        that sizes panels around its text measures with it. The default ignores them."""
        pass

    def hud_key(self, width: Float32, height: Float32) -> Int64:
        """A version of what `hud` would draw at this size: while it stays the same (and >= 0), the host keeps the
        last HUD instead of calling `hud` and rebuilding its vertices (app/hud.mojo `refresh_hud`). -1 (the default)
        means "unknown, rebuild every frame", so a game that does not override it behaves as before."""
        return -1

    def overlay(mut self, width: Float32, height: Float32, pointer_x: Float32, pointer_y: Float32, pointer_down: Bool, toggle: Bool) raises -> DrawList:
        """A panel the game draws above its HUD and operates with the pointer (the live tuning panel, `game/tuning_panel.mojo`).
        Called every frame with the pointer in canvas pixels, origin top-left; `toggle` is True in the frame the host's
        panel key (F2) went down. An empty list (the default) means no overlay."""
        return DrawList()

    def licenses_request(mut self) -> Bool:
        """True once to open the engine's third-party licenses screen (ui/licenses.mojo, #370) over the game: a game's
        "Licenses" menu entry. Asked after each `step`; the default never asks. A game whose action map has an action named
        `licenses` gets the same without code: its press opens and closes the screen. While the screen is open the game is
        not stepped (it stands still, as in photo mode) and is drawn as it was."""
        return False

    def telemetry(mut self, mut out: TelemetryOut):
        """Gameplay events and crash log lines of the last step (game/telemetry_out.mojo, docs/telemetry.md, #147): level
        start and end, deaths, purchases, a setting changed, or the game's own kinds. Asked after each `step`; the shell
        stamps the tick and time and sends them only when the player has opted in. The default adds nothing."""
        pass

    def take_export(mut self) -> String:
        """A file the game wants the host to save, once: the file name, a newline, then its text; empty when there is none
        (the tuning panel's Export button, `game/tuning.mojo`)."""
        return String()

    def file_requests(mut self) -> List[FileRequest]:
        """Open and save dialogs the game wants shown (game/files.mojo), made since the last call; asked after each `step`.
        The host answers each with `file_result`, in a later frame. The default asks for none."""
        return List[FileRequest]()

    def file_result(mut self, result: FileResult) raises:
        """The answer to one `file_requests` dialog: the picked file's bytes, the name it was saved as, a cancel, or
        FILE_REFUSED at once when the host has no dialog. Called before `step`. The default ignores it."""
        pass

    def text_input(mut self, typed: List[Int], preedit: String, cursor: Int):
        """Text the user typed since the last frame (game/text.mojo): `typed` are committed code points, `preedit` the IME's
        composition (empty when none) with its caret `cursor` in code points. Called before `step`, only when the host has
        a text input. The default ignores it."""
        pass

    def text_want(self) -> TextWant:
        """Whether a text field has focus and where its caret is, asked after each `step`; the host opens the system keyboard
        or IME there, and closes it when the answer turns to no. The default wants none."""
        return TextWant()

    def physics_ns(self) -> Int64:
        """Nanoseconds the last `step` spent in fixed physics ticks, for the frame breakdown (app/frame_stats.mojo).
        -1 (the default) means the game does not measure it; the host then shows no physics row."""
        return -1

    def ai_ns(self) -> Int64:
        """Nanoseconds the last `step` spent updating AI agents, for the frame breakdown (an `ai` row, like `physics_ns`:
        inside the step). -1 (the default) means the game has no AI or does not measure it."""
        return -1

    def counters(self) -> FrameCounters:
        """The particles, bodies and AI agents of the latest step, counted per frame and checked against `budgets.toml`
        (scripts/perf_gate.py). The default is all zero: a game that reports nothing has nothing to exceed."""
        return FrameCounters()

    def hash(self) -> UInt64:
        """A value that changes exactly when the game state changes, for parity checks between targets."""
        ...

    def state(self) -> String:
        """The game's state as one JSON object, for a test or an agent to read (`window.game.state()`, docs/automation.md).
        Numbers are written the way `String(Float64)` prints them, so two runs with the same state give the same text.
        The default is the hash alone; a game overrides it with the fields a script needs, e.g. positions and counters."""
        return String('{"hash":"') + String(self.hash()) + String('"}')

    def page_panel(mut self) raises -> String:
        """A panel of the game that the host page draws over the canvas, in HTML: what the page needs for it, one JSON
        object, or "" while no such panel is up. The game leaves the panel's area empty; the page acts only through
        `page_line`. A host asks after every frame when the page has a script for it (`docs/editor-web.md`). The default
        has no such panel."""
        return String()

    def page_line(mut self, line: String) raises:
        """A tap on that panel: one command line, for the game's next step. It does not go through the console, which keeps
        4096 lines, then refuses more, and which a release build does not have. The default refuses every line."""
        raise Error("this game has no panel on the page")

    def reset(mut self, seed: UInt64, scene: String) raises -> Bool:
        """Start over in the named scene ("" = the game's default) with the given seed (0 = the game's fixed layout);
        the host calls it for `?seed=` / `?scene=`, the batch runner once per seed. Raise for an unknown scene. False
        (the default) means the game has no seeds or scenes: the host then reports it instead of ignoring the request."""
        return False

    def console_commands(self) -> List[CommandSpec]:
        """The commands and cvars the game offers the in-game console (game/console.mojo; cheats: game/cheats.mojo).
        The host registers them once. The default is none."""
        return List[CommandSpec]()

    def run_command(mut self, line: ConsoleLine) raises -> String:
        """Run one console line the host took at the start of a frame, before `step` (so a replay runs it at the same
        place). Returns what the console prints; raises for a line the game refuses. A cvar arrives as its name and the
        new value, already checked against its type and bounds."""
        raise Error("this game has no console commands")

    def cheated(self) -> Bool:
        """True once the run used a cheat (and for a game loaded from a save that did). The host then refuses
        achievements and stats (platform/achievements.mojo `CheatGuard`). The default is False."""
        return False

    def save_version(self) -> Int:
        """The version of the bytes `save_state` writes, 1 or more; 0 (the default) means the game cannot be saved. A game
        raises it whenever the layout of `save_state` changes and registers a migration for the step (platform/save_store.mojo)."""
        return 0

    def save_state(self) raises -> List[UInt8]:
        """What a save keeps: the data that rebuilds the run (seed, scene, counters, body poses), not objects. Empty by default."""
        return List[UInt8]()

    def autosave_due(mut self) -> Bool:
        """True: the host writes `save_state` to the autosave slot after this frame (only when `save_version` > 0), the way
        `on_suspend` does when the page is hidden. The host asks once per game frame, so the game decides how often (an
        editor waits for a pause in the edits). The default is False."""
        return False

    def autosave_on_start(self) -> Bool:
        """True: when the host has read the autosave slot at the start, it calls `load_state` with that save at once, without
        the page asking (`app_load_autosave`). A slot that is missing, damaged or of an older version is skipped. The default
        is False."""
        return False

    def save_summary(self) -> String:
        """A line a load screen shows for this save (chapter, place), written into the slot's metadata with every autosave
        (platform/save_meta.mojo, issue #214). "" by default."""
        return String()

    def load_state(mut self, data: List[UInt8]) raises -> Bool:
        """Restore a `save_state` payload of the current `save_version` (older ones are migrated first). Raise when the bytes
        do not parse; the game is then unchanged. False (the default) means the game cannot load saves."""
        return False
