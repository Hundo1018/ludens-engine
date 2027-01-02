/* Android entry point for the wasm2c host (shell/android/, docs/native-shell.md). GameActivity's native glue calls
 * android_main; the imports are w2c_host.c's (included, without its main) and w2c_wgpu.c's, which draws to the
 * activity's window through wgpu-native (Vulkan).
 *
 * What the web shell's page does, done here: the HUD font and the sounds and music from the APK's assets, sound out
 * through AAudio, keyboard, gamepad, on-screen pad, mouse and back button as app_input events, the safe area, text
 * size and language through app_set_ui, and the app paused while it is in the background.
 *
 * Launched with the extra ludens_script (MainActivity), the first 300 frames replay the script of
 * scripts/game_node.mjs (D held, Space at frame 10, 240 frames, then 60 more with D still held) with a fixed 1/60 s
 * step and no assets, then logcat gets one line `LUDENS_RESULT {"meshHash":...,"hash":...,"hash300":...}` (the game
 * hash after 240 and after 300 frames) that CI compares with node (scripts/target_parity.py, #15). Then the assets
 * load and the game goes on
 * as in a normal launch. Every 300 frames logcat gets `LUDENS_STATS {...}`: input, sound, vibration and frame counts.
 *
 * Background (#199): onPause calls app_suspend(1) after app_wall_clock, so the game pauses and writes its autosave as
 * on the web's hidden page (logcat `LUDENS_SUSPEND {...}` with the hash after it); onResume calls app_resume with the
 * time away (`LUDENS_RESUME`). Launched with the boolean extra ludens_restore, the game asks for its autosave at frame
 * RESTORE_FRAME and logcat gets `LUDENS_RESTORE {"state":2,"hash":...}` once it is loaded (android_apk.py compares the
 * hash with the one written at the suspend of the previous process).
 *
 * The haptics imports (os_dev_state / caps / permission_request / vibrate / vibrate_wave / rumble) call Haptics.java
 * through MainActivity: the phone's motor with its strength per step where it has amplitude control, gamepad rumble.
 *
 * Files (os_file_*) are real files under the app's private directory (files/ludens/), written to a temporary file and
 * renamed. A trap inside app_frame writes the crash report (saves/crash/pending, when the game armed one), logs
 * `LUDENS_CRASH` and closes the activity; the next launch sends the report. A fault signal (SIGSEGV, SIGBUS, SIGILL,
 * SIGFPE, SIGABRT) writes it too, with the native stack (w2c_host.c install_fault_handlers, `LUDENS_FAULT` in logcat);
 * outside app_frame the system's handler then runs (its tombstone). Telemetry (#147): the collector is a URL
 * (extra ludens_collector, or the manifest's dev.ludens.collector), posted by Collector.java; `LUDENS_TEL` lines follow
 * the choice; extra ludens_console runs a console line (ludens_console_frame: at frame N, or -N: N frames after the
 * player opted in). Clipboard and WebSocket:
 * w2c_android_os.c. Launched with the int extra ludens_os_probe (1, then 2 in a new process), the os probe
 * (w2c_os_probe.c) runs instead of the game.
 */
#define W2C_NO_MAIN
#define W2C_HOST_CLIPBOARD /* w2c_android_os.c */
#define W2C_HOST_NET
#define W2C_HOST_SVC
#define W2C_HOST_TELEMETRY /* w2c_android_os.c: the collector is a URL MainActivity posts to (#147) */
#include "w2c_host.c"

#include <aaudio/AAudio.h>
#include <android/asset_manager.h>
#include <android/log.h>
#include <game-activity/native_app_glue/android_native_app_glue.h>
#include <jni.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdatomic.h>

/* from w2c_wgpu.c (its header repeats struct w2c_env, which w2c_host.c already defined) */
extern void* w2c_native_window;
void w2c_wgpu_present(void);
void w2c_wgpu_window_lost(void);
void w2c_wgpu_window_new(u32 width, u32 height);

#define LOG(...) __android_log_print(ANDROID_LOG_INFO, "ludens", __VA_ARGS__)

/* app_input kinds (shell/web/keys.ts EV) and MainActivity's own two: a camera turn by (x, y) dp, and its end */
enum { EV_KEY = 1, EV_MOUSE_BUTTON = 2, EV_CURSOR_POS = 3, EV_SCROLL = 4, EV_AXIS = 5, EV_LOOK = 100, EV_LOOK_END = 101,
       EV_TOUCH = 102 /* MainActivity.nativeTouch: key = finger id, action = 0 up, 1 down, 2 move, 3 cancel -> app_touch */ };
enum { UP = 0, DOWN = 1, SCRIPT_FRAMES = 240, SCRIPT_END = 300, STATS_EVERY = 300 };

static struct w2c_env g_env;
static u64 g_id;      /* the app, 0 until the first window exists */
static int g_frames;  /* frames run so far */
static u64 g_hash240; /* the game hash after the script's 240 frames, logged with the one after 300 */
static u64 g_last_ns; /* clock at the previous frame, for dt */
static u64 g_start_ns; /* clock when the app started */
static f64 g_last_dt;  /* the last frame's step, s */
static int g_paused;  /* in the background or without a window: no frames, no sound */
static int g_script;  /* this launch replays the CI script first (set by MainActivity before the window) */
static int g_probe;   /* this launch runs the device probe instead of the game (w2c_android_dev.c) */
static int g_probe_started;
static int g_os_probe;  /* this launch runs the os probe, phase 1 or 2 (w2c_os_probe.c) */
static int g_os_probe_state; /* 0 not started, 1 running, 2 done */
static char g_files_dir[512]; /* the app's private files directory */
static u64 g_inputs;  /* app_input events sent, all sources */
static int g_touch_frames; /* a touch-script launch (extra ludens_touch): its frame count, from MainActivity.touchFrame */
static int g_touch_done;
static int g_restore;    /* this launch loads the autosave (extra ludens_restore, #199): 1 to ask, 2 waiting, 3 done */
static int g_suspended;  /* app_suspend was called and app_resume is owed */
static u64 g_hidden_ns;  /* clock at the suspend */
static int g_lic_open;   /* the licenses screen was open at the last frame (#370) */
#define RESTORE_FRAME 5   /* the autosave slot's first read (start_game) has come back by then */
static char g_console[128]; /* extra ludens_console: a console line (#147's crash check, scripts/android_apk.py) run at */
static int g_console_frame; /* frame N (extra ludens_console_frame N > 0), or N frames after telemetry is on (N < 0) */
static int g_console_wait;
static int g_tel_open;      /* the consent screen was open at the last look, every 30 frames (#147) */
static int g_tel_state = -1; /* app_telemetry(-1) at the last frame: 0 no answer, 1 sending, 2 not sending */
#ifndef LUDENS_BUILD_ID
#define LUDENS_BUILD_ID "unknown" /* scripts/android_apk.py passes the first 16 hex digits of app.wasm's SHA-256 */
#endif

/* ---- input from the Java side (UI thread) ------------------------------------------------------------------- */

