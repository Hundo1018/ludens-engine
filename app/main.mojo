"""Shell entry: one Mojo program, the C-ABI below is only the JS face.

`App` is `AppOf[ShellGame, ShellPasses, ShellPost, ShellAux]` (`ShellGame` is the demo game, or the editor in build/editor.wasm): the shell around one game (a `GameMode`, game/mode.mojo) drawn through one
render pipeline: a pass list (app/render_pass.mojo), a graph of post stages (app/post.mojo) and an aux pass list.
Another game reuses this shell by naming its own types in a shell_game.mojo (docs/game-look.md), e.g.
`AppOf[MyMode, Then[ShadowPass, DefaultPasses], History[Stage[MyStyle]], Aux[NormalPasses]]` (docs/PIPELINES.md);
the C-ABI below exports that instance.

ludens, wgpu and miniaudio are called Mojo to Mojo; none of it goes through ludens' C-ABI."""
from audio_assets import load_music, lsound_to_mono
from access_host import AccessHost
from audio_event import BUS_MUSIC, parse_events
from audio_stream import PIECE, STREAM_WHOLE_BYTES
from mixer import StreamPiece, map_cue_events
from audio_math import Rng
from controls import (
    KEY_BACKSPACE, KEY_E, KEY_ENTER, KEY_F2, KEY_F3, KEY_F8, KEY_F9, KEY_GRAVE, KEY_Q, KEY_X, KEY_Z, MOUSE_LEFT, InputTimes, pointer_state, read_frame,
    typed_text,
)
from frame_stats import (
    FrameStats, now_ns, SEG_NET, SEG_STEP, SEG_PHYSICS, SEG_AI, SEG_SCENE, SEG_PUSH, SEG_HUD, SEG_DRAW, SEG_PRESENT, SEG_FRAME,
    CTR_DRAWS, CTR_TRIANGLES, CTR_TEXTURE_BYTES, CTR_PARTICLES, CTR_BODIES, CTR_AI_AGENTS,
)
from perf_overlay import perf_overlay
from shell_game import ShellAux, ShellGame, ShellPasses, ShellPost  # the demo game (app/shell_demo), or the editor (editor/shell): scripts/build_wasm.sh
from game.mode import GameMode
from game.transition import for_access
from game.display import DisplaySettings, FrameCap
from game.rhythm import AudioClock, beat_probe
from app.memory_report import MemoryReport
from game.scene2d import Scene2D
from game.lines import DebugWhat, LineList, flat_view
from debug_lights import draw_lights
from game.loop import FrameLoop
from game.console import CONSOLE_BUILT, CommandSpec, Console, ConsoleLine
from game.game_input import GameInput
from game.touch import TouchQueue
from game.photo_camera import PhotoMode
from std.math import isfinite, sqrt
from photo import PhotoCapture, PhotoOf, apply_photo
from platform.achievements import CheatGuard, LocalAchievements
from ui.draw import Color, DrawList
from ui.geom import Rect
from ui.immediate import EditKey, Theme, Ui
from geometry.vec import Real
from game.camera_view import View
from game.action_map import GAMEPADS, InputDevice, action_and_slot, pad_button_key, parse_source, slot_of
from game.controls import Controls
from game.input_strings import input_localizer, prompt_text
from hud import Hud, refresh_hud
from platform.transport import NET_DROPPED, NET_NONE
from bug_host import BugHost
from game.bug_report import decode_report, last_frame, reproduce, resumed, run_line, suspended, vars_after
from os_router import OsRouter
from game_services import GameServiceHost
from game_assets import GameAssetHost, PartAsk
from game_files import GameFileHost
from game_text import GameTextHost
from os_device import WebHaptics
from platform.haptics import HAP_RUMBLE, HAP_VIBRATE, Haptics, pack_wave
from profile import ProfileStore
from os_cloud_save import OsCloudSave
from platform.save_meta import SlotMeta, THUMB_H, THUMB_W, make_thumbnail
from platform.save_store import AUTOSAVE_SLOT, SaveStatus, SavePart, SaveStore
from platform.transport_web import WebSocketTransport
from render3d import SceneRendererOf
from app.look_apply import LookApplied, look_caps, look_fits, step_particles
from app.os_video import OsVideoDecoder
from app.video_pass import VideoTextures
from app.video_player import VideoDecoding, VideoPlayer
from app.sound_apply import MixerWas, apply_sound, give_back, hear_streams
from game.look import Look
from game.sound_out import SoundOut
from game.video_out import VideoOut, VideoScreen
from app.render_pass import RenderPass, AuxTarget, NoAux
from app.post import PostEffect, NoPost, scene_aspect
from app.mesh_pass import mesh_probe_hash
from game.lmesh import LMesh, read_lmesh
from game.draw_item import DrawItem
from app.skin_gpu import GpuSkinning, SkinJob
from app.skin_pass import CpuSkinning, Skinning, synthetic_scene
from geometry.vec import Vec3
from reference import Reference, fill
from particle_frame import ParticleReference
from tier2_frame import Tier2Reference
from tier3_frame import Tier3Frames
from sprite_frame import SpriteReference
from sprite_bench import SpriteBench
from hud_frame import HudImageReference
from app.ui_images import image_atlas_of
from post_fx_frame import PostFxFrames
from render import Renderer
from sim import Sim, SAMPLE_RATE
from ui.consent import ConsentChoice, ConsentNav, ConsentView, ConsentState
from game.intent import Intent
from game.telemetry_host import TelemetryHost
from game.telemetry_out import TelemetryOut
from os_crash import os_crash_arm
from os_telemetry import CollectorTransport, collector_name, random_bytes
from platform.telemetry import Consent, EV_SETTING_CHANGED, TelEvent, install_id_from
from ui.licenses import LicensesView, NoticeNav
from ui.loc import Localizer
from ui.scale import UiEnv
from ui.sdf_font import FontMetrics, SdfFont
from ui.geom import Insets
from wgpu import raw_alloc
from wgpu import WGPUTextureFormat, WGPUTextureHandle, WGPUTextureUsage
from wgpu.buffer import MapRequest
from wgpu.capture import FrameCapture, padded_row_pitch
from wgpu.texture import Texture
from wgpu.rendercanvas.glfw import MojoInputEvent
from wgpu.rendercanvas.input import InputState
from wgpu.surface import Surface, create_surface_canvas
from wgpu.web.boot import GPUBoot

comptime NetTransport = WebSocketTransport  # the Transport backend (platform/transport.mojo), chosen at build time
comptime NET_CAP = 65536
comptime NET_PER_FRAME = 16
comptime MODE_DEMO = 0  # the physics demo the parity gates and selftests compare
comptime MODE_GAME = 1  # the game (App.M)
# the mesh_id of the first packed mesh (app_load_mesh): a renderer's static meshes 0 and 1 are its unit cube and sphere
# (app/render3d.mojo), so packed mesh k is 2 + k in the game's and in the photo renderer alike
comptime LOADED_MESH_BASE = 2
comptime CONSOLE_TEXT = Float32(15)  # the console's letters and its lines, in pixels
comptime CONSOLE_LINE = CONSOLE_TEXT * 1.4


def show_videos[D: VideoDecoding, P: RenderPass, F: PostEffect, A: AuxTarget](
    mut r: SceneRendererOf[P, F, A], device: Device, player: VideoPlayer[D], screens: List[VideoScreen],
    mut textures: List[ArcPointer[VideoTextures]], aspect: Float32, full: Bool,
) raises:
    """Upload the new pictures of the videos that are shown, and hand the renderer their screens (without the full-screen ones when
    not `full`). The textures of a video that was stopped are freed."""
    var kept = List[ArcPointer[VideoTextures]]()
    for t in textures:
        if player.serial_of(t[].name) == t[].serial:
            kept.append(t.copy())
    textures = kept^
    var wanted = List[VideoScreen]()
    for s in screens:
        var i = player.find(s.name)
        if i < 0 or (s.full and not full):
            continue
        ref p = player.plays[i]
        var at = -1
        for k in range(len(textures)):
            if textures[k][].name == s.name:
                at = k
        if at < 0:
            textures.append(ArcPointer(VideoTextures(s.name, p.serial)))
            at = len(textures) - 1
        textures[at][].set(device, p.picture, p.bt709, p.full_range)
        wanted.append(s.copy())
    r.set_videos(device, wanted, textures, aspect)


def register_meshes[P: RenderPass, F: PostEffect, A: AuxTarget](mut r: SceneRendererOf[P, F, A], meshes: List[LMesh]) raises:
    """Add the packed meshes this renderer does not hold yet, in arrival order, and check each lands at its mesh_id."""
    while len(r.meshes.meshes) - LOADED_MESH_BASE < len(meshes):
        var k = len(r.meshes.meshes) - LOADED_MESH_BASE
        if k < 0:
            raise Error("register_meshes: the renderer has " + String(len(r.meshes.meshes)) + " built-in meshes, expected " + String(LOADED_MESH_BASE))
        var a = meshes[k].draw_arrays()
        var id = r.meshes.add_static(a[0].copy(), a[1].copy(), a[2].copy(), a[3].copy())
        if id != LOADED_MESH_BASE + k:
            raise Error("register_meshes: packed mesh " + String(k) + " got mesh_id " + String(id))


