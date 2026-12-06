/* Android entry point for the wasm2c host (shell/android/, docs/native-shell.md). GameActivity's native glue calls
 * android_main; the imports are w2c_host.c's (included, without its main) and w2c_wgpu.c's, which draws to the
 * activity's window through wgpu-native (Vulkan).
 *
 * The first 240 frames replay the script of scripts/game_node.mjs (D held, Space at frame 10) with a fixed 1/60 s
 * step, then logcat gets one line `LUDENS_RESULT {"meshHash":...,"hash":...}` that CI compares with node. After that
 * the game runs on the real clock and a touch drag is a left-button mouse drag (camera turn).
 */
#define W2C_NO_MAIN
#include "w2c_host.c"

#include <android/log.h>
#include <game-activity/native_app_glue/android_native_app_glue.h>

/* from w2c_wgpu.c (its header repeats struct w2c_env, which w2c_host.c already defined) */
extern void* w2c_native_window;
void w2c_wgpu_present(void);

#define LOG(...) __android_log_print(ANDROID_LOG_INFO, "ludens", __VA_ARGS__)

enum { EV_KEY = 1, EV_MOUSE_BUTTON = 2, EV_CURSOR_POS = 3, UP = 0, DOWN = 1, SCRIPT_FRAMES = 240 };

static struct w2c_env g_env;
static u64 g_id;      /* the app, 0 until the window exists */
static int g_frames;  /* frames run so far */
static u64 g_last_ns; /* clock at the previous frame, for dt after the script */

static void start(struct android_app* a) {
  w2c_native_window = a->window;
  wasm_rt_init();
  wasm2c_app_instantiate(&g_app, &g_env);
  int w = ANativeWindow_getWidth(a->window), h = ANativeWindow_getHeight(a->window);
  g_id = w2c_app_app_init(&g_app, str_in("#canvas"), 7, (u32)w, (u32)h);
  if (!g_id || w2c_app_app_set_mode(&g_app, g_id, 1) != 0) {
    LOG("app_init or app_set_mode failed");
    g_id = 0;
    return;
  }
  w2c_app_app_input(&g_app, g_id, EV_KEY, 68, DOWN, 0, 0, 0); /* D, as in game_node.mjs */
  LOG("window %dx%d, app started", w, h);
}

static void on_cmd(struct android_app* a, int32_t cmd) {
  if (cmd == APP_CMD_INIT_WINDOW && a->window && !g_id) start(a);
  if (cmd == APP_CMD_WINDOW_RESIZED && g_id && a->window)
    w2c_app_app_resize(&g_app, g_id, (u32)ANativeWindow_getWidth(a->window), (u32)ANativeWindow_getHeight(a->window));
}

static void touches(struct android_app* a) {
  struct android_input_buffer* ib = android_app_swap_input_buffers(a);
  if (!ib) return;
  for (uint64_t i = 0; i < ib->motionEventsCount; i++) {
    GameActivityMotionEvent* e = &ib->motionEvents[i];
    if (e->pointerCount == 0) continue;
    float x = GameActivityPointerAxes_getX(&e->pointers[0]), y = GameActivityPointerAxes_getY(&e->pointers[0]);
    int act = e->action & AMOTION_EVENT_ACTION_MASK;
    w2c_app_app_input(&g_app, g_id, EV_CURSOR_POS, 0, 0, 0, x, y);
    if (act == AMOTION_EVENT_ACTION_DOWN) w2c_app_app_input(&g_app, g_id, EV_MOUSE_BUTTON, 0, DOWN, 0, x, y);
    if (act == AMOTION_EVENT_ACTION_UP || act == AMOTION_EVENT_ACTION_CANCEL)
      w2c_app_app_input(&g_app, g_id, EV_MOUSE_BUTTON, 0, UP, 0, x, y);
  }
  android_app_clear_motion_events(ib);
  android_app_clear_key_events(ib);
}

static void step(struct android_app* a) {
  f64 dt = 1.0 / 60;
  u64 now = mono_ns();
  if (g_frames < SCRIPT_FRAMES) {
    if (g_frames == 10) w2c_app_app_input(&g_app, g_id, EV_KEY, 32, DOWN, 0, 0, 0); /* Space */
  } else {
    touches(a);
    dt = (f64)(now - g_last_ns) / 1e9;
    if (dt > 0.1) dt = 0.1;
  }
  g_last_ns = now;
  frame(g_id, dt);
  w2c_wgpu_present();
  if (g_frames == 10) {
    w2c_app_app_input(&g_app, g_id, EV_KEY, 32, UP, 0, 0, 0);
    u64 buf = w2c_app_mw_alloc(&g_app, 4800 * 2 * 4, 16); /* game_node.mjs renders 4800 frames of audio here */
    w2c_app_app_audio_render(&g_app, g_id, buf, 4800);
  }
  if (++g_frames == SCRIPT_FRAMES) {
    LOG("LUDENS_RESULT {\"meshHash\":\"%llu\",\"hash\":\"%llu\",\"frames\":%d}",
        (unsigned long long)w2c_app_app_mesh_hash(&g_app), (unsigned long long)w2c_app_app_game_hash(&g_app, g_id),
        g_frames);
    w2c_app_app_input(&g_app, g_id, EV_KEY, 68, UP, 0, 0, 0);
  }
}

void android_main(struct android_app* a) {
  a->onAppCmd = on_cmd;
  while (!a->destroyRequested) {
    struct android_poll_source* src = NULL;
    int r = ALooper_pollOnce(g_id ? 0 : -1, NULL, NULL, (void**)&src);
    if (r == ALOOPER_POLL_ERROR) break;
    if (src) src->process(a, src);
    if (g_id && a->window) step(a);
  }
}