typedef struct {
  int kind, key, action;
  float x, y;
} Ev;
#define QUEUE 1024
static Ev q[QUEUE];
static int qn;
static u64 q_dropped;
static pthread_mutex_t q_lock = PTHREAD_MUTEX_INITIALIZER;
static float ui_scale = 1, ui_l, ui_t, ui_r, ui_b;
static int ui_zh, ui_dirty;
static float kb_h; /* window px the on-screen keyboard covers (MainActivity.nativeKeyboard, #17) */
static int kb_dirty;

JNIEXPORT void JNICALL Java_dev_ludens_shell_MainActivity_nativeKeyboard(JNIEnv* env, jclass c, jfloat height) {
  (void)env, (void)c;
  pthread_mutex_lock(&q_lock);
  kb_h = height, kb_dirty = 1;
  pthread_mutex_unlock(&q_lock);
}

JNIEXPORT void JNICALL Java_dev_ludens_shell_MainActivity_nativeConfig(JNIEnv* env, jclass c, jboolean script,
                                                                       jboolean probe) {
  (void)env, (void)c;
  g_script = script ? 1 : 0;
  g_probe = probe ? 1 : 0;
}

JNIEXPORT void JNICALL Java_dev_ludens_shell_MainActivity_nativeRestore(JNIEnv* env, jclass c, jboolean restore) {
  (void)env, (void)c;
  g_restore = restore ? 1 : 0;
}

JNIEXPORT void JNICALL Java_dev_ludens_shell_MainActivity_nativeConsole(JNIEnv* env, jclass c, jstring line, jint frame) {
  (void)c;
  g_console[0] = 0, g_console_frame = 0;
  if (!line) return;
  const char* t = (*env)->GetStringUTFChars(env, line, NULL);
  snprintf(g_console, sizeof g_console, "%s", t);
  (*env)->ReleaseStringUTFChars(env, line, t);
  g_console_frame = frame;
}

JNIEXPORT void JNICALL Java_dev_ludens_shell_MainActivity_nativeOsProbe(JNIEnv* env, jclass c, jint phase) {
  (void)env, (void)c;
  g_os_probe = phase;
}

JNIEXPORT void JNICALL Java_dev_ludens_shell_MainActivity_nativeInput(JNIEnv* env, jclass c, jint kind, jint key,
                                                                      jint action, jfloat x, jfloat y) {
  (void)env, (void)c;
  pthread_mutex_lock(&q_lock);
  if (qn < QUEUE)
    q[qn++] = (Ev){kind, key, action, x, y};
  else
    q_dropped++;
  pthread_mutex_unlock(&q_lock);
}

JNIEXPORT void JNICALL Java_dev_ludens_shell_MainActivity_nativeTouch(JNIEnv* env, jclass c, jint id, jint action, jfloat x,
                                                                      jfloat y) {
  (void)env, (void)c;
  pthread_mutex_lock(&q_lock);
  if (qn < QUEUE)
    q[qn++] = (Ev){EV_TOUCH, id, action, x, y};
  else
    q_dropped++;
  pthread_mutex_unlock(&q_lock);
}

JNIEXPORT void JNICALL Java_dev_ludens_shell_MainActivity_nativeUi(JNIEnv* env, jclass c, jfloat scale, jfloat l,
                                                                   jfloat t, jfloat r, jfloat b, jint zh) {
  (void)env, (void)c;
  pthread_mutex_lock(&q_lock);
  ui_scale = scale, ui_l = l, ui_t = t, ui_r = r, ui_b = b, ui_zh = zh, ui_dirty = 1;
  pthread_mutex_unlock(&q_lock);
}

static void send(int kind, int key, int action, int mods, float x, float y) {
  w2c_app_app_input(&g_app, g_id, (u32)kind, (u32)key, (u32)action, (u32)mods, x, y);
  g_inputs++;
}

/* Camera turns from the on-screen pad and the right stick: a drag of a virtual cursor with the left button held, as
 * the web shell's LookDrag in shell/web/pad.ts. */
static float look_x, look_y;
static int turning;

static void look(float dx, float dy) {
  /* the cursor first: the app's first cursor event only places the pointer, and a phone has had none yet (#379) */
  if (!turning) turning = 1, send(EV_CURSOR_POS, 0, 0, 0, look_x, look_y), send(EV_MOUSE_BUTTON, 0, DOWN, 0, look_x, look_y);
  look_x += dx, look_y += dy;
  send(EV_CURSOR_POS, 0, 0, 0, look_x, look_y);
}

static void look_end(void) {
  if (turning) turning = 0, send(EV_MOUSE_BUTTON, 0, UP, 0, look_x, look_y);
}

static void drain_java(void) {
  static Ev local[QUEUE];
  pthread_mutex_lock(&q_lock);
  int n = qn;
  memcpy(local, q, (size_t)n * sizeof *q);
  qn = 0;
  int dirty = ui_dirty;
  float s = ui_scale, l = ui_l, t = ui_t, r = ui_r, b = ui_b;
  int zh = ui_zh;
  ui_dirty = 0;
  int kdirty = kb_dirty;
  float kh = kb_h;
  kb_dirty = 0;
  pthread_mutex_unlock(&q_lock);
  if (dirty) w2c_app_app_set_ui(&g_app, g_id, s, l, t, r, b, (u32)zh, 0);
  if (kdirty) w2c_app_app_set_keyboard(&g_app, g_id, kh);
  for (int i = 0; i < n; i++) {
    Ev e = local[i];
    if (e.kind == EV_TOUCH)
      w2c_app_app_touch(&g_app, g_id, (u32)e.key, (u32)e.action, e.x, e.y, -1), g_inputs++;
    else if (e.kind == EV_LOOK)
      look(e.x, e.y);
    else if (e.kind == EV_LOOK_END)
      look_end();
    else {
      if (e.kind == EV_CURSOR_POS) look_x = e.x, look_y = e.y; /* a turn after a mouse move starts where it is */
      send(e.kind, e.key, e.action, 0, e.x, e.y);
    }
  }
}

/* ---- keyboard and gamepads (GameActivity's input buffer) ------------------------------------------------------ */

/* Android key code -> GLFW key code, the table of shell/web/keys.ts (letters, digits and the named keys there). */
static int glfw_key(int k) {
  if (k >= AKEYCODE_A && k <= AKEYCODE_Z) return 'A' + (k - AKEYCODE_A);
  if (k >= AKEYCODE_0 && k <= AKEYCODE_9) return '0' + (k - AKEYCODE_0);
  if (k >= AKEYCODE_F1 && k <= AKEYCODE_F12) return 290 + (k - AKEYCODE_F1);
  switch (k) {
    case AKEYCODE_SPACE: return 32;
    case AKEYCODE_ESCAPE: return 256;
    case AKEYCODE_ENTER: return 257;
    case AKEYCODE_TAB: return 258;
    case AKEYCODE_DEL: return 259;
    case AKEYCODE_DPAD_RIGHT: return 262;
    case AKEYCODE_DPAD_LEFT: return 263;
    case AKEYCODE_DPAD_DOWN: return 264;
    case AKEYCODE_DPAD_UP: return 265;
    case AKEYCODE_PAGE_UP: return 266;
    case AKEYCODE_PAGE_DOWN: return 267;
    case AKEYCODE_MOVE_HOME: return 268;
    case AKEYCODE_MOVE_END: return 269;
    case AKEYCODE_GRAVE: return 96;
    case AKEYCODE_MINUS: return 45;
    case AKEYCODE_PERIOD: return 46;
    case AKEYCODE_SHIFT_LEFT: return 340;
    case AKEYCODE_CTRL_LEFT: return 341;
    case AKEYCODE_ALT_LEFT: return 342;
    default: return -1;
  }
}