struct AppOf[M: GameMode, P: RenderPass, F: PostEffect = NoPost, A: AuxTarget = NoAux](Movable):
    var boot: GPUBoot
    var surface: Surface
    var width: UInt32
    var height: UInt32
    var configured: Bool
    var sim: Sim
    var input: InputState
    var renderer: Optional[Renderer]
    var capture: Optional[FrameCapture]
    var capture_target: Optional[Texture]
    var capture_req: Optional[MapRequest]
    var capture_ptr: UInt64
    var capture_width: UInt32  # the size the capture buffer and target were made for (app_resize can change width)
    var capture_height: UInt32
    var want_capture: Bool
    var frames: Int
    var reference: Optional[Reference]
    var reference_frames: Int
    var reference_ptr: UInt64
    var particle_reference: Optional[ParticleReference]  # #121: the particle frame of the pixel parity
    var particles_requested: Bool
    var particles_ptr: UInt64
    var tier2_reference: Optional[Tier2Reference]  # #140: terrain, decals and trails, for the pixel parity
    var tier2_requested: Bool
    var tier2_ptr: UInt64
    var tier3: Optional[Tier3Frames]  # #141: mesh LOD, volumetric fog and probe frames, pixel rows and frame times
    var tier3_scene: Int  # the pending request's scene, -1 when none
    var tier3_w: UInt32
    var tier3_h: UInt32
    var tier3_frames: Int
    var tier3_ptr: UInt64
    var tier3_failed: Bool
    var sprite_reference: Optional[SpriteReference]  # #191: the 2D frame of the pixel parity
    var sprites_requested: Bool
    var sprites_ptr: UInt64
    var sprite_bench: Optional[SpriteBench]  # #191: draw calls and frame time at scale (app_sprite_bench_start)
    var hud_reference: Optional[HudImageReference]  # #210: the HUD image frame of the pixel parity
    var hud_requested: Bool
    var hud_ptr: UInt64
    var post_fx_frames: Optional[PostFxFrames]  # #139: the picture-effects frames of the pixel parity
    var post_fx_requested: Bool
    var post_fx_ptr: List[UInt64]
    var offscreen: Bool
    var probe_cube: Int
    var skin_job: Optional[SkinJob]
    var skin_cpu: List[Vec3]
    var skin_max: Float64  # -1 pending, -2 failed, else max |GPU - CPU|
    var net: NetTransport
    var net_rx: List[UInt8]
    var net_len: Int
    var net_packets: Int
    var mode: Int
    var game: Optional[Self.M]  # the game, behind the GameMode seam (game/mode.mojo)
    var frame_ms: Float32  # CPU time of the previous frame, as the page measured it
    var game_frames: Int  # game frames stepped since the game started (`window.game` events carry it)
    var loop: FrameLoop  # the game's fixed ticks, input latch and draw interpolation (game/loop.mojo, #126)
    var event_log: List[Int]  # (game frame, cue) pairs raised since the last app_events, flattened
    var out_text: String  # what app_state / app_events last wrote; app_text_ptr is its address
    var controls: Controls
    var input_times: InputTimes  # when in the frame's window each key and button went down (app_input_at)
    var touches: TouchQueue  # raw finger events for the next frame (app_touch, game/touch.mojo)
    var os_router: OsRouter  # the one reader of os_poll; the profile, and later the saves, take their results from it
    var haptics: WebHaptics  # the game's vibrations (GameMode.haptics) go to the phone's motor or the first gamepad
    var haptics_played: Int  # vibrations the backend accepted
    var services: GameServiceHost  # the game's store, ad, Play Games and review requests (GameMode.service_requests)
    var files: GameFileHost  # the game's open and save dialogs (GameMode.file_requests)
    var texts: GameTextHost  # the system keyboard and IME for the game's text fields (GameMode.text_input / text_want)
    var profile: ProfileStore  # the saved bindings and accessibility settings (app/profile.mojo)
    var saves: SaveStore[OsCloudSave]  # run saves through the host's files (platform/save_store.mojo): the autosave on suspend
    var load_state: Int  # app_load_autosave: 0 idle, 1 waiting for the file, 2 loaded, -1 failed
    var play_ms: Float64  # play time of the run (game frames), carried on from the autosave's metadata (#214)
    var wall_ms: Float64  # the page's Unix time in ms (app_wall_clock); 0 = not given
    var autosave_meta: SlotMeta  # the autosave slot's metadata, as last read or written (app_autosave_meta)
    var thumb: List[UInt8]  # the latest THUMB_W x THUMB_H RGBA thumbnail, written with the next autosave
    var thumb_every: Int  # frames between thumbnails (app_thumbnail_every); 0 = none, the default
    var thumb_count: Int
    var thumb_capturing: Bool  # the capture in flight is a thumbnail, not the page's
    var play_restored: Bool  # the autosave's play time has been added to play_ms
    var display: DisplaySettings  # window mode, render scale, vsync, fps cap (game/display.mojo, #215), in the profile
    var display_gen: Int  # counts changes to `display` (a set, a reset, the profile arriving): the shell re-applies on a change
    var frame_cap: FrameCap
    var audio_clock: AudioClock  # what the audio output has played (app_audio_clock), handed to the game as GameInput.audio
    var prefs_set: Bool  # the shell sent the system's preferences (app_system_prefs)
    var prefs_done: Bool  # they were applied, or a profile overrode them
    var pref_reduce_motion: Bool
    var pref_text_scale: Int  # percent
    var high_contrast: Bool  # prefers-contrast: more, passed to the game in UiEnv
    var acc: AccessHost  # the player's accessibility settings, captions and camera shake (app/access_host.mojo)
    var input_loc: Localizer  # display names of the input sources (game/input_strings.mojo)
    var cue_events: List[Int]  # the mixer's event id of each game cue, by cue number (-1 for cue 0 and for a waiting event)
    var cue_count: Int  # the game's cues: clips of `sounds()`, or `cue_names()` when it names more
    var cue_names: List[String]  # the event each cue plays (GameMode.cue_names; empty: `cueN`)
    var game_renderer: Optional[SceneRendererOf[Self.P, Self.F, Self.A]]
    var scene2d: Scene2D  # the game's 2D scene (GameMode.scene2d), kept across frames; drawn by a SpritePass in P
    var look: Look  # GameMode.look: the game's lights, sky, post numbers, textures, particles
    var look_game: LookApplied  # what of it `game_renderer` holds
    var look_photo: LookApplied  # and `photo_renderer`
    var sound: SoundOut  # GameMode.sound: music, streams, buses
    var mixer_was: MixerWas  # what the mixer held before the game changed it
    var particles_due: Bool  # a game frame has run since the particles last moved
    var lines: LineList  # the game's line segments of the frame (GameMode.lines)
    var debug: DebugWhat  # what the console's `debug` turned on
    var hud: Optional[Hud]
    var memory: MemoryReport  # wasm memory size from the shell and the assets' bytes (app/memory_report.mojo)
    var font_data: List[UInt8]  # the .lfont the page loaded (app_load_font); the HUD's atlas is made from it
    var font_metrics: Optional[FontMetrics]
    var font_dirty: Bool  # the game has not been given font_metrics yet
    var ui_env: UiEnv  # safe-area insets, text scale and locale from the page (app_set_ui)
    var game_format: UInt32
    var ui_stress: Int  # > 0: that many ui/ buttons drawn over the HUD every frame (`app_ui_stress`, ?selftest=uicount)
    var perf_shown: Bool  # F3: the frame-time overlay (app/perf_overlay.mojo) is drawn over the HUD
    var perf_rect: Rect  # where it was drawn last
    var perf_key_was: Bool
    var overlay_key_was: Bool  # the overlay key (F2) was down at the last draw: `toggle` is its rising edge as drawn
    var export_file: String  # a file the game asked the host to save and the host has not taken yet (app_take_export)
    var stats: FrameStats  # per-segment CPU time of the last FRAME_RING frames (app/frame_stats.mojo, app_frame_stats)
    var console: Console  # ` opens it (game/console.mojo); empty and inert in a release build
    var console_ready: Bool  # the game's commands and the host's photo cvars are registered
    var photo: PhotoMode  # F9 (game/photo_camera.mojo): the game stands still, a free camera, F8 captures
    var photo_renderer: Optional[SceneRendererOf[Self.P, PhotoOf[Self.F], Self.A]]  # made on the first photo frame: the photo stages, then the game's F (app/photo.mojo)
    var photo_hud: Optional[Hud]  # an empty HUD for photo frames (the HUD is hidden) and the capture
    var photo_capture: Optional[PhotoCapture]
    var photo_want: Bool  # F8 or app_photo_capture: capture on the next drawn photo frame
    var photo_png: List[UInt8]  # the latest capture, until the page takes it (app_take_photo)
    var achievements: CheatGuard[LocalAchievements]  # refuses unlocks once the game reports a cheat (platform/achievements.mojo)
    var meshes_in: List[LMesh]  # the packed meshes the shell handed over (app_load_mesh, #12), in arrival order
    var mesh_names: List[String]  # their asset names
    var meshes_told: Int  # how many of them the game has heard of (GameMode.on_mesh)
    var assets_in: List[List[UInt8]]  # the files the game reads itself (GameMode.wants_asset), kept for a game an opened report makes
    var asset_names: List[String]
    var listed: List[Tuple[String, Int]]  # the packed files it does not (GameMode.on_listed), for the same
    var videos: VideoPlayer[OsVideoDecoder]  # the videos that play (#142)
    var video_out: VideoOut  # what the game asked of them (GameMode.video)
    var video_textures: List[ArcPointer[VideoTextures]]
    var assets: GameAssetHost  # the packed files the game asks for while it runs (GameMode.asset_requests, #154)
    var licenses: LicensesView  # the third-party licenses screen (ui/licenses.mojo, #370): the host loads the notices (app_load_notices)
    var lic_nav: Optional[NoticeNav]  # the step of this frame's keys and buttons, taken in the step and used when the screen is drawn
    var lic_dt_ms: Float32
    var lic_wheel: Float32  # wheel notches since the screen was last drawn, positive = down
    var ui_press: Bool  # a left press since the licenses or consent screen was last drawn (see `_pointer_down`)
    var telem: TelemetryHost[OsCloudSave, CollectorTransport]  # events, crash context, next-launch upload (#147, docs/telemetry.md)
    var consent: ConsentView  # the opt-in / withdraw screen (ui/consent.mojo): first launch with a collector, then the `privacy` action
    var tel_ms: Float64  # session time: frames' dt since start-up, also while the game stands still
    var tel_intent: Intent  # the game's intent of this frame (Intent() when it did not step)
    var tel_events: List[TelEvent]  # the shell's own events (a setting changed) for the next telemetry frame
    var tel_lines: List[String]  # the shell's own crash log lines (console lines, scene loads)
    var crash_due: Bool  # the console's `crash` command: a wasm trap at the end of this frame (the crash path's own test)
    var crash_sink: Int
    var bug: BugHost  # bug reports (app/bug_host.mojo, #156): off until app_bug_record

    def __init__(out self, selector: String, width: UInt32, height: UInt32) raises:
        self.boot = GPUBoot("ludens-engine")
        self.surface = create_surface_canvas(
            self.boot.instance.lib(), self.boot.instance.handle(), selector
        )
        self.width = width
        self.height = height
        self.configured = False
        self.sim = Sim()
        self.input = InputState()
        self.renderer = None
        self.capture = None
        self.capture_target = None
        self.capture_req = None
        self.capture_ptr = 0
        self.capture_width = 0
        self.capture_height = 0
        self.want_capture = False
        self.frames = 0
        self.reference = None
        self.reference_frames = -1
        self.reference_ptr = 0
        self.particle_reference = None
        self.particles_requested = False
        self.particles_ptr = 0
        self.tier2_reference = None
        self.tier2_requested = False
        self.tier2_ptr = 0
        self.tier3 = None
        self.tier3_scene = -1
        self.tier3_w = 0
        self.tier3_h = 0
        self.tier3_frames = 0
        self.tier3_ptr = 0
        self.tier3_failed = False
        self.sprite_reference = None
        self.sprites_requested = False
        self.sprites_ptr = 0
        self.sprite_bench = None
        self.hud_reference = None
        self.hud_requested = False
        self.hud_ptr = 0
        self.post_fx_frames = None
        self.post_fx_requested = False
        self.post_fx_ptr = [UInt64(0), UInt64(0)]
        self.offscreen = False
        self.probe_cube = 0
        self.skin_job = None
        self.skin_cpu = List[Vec3]()
        self.skin_max = -1.0
        self.net = NetTransport()
        self.net_rx = List[UInt8](length=NET_CAP, fill=0)
        self.net_len = 0
        self.net_packets = 0
        self.mode = MODE_DEMO
        self.game = None
        self.frame_ms = 0
        self.game_frames = 0
        self.loop = FrameLoop()
        self.event_log = List[Int]()
        self.out_text = String()
        self.controls = Controls()
        self.input_times = InputTimes()
        self.touches = TouchQueue()
        self.os_router = OsRouter()
        self.haptics = WebHaptics(self.os_router)
        self.haptics_played = 0
        self.services = GameServiceHost(self.os_router)
        self.files = GameFileHost(self.os_router)
        self.assets = GameAssetHost(self.os_router)
        self.listed = List[Tuple[String, Int]]()
        self.texts = GameTextHost(self.os_router)
        self.profile = ProfileStore(self.os_router)
        self.saves = SaveStore[OsCloudSave](OsCloudSave(self.os_router))
        self.load_state = 0
        self.play_ms = 0.0
        self.wall_ms = 0.0
        self.autosave_meta = SlotMeta()
        self.thumb = List[UInt8]()
        self.thumb_every = 0
        self.thumb_count = 0
        self.thumb_capturing = False
        self.play_restored = False
        self.display = DisplaySettings()
        self.display_gen = 0
        self.frame_cap = FrameCap()
        self.audio_clock = AudioClock()
        self.prefs_set = False
        self.prefs_done = False
        self.pref_reduce_motion = False
        self.pref_text_scale = 100
        self.high_contrast = False
        self.acc = AccessHost()
        self.input_loc = input_localizer()
        self.cue_events = List[Int]()
        self.cue_count = 0
        self.cue_names = List[String]()
        self.game_renderer = None
        self.scene2d = Scene2D()
        self.look = Look()
        self.look_game = LookApplied()
        self.look_photo = LookApplied()
        self.sound = SoundOut()
        self.videos = VideoPlayer[OsVideoDecoder]()
        self.video_out = VideoOut()
        self.video_textures = List[ArcPointer[VideoTextures]]()
        self.mixer_was = MixerWas()
        self.particles_due = False
        self.assets_in = List[List[UInt8]]()
        self.asset_names = List[String]()
        self.lines = LineList()
        self.debug = DebugWhat()
        self.hud = None
        self.font_data = List[UInt8]()
        self.memory = MemoryReport()
        self.font_metrics = None
        self.font_dirty = False
        self.ui_env = UiEnv.default()
        self.game_format = 0
        self.stats = FrameStats()
        self.export_file = String()
        self.overlay_key_was = False
        self.perf_shown = False
        self.perf_rect = Rect(0, 0, 0, 0)
        self.ui_stress = 0
        self.perf_key_was = False
        self.console = Console()
        self.console_ready = False
        self.photo = PhotoMode()
        self.photo_renderer = None
        self.photo_hud = None
        self.photo_capture = None
        self.photo_want = False
        self.photo_png = List[UInt8]()
        self.achievements = CheatGuard[LocalAchievements](LocalAchievements())
        self.meshes_in = List[LMesh]()
        self.mesh_names = List[String]()
        self.meshes_told = 0
        self.licenses = LicensesView()
        self.lic_nav = None
        self.lic_dt_ms = 1000.0 / 60.0
        self.lic_wheel = 0
        self.ui_press = False
        var sid = random_bytes(8)
        var session = UInt64(0)
        for i in range(len(sid)):
            session |= UInt64(sid[i]) << UInt64(8 * i)
        var coll = collector_name()
        self.telem = TelemetryHost[OsCloudSave, CollectorTransport](
            OsCloudSave(self.os_router, telemetry=True), CollectorTransport(), "unknown", session, coll.byte_length() > 0
        )
        self.bug = BugHost()
        self.telem.start()
        self.consent = ConsentView()
        self.consent.collector = coll
        self.tel_ms = 0
        self.tel_intent = Intent.idle()
        self.tel_events = List[TelEvent]()
        self.tel_lines = List[String]()
        self.crash_due = False
        self.crash_sink = 0

    def __init__(out self, *, deinit move: Self):
        self.boot = move.boot^
        self.surface = move.surface^
        self.width = move.width
        self.height = move.height
        self.configured = move.configured
        self.sim = move.sim^
        self.input = move.input^
        self.renderer = move.renderer^
        self.capture = move.capture^
        self.capture_target = move.capture_target^
        self.capture_req = move.capture_req^
        self.capture_ptr = move.capture_ptr
        self.capture_width = move.capture_width
        self.capture_height = move.capture_height
        self.want_capture = move.want_capture
        self.frames = move.frames
        self.reference = move.reference^
        self.reference_frames = move.reference_frames
        self.reference_ptr = move.reference_ptr
        self.particle_reference = move.particle_reference^
        self.particles_requested = move.particles_requested
        self.particles_ptr = move.particles_ptr
        self.tier2_reference = move.tier2_reference^
        self.tier2_requested = move.tier2_requested
        self.tier2_ptr = move.tier2_ptr
        self.tier3 = move.tier3^
        self.tier3_scene = move.tier3_scene
        self.tier3_w = move.tier3_w
        self.tier3_h = move.tier3_h
        self.tier3_frames = move.tier3_frames
        self.tier3_ptr = move.tier3_ptr
        self.tier3_failed = move.tier3_failed
        self.sprite_reference = move.sprite_reference^
        self.sprites_requested = move.sprites_requested
        self.sprites_ptr = move.sprites_ptr
        self.sprite_bench = move.sprite_bench^
        self.hud_reference = move.hud_reference^
        self.hud_requested = move.hud_requested
        self.hud_ptr = move.hud_ptr
        self.post_fx_frames = move.post_fx_frames^
        self.post_fx_requested = move.post_fx_requested
        self.post_fx_ptr = move.post_fx_ptr^
        self.offscreen = move.offscreen
        self.probe_cube = move.probe_cube
        self.skin_job = move.skin_job^
        self.skin_cpu = move.skin_cpu^
        self.skin_max = move.skin_max
        self.net = move.net^
        self.net_rx = move.net_rx^
        self.net_len = move.net_len
        self.net_packets = move.net_packets
        self.mode = move.mode
        self.game = move.game^
        self.frame_ms = move.frame_ms
        self.game_frames = move.game_frames
        self.loop = move.loop^
        self.event_log = move.event_log^
        self.out_text = move.out_text^
        self.controls = move.controls^
        self.input_times = move.input_times^
        self.touches = move.touches^
        self.os_router = move.os_router
        self.haptics = move.haptics^
        self.haptics_played = move.haptics_played
        self.services = move.services^
        self.files = move.files^
        self.texts = move.texts^
        self.profile = move.profile^
        self.saves = move.saves^
        self.load_state = move.load_state
        self.play_ms = move.play_ms
        self.wall_ms = move.wall_ms
        self.autosave_meta = move.autosave_meta^
        self.thumb = move.thumb^
        self.thumb_every = move.thumb_every
        self.thumb_count = move.thumb_count
        self.thumb_capturing = move.thumb_capturing
        self.play_restored = move.play_restored
        self.display = move.display^
        self.display_gen = move.display_gen
        self.frame_cap = move.frame_cap^
        self.audio_clock = move.audio_clock
        self.prefs_set = move.prefs_set
        self.prefs_done = move.prefs_done
        self.pref_reduce_motion = move.pref_reduce_motion
        self.pref_text_scale = move.pref_text_scale
        self.high_contrast = move.high_contrast
        self.acc = move.acc^
        self.input_loc = move.input_loc^
        self.cue_events = move.cue_events^
        self.cue_count = move.cue_count
        self.cue_names = move.cue_names^
        self.game_renderer = move.game_renderer^
        self.scene2d = move.scene2d^
        self.look = move.look^
        self.look_game = move.look_game^
        self.look_photo = move.look_photo^
        self.sound = move.sound^
        self.videos = move.videos^
        self.video_out = move.video_out^
        self.video_textures = move.video_textures^
        self.mixer_was = move.mixer_was^
        self.particles_due = move.particles_due
        self.assets_in = move.assets_in^
        self.asset_names = move.asset_names^
        self.listed = move.listed^
        self.assets = move.assets^
        self.lines = move.lines^
        self.debug = move.debug
        self.hud = move.hud^
        self.font_data = move.font_data^
        self.memory = move.memory^
        self.font_metrics = move.font_metrics^
        self.font_dirty = move.font_dirty
        self.ui_env = move.ui_env
        self.game_format = move.game_format
        self.stats = move.stats^
        self.export_file = move.export_file^
        self.overlay_key_was = move.overlay_key_was
        self.perf_shown = move.perf_shown
        self.perf_rect = move.perf_rect
        self.ui_stress = move.ui_stress
        self.perf_key_was = move.perf_key_was
        self.console = move.console^
        self.console_ready = move.console_ready
        self.photo = move.photo^
        self.photo_renderer = move.photo_renderer^
        self.photo_hud = move.photo_hud^
        self.photo_capture = move.photo_capture^
        self.photo_want = move.photo_want
        self.photo_png = move.photo_png^
        self.achievements = move.achievements^
        self.meshes_in = move.meshes_in^
        self.mesh_names = move.mesh_names^
        self.meshes_told = move.meshes_told
        self.licenses = move.licenses^
        self.lic_nav = move.lic_nav
        self.lic_dt_ms = move.lic_dt_ms
        self.lic_wheel = move.lic_wheel
        self.ui_press = move.ui_press
        self.telem = move.telem^
        self.consent = move.consent^
        self.tel_ms = move.tel_ms
        self.tel_intent = move.tel_intent
        self.tel_events = move.tel_events^
        self.tel_lines = move.tel_lines^
        self.crash_due = move.crash_due
        self.crash_sink = move.crash_sink
        self.bug = move.bug^

    def take_export(mut self, out_ptr: UInt64, cap: UInt64) -> Int32:
        if self.export_file.byte_length() == 0 and self.mode == MODE_GAME and self.game:
            var m = self.game.take()
            self.export_file = m.take_export()
            self.game = m^
        var n = self.export_file.byte_length()
        if n == 0:
            return 0
        if UInt64(n) > cap:
            return Int32(-n)
        var dst = Pointer[UInt8, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(out_ptr))
        var bytes = self.export_file.as_bytes()
        for i in range(n):
            dst.unsafe_offset(i)[] = bytes[i]
        self.export_file = String()
        return Int32(n)

    def _net(mut self, dt: Float64):
        """Take every packet the host has queued; the newest stays readable through app_net_last_*. The saved input profile
        is asked for on the first frame and applied when it arrives."""
        _ = self.profile.request()
        var was_loaded = self.profile.loaded
        self.profile.poll(self.controls.actions, self.acc.access, self.display)
        if self.profile.loaded and not was_loaded:
            self.display_gen += 1
        if self.prefs_set and not self.prefs_done and self.profile.loaded:
            self._apply_prefs()
        self._poll_saves()
        self._feed_streams(dt)
        for _ in range(NET_PER_FRAME):
            var n = self.net.poll(UInt64(Int(self.net_rx.unsafe_ptr())), NET_CAP)
            if n == NET_DROPPED:
                continue  # a packet larger than NET_CAP: the host dropped it (net_host status.dropped); take the next
            if n <= NET_NONE:
                break  # nothing waiting, or (another backend) NET_CLOSED
            self.net_len = Int(n)
            self.net_packets += 1

    def _reference(mut self) raises:
        if self.reference_frames >= 0 and not self.reference:
            self.reference = Reference(self.boot.device(), self.width, self.height)
            self.reference.value().start(self.boot.device(), self.reference_frames)
        if self.reference and self.reference_ptr == 0:
            self.reference_ptr = self.reference.value().poll()
        if self.particles_requested and not self.particle_reference:
            self.particle_reference = ParticleReference(self.boot.device())
            self.particle_reference.value().start(self.boot.device())
        if self.particle_reference and self.particles_ptr == 0:
            self.particles_ptr = self.particle_reference.value().poll()
        if self.tier2_requested and not self.tier2_reference:
            self.tier2_reference = Tier2Reference(self.boot.device())
            self.tier2_reference.value().start(self.boot.device())
        if self.tier2_reference and self.tier2_ptr == 0:
            self.tier2_ptr = self.tier2_reference.value().poll()
        if self.tier3_scene >= 0:
            var scene = self.tier3_scene
            self.tier3_scene = -1
            try:
                if not self.tier3:
                    self.tier3 = Tier3Frames(self.boot.device())
                self.tier3.value().render(self.boot.device(), scene, self.tier3_w, self.tier3_h, self.tier3_frames)
            except e:
                print("tier3:", e)
                self.tier3_failed = True
        if self.tier3 and self.tier3_ptr == 0 and not self.tier3_failed:
            self.tier3_ptr = self.tier3.value().poll()
        if self.sprites_requested and not self.sprite_reference:
            self.sprite_reference = SpriteReference(self.boot.device())
            self.sprite_reference.value().start(self.boot.device())
        if self.sprite_reference and self.sprites_ptr == 0:
            self.sprites_ptr = self.sprite_reference.value().poll()
        if self.hud_requested and not self.hud_reference:
            self.hud_reference = HudImageReference(self.boot.device())
            self.hud_reference.value().start(self.boot.device())
        if self.hud_reference and self.hud_ptr == 0:
            self.hud_ptr = self.hud_reference.value().poll()
        if self.post_fx_requested and not self.post_fx_frames:
            self.post_fx_frames = PostFxFrames(self.boot.device())
            self.post_fx_frames.value().start(self.boot.device())
        if self.post_fx_frames:
            for i in range(2):
                if self.post_fx_ptr[i] == 0:
                    self.post_fx_ptr[i] = self.post_fx_frames.value().poll(i)

    def _apply_prefs(mut self):
        """The system's preferences are the defaults of a first run: with no profile file, reduced motion and the text size
        become settings (not saved: a later run with no profile reads the system again); a profile wins over them (#199)."""
        self.prefs_done = True
        if self.profile.found:
            return
        try:
            if self.pref_reduce_motion:
                self.acc.access.set_line("reduce_motion on")
            if self.pref_text_scale != 100:
                self.acc.access.set_line("text_scale " + String(min(max(self.pref_text_scale, 100), 200)))
        except e:
            print("system preferences:", e)

    def _feed_streams(mut self, dt: Float64):
        """Bring the playing music and videos the pieces of their files they need next (app/audio_stream.mojo,
        app/video_player.mojo), and the game its files (#154); then the videos play on by `dt`."""
        var parts = self.videos.asks()
        for p in self.sim.mixer.stream_asks():
            ref s = self.sim.mixer.streams[p.stream]
            parts.append(PartAsk(.music, p.stream, p.index, s.file_name, p.index * PIECE, s.file[].piece_bytes(p.index)))
        try:
            var came = self.assets.pump(parts)
            while len(came) > 0:
                var r = came.pop(0)
                if r.owner == .video:
                    self.videos.deliver(r.stream, r.index, r.ok, r.bytes.copy(), self.sim.mixer)
                else:
                    self.sim.mixer.stream_piece(StreamPiece(r.stream, r.index), r.ok, r.bytes.copy())
        except e:
            print("packed files:", e)
        for why in self.sim.mixer.take_stream_errors():
            print(why)
        if self.loop.background:
            return
        for why in self.videos.step(min(dt, 0.25), self.sim.mixer, self.audio_clock):
            print(why)

    def _poll_saves(mut self):
        """Take the save store's results; a load of the autosave asked for by app_load_autosave goes into the game."""
        for ev in self.saves.poll():
            if ev.what == SavePart.meta:
                # the autosave's metadata, read when the game starts: the run's play time goes on from it
                if ev.status == SaveStatus.ok and ev.meta.present:
                    self.autosave_meta = ev.meta.copy()
                    if not self.play_restored:
                        self.play_ms += Float64(ev.meta.play_ms)
                        self.play_restored = True
                continue
            if not ev.is_load:
                if ev.status == SaveStatus.ok and ev.key == String("run/") + String(AUTOSAVE_SLOT):
                    self.autosave_meta.generation = ev.generation
                continue
            if self.load_state != 1:
                continue
            self.load_state = -1
            if ev.usable() and not ev.needs_migration and self.mode == MODE_GAME and self.game:
                try:
                    if self.game.value().load_state(ev.payload):
                        self.load_state = 2
                        self.bug.jumped()
                except e:
                    print("autosave load:", e)

    def _write_autosave(mut self, mut m: Self.M) -> Bool:
        """Queue the game's `save_state` as the autosave, with the slot metadata and the latest thumbnail. False when the store
        refused it or the game's state did not encode, or the game came from a bug report."""
        if self.bug.loaded:
            return False
        try:
            var meta = SlotMeta(Int(self.wall_ms), Int(self.play_ms), m.save_summary())
            var has_thumb = len(self.thumb) == THUMB_W * THUMB_H * 4
            var op = self.saves.autosave_with_meta(m.save_version(), m.save_state(), meta, self.thumb, THUMB_W, THUMB_H) if has_thumb else self.saves.autosave_with_meta(m.save_version(), m.save_state(), meta)
            if op:
                self.autosave_meta = meta^
                self.autosave_meta.thumb_w = THUMB_W if has_thumb else 0
                self.autosave_meta.thumb_h = THUMB_H if has_thumb else 0
                return True
        except e:
            print("autosave:", e)
        return False

    def suspend(mut self, reason: Int) -> Int32:
        """The page is going to the background: let go of input, tell the game, write its autosave if it asks. 1 = an autosave was
        queued, 0 = none. A hidden page (reason 1) also stops the loop until `app_resume` (FrameLoop.background_pause, #126); an
        unloaded page (2) may come back from the back/forward cache without a resume, so it does not."""
        self.input.release_all()
        if reason == 1:
            self.loop.background_pause()
        if self.mode != MODE_GAME or not self.game or (self.bug.held and self.bug.loaded):
            return 0  # an opened report stays at its frame
        var m = self.game.take()
        var wrote: Int32 = 0
        self.bug.ran(suspended(reason))
        if m.on_suspend(reason) and m.save_version() > 0 and self._write_autosave(m):
            wrote = 1
        self.game = m^
        return wrote

    def tell_meshes(mut self) raises:
        """Give the game the meshes it has not heard of yet (GameMode.on_mesh), in arrival order."""
        if not self.game:
            return
        while self.meshes_told < len(self.meshes_in):
            var k = self.meshes_told
            self.meshes_told += 1
            var m = self.game.take()
            var failed = String()
            try:
                m.on_mesh(self.mesh_names[k], LOADED_MESH_BASE + k, self.meshes_in[k])
            except e:
                failed = String(e)
            self.game = m^
            if failed.byte_length() > 0:
                raise Error("on_mesh(" + self.mesh_names[k] + "): " + failed)

    def start_game(mut self) raises:
        if not self.game:
            self.game = Self.M.create()
            var sv = self.game.value().save_version()
            if sv > 0:
                # read the autosave slot once so the store knows its files: SaveStore refuses to write a slot it has not looked
                # at. The payload is not applied (load_state stays 0); app_load_autosave asks for it again.
                _ = self.saves.begin_load(String(AUTOSAVE_SLOT), sv)
                _ = self.saves.begin_load_meta(String(AUTOSAVE_SLOT))
                if self.game.value().autosave_on_start():
                    self.load_state = 1  # the read above goes into the game when it arrives (_poll_saves)
            self.scene2d = Scene2D()
            var own = self.game.value().actions_text()
            if own.byte_length() > 0:
                # the game's own action map; a profile that has already arrived is put over it again
                self.controls = Controls.for_game(own)
                self.profile.reapply(self.controls.actions)
            # The game's sounds go through the mixer: each clip is registered as `cueN`, and cue N plays the event of that name (the
            # game's own `audio_events()`, or a default spatial event).
            var clips = self.game.value().sounds(Int(SAMPLE_RATE))
            for i in range(len(clips)):
                _ = self.sim.mixer.add_clip("cue" + String(i + 1), clips[i].copy())
            # An event whose clips are files the shell hands over later (app_load_audio, the pack) waits for them
            # instead of failing the start (#390); app_audio_waiting names what is still missing.
            for ev in parse_events(self.game.value().audio_events()):
                _ = self.sim.mixer.add_event_later(ev.copy())
            self.cue_names = self.game.value().cue_names()
            self.cue_count = max(len(clips), len(self.cue_names))
            self._map_cues()
            var waiting = self.sim.mixer.waiting_text()
            if waiting.byte_length() > 0:
                print("audio: events waiting for their clips:\n" + waiting, end="")
        self.sim.mixer.set_bus_db(BUS_MUSIC, -14.0)  # music sits under the effects by default
        self.sim.scene.set_tone(330.0, 0.0)  # the demo's contact tone is silent while the game plays
        self.mode = MODE_GAME
        self.tell_meshes()  # meshes the shell handed over before the game existed

    def _map_cues(mut self) raises:
        """cue N -> the mixer event the game names for it (`cue_names()`), else `cueN` (a default spatial event on clip `cueN`
        when the game has none); -1 while the event waits for its clips (a cue mapped to -1 is not played). Run again
        when audio files arrive, since a waiting event may have been registered (#390)."""
        self.cue_events = map_cue_events(self.sim.mixer, self.cue_names, self.cue_count)

    def _advance(mut self, dt: Float64) raises:
        """The simulation half of a frame: the game (or the physics demo) takes its step. Nothing runs, and no play time
        counts, while the page is hidden (`app_suspend` 1 until `app_resume`)."""
        if self.loop.background or self.bug.held:
            return
        if self.mode == MODE_GAME:
            var m = self.game.take()
            # the mode goes back into its slot even when the call raises: the next frame takes it again
            var failed = String()
            try:
                self.tel_intent = Intent.idle()
                self._step_mode(m, dt)
                self.play_ms += dt * 1000.0
                self._telemetry_frame(m, dt)
                if m.autosave_due() and m.save_version() > 0:
                    _ = self._write_autosave(m)
            except e:
                failed = String(e)
            self.game = m^
            if failed.byte_length() > 0:
                self.bug.error = failed
                raise Error(failed)
        else:
            self.sim.step(dt)

    def step_only(mut self, dt: Float64) raises:
        """A frame with no drawing and no presenting (`window.game.step(n, false)`): the packets are read, the game steps, and the
        key edges of this frame end. The GPU is not touched, so it works before the device is ready and under node."""
        self._net(dt)
        self._advance(dt)
        self._end_input()

    def _end_input(mut self):
        """The frame's edges are over; a game that is held has not seen them yet and gets them when it runs on."""
        if not self.bug.held:
            self.input.begin_frame()
            self.input_times.clear()

    def configure_game(mut self, seed: UInt64, scene: String) raises -> Int32:
        """Start the game over in `scene` with `seed` (`?seed=`, `?scene=`). 0 = ok, -1 = the game has no seeds or scenes."""
        self.start_game()
        self.game_frames = 0
        var hidden = self.loop.background  # a restart while the page is hidden stays stopped until `app_resume`
        self.loop = FrameLoop()
        self.loop.background = hidden
        self.event_log.clear()
        self.sim.mixer.rng = Rng(seed)  # the clip and pitch drawn for each play follow the seed, so a replay sounds the same
        if not self.game.value().reset(seed, scene):
            return -1
        give_back(self.sim.mixer, self.sound, self.mixer_was)
        self.videos.stop_all(self.sim.mixer)
        self.video_out = VideoOut()
        self.look.restart()
        self.bug.restarted(seed, scene)
        return 0

    def bug_freeze(mut self, error: String) raises:
        """The report as of this frame, with the settings that differ from the defaults (bindings, accessibility, display)."""
        if self.mode != MODE_GAME:
            raise Error("bug report: no game is running")
        var settings = self.controls.actions.profile() + self.acc.access.rows() + self.display.rows()
        self.bug.freeze(self.game, settings, error)

    def load_report(mut self, data: List[UInt8]) raises -> Bool:
        """Put a fresh game at the report's frame and hold it there (`app_bug_hold` 0 lets it run on). Returns whether its hash
        is the report's. The game running now is kept when the file does not read or does not replay."""
        var report = decode_report(data)
        var m = Self.M.create()
        for k in range(len(self.meshes_in)):
            m.on_mesh(self.mesh_names[k], LOADED_MESH_BASE + k, self.meshes_in[k])
        for k in range(len(self.assets_in)):
            m.on_asset(self.asset_names[k], self.assets_in[k].copy())
        for l in self.listed:
            m.on_listed(l[0], l[1])
        m.set_ui_env(self.acc.ui_env(self.ui_env))
        var loop = FrameLoop()
        var got = reproduce(m, loop, report)
        var vars = vars_after(m, report)
        # what the replayed frames asked of the host is not done again: no sounds, no purchases, no dialogs
        _ = m.cues()
        _ = m.positioned_cues()
        _ = m.haptics()
        _ = m.service_requests()
        _ = m.file_requests()
        self.assets.forget()  # the files are still to come: the replay had none
        self.assets.send_all(m.asset_requests())
        var asked = SoundOut()  # what is still to come of its music and levels is kept, a stream that was played is not
        m.sound(asked)
        asked.fresh = False
        asked.drop_past()
        var films = VideoOut()
        m.video(films)
        films.fresh = False
        films.drop_past()
        self.start_game()
        loop.background = self.loop.background
        self.game = m^
        self.meshes_told = len(self.meshes_in)
        give_back(self.sim.mixer, self.sound, self.mixer_was)
        self.sound = asked^
        self.videos.stop_all(self.sim.mixer)
        self.video_out = films^
        self.look = Look()  # the new game sets its own; the renderers are built again without the old one's
        self.game_renderer = None
        self.photo_renderer = None
        self.font_dirty = True
        self.loop = loop^
        self.game_frames = report.end_frame
        self.event_log.clear()
        self.bug.restarted(report.seed, report.scene)
        self.bug.has_reset = report.has_reset
        if self.bug.rec:
            self.bug.rec.value().frame = report.end_frame
            self.bug.rec.value().vars_before = report.vars_before.copy()
            self.bug.rec.value().vars = vars^
        self.bug.loaded = True
        if report.error.byte_length() > 0:
            self.bug.next = last_frame(report)
            self.game_frames -= 1
        self.input.begin_frame()  # what the page got before is not this game's
        self.input_times.clear()
        _ = self.touches.frame(0.0)
        self.bug.held = True
        var same = got == report.hash or report.error.byte_length() > 0
        self.out_text = (
            String('{"same":') + ("true" if same else "false") + ',"start":' + String(report.start_frame) + ',"shot":' + String(len(report.screenshot)) + ',"end":' + String(report.end_frame)
            + ',"hash":"' + String(got) + '","reported":"' + String(report.hash) + '","seed":"' + String(report.seed)
            + '","scene":' + _json_text(report.scene) + ',"build":' + _json_text(report.build_id) + ',"here":' + _json_text(self.bug.build_id) + ',"sameBuild":'
            + ("true" if report.build_id == self.bug.build_id else "false") + ',"error":' + _json_text(report.error) + ',"note":' + _json_text(report.note)
            + ',"log":' + _json_text(report.log) + ',"settings":' + _json_text(String(from_utf8_lossy=Span(report.settings))) + "}"
        )
        self.bug.bytes = report.screenshot.copy()  # read at `app_bug_ptr`
        return same

    def _console_setup(mut self, m: Self.M) raises:
        if self.console_ready:
            return
        self.console_ready = True
        for spec in m.console_commands():
            self.console.register(spec.copy())
        # the photo settings (game/photo_camera.mojo), applied by the host and never passed to the game
        self.console.register(CommandSpec.cvar("photo.focus", False, Float64(self.photo.focus), 0.2, 1000.0))
        self.console.register(CommandSpec.cvar("photo.fstop", False, 0.0, 0.0, 32.0))
        self.console.register(CommandSpec.cvar("photo.exposure", False, 0.0, -4.0, 4.0))
        self.console.register(CommandSpec.cvar("photo.bloom", False, 0.0, 0.0, 4.0))
        self.console.register(CommandSpec.cvar("photo.scale", True, 2.0, 1.0, 8.0))
        self.console.register(CommandSpec.cvar("photo.focal", False, self.photo.lens.target_mm, 12.0, 300.0))
        for i in range(4):  # the game's own post stages' Frame.user numbers in the photo (game/photo_camera.mojo set_user)
            self.console.register(CommandSpec.cvar("photo.user" + String(i), False, 0.0, -1000.0, 1000.0))
        # what to draw of the game's insides (game/debug_draw.mojo): the host's, but GameMode.lines sees it
        self.console.register(CommandSpec("debug", "[shapes contacts joints rays paths lights] [all] [off] [reach m]", 0, 12))
        # #147: a wasm trap at the end of the frame, to test the crash report end to end (a cheat: dev builds only)
        self.console.register(CommandSpec("crash", "", 0, 0, cheat=True))

    def run_console(mut self, mut m: Self.M) raises:
        """The console's lines for this game frame: a loaded replay's first, then the queue, each run before `step`. A
        line the game refuses is printed, not raised; a cheat marks the achievements guard."""
        self._console_setup(m)
        try:
            self.console.due(self.game_frames)
        except e:
            self.console.print_line(String(e))
        for line in self.console.take():
            self.tel_lines.append("console: " + line.text())
            if line.name == "crash":
                self.crash_due = True
                continue
            if line.name.startswith("photo."):
                self._photo_set(line.name, Float32(line.number(0)))
                continue
            self.bug.ran(line)
            try:
                var answer = self.debug.command(line.args) if line.name == "debug" else m.run_command(line)
                if answer.byte_length() > 0:
                    self.console.print_line(answer)
            except e:
                self.console.print_line(String(e))
        if m.cheated():
            self.achievements.mark_cheated()

    def _photo_set(mut self, name: String, v: Float32) -> Float32:
        if name == "photo.focus":
            return self.photo.set_focus(v)
        if name == "photo.fstop":
            return self.photo.set_fstop(v)
        if name == "photo.exposure":
            return self.photo.set_exposure(v)
        if name == "photo.bloom":
            return self.photo.set_bloom(v)
        if name == "photo.focal":
            return self.photo.set_focal(v)
        for i in range(4):
            if name == "photo.user" + String(i):
                return self.photo.set_user(i, v)
        return Float32(self.photo.set_scale(Int(v)))

    def toggle_photo(mut self, m: Self.M):
        if self.photo.active:
            self.photo.leave()
        else:
            self.photo.enter(self.acc.camera(m.camera()))

    def _step_mode(mut self, mut m: Self.M, dt: Float64) raises:
        """One frame of a game: read the keys, run the console's lines, step it (at most 0.1 s, so a hidden tab does not
        fast-forward), play its cues. With the console open the keys type into it; in photo mode the game is not
        stepped and the keys fly the free camera."""
        self.lic_dt_ms = Float32(min(dt, 0.1) * 1000.0)
        if self.licenses.is_open:
            # kept until the screen is drawn: a host that draws only some frames (?offscreen) loses no key or wheel step
            var nav = self._licenses_nav()
            if nav is not None:
                self.lic_nav = nav
            self.lic_wheel -= Float32(self.input.scroll_y)
        if self.input.is_key_just_pressed(KEY_GRAVE):
            self.console.toggle()
        elif self.console.open:
            self.console.type_text(typed_text(self.input))
            if self.input.is_key_just_pressed(KEY_BACKSPACE):
                self.console.backspace()
            if self.input.is_key_just_pressed(KEY_ENTER):
                self.console.enter(self.game_frames)
        if self.input.is_key_just_pressed(KEY_F9):
            self.toggle_photo(m)
        if self.photo.active and self.input.is_key_just_pressed(KEY_F8):
            self.photo_want = True
        self.run_console(m)
        var frame = read_frame(self.input)
        frame.dt_ms = min(dt, 0.1) * 1000.0
        self.input_times.apply(frame)
        var input = self.controls.poll_input(frame, pointer_state(self.input, Float64(self.width), Float64(self.height), self.input_times))
        # an action named `licenses` in the game's map opens and closes the licenses screen (#370); no game code needed
        # not while the console is open: its keys are typing (L in a command)
        var lic_key = not self.console.open and self.controls.actions.pressed("licenses")
        if lic_key and self.licenses.is_open:
            self.licenses.close()
            input = GameInput()  # the press that closed it is not the game's
        elif lic_key:
            self.licenses.open()
            self.lic_nav = None
        # the consent screen (#147): opened once on the first launch with a collector, then by the `privacy` action
        if self.telem.wants_prompt() and not self.consent.is_open:
            self.consent.open(self._consent_state())
            input = GameInput()
        var priv_key = not self.console.open and self.controls.actions.pressed("privacy")  # O in a command types
        if priv_key and self.consent.is_open:
            self.consent.close()
            input = GameInput()
        elif priv_key:
            self.consent.open(self._consent_state())
        # A press waits for the screen's next drawing, as the keys and the wheel do: a host that draws only some frames
        # (?offscreen draws when a capture is asked for; a frame whose surface is not ready draws nothing) would
        # otherwise lose a click whose down and up both fell between two drawn frames (#147, scripts/consent_tap_probe.mjs)
        if (self.consent.is_open or self.licenses.is_open) and self.input.is_mouse_button_just_pressed(MOUSE_LEFT):
            self.ui_press = True
        if self.consent.is_open:
            # keys and buttons act in the step (a frame that is not drawn still takes them); the pointer acts when drawn
            self.apply_consent_choice(self.consent.navigate(self._consent_nav()))
            return  # the game stands still under the question
        if self.licenses.is_open:
            return  # the game stands still under the screen, as in photo mode: no step, no game frame, no cues
        var touches = self.touches.frame(frame.dt_ms)
        if self.console.open or self.licenses.is_open:
            input = GameInput()  # the keys are typing, or reading the licenses
        input.touches = touches^
        input.touch_ms = self.touches.now_ms()
        input.audio = self.audio_clock
        var intent = input.intent
        if not self.photo.active:
            self.tel_intent = intent
        if self.photo.active:
            var up = Real(0)
            var zoom = Real(0)
            if not self.console.open:
                up = Real(1 if self.input.is_key_pressed(KEY_E) else 0) - Real(1 if self.input.is_key_pressed(KEY_Q) else 0)
                zoom = Real(1 if self.input.is_key_pressed(KEY_Z) else 0) - Real(1 if self.input.is_key_pressed(KEY_X) else 0)
            self.photo.zoom(zoom, min(dt, 0.1))
            self.photo.move(intent.forward, intent.right, up, intent.look_dx, intent.look_dy, min(dt, 0.1))
            return  # the simulation stands still: no step, no game frame, no cues
        m.service_results(self.services.status(), self.services.collect())
        for r in self.files.collect():
            m.file_result(r)
        var arrived = self.assets.collect()
        while len(arrived) > 0:
            m.asset_result(arrived.pop(0))
        self.texts.deliver(m)
        # the screen and the player's settings before the step too, not only before drawing: a game that lays out its
        # controls in step_input (the editor) gets them in a shell that does not draw (node, the touch checks)
        var env = self.acc.ui_env(self.ui_env)
        env.high_contrast = self.high_contrast
        m.set_ui_env(env)
        var step_dt = min(dt, 0.1)
        if self.bug.next:
            var f = self.bug.next.take()
            for c in f.commands:
                self.bug.ran(c)
                run_line(m, c)
            input = f.input.copy()
            step_dt = f.dt
        self.bug.before_frame(m, self.loop, input, step_dt)
        _ = self.loop.advance_input(m, input, step_dt)
        self.services.send_all(m.service_requests())
        self.files.send_all(m.file_requests())
        self.assets.send_all(m.asset_requests())
        self.texts.sync(m)
        if m.licenses_request():
            self.licenses.open()
            self.lic_nav = None
        self.controls.apply(input)
        self.game_frames += 1
        self.stats.add(SEG_PHYSICS, m.physics_ns())  # inside the step segment; -1 (not measured) records nothing
        self.stats.add(SEG_AI, m.ai_ns())
        var gc = m.counters()
        self.stats.set_counter(CTR_PARTICLES, gc.particles)
        self.stats.set_counter(CTR_BODIES, gc.bodies)
        self.stats.set_counter(CTR_AI_AGENTS, gc.ai_agents)
        # The listener is the camera: its position, the direction it looks along and its up axis (the mixer's spatializers
        # place every positioned voice relative to it).
        var cam = m.camera()
        var fwd = cam.forward()
        var up = cam.up()
        self.sim.mixer.set_listener(
            Float32(cam.position[0]), Float32(cam.position[1]), Float32(cam.position[2]),
            Float32(fwd[0]), Float32(fwd[1]), Float32(fwd[2]), Float32(up[0]), Float32(up[1]), Float32(up[2]),
        )
        for cue in m.cues():
            self.event_log.append(self.game_frames)
            self.event_log.append(cue)
            if cue > 0 and cue < len(self.cue_events) and self.cue_events[cue] >= 0:
                _ = self.sim.mixer.play_event(self.cue_events[cue], flat=True)  # no position: heard from the center
                self.acc.heard(self.sim.mixer, self.cue_events[cue])
        for c in m.positioned_cues():
            if c.logged:
                self.event_log.append(self.game_frames)
                self.event_log.append(c.cue)
            if c.cue > 0 and c.cue < len(self.cue_events) and self.cue_events[c.cue] >= 0:
                _ = self.sim.mixer.play_event(self.cue_events[c.cue], c.x, c.y, c.z, c.gain_db, False, c.vx, c.vy, c.vz)
                self.acc.heard(self.sim.mixer, self.cue_events[c.cue])
        hear_streams(self.sim.mixer, self.sound)  # one may have ended since the last frame
        m.sound(self.sound)
        self.sound.fresh = False
        apply_sound(self.sim.mixer, self.sound, self.mixer_was)
        self.videos.tell(self.video_out)
        self.video_out.screens.clear()
        m.video(self.video_out)
        self.video_out.fresh = False
        self.videos.apply(self.video_out, self.sim.mixer)
        self.particles_due = True
        for w in m.haptics():
            self._buzz(w)
        self.acc.step(self.sim.mixer, min(dt, 0.1))

    def _buzz(mut self, steps: List[Int]):
        """One vibration of the game: as a wave on a vibration motor, else as a rumble of the first gamepad at the wave's
        strongest step (weak motor at half) for its whole length. A refused call (bad steps, no device) is dropped."""
        var caps = self.haptics.capabilities()
        if caps & HAP_VIBRATE != 0:
            var bytes = pack_wave(steps)
            if self.haptics.vibrate_wave(UInt64(Int(bytes.unsafe_ptr())), len(steps) // 2) == 0:
                self.haptics_played += 1
            _ = len(bytes)
        elif caps & HAP_RUMBLE != 0:
            var total = 0
            var top = 0
            for i in range(len(steps) // 2):
                total += steps[2 * i]
                top = max(top, steps[2 * i + 1])
            if top > 0 and self.haptics.rumble(0, top, top // 2, max(1, min(total, 5000))) == 0:
                self.haptics_played += 1

    def _licenses_nav(self) -> Optional[NoticeNav]:
        """This frame's keys and gamepad buttons as the licenses screen's NAV_*: Escape (Android's Back) or B closes it, the
        arrows and the d-pad scroll by lines (Up / Down) or move between sections (Left / Right, the shoulder buttons), Page
        Up / Down, Home and End."""
        if self.input.is_key_just_pressed(256):  # Escape
            return NoticeNav.close
        if self.input.is_key_just_pressed(266):
            return NoticeNav.page_up
        if self.input.is_key_just_pressed(267) or self.input.is_key_just_pressed(32):  # Page Down, Space
            return NoticeNav.page_down
        if self.input.is_key_just_pressed(268):
            return NoticeNav.home
        if self.input.is_key_just_pressed(269):
            return NoticeNav.end
        if self.input.is_key_just_pressed(263):
            return NoticeNav.prev_section
        if self.input.is_key_just_pressed(262):
            return NoticeNav.next_section
        if self.input.is_key_pressed(265):  # held: keeps scrolling
            return NoticeNav.line_up
        if self.input.is_key_pressed(264):
            return NoticeNav.line_down
        for d in range(GAMEPADS + 1):  # the gamepads and the on-screen pad (VPAD_DEVICE)
            if self.input.is_key_just_pressed(Int32(pad_button_key(d, 1))):  # B / circle
                return NoticeNav.close
            if self.input.is_key_just_pressed(Int32(pad_button_key(d, 4))):  # left shoulder
                return NoticeNav.prev_section
            if self.input.is_key_just_pressed(Int32(pad_button_key(d, 5))):
                return NoticeNav.next_section
            if self.input.is_key_just_pressed(Int32(pad_button_key(d, 6))):  # left trigger
                return NoticeNav.page_up
            if self.input.is_key_just_pressed(Int32(pad_button_key(d, 7))):
                return NoticeNav.page_down
            if self.input.is_key_pressed(Int32(pad_button_key(d, 12))):
                return NoticeNav.line_up
            if self.input.is_key_pressed(Int32(pad_button_key(d, 13))):
                return NoticeNav.line_down
        return None

    def _licenses_list(mut self, env: UiEnv, cancel: Bool) -> DrawList:
        """The licenses screen over the safe area, body text 16 dp at the player's text scale."""
        var ins = env.insets
        var w = Float32(self.width)
        var h = Float32(self.height)
        var area = Rect(ins.left, ins.top, max(w - ins.left - ins.right, Float32(1)), max(h - ins.top - ins.bottom, Float32(1)))
        var size = Float32(16) * env.px_per_dp * env.text_scale
        var mx = Float32(-1.0e6) if cancel else Float32(self.input.mouse_x)
        var my = Float32(-1.0e6) if cancel else Float32(self.input.mouse_y)
        var dl = self.licenses.frame(
            area, size, self.font_metrics, mx, my, self._pointer_down(), self.lic_wheel,
            self.lic_nav, self.lic_dt_ms,
        )
        self.lic_nav = None
        self.lic_wheel = 0
        return dl^

    def _consent_state(self) -> ConsentState:
        var st = self.telem.state()
        return ConsentState.sending if st == Consent.granted else (ConsentState.not_sending if st == Consent.withdrawn else ConsentState.unset)

    def _consent_nav(self) -> Optional[ConsentNav]:
        """This frame's keys and gamepad buttons as the consent screen's CNAV_*: Left / Right, the d-pad and the shoulder
        buttons move the focus; Enter, Space or A presses it; Escape (Android's Back) or B closes without an answer."""
        if self.input.is_key_just_pressed(256):
            return ConsentNav.close
        if self.input.is_key_just_pressed(257) or self.input.is_key_just_pressed(335) or self.input.is_key_just_pressed(32):
            return ConsentNav.press
        if self.input.is_key_just_pressed(263):
            return ConsentNav.left
        if self.input.is_key_just_pressed(262):
            return ConsentNav.right
        for g in range(GAMEPADS):
            if self.input.is_key_just_pressed(Int32(pad_button_key(g, 1))):
                return ConsentNav.close
            if self.input.is_key_just_pressed(Int32(pad_button_key(g, 0))):
                return ConsentNav.press
            if self.input.is_key_just_pressed(Int32(pad_button_key(g, 14))) or self.input.is_key_just_pressed(Int32(pad_button_key(g, 4))):
                return ConsentNav.left
            if self.input.is_key_just_pressed(Int32(pad_button_key(g, 15))) or self.input.is_key_just_pressed(Int32(pad_button_key(g, 5))):
                return ConsentNav.right
        return None

    def _consent_list(mut self, env: UiEnv, cancel: Bool) -> DrawList:
        """The consent screen over the safe area, body text 16 dp at the player's text scale; applies the choice."""
        var ins = env.insets
        var w = Float32(self.width)
        var h = Float32(self.height)
        var area = Rect(ins.left, ins.top, max(w - ins.left - ins.right, Float32(1)), max(h - ins.top - ins.bottom, Float32(1)))
        var size = Float32(16) * env.px_per_dp * env.text_scale
        var mx = Float32(-1.0e6) if cancel else Float32(self.input.mouse_x)
        var my = Float32(-1.0e6) if cancel else Float32(self.input.mouse_y)
        var dl = self.consent.frame(area, size, self.font_metrics, mx, my, self._pointer_down(), None, self.lic_dt_ms)
        var choice = self.consent.choice
        self.apply_consent_choice(choice)
        return dl^

    def _pointer_down(self) -> Bool:
        """The left button for a screen drawn this frame: held, or pressed since the last frame even if already up. A
        finger's tap reaches the module as a down and an up 50 ms apart (the Android pad, shell/web/app.ts), which a frame
        slower than that (80 ms on the CI emulator) holds both of; the screen still sees the press, then the release.
        `ui_press` keeps a press from frames that were not drawn until the next drawn one."""
        return (
            self.input.is_mouse_button_pressed(MOUSE_LEFT) or self.input.is_mouse_button_just_pressed(MOUSE_LEFT)
            or self.ui_press
        )

    def apply_consent_choice(mut self, choice: Optional[ConsentChoice]):
        """Send: a new random install id, the record written, the crash context armed on the next frame (already
        sending: nothing changes, the id stays). Don't send: the queue, the id and the context dropped, the host's
        crash capture disarmed."""
        if choice == ConsentChoice.send and self.telem.state() != Consent.granted:
            var r = random_bytes(16)
            if len(r) == 16:
                var a = UInt64(0)
                var b = UInt64(0)
                for i in range(8):
                    a |= UInt64(r[i]) << UInt64(8 * i)
                    b |= UInt64(r[8 + i]) << UInt64(8 * i)
                _ = self.telem.grant(install_id_from(a, b))
        elif choice == ConsentChoice.dont_send:
            self.telem.withdraw()
            _ = os_crash_arm(0, 0)

    def _telemetry_frame(mut self, mut m: Self.M, dt: Float64) raises:
        """After the game's step: its events and log lines, the shell's own, the black box and the crash context
        (game/telemetry_host.mojo); then the console's `crash` command, if it ran."""
        self.tel_ms += min(dt, 0.1) * 1000.0
        var out = TelemetryOut()
        m.telemetry(out)
        var events = self.tel_events^
        self.tel_events = List[TelEvent]()
        events.extend(out.events.copy())
        var lines = self.tel_lines^
        self.tel_lines = List[String]()
        lines.extend(out.lines.copy())
        self.bug.logged(lines)
        var ms = Int(self.tel_ms)
        if self.crash_due:
            self.telem.last_arm_ms = -1000000  # pack the context with this frame's lines (the console's `crash`) before the trap
        var snap = m.save_state() if self.telem.arm_due(ms) else List[UInt8]()
        self.telem.frame(self.game_frames, ms, min(dt, 0.1) * 1000.0, self.tel_intent, events, lines, snap)
        if self.telem.armed():
            _ = os_crash_arm(self.telem.rep.context_ptr(), UInt64(self.telem.rep.context_len()))
        if self.crash_due:
            self.crash_due = False
            # kept in a field: a load whose value is unused may be removed by the optimizer, and with it the trap
            self.crash_sink = Int(_crash_now(CRASH_ADDRESS + UInt64(self.game_frames & 1)))

    def _console_height(self) -> Float32:
        """How much of the window's top the console covers, in pixels; 0 while it is closed."""
        return CONSOLE_LINE * Float32(len(self.console.lines) + 1) + 12 if self.console.open else Float32(0)

    def page_panel(self, game: String) -> String:
        """What the page draws over the canvas: `game` (GameMode.page_panel), how much of the window's top the console covers,
        and where the frame times (F3) lie, which the page's HTML lets through. "" when there is nothing to draw, and under a
        screen of the shell's own, which that HTML would hide."""
        if not game or self.photo.active or self.licenses.is_open or self.consent.is_open:
            return String()
        ref r = self.perf_rect
        var dim = String("[") + String(r.x) + "," + String(r.y) + "," + String(r.w) + "," + String(r.h) + "]" if self.perf_shown else String("null")
        return String('{"above":') + String(self._console_height()) + ',"dim":' + dim + ',"panel":' + game + "}"

    def _console_list(self, width: Float32) -> DrawList:
        """The console panel: its last lines and the line being typed, across the top of the frame."""
        var dl = DrawList()
        comptime if CONSOLE_BUILT:
            if self.console.open:
                var size = CONSOLE_TEXT
                var lh = CONSOLE_LINE
                var n = len(self.console.lines)
                dl.fill(Rect(0, 0, width, self._console_height()), Color(0.02, 0.03, 0.05, 0.88))
                for i in range(n):
                    dl.text(Rect(8, 6 + lh * Float32(i), width - 16, lh), self.console.lines[i], Color(0.85, 0.9, 1.0, 1.0), size)
                dl.text(Rect(8, 6 + lh * Float32(n), width - 16, lh), "] " + self.console.edit + "_", Color(1.0, 1.0, 0.6, 1.0), size)
        return dl^

    def _count_memory(mut self):
        """The asset categories of `memory` from where the data is kept."""
        self.memory.font_bytes = len(self.font_data)
        self.memory.audio_bytes = self.sim.mixer.clip_bytes() + self.sim.mixer.stream_bytes()
        var mesh = 0
        for m in self.meshes_in:
            # the .lmesh arrays, then the draw arrays (positions, normals, uv, u32 indices) per renderer that holds them
            mesh += 4 * (len(m.pos) + len(m.nrm) + len(m.col_pos)) + 8 * (len(m.idx) + len(m.col_idx)) + len(m.active)
            var per_renderer = 4 * (2 * len(m.pos) + 2 * m.vertices() + len(m.idx))
            mesh += per_renderer * ((1 if self.game_renderer else 0) + (1 if self.photo_renderer else 0))
        self.memory.mesh_bytes = mesh
        var gpu = self.game_renderer.value().tex_bytes if self.game_renderer else 0
        if self.photo_renderer:
            gpu += self.photo_renderer.value().tex_bytes
        if self.hud:
            gpu += self.hud.value().image_bytes
        for t in self.video_textures:
            gpu += t[].gpu_bytes()
        self.memory.texture_gpu_bytes = gpu

    def _draw_photo(mut self, mut m: Self.M, target: WGPUTextureHandle, format: UInt32, aspect: Float32) raises:
        """A photo frame: the free camera through the photo pipeline (app/photo.mojo), no HUD (only the console, when
        open); a capture asked for is drawn at the capture size into its own texture and read back."""
        var view = View(self.photo.pose(), Real(aspect))
        self._take_look(m, view)
        if self.photo_renderer and not look_fits(self.photo_renderer.value(), self.look, self.look_photo):
            self.photo_renderer = None
        if not self.photo_renderer:
            self.photo_renderer = SceneRendererOf[Self.P, PhotoOf[Self.F], Self.A](
                self.boot.device(), format, view, UInt32(self.look.texture_layers()), look_caps(self.look),
            )
            self.look_photo = LookApplied()
            self.photo_renderer.value().add_atlases(self.boot.device(), m.sprite_atlases())
            self.photo_hud = Hud(self.boot.device(), format)
            if len(self.font_data) > 0:
                self.photo_hud.value().set_font(self.boot.device(), self.font_data.copy())
        register_meshes(self.photo_renderer.value(), self.meshes_in)
        self.look_photo.apply(self.photo_renderer.value(), self.boot.device(), self.look)
        apply_photo(self.photo_renderer.value(), self.photo, self._post_user())
        self.photo_renderer.value().reduce_motion = self.acc.access.reduce_motion
        var items = m.scene()
        self.scene2d.begin_frame()
        m.scene2d(self.scene2d)
        self.photo_renderer.value().passes.take_scene2d(self.scene2d)
        var flat = self._take_lines(m, view)
        if self.debug.lights and not self.lines.flat:
            draw_lights(self.lines, self.photo_renderer.value().res)
        self.photo_renderer.value().set_lines(self.boot.device(), self.lines, flat^)
        show_videos(self.photo_renderer.value(), self.boot.device(), self.videos, self.video_out.screens, self.video_textures, aspect, False)
        if self.photo_want and not self.photo_capture:
            self.photo_want = False
            var size = self.photo.capture_size(Int(self.width), Int(self.height))
            var pc = PhotoCapture(self.boot.device(), UInt32(size[0]), UInt32(size[1]), format)
            self.photo_hud.value().set(DrawList(), Float32(size[0]), Float32(size[1]))
            self.photo_renderer.value().passes.swap_particles(self.look.particles)
            self.photo_renderer.value().begin(view.copy())
            for it in items:
                self.photo_renderer.value().push(it)
            try:
                pc.start(self.boot.device(), self.photo_renderer.value(), self.photo_hud.value())
            finally:
                self.photo_renderer.value().passes.swap_particles(self.look.particles)
            self.photo_hud.value().uploaded()
            self.photo_capture = pc^
        self.photo_renderer.value().begin(view.copy())
        for it in items:
            self.photo_renderer.value().push(it)
        self.photo_hud.value().set(self._console_list(Float32(self.width)), Float32(self.width), Float32(self.height))
        self.photo_renderer.value().passes.swap_particles(self.look.particles)
        try:
            self.photo_renderer.value().draw(self.boot.device(), target, self.width, self.height, self.photo_hud.value())
        finally:
            self.photo_renderer.value().passes.swap_particles(self.look.particles)
        self.photo_hud.value().uploaded()

    def _finish_photo(mut self) raises:
        if self.photo_capture and self.photo_capture.value().poll():
            self.photo_png = self.photo_capture.value().png.copy()
            self.photo_capture = None

    def take_photo(mut self, out_ptr: UInt64, cap: UInt64) -> Int32:
        var n = len(self.photo_png)
        if n == 0:
            return 0
        if UInt64(n) > cap:
            return Int32(-n)
        var dst = Pointer[UInt8, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(out_ptr))
        for i in range(n):
            dst.unsafe_offset(i)[] = self.photo_png[i]
        self.photo_png = List[UInt8]()
        return Int32(n)

    def _take_look(mut self, mut m: Self.M, view: View) raises:
        """The game's lights, sky, post numbers, textures and particles of this frame into `look`."""
        self.look.begin_frame()
        var rev = self.look.rev
        m.look(self.look)
        if self.look.rev < rev:  # the game put a new Look in its place
            self.look.after(rev)
        self.look.fresh = False
        self.look.check_lights()
        # a second picture of the same frame (a capture, a thumbnail) and photo mode do not move them
        if self.particles_due:
            step_particles(self.look, view)
        self.particles_due = False

    def _post_user(self) -> SIMD[DType.float32, 4]:
        """The four numbers of the host's stages: the game's when it set them, else the accessibility stages'."""
        if self.look.post_user:
            var u = self.look.post_user.value()
            if isfinite(u[0]) and isfinite(u[1]) and isfinite(u[2]) and isfinite(u[3]):
                return u
        return self.acc.access.post_user(self.acc.frame_dt)

    def _take_lines(mut self, mut m: Self.M, view: View) raises -> Optional[View]:
        """The game's line segments of this frame into `lines`. Returns the 2D scene's camera when they are a 2D scene's."""
        self.lines.clear()
        self.debug.eye = view.eye
        m.lines(self.lines, self.debug)
        if self.lines.flat:
            return flat_view(self.scene2d, view.sy / view.sx)  # as the sprite pass
        return None

    def _line_labels(self, view: View) -> DrawList:
        """The labels of `lines` as HUD text beside their points; none behind the camera or off the picture."""
        var dl = DrawList()
        for l in self.lines.labels:
            var at = view.screen(l.at, Real(self.width), Real(self.height))
            if at[2]:
                dl.text(
                    Rect(Float32(at[0]) + 4, Float32(at[1]) - CONSOLE_LINE / 2, Float32(self.width), CONSOLE_LINE), l.text,
                    Color(l.color[0], l.color[1], l.color[2], l.color[3]), CONSOLE_TEXT,
                )
        if self.lines.dropped > 0 and self.debug.any():
            var y = Float32(self.height) - 2 * CONSOLE_LINE
            dl.text(Rect(8, y, Float32(self.width), CONSOLE_LINE), "debug: " + String(self.lines.dropped) + " lines not drawn, the list is full", Color(1, 0.3, 0.2, 1), CONSOLE_TEXT)
        return dl^

    def _draw_mode(mut self, mut m: Self.M, target: WGPUTextureHandle, format: UInt32, aspect: Float32) raises:
        if self.photo.active:
            self._draw_photo(m, target, format, aspect)
            return
        # a pipeline that draws the scene for a picture of its own proportions (SceneSize) sets the camera's
        var view = View(self.acc.camera(self.loop.camera(m)), Real(scene_aspect[Self.F](Float64(aspect))))
        if self.game_format != format:  # the pipelines are built for one target format
            self.hud = None
            self.game_renderer = None
            self.game_format = format
        if not self.hud:
            self.hud = Hud(self.boot.device(), format)
            if len(self.font_data) > 0:
                self.hud.value().set_font(self.boot.device(), self.font_data.copy())
            var images = m.hud_images()
            if len(images) > 1:
                raise Error("GameMode.hud_images: at most one atlas, got " + String(len(images)))
            if len(images) == 1:
                self.hud.value().set_images(self.boot.device(), image_atlas_of(images[0], images[0].linear), images[0].pixels)
        if self.font_dirty and self.font_metrics:
            m.set_font_metrics(self.font_metrics.value())
            self.font_dirty = False
        var env = self.acc.ui_env(self.ui_env)
        env.high_contrast = self.high_contrast
        m.set_ui_env(env)
        self._take_look(m, view)
        if self.game_renderer and not look_fits(self.game_renderer.value(), self.look, self.look_game):
            self.game_renderer = None
        if not self.game_renderer:
            self.game_renderer = SceneRendererOf[Self.P, Self.F, Self.A](
                self.boot.device(), format, view, UInt32(self.look.texture_layers()), look_caps(self.look),
            )
            self.look_game = LookApplied()
            self.game_renderer.value().add_atlases(self.boot.device(), m.sprite_atlases())
        register_meshes(self.game_renderer.value(), self.meshes_in)
        self.game_renderer.value().begin(view)
        self.game_renderer.value().probe = self.probe_cube
        self.look_game.apply(self.game_renderer.value(), self.boot.device(), self.look)
        self.game_renderer.value().post_user = self._post_user()
        self.game_renderer.value().reduce_motion = self.acc.access.reduce_motion
        # a screen transition (#212); drawn only when the pipeline F has app/transition_post.mojo's stage
        self.game_renderer.value().post_transition = for_access(m.transition(self.acc.access.reduce_motion), self.acc.access.reduce_motion)
        var t = now_ns()
        var items = self.loop.items(m)  # blended between the last two ticks by alpha
        t = self.stats.lap(SEG_SCENE, t)
        for it in items:
            self.game_renderer.value().push(it)
        self.scene2d.begin_frame()
        m.scene2d(self.scene2d)
        self.game_renderer.value().passes.take_scene2d(self.scene2d)
        var flat = self._take_lines(m, view)
        if self.debug.lights and not self.lines.flat:
            draw_lights(self.lines, self.game_renderer.value().res)
        self.game_renderer.value().set_lines(self.boot.device(), self.lines, flat.copy())
        show_videos(self.game_renderer.value(), self.boot.device(), self.videos, self.video_out.screens, self.video_textures, aspect, True)
        t = self.stats.lap(SEG_PUSH, t)
        var f2 = self.input.is_key_pressed(KEY_F2)  # the edge is taken here, so a draw that skips frames cannot miss a tap
        # a cancelled press is let go off the canvas, so the overlay's widget sees no release over itself and makes no click
        var cancel = self.input_times.mouse_cancel[0]
        var over = m.overlay(
            Float32(self.width), Float32(self.height), Float32(-1.0e6) if cancel else Float32(self.input.mouse_x),
            Float32(-1.0e6) if cancel else Float32(self.input.mouse_y), self.input.is_mouse_button_pressed(MOUSE_LEFT),
            f2 and not self.overlay_key_was,
        )
        self.overlay_key_was = f2
        var f3 = self.input.is_key_pressed(KEY_F3)
        if f3 and not self.perf_key_was:
            self.perf_shown = not self.perf_shown
            self.hud.value().key = -1  # the cached HUD no longer matches what is drawn
        self.perf_key_was = f3
        self.acc.captions_into(over, Float32(self.width), Float32(self.height), env, self.font_metrics)
        var con = self._line_labels(flat.value().copy() if flat else view.copy())
        var panel = self._console_list(Float32(self.width))
        for i in range(panel.count()):
            con.cmds.append(panel.cmds[i].copy())
        for i in range(con.count()):
            over.cmds.append(con.cmds[i].copy())
        if self.licenses.is_open:  # over everything the game draws
            var lic = self._licenses_list(env, cancel)
            for i in range(lic.count()):
                over.cmds.append(lic.cmds[i].copy())
        if self.consent.is_open:
            var cl = self._consent_list(env, cancel)
            for i in range(cl.count()):
                over.cmds.append(cl.cmds[i].copy())
        self.ui_press = False  # the screens drawn this frame have seen it
        if self.ui_stress > 0:
            var sl = ui_stress_list(self.ui_stress, Float32(self.width))
            for i in range(sl.count()):
                over.cmds.append(sl.cmds[i].copy())
        if over.count() > 0 or self.perf_shown:  # a panel, a caption or the frame-time overlay is up: the HUD and they are rebuilt every frame
            var list = m.hud(Float32(self.width), Float32(self.height), self.frame_ms)
            for i in range(over.count()):
                list.cmds.append(over.cmds[i].copy())
            if self.perf_shown:
                self._count_memory()
                var pl = perf_overlay(self.stats, 8.0, 8.0, self.memory.lines())
                self.perf_rect = pl.cmds[0].rect()  # its ground
                for i in range(pl.count()):
                    list.cmds.append(pl.cmds[i].copy())
            self.hud.value().set(list, Float32(self.width), Float32(self.height))
        else:
            refresh_hud(self.hud.value(), m, Float32(self.width), Float32(self.height), self.frame_ms)
        t = self.stats.lap(SEG_HUD, t)
        self.game_renderer.value().passes.swap_particles(self.look.particles)
        try:
            self.game_renderer.value().draw(self.boot.device(), target, self.width, self.height, self.hud.value())
        finally:
            self.game_renderer.value().passes.swap_particles(self.look.particles)
        self.hud.value().uploaded()
        _ = self.stats.lap(SEG_DRAW, t)
        self.stats.set_counter(CTR_DRAWS, self.game_renderer.value().counts.draws)
        self.stats.set_counter(CTR_TRIANGLES, self.game_renderer.value().counts.triangles)
        self.stats.set_counter(CTR_TEXTURE_BYTES, self.game_renderer.value().tex_bytes)

    def _draw_scene(mut self, target: WGPUTextureHandle, format: UInt32) raises:
        var aspect = Float32(self.width) / Float32(self.height)
        if self.mode == MODE_GAME:
            var m = self.game.take()
            # the mode goes back into its slot even when the call raises: the next frame takes it again
            var failed = String()
            try:
                self._draw_mode(m, target, format, aspect)
            except e:
                failed = String(e)
            self.game = m^
            if failed.byte_length() > 0:
                raise Error(failed)
            return
        if not self.renderer:
            self.renderer = Renderer(self.boot.device(), format)
        var t = now_ns()
        fill(self.renderer.value(), self.sim, aspect)
        t = self.stats.lap(SEG_SCENE, t)
        self.renderer.value().draw(self.boot.device(), target)
        _ = self.stats.lap(SEG_DRAW, t)

    def _capture(mut self, format: UInt32) raises:
        if self.thumb_every > 0 and self.mode == MODE_GAME:
            self.thumb_count += 1
            if self.thumb_count >= self.thumb_every and not self.want_capture and not self.capture_req and self.capture_ptr == 0:
                self.thumb_count = 0
                self.want_capture = True
                self.thumb_capturing = True
        if self.bug.shot_want and not self.want_capture and not self.capture_req and self.capture_ptr == 0:
            self.bug.shot_want = False
            self.want_capture = True
            self.bug.shot_capturing = True
        if self.want_capture and not self.capture_req:
            # Frames are read back from an app-owned target: headless Chrome cannot read a canvas texture.
            if self.capture and (self.capture_width != self.width or self.capture_height != self.height):
                self.capture = None  # resized since the last capture: the readback buffer and target are the old size
                self.capture_target = None
            if not self.capture:
                self.capture_width = self.width
                self.capture_height = self.height
                self.capture = FrameCapture(self.boot.device(), self.width, self.height)
                self.capture_target = self.boot.device().create_texture(
                    self.width, self.height, 1, format,
                    WGPUTextureUsage.RENDER_ATTACHMENT | WGPUTextureUsage.COPY_SRC,
                    label="capture_target",
                )
            var target = self.capture_target.value().handle().raw
            self._draw_scene(target, format)
            self.capture_req = self.capture.value().capture(self.boot.device(), target)
            self.want_capture = False

    def _finish_capture(mut self) raises:
        if self.capture_req and self.capture_req.value().ready():
            var req = self.capture_req.take()
            var ptr = UInt64(Int(req.take()))
            var stale = self.bug.shot_capturing and self.bug.shot_want  # of a report that was cancelled; the next is asked for
            var fmt = self.surface.format() if not self.offscreen else WGPUTextureFormat.RGBA8Unorm
            var bgra = fmt == WGPUTextureFormat.BGRA8Unorm or fmt == WGPUTextureFormat.BGRA8UnormSrgb
            if stale:
                self.bug.shot_capturing = False
                self.capture.value().unmap()
            elif self.bug.shot_capturing:
                self.bug.shot_from(ptr, Int(self.capture_width), Int(self.capture_height), Int(padded_row_pitch(self.capture_width)), bgra)
                self.capture.value().unmap()
            elif self.thumb_capturing:
                # a thumbnail for the next autosave: shrunk here, the readback is unmapped and the page sees no capture
                self.thumb_capturing = False
                self.thumb = make_thumbnail(ptr, Int(self.capture_width), Int(self.capture_height), Int(padded_row_pitch(self.capture_width)), bgra, THUMB_W, THUMB_H)
                self.capture.value().unmap()
            else:
                self.capture_ptr = ptr

    def frame(mut self, dt: Float64) raises -> Int32:
        """0 while the GPU is still being set up, 1 once a frame was drawn."""
        self.stats.begin()
        self.stats.interval(dt * 1000.0)
        var t0 = now_ns()
        var rc = self._frame(dt)
        # input to frame (#200): the oldest press this frame read happened `dt - t` before the frame started, and the frame's
        # commands are out now (the display's own scan-out is not in it: the browser does not report it)
        var first = self.input_times.earliest_ms()
        if first >= 0.0:
            var ms = max(dt * 1000.0 - first, 0.0)
            self.stats.input_latency(Int64(ms * 1.0e6) + Int64(now_ns() - t0))
        # Every frame ends here, drawn or not: a key edge or a pointer movement lasts exactly one frame.
        self._end_input()
        _ = self.stats.lap(SEG_FRAME, t0)
        self.stats.end()
        return rc

    def _frame(mut self, dt: Float64) raises -> Int32:
        var t = now_ns()
        self._net(dt)
        t = self.stats.lap(SEG_NET, t)
        self._advance(dt)
        _ = self.stats.lap(SEG_STEP, t)
        if not self.boot.step():
            return 0
        if self.offscreen:
            # Never touch the canvas: headless Chrome loses the device after a canvas draw.
            if self.mode != MODE_DEMO:
                self._capture(WGPUTextureFormat.RGBA8Unorm)  # the game still can be looked at, with no canvas draw
            self._reference()
            self._finish_capture()
            self._finish_photo()
            return 1
        if not self.configured:
            self.surface.configure(
                self.boot.adapter().handle(), self.boot.device().handle().raw,
                self.width, self.height,
            )
            self.configured = True
        t = now_ns()
        var tex = self.surface.get_current_texture()
        t = self.stats.lap(SEG_PRESENT, t)
        if tex.is_renderable():
            self._draw_scene(tex.texture, self.surface.format())
            self._capture(self.surface.format())
            t = now_ns()
            self.surface.present()
            _ = self.stats.lap(SEG_PRESENT, t)
            self.frames += 1
        self._reference()
        self._finish_capture()
        self._finish_photo()
        return 1


comptime App = AppOf[ShellGame, ShellPasses, ShellPost, ShellAux]
"""The shell the C-ABI exports: the build's game (`ShellGame`: the demo game, or the editor in `build/editor.wasm`) and the
passes and post stages it is drawn with, all four named by the build's shell_game.mojo."""


comptime CRASH_ADDRESS = UInt64(0) - (UInt64(1) << 36)
"""The wasm address the console's `crash` loads: 2^64 - 2^36, past any linear memory. A native build without bounds checks
adds it to the memory's base, which wraps to 64 GiB below the base: an unmapped, canonical host address wherever the base
is. The address 2^36 used before (#444) landed above 2^47 when the base was high (no ASLR, or a high ASLR draw): a
non-canonical address, a general protection fault, and a SIGSEGV whose address is 0."""


@no_inline
def _crash_now(address: UInt64) -> UInt8:
    """A load at `address` (`CRASH_ADDRESS` for the console's `crash`, #147): a trap on the web; in a native build without
    bounds checks, a SIGSEGV at the base plus that address (mod 2^64) inside app_frame, which the shell reports."""
    var p = Pointer[UInt8, MutAnyOrigin](unsafe_from_address=Int(address))
    return p[]  # CRASH-LINE


def _app(handle: UInt64) -> Pointer[App, MutUnsafeUntrackedOrigin]:
    return Pointer[App, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(handle))


@export
def app_init(selector: UInt64, selector_len: UInt64, width: UInt32, height: UInt32) abi("C") -> UInt64:
    """Create the app on the canvas matching `selector` (UTF-8, not NUL-terminated). 0 on failure."""
    try:
        var bytes = Span(
            unsafe_ptr=Pointer[UInt8, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(selector)),
            length=Int(selector_len),
        )
        var p = raw_alloc[App](1)
        p.unsafe_write(App(String(StringSpan(unsafe_from_utf8=bytes)), width, height))
        return UInt64(Int(p))
    except e:
        print("app_init:", e)
        return 0


@export
def app_frame(app: UInt64, dt: Float64) abi("C") -> Int32:
    """Advance one frame. 0 = setting up, 1 = drew a frame, -1 = error."""
    try:
        return _app(app)[].frame(dt)
    except e:
        print("app_frame:", e)
        return -1


@export
def app_take_export(app: UInt64, out_ptr: UInt64, cap: UInt64) abi("C") -> Int32:
    """A file the game wants saved (`GameMode.take_export`: file name, newline, text, UTF-8) is copied to `out_ptr`, at most
    `cap` bytes, and cleared. Returns its length, 0 when there is none, or -(its length) when `cap` is too small (nothing
    is copied and the file stays for the next call)."""
    return _app(app)[].take_export(out_ptr, cap)


@export
def app_frame_stats(app: UInt64, out_ptr: UInt64) abi("C") -> Int32:
    """Frame timings and counters over the last 300 frames (app/frame_stats.mojo). Writes to `out_ptr`, as u64:
    16 segments x [avg, p50, p95, p99, max ns, frames it ran in] in the order net, step, physics (inside step), scene, push,
    hud, draw, present, frame, ai (inside step), audio, gpu_shadow, gpu_scene, gpu_post, gpu_frame, input (input to frame);
    then 7 counters x [last, avg, max] in the order draw calls, triangles, texture bytes, particles, bodies, ai agents, long
    frames. 16 * 6 + 7 * 3 = 117 u64 (936 bytes). A segment that never ran has count 0. Returns the frames in the ring."""
    return _app(app)[].stats.write(out_ptr)


@export
def app_frame_ring(app: UInt64, out_ptr: UInt64) abi("C") -> Int32:
    """The frames in the ring, oldest first, 23 i64 each: the 16 segment times in ns (-1 = did not run) then the 7
    counters. Room for 300 frames is 55200 bytes. Returns the number of frames written (scripts/frame_trace.py)."""
    return _app(app)[].stats.write_ring(out_ptr)


@export
def app_input(
    app: UInt64, kind: Int32, key: Int32, action: Int32, mods: Int32, x: Float64, y: Float64
) abi("C"):
    """A DOM event, already translated to the GLFW codes InputState uses. Dropped while the game is held (`app_bug_hold`)."""
    var a = _app(app)
    if a[].bug.held:
        return
    a[].input_times.note_press(a[].input, kind, key, action)
    var act = a[].input_times.record(kind, key, action, -1.0)  # a cancel (ACTION_CANCEL) is an up for InputState
    a[].input.process_event(MojoInputEvent(kind, key, act, mods, x, y))


@export
def app_input_at(
    app: UInt64, kind: Int32, key: Int32, action: Int32, mods: Int32, x: Float64, y: Float64, t_ms: Float64
) abi("C"):
    """`app_input` with the event's time: ms since the start of the window of input the next frame consumes (the shell's
    `event.timeStamp` minus the time of the frame before). A press keeps the time of its first down in the frame
    (`GameInput.press_ms`, docs/input.md)."""
    var a = _app(app)
    if a[].bug.held:
        return
    a[].input_times.note_press(a[].input, kind, key, action)
    var act = a[].input_times.record(kind, key, action, t_ms)
    a[].input.process_event(MojoInputEvent(kind, key, act, mods, x, y))


@export
def app_resize(app: UInt64, width: UInt32, height: UInt32) abi("C"):
    var a = _app(app)
    a[].width = width
    a[].height = height
    a[].configured = False


@export
def app_audio_render(app: UInt64, dst_ptr: UInt64, frames: UInt32) abi("C") -> Int32:
    """Mix `frames` stereo f32 frames into `dst_ptr`. 0 = ok."""
    try:
        var a = _app(app)
        var dst = Pointer[Float32, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(dst_ptr))
        var t0 = now_ns()
        a[].sim.render_audio(Int(frames))
        for i in range(Int(frames) * 2):
            dst.unsafe_offset(i)[] = a[].sim.pcm[i]
        a[].stats.add_audio(Int64(now_ns() - t0))
        return 0
    except e:
        print("app_audio_render:", e)
        return -1


@export
def app_destroy(app: UInt64) abi("C"):
    var p = _app(app)
    _ = p.unsafe_take_pointee()
    p.unsafe_free()


@export
def app_contacts(app: UInt64) abi("C") -> Int32:
    """Contact events seen since init."""
    return Int32(_app(app)[].sim.contacts)


@export
def app_body_count(app: UInt64) abi("C") -> Int32:
    return Int32(len(_app(app)[].sim.world.bodies()))


@export
def app_request_capture(app: UInt64) abi("C"):
    """Capture the next drawn frame; poll app_capture_ptr for the pixels."""
    _app(app)[].want_capture = True


@export
def app_capture_ptr(app: UInt64) abi("C") -> UInt64:
    """Address of the captured pixels in wasm memory, 0 until ready (rows are app_capture_pitch bytes)."""
    return _app(app)[].capture_ptr


@export
def app_capture_pitch(app: UInt64) abi("C") -> UInt32:
    """Bytes per row of the captured frame: of the size it was captured at, not the current one."""
    var a = _app(app)
    return padded_row_pitch(a[].capture_width if a[].capture_width > 0 else a[].width)


@export
def app_capture_release(app: UInt64) abi("C"):
    """Unmap the captured frame so another capture can follow."""
    var a = _app(app)
    if a[].capture_ptr != 0:
        a[].capture.value().unmap()
        a[].capture_ptr = 0


@export
def app_format(app: UInt64) abi("C") -> UInt32:
    """The surface's texture format (WGPUTextureFormat); the capture has the same layout."""
    return _app(app)[].surface.format()


@export
def app_reference_request(app: UInt64, frames: Int32) abi("C"):
    """Render the reproducible reference frame (fresh sim, `frames` steps) for the native/web pixel parity."""
    _app(app)[].reference_frames = Int(frames)


@export
def app_reference_ptr(app: UInt64) abi("C") -> UInt64:
    """Address of the reference pixels (RGBA8, rows of app_reference_pitch bytes), 0 until ready."""
    return _app(app)[].reference_ptr


@export
def app_reference_pitch(app: UInt64) abi("C") -> UInt32:
    """Bytes per row of the reference frame; 0 before app_reference_request has started one."""
    var a = _app(app)
    if not a[].reference:
        return 0
    return a[].reference.value().pitch()


@export
def app_particles_request(app: UInt64) abi("C"):
    """Render the particle frame (app/particle_frame.mojo, 480 x 270) for the native/web pixel parity (#121)."""
    _app(app)[].particles_requested = True


@export
def app_particles_ptr(app: UInt64) abi("C") -> UInt64:
    """Address of the particle frame's pixels (RGBA8, rows of app_particles_pitch bytes), 0 until ready."""
    return _app(app)[].particles_ptr


@export
def app_particles_pitch(app: UInt64) abi("C") -> UInt32:
    """Bytes per row of the particle frame; 0 before app_particles_request has started it."""
    var a = _app(app)
    if not a[].particle_reference:
        return 0
    return a[].particle_reference.value().pitch()


@export
def app_tier2_request(app: UInt64) abi("C"):
    """Render the tier 2 frame (app/tier2_frame.mojo: terrain, decals, trails; 480 x 270) for the pixel parity (#140)."""
    _app(app)[].tier2_requested = True


@export
def app_tier2_ptr(app: UInt64) abi("C") -> UInt64:
    """Address of the tier 2 frame's pixels (RGBA8, rows of app_tier2_pitch bytes), 0 until ready."""
    return _app(app)[].tier2_ptr


@export
def app_tier2_pitch(app: UInt64) abi("C") -> UInt32:
    """Bytes per row of the tier 2 frame; 0 before app_tier2_request has started it."""
    var a = _app(app)
    if not a[].tier2_reference:
        return 0
    return a[].tier2_reference.value().pitch()


@export
def app_tier3_request(app: UInt64, scene: UInt32, w: UInt32, h: UInt32, frames: UInt32) abi("C"):
    """Draw tier 3 scene `scene` (app/tier3_frame.mojo: 0 .. 8) `frames` times at w x h on the next frame, then read the
    last one back (#141). Releases the previous read-back. Time it from here to app_tier3_ptr turning non-zero."""
    var a = _app(app)
    if a[].tier3 and a[].tier3_ptr != 0:
        a[].tier3.value().release()
    a[].tier3_ptr = 0
    a[].tier3_failed = False
    a[].tier3_scene = Int(scene)
    a[].tier3_w = w
    a[].tier3_h = h
    a[].tier3_frames = Int(frames)


@export
def app_tier3_ptr(app: UInt64) abi("C") -> UInt64:
    """Address of the requested tier 3 frame's pixels (RGBA8, rows of app_tier3_pitch bytes), 0 until ready."""
    return _app(app)[].tier3_ptr


@export
def app_tier3_pitch(app: UInt64) abi("C") -> UInt32:
    """Bytes per row of the last tier 3 frame; 0 before the first request has run."""
    var a = _app(app)
    if not a[].tier3:
        return 0
    return a[].tier3.value().pitch()


@export
def app_tier3_failed(app: UInt64) abi("C") -> UInt32:
    """1 when the last tier 3 request raised (the message went to the console), else 0."""
    return UInt32(1) if _app(app)[].tier3_failed else UInt32(0)


@export
def app_sprites_request(app: UInt64) abi("C"):
    """Render the 2D frame (app/sprite_frame.mojo: sprites, tilemap, mesh, lights, normal map, shadows; 480 x 270) for
    the pixel parity (#191)."""
    _app(app)[].sprites_requested = True


@export
def app_sprites_ptr(app: UInt64) abi("C") -> UInt64:
    """Address of the 2D frame's pixels (RGBA8, rows of app_sprites_pitch bytes), 0 until ready."""
    return _app(app)[].sprites_ptr


@export
def app_sprites_pitch(app: UInt64) abi("C") -> UInt32:
    """Bytes per row of the 2D frame; 0 before app_sprites_request has started it."""
    var a = _app(app)
    if not a[].sprite_reference:
        return 0
    return a[].sprite_reference.value().pitch()


@export
def app_sprite_bench_start(app: UInt64, scene: UInt32, frames: UInt32) abi("C") -> UInt32:
    """Run scene `scene` of the 2D draw-cost bench (app/sprite_bench.mojo, #191) for `frames` frames now, offscreen at
    1920 x 1080; 1 if it started, 0 before the GPU is ready or on an error. Poll app_sprite_bench_poll for the results."""
    var a = _app(app)
    try:
        if not a[].sprite_bench:
            a[].sprite_bench = SpriteBench(a[].boot.device())
        a[].sprite_bench.value().start(a[].boot.device(), Int(scene), Int(frames))
        return 1
    except e:
        print("app_sprite_bench_start:", e)
        return 0


@export
def app_sprite_bench_poll(app: UInt64) abi("C") -> UInt64:
    """Address of the bench results (SPRITE_BENCH_FIELDS UInt64, app/sprite_bench.mojo) once the last frame was read
    back, else 0."""
    var a = _app(app)
    if not a[].sprite_bench:
        return 0
    try:
        if a[].sprite_bench.value().poll():
            return a[].sprite_bench.value().results_ptr()
    except e:
        print("app_sprite_bench_poll:", e)
    return 0


@export
def app_hud_request(app: UInt64) abi("C"):
    """Render the HUD image frame (app/hud_frame.mojo: images, nine-slice panels, progress bars, image buttons over a
    3D scene; 480 x 270) for the pixel parity (#210)."""
    _app(app)[].hud_requested = True


@export
def app_hud_ptr(app: UInt64) abi("C") -> UInt64:
    """Address of the HUD image frame's pixels (RGBA8, rows of app_hud_pitch bytes), 0 until ready."""
    return _app(app)[].hud_ptr


@export
def app_hud_pitch(app: UInt64) abi("C") -> UInt32:
    """Bytes per row of the HUD image frame; 0 before app_hud_request has started it."""
    var a = _app(app)
    if not a[].hud_reference:
        return 0
    return a[].hud_reference.value().pitch()


@export
def app_post_fx_request(app: UInt64) abi("C"):
    """Render the picture-effects frames (app/post_fx_frame.mojo, 480 x 270) for the native/web pixel parity (#139)."""
    _app(app)[].post_fx_requested = True


@export
def app_post_fx_ptr(app: UInt64, which: Int32) abi("C") -> UInt64:
    """Address of the pixels of frame `which` (0 FXAA + bloom + grade, 1 MSAA 4x + bloom + grade; RGBA8, rows of
    app_post_fx_pitch bytes), 0 until ready."""
    var a = _app(app)
    return a[].post_fx_ptr[Int(which)] if which == 0 or which == 1 else UInt64(0)


@export
def app_post_fx_pitch(app: UInt64) abi("C") -> UInt32:
    """Bytes per row of the picture-effects frames; 0 before app_post_fx_request has started them."""
    var a = _app(app)
    if not a[].post_fx_frames:
        return 0
    return a[].post_fx_frames.value().pitch()


@export
def app_probe_cube(app: UInt64, mode: Int32) abi("C"):
    """The centre probe, for the frame check: 0 off, 1 a rigid unit cube (A.2), 2 a skinned cube with the
    identity joint, 3 a skinned cube with its joint turned 20 degrees about Y (B3)."""
    _app(app)[].probe_cube = Int(mode)


@export
def app_skin_start(app: UInt64) abi("C"):
    """B2 on the web: the synthetic scene through the CPU reference and through the GPU compute path. The GPU result
    is collected by app_skin_result, which the page polls."""
    var a = _app(app)
    try:
        var scene = synthetic_scene()
        var cpu = CpuSkinning()
        a[].skin_cpu = cpu.skin(a[].boot.device(), scene.palette, scene.rest, scene.joints, scene.weights)
        var gpu = GpuSkinning(a[].boot.device())
        a[].skin_job = gpu.submit(a[].boot.device(), scene.palette, scene.rest, scene.joints, scene.weights)
        a[].skin_max = -1.0
    except e:
        print("app_skin_start:", e)
        a[].skin_max = -2.0


@export
def app_skin_result(app: UInt64) abi("C") -> Float64:
    """-1 while the GPU job is pending, -2 if it failed, else max |GPU - CPU| over the B2 scene."""
    var a = _app(app)
    if a[].skin_max != -1.0:
        return a[].skin_max
    if not a[].skin_job:
        return -2.0
    if not a[].skin_job.value().ready():
        return -1.0
    try:
        var job = a[].skin_job.take()
        var gpu = job.collect()
        var worst = 0.0
        for v in range(len(gpu)):
            for c in range(3):
                var d = Float64(a[].skin_cpu[v][c] - gpu[v][c])
                if d < 0.0:
                    d = -d
                if d > worst:
                    worst = d
        a[].skin_max = worst
    except e:
        print("app_skin_result:", e)
        a[].skin_max = -2.0
    return a[].skin_max


def ui_stress_list(n: Int, width: Float32) -> DrawList:
    """`n` labelled ui/ buttons, 56 x 20 px in rows across the window, from one `Ui` frame: the widget load of the per-frame
    `wgpu*` import count in ui/README.md (#17)."""
    var ui = Ui(Theme.dark())
    ui.begin_frame(-1, -1, False, None)
    var per_row = max(Int(width / 60), 1)
    for i in range(n):
        _ = ui.button(Rect(Float32(i % per_row) * 60, Float32(i // per_row) * 22, 56, 20), "W" + String(i))
    ui.end_frame()
    var out = DrawList()
    out.extend(ui.list)
    return out^


@export
def app_ui_stress(app: UInt64, n: Int32) abi("C"):
    """Draw `n` ui/ buttons over the HUD every frame (0: none), for measuring what a widget costs per frame (`?selftest=uicount`)."""
    _app(app)[].ui_stress = max(Int(n), 0)


@export
def app_offscreen(app: UInt64, on: Int32) abi("C"):
    """On: frames only render the reference, nothing is drawn to the canvas."""
    _app(app)[].offscreen = on != 0


@export
def app_net_send(app: UInt64, ptr: UInt64, length: UInt64) abi("C") -> Int32:
    """Send `length` bytes at `ptr` as one packet through the app's Transport (the host's net_send). 0 = ok."""
    return Int32(_app(app)[].net.send(ptr, Int(length)))


@export
def app_net_packets(app: UInt64) abi("C") -> Int32:
    """Packets received so far through net_poll."""
    return Int32(_app(app)[].net_packets)


@export
def app_net_last_ptr(app: UInt64) abi("C") -> UInt64:
    """Address of the newest received packet (app_net_last_len bytes)."""
    return UInt64(Int(_app(app)[].net_rx.unsafe_ptr()))


@export
def app_net_last_len(app: UInt64) abi("C") -> Int32:
    return Int32(_app(app)[].net_len)


@export
def app_set_mode(app: UInt64, mode: Int32) abi("C") -> Int32:
    """0 = the physics demo (what the selftests and parity gates compare), 1 = the game. 0 = ok."""
    try:
        var a = _app(app)
        if mode == MODE_GAME:
            a[].start_game()
        else:
            a[].mode = MODE_DEMO
        return 0
    except e:
        print("app_set_mode:", e)
        return -1


@export
def app_mesh_hash() abi("C") -> UInt64:
    """The mesh draw-list hash of the fixed probe scene (app/mesh_pass.mojo mesh_probe_hash). No app handle needed."""
    try:
        return mesh_probe_hash()
    except e:
        print("app_mesh_hash:", e)
        return 0


@export
def app_game_hash(app: UInt64) abi("C") -> UInt64:
    """The game state's hash, for comparing runs."""
    var a = _app(app)
    return a[].game.value().hash() if a[].game else 0


@export
def app_load_font(app: UInt64, ptr: UInt64, length: UInt64) abi("C") -> Int32:
    """Hand over an `.lfont` file (scripts/assets/convert_font.py, ui/sdf_font.mojo): the HUD draws its text runs from it. The
    bytes are copied, so the page may free its buffer. 0 = ok, -1 = the file does not parse (the HUD keeps drawing no text)."""
    try:
        var a = _app(app)
        var bytes = List[UInt8](length=Int(length), fill=0)
        var src = Pointer[UInt8, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(ptr))
        for i in range(Int(length)):
            bytes[i] = src.unsafe_offset(i)[]
        var probe = SdfFont(bytes.copy())  # parse once here so a bad file is reported to the page
        a[].font_metrics = probe.m.copy()
        a[].font_data = bytes^
        a[].font_dirty = True
        a[].hud = None  # rebuilt with the atlas on the next frame
        return 0
    except e:
        print("app_load_font:", e)
        return -1


@export
def app_set_ui(
    app: UInt64, text_scale: Float32, left: Float32, top: Float32, right: Float32, bottom: Float32, locale: Int32, pseudo: Int32,
) abi("C"):
    """The player's UI settings and the window's safe area (`UiEnv`): text scale (clamped by the game to 0.5 .. 2), insets in
    window pixels, the locale index in the game's own list and the pseudo-localization flag. Applied from the next frame."""
    var a = _app(app)
    a[].ui_env = UiEnv(
        text_scale, Insets(left, top, right, bottom), Int(locale), pseudo != 0, keyboard=a[].ui_env.keyboard,
        px_per_dp=a[].ui_env.px_per_dp,
    )


@export
def app_set_density(app: UInt64, px_per_dp: Float32) abi("C"):
    """Window pixels per dp: the web shell's devicePixelRatio, Android's density / 160. The game gets it as
    `UiEnv.px_per_dp` and sizes its touch targets with it (the editor's A2 layout). Not set: 1."""
    _app(app)[].ui_env.px_per_dp = px_per_dp if px_per_dp > 0 else Float32(1)


@export
def app_fills_window(app: UInt64) abi("C") -> Int32:
    """1 when the game asks the shell for a canvas the size of the window, at the screen's pixel density, that follows
    rotation and resizing (`GameMode.fills_window`; the editor); 0 for the shell's own size."""
    var a = _app(app)
    if not a[].game:
        return 0
    return 1 if a[].game.value().fills_window() else 0


@export
def app_set_keyboard(app: UInt64, height: Float32) abi("C"):
    """The on-screen keyboard covers `height` window pixels at the bottom (0: closed). The web shell reports it from
    `visualViewport`, the Android shell from the IME's window inset. The game gets it as `UiEnv.keyboard` and hands it to
    its `Ui` with `set_keyboard`, which moves the focused text field above it (ludens-engine #17)."""
    _app(app)[].ui_env.keyboard = max(height, Float32(0))


@export
def app_suspend(app: UInt64, reason: Int32) abi("C") -> Int32:
    """The page is hidden (reason 1) or being unloaded (2, `pagehide`): input is let go, `GameMode.on_suspend` runs, and the game's
    autosave is written if it asks for one. 1 = an autosave was queued, 0 = none."""
    var a = _app(app)
    a[].tel_lines.append("suspend " + String(reason))
    _ = a[].telem.tel.flush(a[].telem.sink)  # what is queued goes out before the page or the activity may be killed
    return a[].suspend(Int(reason))


@export
def app_wall_clock(app: UInt64, unix_ms: Float64) abi("C"):
    """The page's clock (`Date.now()`), written into the next autosave's metadata as its time (#214). The page sets it before
    `app_suspend`; without it the time is 0."""
    _app(app)[].wall_ms = unix_ms


@export
def app_thumbnail_every(app: UInt64, frames: Int32) abi("C"):
    """Capture a THUMB_W x THUMB_H thumbnail every `frames` drawn game frames (one extra scene draw and a readback each time);
    the next autosave carries the latest one. 0 (the default) captures none: headless runs and tests leave it off."""
    var a = _app(app)
    a[].thumb_every = max(Int(frames), 0)
    a[].thumb_count = 0


@export
def app_play_ms(app: UInt64) abi("C") -> Float64:
    """Play time of the run in ms: game frames since the start, on top of the autosave's when one was read."""
    return _app(app)[].play_ms


def _json_text(s: String) -> String:
    var out = List[UInt8]()
    out.append(34)
    for b in s.as_bytes():
        if b == 34 or b == 92:
            out.append(92)
            out.append(b)
        elif b < 32:
            var hex = String("0123456789abcdef").as_bytes()
            for c in String("\\u00").as_bytes():
                out.append(c)
            out.append(hex[Int(b) >> 4])
            out.append(hex[Int(b) & 15])
        else:
            out.append(b)
    out.append(34)
    return String(unsafe_from_utf8=out)


@export
def app_autosave_meta(app: UInt64) abi("C") -> Int32:
    """The autosave slot's metadata as JSON {"present":B,"generation":N,"saved_at_ms":N,"play_ms":N,"summary":S,
    "thumb_w":N,"thumb_h":N} in the text buffer (as read when the game started, or as the last autosave wrote it). Returns
    the byte length."""
    var a = _app(app)
    var m = a[].autosave_meta.copy()
    a[].out_text = String('{"present":') + String("true" if m.present else "false") + String(',"generation":') + String(m.generation) + String(',"saved_at_ms":') + String(m.saved_at_ms) + String(',"play_ms":') + String(m.play_ms) + String(',"summary":') + _json_text(m.summary) + String(',"thumb_w":') + String(m.thumb_w) + String(',"thumb_h":') + String(m.thumb_h) + String("}")
    return Int32(a[].out_text.byte_length())


@export
def app_resume(app: UInt64, hidden_ms: Float64) abi("C"):
    """Back in the foreground after `hidden_ms` (`GameMode.on_resume`). The loop starts again; its first frame runs at most
    one tick, so the time away is not caught up (FrameLoop.background_resume, #126)."""
    var a = _app(app)
    _ = a[].loop.background_resume()
    if a[].mode == MODE_GAME and a[].game and not (a[].bug.held and a[].bug.loaded):
        a[].bug.ran(resumed(hidden_ms))
        a[].game.value().on_resume(hidden_ms)


@export
def app_load_autosave(app: UInt64) abi("C") -> Int32:
    """Ask for the autosave slot; it is loaded into the game when the file arrives (`app_load_autosave_state`). 0 = asked."""
    var a = _app(app)
    if a[].mode != MODE_GAME or not a[].game:
        return -1
    var v = a[].game.value().save_version()
    if v <= 0:
        return -1
    a[].load_state = 1
    _ = a[].saves.begin_load(String(AUTOSAVE_SLOT), v)
    return 0


@export
def app_load_autosave_state(app: UInt64) abi("C") -> Int32:
    """0 idle, 1 waiting for the file, 2 loaded into the game, -1 failed (no file, damaged, or the game refused it)."""
    return Int32(_app(app)[].load_state)


@export
def app_system_prefs(app: UInt64, reduce_motion: Int32, text_scale_pct: Int32, high_contrast: Int32) abi("C"):
    """The system's preferences, once at start (`prefers-reduced-motion`, the root font size over 16 px as a percent,
    `prefers-contrast: more`). Reduced motion and the text size become the first run's settings when there is no profile file;
    high contrast goes to the game in `UiEnv.high_contrast` every run."""
    var a = _app(app)
    a[].prefs_set = True
    a[].pref_reduce_motion = reduce_motion != 0
    a[].pref_text_scale = Int(text_scale_pct)
    a[].high_contrast = high_contrast != 0


@export
def app_release_input(app: UInt64) abi("C"):
    """The page lost focus: let go of every held key and button (their releases happen elsewhere and never arrive), and
    cancel every finger still down."""
    _app(app)[].input.release_all()
    _app(app)[].touches.release_all()


@export
def app_touch(app: UInt64, id: Int32, action: Int32, x: Float64, y: Float64, t_ms: Float64) abi("C"):
    """One finger's change, for a game that wants raw touches (`app_touch_input`): `id` as the platform numbers it,
    `action` 0 up, 1 down, 2 move, 3 cancel (ui/gesture.mojo TOUCH_*), the position in canvas pixels, `t_ms` ms into
    the window of input the next frame consumes (-1: not known). The game reads them as `GameInput.touches`."""
    if _app(app)[].bug.held:
        return
    _app(app)[].touches.record(Int(id), Int(action), x, y, t_ms)


@export
def app_touch_input(app: UInt64) abi("C") -> Int32:
    """1 when the game wants every finger through `app_touch` (`GameMode.touch_input`) and no on-screen pad, else 0."""
    var a = _app(app)
    if not a[].game:
        return 0
    return 1 if a[].game.value().touch_input() else 0


@export
def app_touch_counts(app: UInt64) abi("C") -> Int64:
    """Touch events accepted since the start, plus dropped (a full queue) times 2^20 and refused times 2^40 (checks)."""
    var t = _app(app)[].touches.copy_counts()
    return Int64(t[0] + (t[1] << 20) + (t[2] << 40))


@export
def app_step(app: UInt64, dt: Float64) abi("C") -> Int32:
    """Advance one frame without drawing (`window.game.step(n, false)`). 1 = ok, -1 = error."""
    try:
        _app(app)[].step_only(dt)
        return 1
    except e:
        print("app_step:", e)
        return -1


@export
def app_configure(app: UInt64, seed: UInt64, scene_ptr: UInt64, scene_len: UInt64) abi("C") -> Int32:
    """Switch to the game and start it over with `seed` and the scene named by the UTF-8 bytes at `scene_ptr` (empty = the
    game's default). 0 = ok, -1 = the game has no seeds or scenes, -2 = error (an unknown scene), printed."""
    try:
        var bytes = Span(
            unsafe_ptr=Pointer[UInt8, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(scene_ptr)),
            length=Int(scene_len),
        )
        return _app(app)[].configure_game(seed, String(StringSpan(unsafe_from_utf8=bytes)))
    except e:
        print("app_configure:", e)
        return -2


@export
def app_state(app: UInt64) abi("C") -> Int32:
    """The game's `state()` JSON, written to the text buffer: returns its byte length (read at app_text_ptr), -1 = no game."""
    var a = _app(app)
    if not a[].game:
        return -1
    a[].out_text = a[].game.value().state()
    return Int32(a[].out_text.byte_length())


@export
def app_page_panel(app: UInt64) abi("C") -> Int32:
    """The panel the page draws itself, as JSON in the text buffer: `{"above":<px of the window's top under the console>,
    "panel":<GameMode.page_panel>}`. Returns its byte length, 0 = nothing to draw now, -1 = no game or the game failed."""
    var a = _app(app)
    if not a[].game:
        return -1
    try:
        a[].out_text = a[].page_panel(a[].game.value().page_panel())
    except e:
        print("page panel:", e)
        return -1
    return Int32(a[].out_text.byte_length())


@export
def app_page_line(app: UInt64, ptr: UInt64, length: UInt64) abi("C") -> Int32:
    """A tap on the panel the page draws: one command line (UTF-8) for the game's next step (GameMode.page_line). 0 = taken,
    -1 = the game refused it (the reason is in the text buffer: app_text_len / app_text_ptr), -2 = no game."""
    var a = _app(app)
    if not a[].game:
        return -2
    try:
        a[].game.value().page_line(_text_of(ptr, length))
        return 0
    except e:
        a[].out_text = String(e)
        return -1


@export
def app_load_audio(app: UInt64, name_ptr: UInt64, name_len: UInt64, ptr: UInt64, length: UInt64) abi("C") -> Int32:
    """Hand over an audio file by name: `<clip>.lsound` registers a clip, `<name>.audio` adds the events of an event asset,
    `<name>.music` adds the tracks of a track list (its layers must be loaded already), `<name>.flac` / `<name>.mp3` registers a
    stream played with `app_stream` (#142; kept compressed, decoded per block). The bytes are copied. 0 = ok, -1 = the file
    does not parse or names something unknown (the error is printed)."""
    try:
        var a = _app(app)
        var name_src = Pointer[UInt8, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(name_ptr))
        var name_bytes = List[UInt8](length=Int(name_len), fill=0)
        for i in range(Int(name_len)):
            name_bytes[i] = name_src.unsafe_offset(i)[]
        var name = String(unsafe_from_utf8=Span(name_bytes))
        var bytes = List[UInt8](length=Int(length), fill=0)
        var src = Pointer[UInt8, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(ptr))
        for i in range(Int(length)):
            bytes[i] = src.unsafe_offset(i)[]
        if name.endswith(".lsound"):
            _ = a[].sim.mixer.add_clip_mono(String(name[byte = 0 : name.byte_length() - 7]), lsound_to_mono(bytes))
            if a[].game:
                a[]._map_cues()  # the clip may have completed a game event that waited for it (#390)
        elif name.endswith(".audio"):
            for ev in parse_events(String(unsafe_from_utf8=Span(bytes))):
                _ = a[].sim.mixer.add_event(ev.copy())
        elif name.endswith(".music"):
            _ = load_music(a[].sim.mixer, String(unsafe_from_utf8=Span(bytes)))
        elif name.endswith(".flac") or name.endswith(".mp3"):
            var dot = name.byte_length() - (5 if name.endswith(".flac") else 4)
            _ = a[].sim.mixer.add_stream(String(name[byte=0:dot]), bytes^)
        else:
            raise Error("unknown audio file type: " + name)
        return 0
    except e:
        print("app_load_audio:", e)
        return -1


@export
def app_list_stream(app: UInt64, name_ptr: UInt64, name_len: UInt64, size: UInt64) abi("C") -> Int32:
    """A packed `<name>.mp3` / `<name>.flac` of `size` bytes. 0 = registered: it is read in pieces while it plays
    (`os_asset_request`), so the host needs only to know the file; 1 = it is small, hand it over whole (`app_load_audio`); -1 = refused (the error is printed)."""
    try:
        if Int(size) <= STREAM_WHOLE_BYTES:
            return 1
        var name = _text_of(name_ptr, name_len)
        if not name.endswith(".flac") and not name.endswith(".mp3"):
            raise Error("not a .mp3 or .flac: " + name)
        var dot = name.byte_length() - (5 if name.endswith(".flac") else 4)
        _ = _app(app)[].sim.mixer.add_stream_file(String(name[byte=0:dot]), name, Int(size))
        return 0
    except e:
        print("app_list_stream:", e)
        return -1


@export
def app_stream_report(app: UInt64) abi("C") -> Int32:
    """The streams as JSON in the text buffer (app_text_ptr; returns its byte length): what each played, how often and how long it
    was silent for want of its file, and the bytes of the file in memory now and at most (app/audio_stream.mojo)."""
    var a = _app(app)
    var out = String("[")
    for i in range(len(a[].sim.mixer.streams)):
        ref s = a[].sim.mixer.streams[i]
        out += String("," if i else "") + '{"name":"' + s.name + '","bytes":' + String(s.compressed_bytes) + ',"playing":' + ("true" if s.playing else "false")
        out += ',"frames":' + String(s.frames_out) + ',"loops":' + String(s.loops) + ',"waits":' + String(s.waits) + ',"late":' + String(s.late_frames)
        out += ',"held":' + String(s.held_bytes()) + ',"peak":' + String(s.peak_bytes) + "}"
    a[].out_text = out + "]"
    return Int32(a[].out_text.byte_length())


@export
def app_list_video(app: UInt64, name_ptr: UInt64, name_len: UInt64, size: UInt64) abi("C") -> Int32:
    """A packed `<name>.webm` of `size` bytes: read in pieces while it plays (`os_asset_request`), so the host needs only to know the
    file. 0 = registered, -1 = refused (the error is printed)."""
    var name = _text_of(name_ptr, name_len)
    if not name.endswith(".webm") or name.byte_length() == 5 or Int(size) <= 0:
        print("app_list_video: not a .webm with something in it:", name)
        return -1
    _app(app)[].videos.files[String(name[byte=0 : name.byte_length() - 5])] = Int(size)
    return 0


@export
def app_video_report(app: UInt64) abi("C") -> Int32:
    """The videos that play as JSON in the text buffer (app_text_ptr; returns its byte length): where each is, where its sound is,
    the pictures shown and left out, and the bytes of the file in memory now and at most (app/video_player.mojo)."""
    var a = _app(app)
    a[].out_text = a[].videos.report(a[].sim.mixer, a[].audio_clock)
    return Int32(a[].out_text.byte_length())


@export
def app_wants_asset(app: UInt64, name_ptr: UInt64, name_len: UInt64) abi("C") -> Int32:
    """Whether the game reads the packed file `<name>.<kind>` itself (`GameMode.wants_asset`): 1 = download it and call
    `app_load_asset`, 0 = skip it. Without a game yet, 0."""
    var a = _app(app)
    if not a[].game:
        return 0
    return 1 if a[].game.value().wants_asset(_text_of(name_ptr, name_len)) else 0


@export
def app_load_asset(app: UInt64, name_ptr: UInt64, name_len: UInt64, ptr: UInt64, length: UInt64) abi("C") -> Int32:
    """Hand the game a packed file it wants (`GameMode.on_asset`), under `<name>.<kind>`. The bytes are copied. 0 = taken,
    -1 = the game could not read it (the error is printed; the game goes on without it), -2 = no game."""
    var a = _app(app)
    if not a[].game:
        return -2
    var name = _text_of(name_ptr, name_len)
    var src = Pointer[UInt8, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(ptr))
    var bytes = List[UInt8](length=Int(length), fill=0)
    for i in range(Int(length)):
        bytes[i] = src.unsafe_offset(i)[]
    try:
        a[].game.value().on_asset(name, bytes.copy())
    except e:
        print("app_load_asset(" + name + "):", e)
        return -1
    a[].asset_names.append(name)
    a[].assets_in.append(bytes^)
    return 0


@export
def app_list_asset(app: UInt64, name_ptr: UInt64, name_len: UInt64, size: UInt64) abi("C") -> Int32:
    """Tell the game of a packed file it did not want at the start (`GameMode.on_listed`), `size` bytes long; it may ask for it
    while it runs (`os_asset_request`). 0 = told, -1 = the game refused it (the error is printed), -2 = no game."""
    var a = _app(app)
    if not a[].game:
        return -2
    var name = _text_of(name_ptr, name_len)
    try:
        a[].game.value().on_listed(name, Int(size))
    except e:
        print("app_list_asset(" + name + "):", e)
        return -1
    a[].listed.append((name, Int(size)))
    return 0


@export
def app_load_mesh(app: UInt64, name_ptr: UInt64, name_len: UInt64, ptr: UInt64, length: UInt64) abi("C") -> Int32:
    """Hand over a packed `.lmesh` (#12; `ludens pack` writes it, `assets/index.txt` names it): it is read and checked
    (game/lmesh.mojo `read_lmesh`), kept, added to the game's renderers, and given to the game (`GameMode.on_mesh`) with
    `name` and its mesh_id: the n-th mesh handed over (from 0) is mesh_id 2 + n. The bytes are copied. Returns the mesh_id,
    or -1 when the file does not parse or the game refuses it (the error is printed; nothing is kept)."""
    try:
        var a = _app(app)
        var name_src = Pointer[UInt8, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(name_ptr))
        var name_bytes = List[UInt8](length=Int(name_len), fill=0)
        for i in range(Int(name_len)):
            name_bytes[i] = name_src.unsafe_offset(i)[]
        var bytes = List[UInt8](length=Int(length), fill=0)
        var src = Pointer[UInt8, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(ptr))
        for i in range(Int(length)):
            bytes[i] = src.unsafe_offset(i)[]
        var mesh = read_lmesh(bytes)
        var name = String(unsafe_from_utf8=Span(name_bytes))
        a[].meshes_in.append(mesh^)
        a[].mesh_names.append(name)
        var id = LOADED_MESH_BASE + len(a[].meshes_in) - 1
        try:
            if a[].game_renderer:
                register_meshes(a[].game_renderer.value(), a[].meshes_in)
            if a[].photo_renderer:
                register_meshes(a[].photo_renderer.value(), a[].meshes_in)
            a[].tell_meshes()
        except e:
            # a renderer that already took it keeps it under an id no later mesh reuses: drop it from both lists so the
            # next mesh is not shifted, and rebuild the renderers on the next frame
            _ = a[].meshes_in.pop()
            _ = a[].mesh_names.pop()
            a[].meshes_told = min(a[].meshes_told, len(a[].meshes_in))
            a[].game_renderer = None
            a[].photo_renderer = None
            raise e^
        return Int32(id)
    except e:
        print("app_load_mesh:", e)
        return -1


@export
def app_mesh_scene_hash(app: UInt64) abi("C") -> UInt64:
    """FNV-1a 64 over the packed meshes and how the game draws them (#12): per mesh handed over, its name, mesh_id and
    `LMesh.content_hash`; then per item of the game's current `scene()` with a packed mesh_id, that id and its position,
    rotation and half extent rounded to 1e-4. Equal on every target for the same pack and inputs (node, native, Android, a
    browser); 0 = no game."""
    try:
        var a = _app(app)
        if not a[].game:
            return 0
        var h = UInt64(0xCBF29CE484222325)
        for k in range(len(a[].meshes_in)):
            for c in a[].mesh_names[k].as_bytes():
                h = (h ^ UInt64(c)) * 0x100000001B3
            h = _fnv_u64(h, UInt64(LOADED_MESH_BASE + k))
            h = _fnv_u64(h, a[].meshes_in[k].content_hash())
        var m = a[].game.take()
        var items = List[DrawItem]()
        var failed = String()
        try:
            items = m.scene()
        except e:
            failed = String(e)
        a[].game = m^
        if failed.byte_length() > 0:
            raise Error(failed)
        for it in items:
            if it.mesh_id < LOADED_MESH_BASE:
                continue
            h = _fnv_u64(h, UInt64(it.mesh_id))
            for v in [Float64(it.pos[0]), Float64(it.pos[1]), Float64(it.pos[2]), Float64(it.qx), Float64(it.qy), Float64(it.qz), Float64(it.qw), Float64(it.half[0]), Float64(it.half[1]), Float64(it.half[2])]:
                var q = v * 10000.0
                h = _fnv_u64(h, UInt64(Int(q + 0.5) if q >= 0.0 else -Int(-q + 0.5)))
        return h
    except e:
        print("app_mesh_scene_hash:", e)
        return 0


def _fnv_u64(h0: UInt64, w: UInt64) -> UInt64:
    var h = h0
    for k in range(8):
        h = (h ^ ((w >> UInt64(8 * k)) & 0xFF)) * 0x100000001B3
    return h


@export
def app_audio_waiting(app: UInt64) abi("C") -> Int32:
    """The game's audio events still waiting for clips (#390), one line each, `<event>: <missing clip> ...`, written to the
    text buffer (read at app_text_ptr); returns its byte length, 0 when none waits."""
    var a = _app(app)
    a[].out_text = a[].sim.mixer.waiting_text()
    return Int32(a[].out_text.byte_length())


@export
def app_music(app: UInt64, name_ptr: UInt64, name_len: UInt64) abi("C") -> Int32:
    """Play the music track `name` from the loaded track list: at once when nothing plays, else from the next bar line. 0 = ok,
    -1 = no such track."""
    var a = _app(app)
    var src = Pointer[UInt8, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(name_ptr))
    var bytes = List[UInt8](length=Int(name_len), fill=0)
    for i in range(Int(name_len)):
        bytes[i] = src.unsafe_offset(i)[]
    guard case .some(id) = a[].sim.mixer.track_id(String(unsafe_from_utf8=Span(bytes))) else:
        return -1
    a[].sim.mixer.music.request_track(id)
    return 0


@export
def app_stream(app: UInt64, name_ptr: UInt64, name_len: UInt64, bus: Int32, gain: Float32, loop: Int32, loop_start: Int32) abi("C") -> Int32:
    """Play the stream `name` (a `.flac` / `.mp3` given to app_load_audio) from its start on `bus` (1 music .. 5 voice) at
    `gain`; `loop` != 0 goes back to frame `loop_start` (48 kHz) at the end. A negative `bus` stops it. 0 = ok, -1 = no such
    stream or a bad bus."""
    try:
        var a = _app(app)
        var src = Pointer[UInt8, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(name_ptr))
        var bytes = List[UInt8](length=Int(name_len), fill=0)
        for i in range(Int(name_len)):
            bytes[i] = src.unsafe_offset(i)[]
        guard case .some(id) = a[].sim.mixer.stream_id(String(unsafe_from_utf8=Span(bytes))) else:
            return -1
        if bus < 0:
            a[].sim.mixer.stop_stream(id)
        else:
            a[].sim.mixer.play_stream(id, Int(bus), gain, loop != 0, Int(loop_start))
        return 0
    except e:
        print("app_stream:", e)
        return -1


@export
def app_set_bus(app: UInt64, bus: Int32, db: Float32, mute: Int32) abi("C") -> Int32:
    """Volume in dB and mute of a bus (0 master, 1 music, 2 sfx, 3 ambience, 4 ui, 5 voice): the per-bus volume settings of
    the accessibility menu. 0 = ok, -1 = no such bus."""
    var a = _app(app)
    if bus < 0 or bus > 5:
        return -1
    # telemetry (#147): a setting changed, key 100 + bus, values in hundredths of a dB (mute as -10000)
    var old = Int(a[].sim.mixer.bus_db[Int(bus)] * 100) if not a[].sim.mixer.bus_mute[Int(bus)] else -10000
    var new = Int(db * 100) if mute == 0 else -10000
    if old != new:
        a[].tel_events.append(TelEvent(EV_SETTING_CHANGED, 0, 0, 100 + Int(bus), [old, new]))
    a[].sim.mixer.set_bus_db(Int(bus), db)
    a[].sim.mixer.set_bus_mute(Int(bus), mute != 0)
    return 0


@export
def app_loudness(app: UInt64, which: Int32) abi("C") -> Float64:
    """Loudness of the master bus in LUFS: 0 = momentary (last 400 ms), 1 = integrated (gated, since the start). -120 = silent."""
    var a = _app(app)
    return a[].sim.mixer.meter.momentary() if which == 0 else a[].sim.mixer.meter.integrated()


@export
def app_events(app: UInt64) abi("C") -> Int32:
    """The sound cues raised since the last call as a JSON array [{"frame":N,"cue":C}, ...] (N counts game frames since
    the game started), written to the text buffer and cleared here. Returns the byte length."""
    var a = _app(app)
    var out = String("[")
    for i in range(0, len(a[].event_log), 2):
        out += String("," if i > 0 else "") + String('{"frame":') + String(a[].event_log[i]) + String(',"cue":') + String(a[].event_log[i + 1]) + String("}")
    a[].event_log.clear()
    a[].out_text = out + String("]")
    return Int32(a[].out_text.byte_length())


def _text_of(ptr: UInt64, length: UInt64) -> String:
    var bytes = Span(unsafe_ptr=Pointer[UInt8, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(ptr)), length=Int(length))
    return String(StringSpan(unsafe_from_utf8=bytes))


@export
def app_rebind(app: UInt64, ptr: UInt64, length: UInt64) abi("C") -> Int32:
    """Rebind from one line of text, `<action>[.<slot>] <source> [take]` (for example `jump key:KeyJ`, `move.up key:KeyI take`),
    or change a player setting, `<action>.<trigger|toggle|invert_x|invert_y|sensitivity> <value>` (`look.invert_y on`), and save
    the profile. 0 = applied. n > 0 = n slots already use that control and nothing changed (their names, space
    separated, are in the text buffer); `take` moves the control here instead. -1 = the line is wrong (printed)."""
    try:
        var a = _app(app)
        var words = List[String]()
        for w in _text_of(ptr, length).split():
            words.append(String(w))
        if len(words) < 2 or len(words) > 3 or (len(words) == 3 and words[2] != "take"):
            raise Error("expected `<action>[.<slot>] <source> [take]`")
        var name, sn = action_and_slot(words[0])
        guard case .some(ai) = a[].controls.actions.index(name) else:
            raise Error("no action `" + name + "`")
        if len(words) == 2 and (sn == "trigger" or sn == "toggle" or sn == "invert_x" or sn == "invert_y" or sn == "sensitivity"):
            a[].controls.actions.set_option(name, sn, words[1])  # a player setting (docs/input.md "Triggers")
            _ = a[].profile.save(a[].controls.actions.profile())
            return 0
        guard case .some(slot) = slot_of(a[].controls.actions.actions[ai].kind, sn) else:
            raise Error("no such slot in `" + words[0] + "`")
        var clash = a[].controls.actions.rebind(name, slot, parse_source(words[1]), len(words) == 3)
        if len(clash) > 0:
            var out = String()
            for i in range(len(clash)):
                out += String(" " if i > 0 else "") + clash[i]
            a[].out_text = out
            return Int32(len(clash))
        _ = a[].profile.save(a[].controls.actions.profile())
        return 0
    except e:
        print("app_rebind:", e)
        return -1


@export
def app_bindings_reset(app: UInt64) abi("C") -> Int32:
    """Every action back to its default bindings and settings; the saved profile is rewritten (empty). 0 = ok."""
    var a = _app(app)
    a[].controls.actions.reset()
    a[].controls.actions.reset_options()
    return a[].profile.save(a[].controls.actions.profile())


@export
def app_prompt(app: UInt64, ptr: UInt64, length: UInt64, device: Int32) abi("C") -> Int32:
    """What to show for an action: `<action>[.<slot>]` on `device` (0 keyboard, 1 mouse, 2 gamepad, 3 on-screen pad), in the
    text buffer (`Space`, `A`, `W`), in the UI locale. Returns its byte length, 0 = no binding on that device, -1 = no such action."""
    var a = _app(app)
    var an, sn = action_and_slot(_text_of(ptr, length))
    guard case .some(ai) = a[].controls.actions.index(an) else:
        return -1
    guard case .some(slot) = slot_of(a[].controls.actions.actions[ai].kind, sn) else:
        return -1
    var dev: InputDevice
    try:
        dev = InputDevice.from_code(Int(device))
    except:
        return 0
    _ = a[].input_loc.set_locale("zh-TW" if a[].ui_env.locale == 1 else "en")
    a[].out_text = prompt_text(a[].controls.actions, a[].input_loc, an, slot, dev)
    return Int32(a[].out_text.byte_length())


@export
def app_action_ms(app: UInt64, ptr: UInt64, length: UInt64) abi("C") -> Float64:
    """When the action named by the UTF-8 bytes went down in the last stepped frame, ms into that frame's window of input
    (`GameInput.press_ms`): -1 when it did not go down, -2 when there is no such action."""
    var a = _app(app)
    var name = _text_of(ptr, length)
    if a[].controls.actions.index(name) is None:
        return -2.0
    return a[].controls.actions.press_ms(name)


@export
def app_text_len(app: UInt64) abi("C") -> Int32:
    """Byte length of the text app_state / app_events / app_rebind / app_prompt last wrote."""
    return Int32(_app(app)[].out_text.byte_length())


@export
def app_text_ptr(app: UInt64) abi("C") -> UInt64:
    """Address of the text app_state / app_events last wrote (not NUL-terminated; valid until the next call of either)."""
    return UInt64(Int(_app(app)[].out_text.unsafe_ptr()))


@export
def app_access_set(app: UInt64, ptr: UInt64, length: UInt64) abi("C") -> Int32:
    """Change one accessibility setting from `<key> <value>` (game/access.mojo: `text_scale 150`, `volume.music 40`, `colorblind
    deuteranopia`, `mono on`) and save the profile. 0 = applied; -1 = unknown key or value out of range (printed, nothing changed)."""
    try:
        var a = _app(app)
        a[].acc.access.set_line(_text_of(ptr, length))
        a[].profile.set_access(a[].acc.access)
        _ = a[].profile.save(a[].controls.actions.profile())
        return 0
    except e:
        print("app_access_set:", e)
        return -1


@export
def app_access_reset(app: UInt64) abi("C") -> Int32:
    """Every accessibility setting back to its default; the profile is rewritten without the access rows. 0 = ok."""
    var a = _app(app)
    a[].acc.access.reset()
    a[].profile.set_access(a[].acc.access)
    return a[].profile.save(a[].controls.actions.profile())


@export
def app_access_text(app: UInt64) abi("C") -> Int32:
    """The settings that differ from their defaults as profile rows (`access <key> <value>`, one per line), in the text buffer.
    Returns its byte length (0 = all defaults)."""
    var a = _app(app)
    a[].out_text = a[].acc.access.rows()
    return Int32(a[].out_text.byte_length())


@export
def app_display_caps(app: UInt64, caps: Int32) abi("C"):
    """What the shell can apply (game/display.mojo DISPLAY_CAP_*), once at start before the profile arrives. A setting the
    profile holds that the platform cannot do stays at its default."""
    _app(app)[].display.caps = Int(caps)


@export
def app_display_set(app: UInt64, ptr: UInt64, length: UInt64) abi("C") -> Int32:
    """Change one display setting from `<key> <value>` (`window fullscreen`, `scale 75`, `vsync off`, `fps 60`) and save the
    profile. 0 = applied; -3 = unknown key or value (DEV_INVALID); -5 = the platform cannot do it (DEV_UNSUPPORTED)."""
    var a = _app(app)
    var rc = a[].display.set_line(_text_of(ptr, length))
    if rc != 0:
        return Int32(rc)
    a[].display_gen += 1
    a[].profile.set_display(a[].display)
    _ = a[].profile.save(a[].controls.actions.profile())
    return 0


@export
def app_display_reset(app: UInt64) abi("C") -> Int32:
    """Every display setting back to its default; the profile is rewritten without the display rows. 0 = ok."""
    var a = _app(app)
    var caps = a[].display.caps
    a[].display = DisplaySettings()
    a[].display.caps = caps
    a[].display_gen += 1
    a[].profile.set_display(a[].display)
    return a[].profile.save(a[].controls.actions.profile())


@export
def app_display(app: UInt64) abi("C") -> Int32:
    """The display settings as JSON {"window":"windowed","scale":100,"vsync":true,"fps":0,"caps":N} in the text buffer.
    Returns its byte length."""
    var a = _app(app)
    a[].out_text = a[].display.json()
    return Int32(a[].out_text.byte_length())


@export
def app_display_gen(app: UInt64) abi("C") -> Int32:
    """Counts changes to the display settings; the shell applies them again when it moves."""
    return Int32(_app(app)[].display_gen)


@export
def app_frame_due(app: UInt64, now_ms: Float64, refresh_ms: Float64) abi("C") -> Int32:
    """1 if the display refresh at `now_ms` should run `app_frame` under the fps cap (game/display.mojo FrameCap), 0 to skip
    it. With no cap every refresh is due."""
    var a = _app(app)
    return 1 if a[].frame_cap.due(now_ms, a[].display.fps, refresh_ms) else 0


@export
def app_memory_pages(app: UInt64, pages: UInt32, grows: UInt32) abi("C"):
    """The module's linear memory size in 64 KiB pages and how many frames it grew in; the shell calls it once a frame."""
    _app(app)[].memory.set_pages(Int(pages), Int(grows))


@export
def app_memory_report(app: UInt64) abi("C") -> Int32:
    """The memory report (app/memory_report.mojo) as JSON {"pages":..,"peak_pages":..,"grows":..,"linear_bytes":..,"font":..,
    "audio":..,"texture_gpu":..,"other":..} in the text buffer. Returns its byte length."""
    var a = _app(app)
    a[]._count_memory()
    a[].out_text = a[].memory.json()
    return Int32(a[].out_text.byte_length())


@export
def app_audio_clock(app: UInt64, played_frames: UInt64, rate: UInt32, latency_us: UInt32) abi("C"):
    """The audio output's clock (game/rhythm.mojo): frames played since it started, its rate and the output latency. The
    shell calls it before each `app_frame`; the game reads it as `GameInput.audio`."""
    var a = _app(app)
    a[].audio_clock = AudioClock(Int(rate), Int(played_frames), Int(latency_us), True)


@export
def app_beat_probe(bpm_milli: UInt32, beats_per_bar: UInt32, offset_ms: UInt32, step_us: UInt32, steps: UInt32) abi("C") -> UInt64:
    """FNV-1a over the beat events of `steps` frames (game/rhythm.mojo `beat_probe`): tests/test_rhythm.mjs compares it with
    the native build's value."""
    return beat_probe(Int(bpm_milli), Int(beats_per_bar), Int(offset_ms), Int(step_us), Int(steps))


@export
def app_captions_load(app: UInt64, ptr: UInt64, length: UInt64) abi("C") -> Int32:
    """Load a caption track (game/captions.mojo: `ludens-captions 1`, `caption <event> ...`, `text <locale> <key> <string>`). The
    host raises an event's caption when the mixer starts that event. 0 = ok; -1 = the track is wrong (printed, the old one stays)."""
    try:
        _app(app)[].acc.captions.load(_text_of(ptr, length))
        return 0
    except e:
        print("app_captions_load:", e)
        return -1


@export
def app_caption_say(app: UInt64, ptr: UInt64, length: UInt64, duration_ms: Int32) abi("C") -> Int32:
    """Show a line of dialogue as a caption: the text is `<speaker>`, a tab, `<line>` (no tab: no speaker). 0 = ok."""
    var line = _text_of(ptr, length)
    var a = _app(app)
    if case .some(tab) = line.find("\t"):
        a[].acc.captions.say(String(line[byte=:tab]), String(line[byte = tab + 1 :]), Int(duration_ms))
    else:
        a[].acc.captions.say(String(), line, Int(duration_ms))
    return 0


@export
def app_captions_state(app: UInt64) abi("C") -> Int32:
    """The captions up now as a JSON array of the strings drawn (speaker names as the player's setting says), oldest first, in the
    text buffer. Returns its byte length. Captions off in the settings only hides them from the screen: they are listed here."""
    var a = _app(app)
    a[].out_text = a[].acc.captions.state(a[].acc.access.caption_speaker)
    return Int32(a[].out_text.byte_length())


@export
def app_shake(app: UInt64, trauma: Float32) abi("C") -> Int32:
    """Add camera shake trauma (0 .. 1); the view moves by the player's shake scale (game/camera_shake.mojo). Reads back as
    app_shake_offset. 0 = ok."""
    _app(app)[].acc.shake.add(trauma)
    return 0


@export
def app_shake_offset(app: UInt64, axis: Int32) abi("C") -> Float64:
    """The camera offset now in metres along the camera's right (axis 0) or up (axis 1) at the player's shake scale: 0 at scale 0
    or with reduce motion on."""
    var a = _app(app)
    var scale = a[].acc.access.shake_factor()
    return Float64(a[].acc.shake.offset_x(scale) if axis == 0 else a[].acc.shake.offset_y(scale))


@export
def app_console(app: UInt64, ptr: UInt64, length: UInt64) abi("C") -> Int32:
    """Submit one console line (UTF-8) as if typed (`window.game.console`): it runs before the next game frame and is
    logged. 0 = accepted, -1 = refused (the reason is in the text buffer: app_text_len / app_text_ptr), -2 = no game.
    The answer of a cvar read or `help` is in the text buffer too. In a release build every line is accepted and does
    nothing (game/console.mojo)."""
    var a = _app(app)
    if not a[].game:
        return -2
    try:
        var m = a[].game.take()
        a[]._console_setup(m)
        a[].game = m^
        a[].out_text = a[].console.submit(_text_of(ptr, length), a[].game_frames)
        return 0
    except e:
        a[].out_text = String(e)
        return -1


@export
def app_console_log(app: UInt64) abi("C") -> Int32:
    """The console log (`frame line` per line, game/console.mojo) written to the text buffer; returns its byte length."""
    var a = _app(app)
    a[].out_text = a[].console.log_text()
    return Int32(a[].out_text.byte_length())


@export
def app_load_notices(app: UInt64, name_ptr: UInt64, name_len: UInt64, ptr: UInt64, length: UInt64) abi("C") -> Int32:
    """Add a licenses file for the licenses screen (#370): `THIRD_PARTY_NOTICES.txt` and any other notice file the build
    ships (scripts/third_party.py), UTF-8. Returns the sections it added (ui/licenses.mojo `parse_notices`)."""
    var a = _app(app)
    var data = List[UInt8](capacity=Int(length))
    var p = Pointer[UInt8, MutAnyOrigin](unsafe_from_address=Int(ptr))
    for i in range(Int(length)):
        data.append(p.unsafe_offset(i)[])
    return Int32(a[].licenses.add_file(_text_of(name_ptr, name_len), data))


@export
def app_licenses(app: UInt64, op: Int32) abi("C") -> Int32:
    """Open (1) or close (0) the licenses screen, or only ask (-1). Returns 1 when it is open after the call. A game opens it
    with `GameMode.licenses_request`; a host opens it from its own menu."""
    var a = _app(app)
    if op == 1 and not a[].licenses.is_open:
        a[].licenses.open()
    elif op == 0:
        a[].licenses.close()
    return 1 if a[].licenses.is_open else 0


@export
def app_licenses_info(app: UInt64) abi("C") -> Int32:
    """The licenses screen as JSON in the text buffer: {"open":B,"files":N,"sections":N,"rows":N,"layouts":N,"pos":F,
    "max":F,"section":N,"lines":N,"glyphs":N} (lines and glyphs of the last drawn frame). Returns its byte length."""
    var a = _app(app)
    ref v = a[].licenses
    var s = String('{"open":') + ("true" if v.is_open else "false") + ',"files":' + String(v.files) + ',"sections":' + String(len(v.sections))
    s += ',"rows":' + String(len(v.rows)) + ',"layouts":' + String(v.layouts) + ',"pos":' + String(v.scroll.pos) + ',"max":' + String(v.scroll.hi)
    s += ',"section":' + String(v.section_at(v.scroll.pos)) + ',"lines":' + String(v.last_lines) + ',"glyphs":' + String(v.last_glyphs) + "}"
    a[].out_text = s^
    return Int32(a[].out_text.byte_length())


@export
def app_set_build_id(app: UInt64, ptr: UInt64, length: UInt64) abi("C"):
    """The build id telemetry batches and crash reports carry (#147): printable ASCII, at most 64 bytes, e.g. the first
    16 hex digits of the module's SHA-256 (what the shells pass), so a report is matched to its source map."""
    var a = _app(app)
    var id = _text_of(ptr, length)
    a[].telem.tel.set_build_id(id)
    a[].telem.rep.set_build_id(id)
    a[].bug.build_id = id


@export
def app_telemetry(app: UInt64, op: Int32) abi("C") -> Int32:
    """The player's telemetry choice, as the consent screen's buttons make it: 1 = send (opt in with a new install id),
    0 = don't send (withdraw), 2 = open the consent screen, -1 = only ask. Returns the state: 0 no answer, 1 sending,
    2 not sending. A choice closes the consent screen if it is open, as its buttons do."""
    var a = _app(app)
    if op == 1 or op == 0:
        a[].apply_consent_choice(ConsentChoice.send if op == 1 else ConsentChoice.dont_send)
        a[].consent.close()
    elif op == 2 and not a[].consent.is_open:
        a[].consent.open(a[]._consent_state())
    return Int32(a[].telem.state().code())


@export
def app_telemetry_info(app: UInt64) abi("C") -> Int32:
    """Telemetry as JSON in the text buffer (game/telemetry_host.mojo `info`, plus "consentOpen", "consentOpened",
    "collector", "installId"). Returns its byte length."""
    var a = _app(app)
    var s = a[].telem.info()
    var id = a[].telem.tel.install_id()
    var hexid = String()
    for b in id:
        var hx = hex(Int(b), prefix="")
        hexid += ("0" + hx) if hx.byte_length() < 2 else hx
    s = String(s[byte=0:s.byte_length() - 1]) + ',"consentOpen":' + ("true" if a[].consent.is_open else "false")
    s += ',"consentOpened":' + String(a[].consent.opened) + ',"consentGlyphs":' + String(a[].consent.last_glyphs)
    var sr = a[].consent.send_rect
    s += ',"consentSend":[' + String(Int(sr.x)) + "," + String(Int(sr.y)) + "," + String(Int(sr.w)) + "," + String(Int(sr.h)) + "]"
    s += ',"collector":"' + a[].consent.collector + '","installId":"' + hexid + '"}'
    a[].out_text = s^
    return Int32(a[].out_text.byte_length())


@export
def app_console_replay(app: UInt64, ptr: UInt64, length: UInt64) abi("C") -> Int32:
    """Load a console log to play back: each line is submitted at the start of its game frame. 0 = loaded, -1 = it does
    not parse (the reason is in the text buffer)."""
    var a = _app(app)
    try:
        a[].console.load_replay(_text_of(ptr, length))
        return 0
    except e:
        a[].out_text = String(e)
        return -1


@export
def app_cheated(app: UInt64) abi("C") -> Int32:
    """1 once the game reports a cheat (achievements and stats are then refused), else 0."""
    return Int32(1 if _app(app)[].achievements.cheated else 0)


@export
def app_photo(app: UInt64, on: Int32) abi("C") -> Int32:
    """Enter (1) or leave (0) photo mode, as F9 does. Returns 1 if photo mode is on afterwards, -1 = no game."""
    var a = _app(app)
    if not a[].game:
        return -1
    if (on != 0) != a[].photo.active:
        var m = a[].game.take()
        a[].toggle_photo(m)
        a[].game = m^
    return Int32(1 if a[].photo.active else 0)


@export
def app_photo_set(app: UInt64, which: Int32, value: Float32) abi("C") -> Float32:
    """Set a photo setting: 0 focus (m), 1 f-number (0 = pinhole), 2 exposure (EV), 3 bloom, 4 capture scale, 5 focal
    length (mm; the zoom gets there over game/zoom_lens.mojo's ZOOM_TIME), 6 .. 9 the game's post stages' numbers
    `Frame.user` x .. w in the photo (NaN gives one back to the game). Returns the value kept after clamping
    (game/photo_camera.mojo)."""
    var names = ["photo.focus", "photo.fstop", "photo.exposure", "photo.bloom", "photo.scale", "photo.focal",
                 "photo.user0", "photo.user1", "photo.user2", "photo.user3"]
    if which < 0 or which > 9:
        return -1
    return _app(app)[]._photo_set(names[Int(which)], value)


@export
def app_photo_move(app: UInt64, forward: Float32, right: Float32, up: Float32, seconds: Float32) abi("C") -> Float64:
    """Fly the photo camera as the keys would for `seconds`; returns its distance from where photo mode started."""
    var a = _app(app)
    a[].photo.move(Real(forward), Real(right), Real(up), 0.0, 0.0, Float64(seconds))
    var d = a[].photo.pos - a[].photo.origin
    return sqrt(Float64(d[0] * d[0] + d[1] * d[1] + d[2] * d[2]))


@export
def app_photo_capture(app: UInt64) abi("C") -> Int32:
    """Capture the next photo frame at the capture size, as F8 does. -1 = not in photo mode."""
    var a = _app(app)
    if not a[].photo.active:
        return -1
    a[].photo_want = True
    return 0


@export
def app_take_photo(app: UInt64, out_ptr: UInt64, cap: UInt64) abi("C") -> Int32:
    """The latest capture as a PNG file, copied to `out_ptr` and cleared. Returns its length, 0 when there is none, or
    -(its length) when `cap` is too small (nothing is copied; the file stays)."""
    return _app(app)[].take_photo(out_ptr, cap)


def _bytes_of(ptr: UInt64, length: UInt64) -> List[UInt8]:
    var out = List[UInt8](capacity=Int(length))
    if length > 0:
        var p = Pointer[UInt8, MutAnyOrigin](unsafe_from_address=Int(ptr))
        for i in range(Int(length)):
            out.append(p.unsafe_offset(i)[])
    return out^


@export
def app_bug_record(app: UInt64, window: Int32, snapshot_every: Int32) abi("C") -> Int32:
    """Record the game for bug reports (#156, docs/playtest.md): the last `window` frames (0 = the whole session), with the
    game's state every `snapshot_every` frames. A negative `window` stops it. 0 = ok, -1 = bad numbers (text buffer)."""
    var a = _app(app)
    if window < 0:
        a[].bug.rec = None
        return 0
    try:
        a[].bug.record(Int(window), Int(snapshot_every), a[].game_frames)
        return 0
    except e:
        a[].out_text = String(e)
        return -1


@export
def app_bug_freeze(app: UInt64, error_ptr: UInt64, error_len: UInt64) abi("C") -> Int32:
    """Take the report as of this frame; `app_bug_finish` completes it. A non-empty error text says that the last frame failed
    (the page caught a trap): opening the report stops before that frame, and running on steps it. 0 = taken, -1 = recording is off, or nothing is
    recorded yet (the reason is in the text buffer)."""
    var a = _app(app)
    try:
        a[].bug_freeze(_text_of(error_ptr, error_len))
        return 0
    except e:
        a[].out_text = String(e)
        return -1


@export
def app_bug_finish(app: UInt64, png_ptr: UInt64, png_len: UInt64, note_ptr: UInt64, note_len: UInt64) abi("C") -> Int32:
    """Add the tester's note (UTF-8) and a screenshot (PNG bytes; none: the one of `app_bug_shot`) to the frozen report. Returns
    the file's length, read at `app_bug_ptr`, or -1 when nothing was frozen."""
    var a = _app(app)
    try:
        return Int32(a[].bug.finish(_bytes_of(png_ptr, png_len), _text_of(note_ptr, note_len)))
    except e:
        a[].out_text = String(e)
        return -1


@export
def app_bug_shot(app: UInt64) abi("C") -> Int32:
    """The frozen frame's screenshot: 0 while it is on its way (it is taken from the next drawn frame, so hold the game:
    `app_bug_hold`), else the PNG's length, read at `app_bug_ptr`."""
    var a = _app(app)
    a[].bug.bytes = a[].bug.shot.copy()
    return Int32(len(a[].bug.bytes))


@export
def app_bug_ptr(app: UInt64) abi("C") -> UInt64:
    """Where the bytes of the last `app_bug_finish`, `app_bug_shot` or `app_bug_load` lie in wasm memory; valid until the next of
    them."""
    return UInt64(Int(_app(app)[].bug.bytes.unsafe_ptr()))


@export
def app_bug_hold(app: UInt64, on: Int32) abi("C") -> Int32:
    """Keep the game still (1) or let it run (0); -1 only asks. Returns 1 while it is held."""
    var a = _app(app)
    if on > 0 and not a[].bug.held:
        a[].bug.held = True
        a[].input.release_all()  # the game hears of it in its next frame
        a[].touches.release_all()
    elif on == 0:
        a[].bug.held = False
    return Int32(1 if a[].bug.held else 0)


@export
def app_bug_load(app: UInt64, ptr: UInt64, length: UInt64) abi("C") -> Int32:
    """Replay a report file and hold the game at its frame. 1 = the same hash as reported, 0 = another one (a different build,
    or something the file does not hold); the text buffer then has the report as JSON. -1 = it does not read or replay, the
    reason in the text buffer and the running game unchanged. The report's screenshot (`shot` bytes) is then at `app_bug_ptr`."""
    var a = _app(app)
    try:
        return Int32(1 if a[].load_report(_bytes_of(ptr, length)) else 0)
    except e:
        a[].out_text = String(e)
        return -1