/* Android gamepad key -> button of the W3C standard gamepad (the layout shell/web/pad.ts reads), -1 for none. */
static int pad_button(int k) {
  switch (k) {
    case AKEYCODE_BUTTON_A: return 0;
    case AKEYCODE_BUTTON_B: return 1;
    case AKEYCODE_BUTTON_X: return 2;
    case AKEYCODE_BUTTON_Y: return 3;
    case AKEYCODE_BUTTON_L1: return 4;
    case AKEYCODE_BUTTON_R1: return 5;
    case AKEYCODE_BUTTON_L2: return 6;
    case AKEYCODE_BUTTON_R2: return 7;
    case AKEYCODE_BUTTON_SELECT: return 8;
    case AKEYCODE_BUTTON_START: return 9;
    case AKEYCODE_BUTTON_THUMBL: return 10;
    case AKEYCODE_BUTTON_THUMBR: return 11;
    case AKEYCODE_DPAD_UP: return 12;
    case AKEYCODE_DPAD_DOWN: return 13;
    case AKEYCODE_DPAD_LEFT: return 14;
    case AKEYCODE_DPAD_RIGHT: return 15;
    case AKEYCODE_BUTTON_MODE: return 16;
    default: return -1;
  }
}

/* shell/web/pad.ts: devices 0..2 are gamepads; button b of device d is key 400 + 20 d + b. */
enum { GAMEPADS = 3, PAD_BASE = 400, PAD_STRIDE = 20, PAD_BUTTONS = 17, PAD_AXES = 4 };
#define DEADZONE 0.3f
#define LOOK_PX_PER_S 900.0f

typedef struct {
  int32_t device; /* Android device id, -1 = free slot */
  int keys[PAD_BUTTONS];   /* held through key events */
  int analog[PAD_BUTTONS]; /* held through axes (triggers, hat) */
  int held[PAD_BUTTONS];   /* what the app was last told */
  float axes[PAD_AXES], sent[PAD_AXES];
  int looking;
} Pad;
static Pad pads[GAMEPADS] = {{-1}, {-1}, {-1}};

static int pad_slot(int32_t device) {
  for (int i = 0; i < GAMEPADS; i++)
    if (pads[i].device == device) return i;
  for (int i = 0; i < GAMEPADS; i++)
    if (pads[i].device == -1) {
      memset(&pads[i], 0, sizeof pads[i]);
      pads[i].device = device;
      return i;
    }
  return -1; /* a fourth gamepad is ignored, as on the web */
}

static int from_pad(int32_t source) {
  return (source & AINPUT_SOURCE_GAMEPAD) == AINPUT_SOURCE_GAMEPAD ||
         (source & AINPUT_SOURCE_JOYSTICK) == AINPUT_SOURCE_JOYSTICK;
}

static float dead(float v) { return fabsf(v) < DEADZONE ? 0 : v; }

/* Once a frame, as PadInput.poll: button edges as keys, changed axes as AXIS events, the right stick as a turn. */
static void poll_pads(f64 dt) {
  for (int d = 0; d < GAMEPADS; d++) {
    Pad* p = &pads[d];
    if (p->device == -1) continue;
    for (int b = 0; b < PAD_BUTTONS; b++) {
      int on = p->keys[b] || p->analog[b];
      if (on != p->held[b]) p->held[b] = on, send(EV_KEY, PAD_BASE + PAD_STRIDE * d + b, on ? DOWN : UP, 0, 0, 0);
    }
    for (int a = 0; a < PAD_AXES; a++)
      if (p->axes[a] != p->sent[a]) p->sent[a] = p->axes[a], send(EV_AXIS, a, d, 0, p->axes[a], 0);
    float k = LOOK_PX_PER_S * (float)dt, dx = dead(p->axes[2]) * k, dy = dead(p->axes[3]) * k;
    if (dx != 0 || dy != 0)
      p->looking = 1, look(dx, dy);
    else if (p->looking)
      p->looking = 0, look_end();
  }
}

static void release_pads(void) {
  for (int d = 0; d < GAMEPADS; d++) {
    memset(pads[d].keys, 0, sizeof pads[d].keys), memset(pads[d].analog, 0, sizeof pads[d].analog);
    memset(pads[d].axes, 0, sizeof pads[d].axes);
  }
  poll_pads(0);
}

static void read_input(struct android_app* a) {
  struct android_input_buffer* ib = android_app_swap_input_buffers(a);
  if (!ib) return;
  for (uint64_t i = 0; i < ib->keyEventsCount; i++) {
    GameActivityKeyEvent* e = &ib->keyEvents[i];
    if (e->action != AKEY_EVENT_ACTION_DOWN && e->action != AKEY_EVENT_ACTION_UP) continue;
    int down = e->action == AKEY_EVENT_ACTION_DOWN, b = pad_button(e->keyCode);
    if (from_pad(e->source) && b >= 0) {
      int s = pad_slot(e->deviceId);
      if (s >= 0) pads[s].keys[b] = down;
      continue;
    }
    int k = glfw_key(e->keyCode);
    if (k < 0) continue;
    int mods = ((e->modifiers & AMETA_SHIFT_ON) ? 1 : 0) | ((e->modifiers & AMETA_CTRL_ON) ? 2 : 0) |
               ((e->modifiers & AMETA_ALT_ON) ? 4 : 0);
    send(EV_KEY, k, down ? (e->repeatCount > 0 ? 2 : DOWN) : UP, mods, 0, 0);
  }
  for (uint64_t i = 0; i < ib->motionEventsCount; i++) {
    GameActivityMotionEvent* e = &ib->motionEvents[i];
    if (!from_pad(e->source) || e->pointerCount == 0) continue;
    int s = pad_slot(e->deviceId);
    if (s < 0) continue;
    Pad* p = &pads[s];
    GameActivityPointerAxes* ax = &e->pointers[0];
    p->axes[0] = GameActivityPointerAxes_getAxisValue(ax, AMOTION_EVENT_AXIS_X);
    p->axes[1] = GameActivityPointerAxes_getAxisValue(ax, AMOTION_EVENT_AXIS_Y);
    p->axes[2] = GameActivityPointerAxes_getAxisValue(ax, AMOTION_EVENT_AXIS_Z);
    p->axes[3] = GameActivityPointerAxes_getAxisValue(ax, AMOTION_EVENT_AXIS_RZ);
    float lt = fmaxf(GameActivityPointerAxes_getAxisValue(ax, AMOTION_EVENT_AXIS_LTRIGGER),
                     GameActivityPointerAxes_getAxisValue(ax, AMOTION_EVENT_AXIS_BRAKE));
    float rt = fmaxf(GameActivityPointerAxes_getAxisValue(ax, AMOTION_EVENT_AXIS_RTRIGGER),
                     GameActivityPointerAxes_getAxisValue(ax, AMOTION_EVENT_AXIS_GAS));
    float hx = GameActivityPointerAxes_getAxisValue(ax, AMOTION_EVENT_AXIS_HAT_X);
    float hy = GameActivityPointerAxes_getAxisValue(ax, AMOTION_EVENT_AXIS_HAT_Y);
    p->analog[6] = lt > 0.5f, p->analog[7] = rt > 0.5f;
    p->analog[12] = hy < -0.5f, p->analog[13] = hy > 0.5f, p->analog[14] = hx < -0.5f, p->analog[15] = hx > 0.5f;
  }
  android_app_clear_motion_events(ib);
  android_app_clear_key_events(ib);
}

/* Keys: all but Back, which MainActivity turns into Escape (GameActivity hands a refused key to the activity). */
static bool key_filter(const GameActivityKeyEvent* e) { return e->keyCode != AKEYCODE_BACK; }

/* Motion: gamepads and joysticks only; touches and the mouse go to MainActivity's pad view. */
static bool motion_filter(const GameActivityMotionEvent* e) { return from_pad(e->source); }

/* ---- sound: app_audio_render on this thread into a ring, AAudio's callback reads it (shell/web/app.ts startAudio) */

/* The ring holds up to CAPACITY frames. The game thread keeps TARGET_FRAMES (the web's 128 ms) in it, more when its
 * frames are slow: a frame of dt seconds must leave enough to play until the next one (1.5 dt plus 2048), up to the
 * ring's size. A slow software-rendered emulator runs at 8 to 40 frames a second. */
enum { RATE = 48000, CAPACITY = 16384, TARGET_FRAMES = 6144, BLOCK = 128 };
static float ring[CAPACITY * 2];
static atomic_uint ring_w, ring_r;     /* frames written and read, counting up (u32 wrap is fine: capacity is 2^13) */
static atomic_uint underruns, played;  /* callbacks short of frames; frames played */
static atomic_int stream_lost;         /* the device went away (headphones out): reopen */
static AAudioStream* stream;
static u64 rendered, audio_scratch;
static int audio_on;                   /* the game has its assets and may play */
static unsigned audio_target = TARGET_FRAMES; /* frames kept in the ring, from the last frame's length */
static aaudio_result_t audio_error;

static aaudio_data_callback_result_t on_audio(AAudioStream* s, void* user, void* data, int32_t frames) {
  (void)s, (void)user;
  float* out = data;
  unsigned r = atomic_load_explicit(&ring_r, memory_order_relaxed);
  unsigned w = atomic_load_explicit(&ring_w, memory_order_acquire);
  unsigned have = w - r, n = have < (unsigned)frames ? have : (unsigned)frames;
  for (unsigned i = 0; i < n; i++) {
    unsigned at = (r + i) % CAPACITY;
    out[2 * i] = ring[2 * at], out[2 * i + 1] = ring[2 * at + 1];
  }
  if (n < (unsigned)frames) {
    memset(out + 2 * n, 0, (size_t)(frames - (int32_t)n) * 2 * sizeof *out);
    if (audio_on) atomic_fetch_add(&underruns, 1);
  }
  atomic_store_explicit(&ring_r, r + n, memory_order_release);
  atomic_fetch_add(&played, n);
  return AAUDIO_CALLBACK_RESULT_CONTINUE;
}

static void on_audio_error(AAudioStream* s, void* user, aaudio_result_t err) {
  (void)s, (void)user;
  if (err == AAUDIO_ERROR_DISCONNECTED) atomic_store(&stream_lost, 1);
}

static void audio_close(void) {
  if (!stream) return;
  AAudioStream_requestStop(stream);
  AAudioStream_close(stream);
  stream = NULL;
}

static void audio_open(void) {
  if (stream || !audio_on) return;
  AAudioStreamBuilder* b;
  if ((audio_error = AAudio_createStreamBuilder(&b)) != AAUDIO_OK) return;
  AAudioStreamBuilder_setFormat(b, AAUDIO_FORMAT_PCM_FLOAT);
  AAudioStreamBuilder_setChannelCount(b, 2);
  AAudioStreamBuilder_setSampleRate(b, RATE);
  AAudioStreamBuilder_setPerformanceMode(b, AAUDIO_PERFORMANCE_MODE_LOW_LATENCY);
  if (__builtin_available(android 28, *)) { /* minSdk is 26 */
    AAudioStreamBuilder_setUsage(b, AAUDIO_USAGE_GAME);
    AAudioStreamBuilder_setContentType(b, AAUDIO_CONTENT_TYPE_SONIFICATION);
  }
  AAudioStreamBuilder_setDataCallback(b, on_audio, NULL);
  AAudioStreamBuilder_setErrorCallback(b, on_audio_error, NULL);
  audio_error = AAudioStreamBuilder_openStream(b, &stream);
  AAudioStreamBuilder_delete(b);
  if (audio_error != AAUDIO_OK) {
    LOG("AAudio open failed: %s", AAudio_convertResultToText(audio_error));
    stream = NULL;
    return;
  }
  if (AAudioStream_getSampleRate(stream) != RATE) /* the mixer renders 48 kHz; AAudio resamples when asked to */
    LOG("AAudio stream at %d Hz", AAudioStream_getSampleRate(stream));
  audio_error = AAudioStream_requestStart(stream);
  LOG("AAudio %s: %d Hz, burst %d frames", audio_error == AAUDIO_OK ? "started" : "start failed",
      AAudioStream_getSampleRate(stream), AAudioStream_getFramesPerBurst(stream));
}

static void audio_fill(void) {
  if (!stream) return;
  if (atomic_exchange(&stream_lost, 0)) {
    audio_close();
    audio_open();
    if (!stream) return;
  }
  if (!audio_scratch) audio_scratch = w2c_app_mw_alloc(&g_app, BLOCK * 2 * 4, 16);
  unsigned w = atomic_load_explicit(&ring_w, memory_order_relaxed);
  while (w - atomic_load_explicit(&ring_r, memory_order_acquire) + BLOCK <= audio_target) {
    if (w2c_app_app_audio_render(&g_app, g_id, audio_scratch, BLOCK) != 0) {
      LOG("app_audio_render failed");
      audio_close();
      return;
    }
    const float* block = (const float*)at(audio_scratch); /* memory may have grown: read the address each time */
    for (int i = 0; i < BLOCK; i++) {
      unsigned at_ = (w + (unsigned)i) % CAPACITY;
      ring[2 * at_] = block[2 * i], ring[2 * at_ + 1] = block[2 * i + 1];
    }
    w += BLOCK;
    rendered += BLOCK;
    atomic_store_explicit(&ring_w, w, memory_order_release);
  }
}

/* ---- assets: the HUD font and the sounds, as shell/web/app.ts loads them ------------------------------------- */

static u64 asset_in(AAssetManager* m, const char* name, u64* len) {
  AAsset* as = AAssetManager_open(m, name, AASSET_MODE_BUFFER);
  if (!as) return 0;
  off_t n = AAsset_getLength(as);
  u64 p = w2c_app_mw_alloc(&g_app, n ? (u64)n : 1, 16);
  memcpy(at(p), AAsset_getBuffer(as), (size_t)n);
  AAsset_close(as);
  *len = (u64)n;
  return p;
}

static u64 read_pack_asset(void* ctx, const char* name, u64* len) {
  char path[300];
  snprintf(path, sizeof path, "pack/%s", name);
  return asset_in((AAssetManager*)ctx, path, len);
}

/* On a worker thread: an AAssetManager may be shared between threads, an AAsset may not, so each read opens its own. */
static int read_pack_later(void* ctx, const char* file, u64 size, u64 from, u8* dst, u64 n) {
  char path[300];
  snprintf(path, sizeof path, "pack/%s", file);
  AAsset* as = AAssetManager_open((AAssetManager*)ctx, path, n == size ? AASSET_MODE_STREAMING : AASSET_MODE_RANDOM);
  if (!as) return ASSET_NOT_FOUND;
  int ok = (u64)AAsset_getLength64(as) == size && (from == 0 || AAsset_seek64(as, (off64_t)from, SEEK_SET) == (off64_t)from);
  for (u64 got = 0; ok && got < n;) {
    int r = AAsset_read(as, dst + got, (size_t)(n - got));
    if (r <= 0) ok = 0;
    else got += (u64)r;
  }
  AAsset_close(as);
  return ok ? ASSET_OK : ASSET_ERROR;
}

static void load_assets(struct android_app* a) {
  AAssetManager* m = a->activity->assetManager;
  u64 n, p = asset_in(m, "font.lfont", &n);
  if (!p || w2c_app_app_load_font(&g_app, g_id, p, n) != 0)
    LOG("HUD font not loaded, text is not drawn");
  else
    LOG("font.lfont loaded, %llu bytes", (unsigned long long)n);
  if (p) w2c_app_mw_free(&g_app, p);
  u64 ln, lp = asset_in(m, "audio/index.txt", &ln);
  int sounds = 0;
  if (lp) {
    char list[1024];
    size_t cut = ln < sizeof list - 1 ? (size_t)ln : sizeof list - 1;
    memcpy(list, at(lp), cut);
    list[cut] = 0;
    w2c_app_mw_free(&g_app, lp);
    for (char* name = strtok(list, "\n"); name; name = strtok(NULL, "\n")) {
      char path[300];
      snprintf(path, sizeof path, "audio/%s", name);
      u64 dn, dp = asset_in(m, path, &dn);
      if (!dp) {
        LOG("%s missing", path);
        continue;
      }
      u64 np = str_in(name);
      if (w2c_app_app_load_audio(&g_app, g_id, np, strlen(name), dp, dn) != 0)
        LOG("app_load_audio(%s) failed", name);
      else
        sounds++;
      w2c_app_mw_free(&g_app, np), w2c_app_mw_free(&g_app, dp);
    }
  }
  /* #12: the scene's packed assets (ludens build --target android puts them in assets/pack/, android_apk.py --pack) */
  PackCount packed = {0};
  if (load_pack(g_id, m, read_pack_asset, read_pack_later, &packed))
    LOG("pack: %d meshes, %d sounds, %d assets, %d skipped, %d failed; mesh scene hash %llu", packed.meshes, packed.sounds,
        packed.assets, packed.skipped, packed.failed, (unsigned long long)w2c_app_app_mesh_scene_hash(&g_app, g_id));
  /* #370: the licenses screen (ui/licenses.mojo) shows the notices the APK carries (android_apk.py stage_assets) */
  static const char* notices[] = {"THIRD_PARTY_NOTICES.txt", "font-LICENSE.txt", "audio-LICENSE.txt"};
  int sections = 0;
  u64 notice_bytes = 0;
  for (size_t i = 0; i < sizeof notices / sizeof *notices; i++) {
    u64 dn, dp = asset_in(m, notices[i], &dn);
    if (!dp) {
      LOG("%s missing", notices[i]);
      continue;
    }
    u64 np = str_in(notices[i]);
    sections += (int)w2c_app_app_load_notices(&g_app, g_id, np, strlen(notices[i]), dp, dn);
    notice_bytes += dn;
    w2c_app_mw_free(&g_app, np), w2c_app_mw_free(&g_app, dp);
  }
  LOG("LUDENS_NOTICES {\"sections\":%d,\"bytes\":%llu}", sections, (unsigned long long)notice_bytes);
  u64 mp = str_in("calm");
  u32 music = w2c_app_app_music(&g_app, g_id, mp, 4);
  w2c_app_mw_free(&g_app, mp);
  LOG("%d sound files loaded, music %s", sounds, music == 0 ? "playing" : "not started");
  audio_on = 1;
  audio_open();
}

/* ---- device imports (os_dev_*, shell/web/device_host.mjs for the web): haptics through MainActivity / Haptics.java -- */

enum { HAP_OK = 0, HAP_INVALID = -3, HAP_UNSUPPORTED = -5, MAX_VIBRATE_MS = 5000, MAX_STEPS = 32 };

static JNIEnv* jenv;      /* the game thread's, attached in android_main */
static jobject jactivity; /* MainActivity */
static jmethodID m_caps, m_pattern, m_wave, m_rumble, m_cancel, m_played, m_raw_touch, m_touch_frame;
static u64 haptic_calls;

static void dev_jni_init(jclass c);
static void os_jni_init(jclass c);

static void jni_init(struct android_app* a) {
  (*a->activity->vm)->AttachCurrentThread(a->activity->vm, &jenv, NULL);
  jactivity = a->activity->javaGameActivity;
  jclass c = (*jenv)->GetObjectClass(jenv, jactivity);
  m_caps = (*jenv)->GetMethodID(jenv, c, "hapticCaps", "()I");
  m_pattern = (*jenv)->GetMethodID(jenv, c, "hapticPattern", "([J)I");
  m_wave = (*jenv)->GetMethodID(jenv, c, "hapticWave", "([J[I)I");
  m_rumble = (*jenv)->GetMethodID(jenv, c, "hapticRumble", "(IIII)I");
  m_cancel = (*jenv)->GetMethodID(jenv, c, "hapticCancel", "()I");
  m_played = (*jenv)->GetMethodID(jenv, c, "hapticPlayed", "()I");
  m_raw_touch = (*jenv)->GetMethodID(jenv, c, "rawTouch", "(Z)V");
  m_touch_frame = (*jenv)->GetMethodID(jenv, c, "touchFrame", "(I)I");
  dev_jni_init(c);
  os_jni_init(c);
  (*jenv)->DeleteLocalRef(jenv, c);
}

static int jcall_int(jmethodID m, ...) {
  if (!jenv || !m) return HAP_UNSUPPORTED;
  va_list ap;
  va_start(ap, m);
  jint r = (*jenv)->CallIntMethodV(jenv, jactivity, m, ap);
  va_end(ap);
  if ((*jenv)->ExceptionCheck(jenv)) {
    (*jenv)->ExceptionDescribe(jenv);
    (*jenv)->ExceptionClear(jenv);
    return HAP_UNSUPPORTED;
  }
  return r;
}

static int haptic_caps(void) { return jcall_int(m_caps); }

#include "w2c_android_dev.c" /* the other device imports and the device probe: motion, screen, pointer, camera, mic */
#include "w2c_android_os.c"  /* clipboard, WebSocket */
#ifdef LUDENS_PROBE
#include "w2c_os_probe.c" /* files, clipboard and crash report against app/os_probe.mojo */
#endif

u32 w2c_env_os_dev_vibrate(struct w2c_env* env, u64 ptr, u32 count) {
  (void)env;
  haptic_calls++;
  if (count == 0) return (u32)jcall_int(m_cancel);
  if ((int)count < 0 || count > MAX_STEPS || !in_bounds(ptr, 2 * (u64)count)) return (u32)HAP_INVALID;
  jlong ms[MAX_STEPS];
  const u8* b = at(ptr);
  for (u32 i = 0; i < count; i++) ms[i] = b[2 * i] | (b[2 * i + 1] << 8);
  jlongArray arr = (*jenv)->NewLongArray(jenv, (jsize)count);
  (*jenv)->SetLongArrayRegion(jenv, arr, 0, (jsize)count, ms);
  int r = jcall_int(m_pattern, arr);
  (*jenv)->DeleteLocalRef(jenv, arr);
  return (u32)r;
}

/* Steps of [u16 LE ms][u8 strength][u8 0] (platform/haptics.mojo vibrate_wave). */
u32 w2c_env_os_dev_vibrate_wave(struct w2c_env* env, u64 ptr, u32 count) {
  (void)env;
  haptic_calls++;
  if (count < 1 || count > MAX_STEPS || !in_bounds(ptr, 4 * (u64)count)) return (u32)HAP_INVALID;
  jlong ms[MAX_STEPS];
  jint strength[MAX_STEPS];
  const u8* b = at(ptr);
  for (u32 i = 0; i < count; i++) {
    ms[i] = b[4 * i] | (b[4 * i + 1] << 8), strength[i] = b[4 * i + 2];
    if (ms[i] > MAX_VIBRATE_MS || b[4 * i + 3] != 0) return (u32)HAP_INVALID;
  }
  jlongArray ja = (*jenv)->NewLongArray(jenv, (jsize)count);
  jintArray jb = (*jenv)->NewIntArray(jenv, (jsize)count);
  (*jenv)->SetLongArrayRegion(jenv, ja, 0, (jsize)count, ms);
  (*jenv)->SetIntArrayRegion(jenv, jb, 0, (jsize)count, strength);
  int r = jcall_int(m_wave, ja, jb);
  (*jenv)->DeleteLocalRef(jenv, ja), (*jenv)->DeleteLocalRef(jenv, jb);
  return (u32)r;
}

/* Pad n is the gamepad in input slot n (pads[], the same numbering the key codes use). */
u32 w2c_env_os_dev_rumble(struct w2c_env* env, u32 pad, u32 strong, u32 weak, u32 ms) {
  (void)env;
  haptic_calls++;
  int device = pad < GAMEPADS ? pads[pad].device : -1;
  return (u32)jcall_int(m_rumble, (jint)device, (jint)strong, (jint)weak, (jint)ms);
}

/* ---- life cycle ------------------------------------------------------------------------------------------------ */

/* Window pixels per dp (density / 160): the game's touch targets are sized in dp (UiEnv.px_per_dp, the editor's layout). */
static void set_density(struct android_app* a) {
  int32_t dpi = a->config ? AConfiguration_getDensity(a->config) : 0;
  if (g_id && dpi > 0 && dpi != ACONFIGURATION_DENSITY_ANY && dpi != ACONFIGURATION_DENSITY_NONE)
    w2c_app_app_set_density(&g_app, g_id, (float)dpi / 160.0f);
}

static void start(struct android_app* a) {
  w2c_native_window = a->window;
  fault_handlers_save_system();
  wasm_rt_init();
  install_fault_handlers(); /* this thread runs the module: the alternate signal stack is per thread */
  wasm2c_app_instantiate(&g_app, &g_env);
  int w = ANativeWindow_getWidth(a->window), h = ANativeWindow_getHeight(a->window);
  g_id = w2c_app_app_init(&g_app, str_in("#canvas"), 7, (u32)w, (u32)h);
  if (!g_id || w2c_app_app_set_mode(&g_app, g_id, 1) != 0) {
    LOG("app_init or app_set_mode failed");
    g_id = 0;
    return;
  }
  look_x = (float)w / 2, look_y = (float)h / 2;
  set_density(a);
  w2c_app_app_set_build_id(&g_app, g_id, str_in(LUDENS_BUILD_ID), strlen(LUDENS_BUILD_ID));
  int raw = (int)w2c_app_app_touch_input(&g_app, g_id); /* the game wants every finger: PadView sends them, no pad */
  if (m_raw_touch) (*jenv)->CallVoidMethod(jenv, jactivity, m_raw_touch, (jboolean)(raw == 1));
  g_touch_frames = raw == 1 ? jcall_int(m_touch_frame, 0) : 0;
  if (g_touch_frames < 0) g_touch_frames = 0;
  LOG("window %dx%d, app started%s%s", w, h, g_script ? ", script first" : "", raw == 1 ? ", raw touches" : "");
  if (g_script)
    send(EV_KEY, 68, DOWN, 0, 0, 0); /* D, as in game_node.mjs */
  else
    load_assets(a);
  g_last_ns = g_start_ns = mono_ns();
}

/* Into the background: let go of every held input (its release would never arrive), stop the sound. */
static int in_script(void) { return g_script && g_frames < SCRIPT_END; }

static void pause_app(void) {
  if (g_paused || !g_id) return;
  g_paused = 1;
  if (in_script()) return; /* the script holds D: releasing it would change the hash CI compares */
  look_end();
  release_pads();
  w2c_app_app_release_input(&g_app, g_id);
  audio_close();
  /* The game pauses and writes its autosave now: after onPause the process may be killed without another call (#199). */
  struct timespec wall;
  clock_gettime(CLOCK_REALTIME, &wall);
  w2c_app_app_wall_clock(&g_app, g_id, (f64)wall.tv_sec * 1000.0 + (f64)(wall.tv_nsec / 1000000));
  int wrote = (int)w2c_app_app_suspend(&g_app, g_id, 1);
  g_suspended = 1;
  g_hidden_ns = mono_ns();
  LOG("LUDENS_SUSPEND {\"reason\":1,\"wrote\":%d,\"frame\":%d,\"hash\":\"%llu\",\"fileWrites\":%d,\"fileErrors\":%d}", wrote,
      g_frames, (unsigned long long)w2c_app_app_game_hash(&g_app, g_id), file_writes, file_errors);
}

static void resume_app(struct android_app* a) {
  if (!g_paused || !g_id || !a->window) return;
  g_paused = 0;
  g_last_ns = mono_ns(); /* the time away is not game time */
  if (g_suspended) {
    f64 hidden_ms = (f64)(g_last_ns - g_hidden_ns) / 1e6;
    w2c_app_app_resume(&g_app, g_id, hidden_ms);
    g_suspended = 0;
    LOG("LUDENS_RESUME {\"hiddenMs\":%.0f,\"frame\":%d}", hidden_ms, g_frames);
  }
  audio_open();
}

static void on_cmd(struct android_app* a, int32_t cmd) {
#ifdef LUDENS_PROBE
  if (g_os_probe) {
    if (cmd == APP_CMD_INIT_WINDOW && !g_os_probe_state) {
      wasm_rt_init();
      g_os_probe_state = os_probe_start(g_os_probe) ? 1 : 2;
      LOG("os probe phase %d %s", g_os_probe, g_os_probe_state == 1 ? "started" : "failed to start");
    }
    return;
  }
  if (g_probe) {
    if (cmd == APP_CMD_INIT_WINDOW && !g_probe_started) {
      wasm_rt_init();
      g_probe_started = probe_start();
      LOG("device probe %s", g_probe_started ? "started" : "failed to start");
    }
    return;
  }
#endif
  switch (cmd) {
    case APP_CMD_INIT_WINDOW:
      if (!a->window) break;
      if (!g_id) {
        start(a);
      } else {
        w2c_native_window = a->window;
        u32 w = (u32)ANativeWindow_getWidth(a->window), h = (u32)ANativeWindow_getHeight(a->window);
        w2c_wgpu_window_new(w, h);
        w2c_app_app_resize(&g_app, g_id, w, h);
        LOG("new window %ux%u", w, h);
      }
      if (a->activityState == APP_CMD_RESUME) resume_app(a);
      break;
    case APP_CMD_TERM_WINDOW:
      pause_app();
      w2c_wgpu_window_lost();
      w2c_native_window = NULL;
      break;
    case APP_CMD_WINDOW_RESIZED:
    case APP_CMD_CONFIG_CHANGED:
      if (g_id && a->window)
        w2c_app_app_resize(&g_app, g_id, (u32)ANativeWindow_getWidth(a->window), (u32)ANativeWindow_getHeight(a->window));
      set_density(a);
      break;
    case APP_CMD_PAUSE:
      pause_app();
      LOG("paused at frame %d", g_frames);
      break;
    case APP_CMD_RESUME:
      resume_app(a);
      LOG("resumed");
      break;
    case APP_CMD_LOST_FOCUS: /* a system dialog or the notification shade: keys held now are never released */
      LOG("focus lost at frame %d", g_frames);
      if (g_id && !in_script()) look_end(), release_pads(), w2c_app_app_release_input(&g_app, g_id);
      break;
    default:
      break;
  }
}

static void stats(void) {
  LOG("LUDENS_STATS {\"frames\":%d,\"inputs\":%llu,\"inputsDropped\":%llu,\"audioRendered\":%llu,\"audioPlayed\":%u,"
      "\"underruns\":%u,\"audioOpen\":%d,\"audioError\":\"%s\",\"audioTarget\":%u,\"lastFrameMs\":%.1f,"
      "\"uptimeMs\":%llu,\"hapticCaps\":%d,\"hapticCalls\":%llu,\"hapticPlayed\":%d,\"fileWrites\":%d,"
      "\"fileReads\":%d,\"fileErrors\":%d,\"net\":%d,\"netSent\":%llu,\"netReceived\":%llu,\"hash\":\"%llu\"}",
      g_frames, (unsigned long long)g_inputs, (unsigned long long)q_dropped, (unsigned long long)rendered,
      atomic_load(&played), atomic_load(&underruns), stream != NULL, AAudio_convertResultToText(audio_error),
      audio_target, g_last_dt * 1000, (unsigned long long)((mono_ns() - g_start_ns) / 1000000),
      haptic_caps(), (unsigned long long)haptic_calls, jcall_int(m_played), file_writes, file_reads, file_errors,
      net_state, (unsigned long long)net_sent, (unsigned long long)net_received,
      (unsigned long long)w2c_app_app_game_hash(&g_app, g_id));
}

static void step(struct android_app* a) {
  f64 dt = 1.0 / 60;
  u64 now = mono_ns();
  int scripted = g_script && g_frames < SCRIPT_END;
  int touching = g_touch_frames > 0 && !g_touch_done;
  if (touching) { /* a touch-script launch: frame f's fingers come from MainActivity.touchFrame, a fixed 1/60 s step */
    if (g_frames > 0) jcall_int(m_touch_frame, g_frames); /* frame 0's were queued at start */
    read_input(a);
    drain_java();
  } else if (scripted) {
    if (g_frames == 10) send(EV_KEY, 32, DOWN, 0, 0, 0); /* Space */
    read_input(a); /* emptied, not used: the script's input only */
    pthread_mutex_lock(&q_lock), qn = 0, pthread_mutex_unlock(&q_lock);
  } else {
    dt = (f64)(now - g_last_ns) / 1e9;
    if (dt > 0.1) dt = 0.1;
    read_input(a);
    poll_pads(dt);
    drain_java();
    dev_poll();
  }
  os_android_poll();
  g_last_ns = now;
  g_last_dt = dt;
  if (!scripted) {
    unsigned want = (unsigned)(1.5 * dt * RATE) + 2048;
    audio_target = want < TARGET_FRAMES ? TARGET_FRAMES : want > CAPACITY - BLOCK ? CAPACITY - BLOCK : want;
  }
  frame(g_id, dt);
  if (g_trap) { /* the module is stopped where it trapped: no more frames; the report goes out on the next launch */
    LOG("LUDENS_CRASH {\"trap\":\"%s\",\"frame\":%d,\"armed\":%d,\"written\":%d}", trap_name(g_trap), g_frames,
        crash_armed, crash_written);
    audio_close();
    g_id = 0;
    GameActivity_finish(a->activity);
    return;
  }
  w2c_wgpu_present();
  if (scripted && g_frames == 10) {
    send(EV_KEY, 32, UP, 0, 0, 0);
    u64 buf = w2c_app_mw_alloc(&g_app, 4800 * 2 * 4, 16); /* game_node.mjs renders 4800 frames of audio here */
    w2c_app_app_audio_render(&g_app, g_id, buf, 4800);
  }
  ++g_frames;
  if (touching && g_frames >= g_touch_frames) { /* the module's touch report: scripts/android_apk.py --touch compares it */
    g_touch_done = 1;
    u32 len = w2c_app_app_state(&g_app, g_id);
    const char* st = (const char*)at(w2c_app_app_text_ptr(&g_app, g_id));
    const char* t = st; /* the whole state: touches, controls, selection, journal (scripts/android_apk.py compares) */
    int n = (int)len;
    /* One Android log entry holds about 1000 bytes (the 45-gesture report is longer), so the report goes out in parts
       of 800 bytes, each ending with '|' so that no trailing space is lost; scripts/android_apk.py joins them. */
    char head[96];
    int hn = snprintf(head, sizeof head, "{\"frames\":%d,\"inputs\":%llu,\"state\":", g_frames, (unsigned long long)g_inputs);
    const char* body = n > 0 ? t : "{}";
    int bn = n > 0 ? n : 2, part = 0;
    LOG("LUDENS_TOUCH_PART %d %.*s|", part++, hn, head);
    for (int i = 0; i < bn; i += 800) LOG("LUDENS_TOUCH_PART %d %.*s|", part++, bn - i < 800 ? bn - i : 800, body + i);
    LOG("LUDENS_TOUCH_PART %d }|", part++);
    LOG("LUDENS_TOUCH_END %d", part);
  }
  if (g_script && g_frames == SCRIPT_FRAMES) g_hash240 = w2c_app_app_game_hash(&g_app, g_id);
  if (g_script && g_frames == SCRIPT_END) {
    LOG("LUDENS_RESULT {\"meshHash\":\"%llu\",\"hash\":\"%llu\",\"hash300\":\"%llu\",\"frames\":%d}",
        (unsigned long long)w2c_app_app_mesh_hash(&g_app), (unsigned long long)g_hash240,
        (unsigned long long)w2c_app_app_game_hash(&g_app, g_id), g_frames);
    send(EV_KEY, 68, UP, 0, 0, 0);
    load_assets(a);
  }
  if (g_script && g_frames > SCRIPT_END) net_test_step();
  int lic_open = (int)w2c_app_app_licenses(&g_app, g_id, -1);
  if (lic_open != g_lic_open || (lic_open && g_frames % 30 == 0)) { /* android_apk.py follows the licenses screen here */
    g_lic_open = lic_open;
    u32 n = w2c_app_app_licenses_info(&g_app, g_id);
    LOG("LUDENS_LICENSES %.*s", (int)n, (const char*)at(w2c_app_app_text_ptr(&g_app, g_id)));
  }
  if (g_console_frame < 0 && w2c_app_app_telemetry(&g_app, g_id, -1) == 1) g_console_wait++;
  if (g_console_frame && (g_frames == g_console_frame || (g_console_frame < 0 && g_console_wait == -g_console_frame))) {
    g_console_frame = 0;
    LOG("console: %s (frame %d, %d frames with telemetry on)", g_console, g_frames, g_console_wait);
    int crc = (int)w2c_app_app_console(&g_app, g_id, str_in(g_console), strlen(g_console));
    LOG("console: %s answered %d", g_console, crc); /* not reached when the line traps (crash) */
  }
  if (tel_collector_set()) { /* android_apk.py follows telemetry here (#147): logged when the choice changes, when the
                                 consent screen opens or closes (looked at every 30 frames) and every 300 frames */
    int st = (int)w2c_app_app_telemetry(&g_app, g_id, -1);
    if (st != g_tel_state || g_frames % 30 == 0) {
      u32 tn = w2c_app_app_telemetry_info(&g_app, g_id);
      const char* tj = (const char*)at(w2c_app_app_text_ptr(&g_app, g_id));
      int tel_open = strstr(tj, "\"consentOpen\":true") != NULL;
      if (st != g_tel_state || tel_open != g_tel_open || g_frames % STATS_EVERY == 0) LOG("LUDENS_TEL %.*s", (int)tn, tj);
      g_tel_open = tel_open, g_tel_state = st;
    }
  }
  if (g_restore == 1 && g_frames >= RESTORE_FRAME) {
    int rc = (int)w2c_app_app_load_autosave(&g_app, g_id);
    g_restore = rc == 0 ? 2 : 3;
    if (rc != 0) LOG("LUDENS_RESTORE {\"state\":-2,\"asked\":%d}", rc);
  } else if (g_restore == 2) {
    int st = (int)w2c_app_app_load_autosave_state(&g_app, g_id);
    if (st != 1) {
      g_restore = 3;
      LOG("LUDENS_RESTORE {\"state\":%d,\"frame\":%d,\"hash\":\"%llu\"}", st, g_frames,
          (unsigned long long)w2c_app_app_game_hash(&g_app, g_id));
    }
  }
  audio_fill();
  if (g_frames % STATS_EVERY == 0) stats();
}

void android_main(struct android_app* a) {
  a->onAppCmd = on_cmd;
  jni_init(a);
  snprintf(g_files_dir, sizeof g_files_dir, "%s", a->activity->internalDataPath ? a->activity->internalDataPath : ".");
  static char files_root[600];
  snprintf(files_root, sizeof files_root, "%s/ludens", g_files_dir);
  mkdir(files_root, 0700);
  g_files_root = files_root; /* os_file_* on disk (w2c_host.c) */
  android_app_set_key_event_filter(a, key_filter);
  android_app_set_motion_event_filter(a, motion_filter);
  static const int32_t axes[] = {AMOTION_EVENT_AXIS_Z,        AMOTION_EVENT_AXIS_RZ,    AMOTION_EVENT_AXIS_HAT_X,
                                 AMOTION_EVENT_AXIS_HAT_Y,    AMOTION_EVENT_AXIS_LTRIGGER, AMOTION_EVENT_AXIS_RTRIGGER,
                                 AMOTION_EVENT_AXIS_BRAKE,    AMOTION_EVENT_AXIS_GAS};
  for (size_t i = 0; i < sizeof axes / sizeof *axes; i++) GameActivityPointerAxes_enableAxis(axes[i]);
  while (!a->destroyRequested) {
    struct android_poll_source* src = NULL;
    int running = (g_id && a->window && !g_paused) || g_probe_started || g_os_probe_state == 1;
    int r = ALooper_pollOnce(running ? 0 : -1, NULL, NULL, (void**)&src);
    if (r == ALOOPER_POLL_ERROR) break;
    if (src) src->process(a, src);
#ifdef LUDENS_PROBE
    if (g_probe) {
      if (g_probe_started) probe_step(), usleep(16667); /* about 60 steps a second, as frames */
      continue;
    }
    if (g_os_probe) {
      if (g_os_probe_state == 1) {
        os_android_poll();
        if (os_probe_step()) LOG("LUDENS_OS %s", os_probe_result()), g_os_probe_state = 2;
        usleep(16667);
      }
      continue;
    }
#endif
    if (g_id && a->window && !g_paused) step(a);
  }
  audio_close();
  asset_stop(&g_pack); /* the workers read through this activity's asset manager */
  (*a->activity->vm)->DetachCurrentThread(a->activity->vm);
}
