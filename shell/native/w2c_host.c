/* Native host for build/app.wasm compiled ahead of time by wasm2c (probe for the shared native shell; see
 * docs/native-shell.md). The same .wasm the web shell loads is turned into C by wasm2c, compiled with clang and linked
 * with this file, wasm2c's runtime and the generated stubs (build/w2c/stubs.c, the imports this file does not define).
 *
 *     build/w2c/app_native [stats-frames [capture.ppm [font.lfont]]]   (capture: the -DW2C_GPU build only)
 *
 * runs the same script as scripts/game_node.mjs (D held, Space at frame 10, 240 frames, audio after the jump, then
 * stats-frames more) and prints the same JSON, so scripts/w2c_host.py can compare it with node field by field.
 * Default build: the wgpu* imports are stubs that never deliver an adapter, as under node (no navigator.gpu), so the
 * game steps and no frame is drawn. Built with -DW2C_GPU (scripts/w2c_host.py --gpu), shell/native/w2c_wgpu.c and the
 * generated wgpu_imports.c implement them on wgpu-native, and a capture path writes one drawn frame.
 *
 * Imports defined here: host_* (clock, write), os_* files (in-memory storage, results delivered between frames like
 * the web host's Promise callbacks), net_* (no socket: send -1, poll 0, like net_host.mjs without ?ws).
 */
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include "app.h"
#ifdef __ANDROID__
#include <android/log.h>
#endif

struct w2c_env {
  int unused;
};

static w2c_app g_app;
w2c_app* host_app(void) { return &g_app; }

/* The memory the imports read and write: the app's, unless a host runs a second module (w2c_android.c's device probe)
 * and points this at that module's memory while it calls it. */
static wasm_rt_memory_t* g_mem;
static wasm_rt_memory_t* mem(void) { return g_mem ? g_mem : w2c_app_memory(&g_app); }
static u8* at(u64 ptr) { return mem()->data + ptr; }
static int in_bounds(u64 ptr, u64 n) { return ptr <= mem()->size && n <= mem()->size - ptr; }

/* ---- host_* ---------------------------------------------------------------------------------------------- */

static u64 mono_ns(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (u64)ts.tv_sec * 1000000000ull + (u64)ts.tv_nsec;
}

u64 w2c_env_host_now_ns(struct w2c_env* env) {
  (void)env;
  return mono_ns();
}

void w2c_env_host_write(struct w2c_env* env, u32 fd, u64 ptr, u64 n) {
  (void)env;
  if (in_bounds(ptr, n)) {
#ifdef __ANDROID__
    __android_log_print(fd == 2 ? ANDROID_LOG_WARN : ANDROID_LOG_INFO, "ludens", "%.*s", (int)n, (const char*)at(ptr));
#else
    ssize_t r = write(fd == 2 ? 2 : 1, at(ptr), (size_t)n);
    (void)r;
#endif
  }
}

/* ---- net_*: no socket ------------------------------------------------------------------------------------ */

u32 w2c_env_net_send(struct w2c_env* env, u64 ptr, u64 len) {
  (void)env, (void)ptr, (void)len;
  return (u32)-1;
}

u64 w2c_env_net_poll(struct w2c_env* env, u64 buf, u64 cap) {
  (void)env, (void)buf, (void)cap;
  return 0;
}

/* ---- os_*: files in memory, results queued ---------------------------------------------------------------- */

enum { KIND_FILE = 2, MAX_FILES = 64, MAX_PACKETS = 256, MAX_FILE_BYTES = 64 << 20 };

typedef struct {
  char path[257];
  u8* data;
  u64 len;
} File;

typedef struct {
  u8* bytes;
  u64 len;
} Packet;

static File files[MAX_FILES];
static int nfiles;
/* `pending` holds results made during this frame; they move to `inbox` between frames, the point where the web host's
 * Promise callbacks run. */
static Packet pending[MAX_PACKETS], inbox[MAX_PACKETS];
static int npending, ninbox, inbox_head;
static int file_writes, file_reads, refused, dropped;

static int valid_path(const char* p, u64 n) {
  if (n == 0 || n > 256 || p[0] == '/' || p[n - 1] == '/') return 0;
  for (u64 i = 0; i < n; i++) {
    char c = p[i];
    int ok = (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '.' || c == '_' ||
             c == '-' || c == ' ' || c == '/';
    if (!ok) return 0;
  }
  /* no empty, "." or ".." segment */
  u64 s = 0;
  for (u64 i = 0; i <= n; i++) {
    if (i == n || p[i] == '/') {
      u64 l = i - s;
      if (l == 0 || (l == 1 && p[s] == '.') || (l == 2 && p[s] == '.' && p[s + 1] == '.')) return 0;
      s = i + 1;
    }
  }
  return 1;
}

static File* find_file(const char* path) {
  for (int i = 0; i < nfiles; i++)
    if (strcmp(files[i].path, path) == 0) return &files[i];
  return NULL;
}

static void queue(u8 kind, u32 id, u8 status, const u8* payload, u64 n) {
  if (npending == MAX_PACKETS) {
    dropped++;
    return;
  }
  u8* b = malloc(6 + n);
  b[0] = kind;
  memcpy(b + 1, &id, 4); /* little-endian host */
  b[5] = status;
  if (n) memcpy(b + 6, payload, n);
  pending[npending++] = (Packet){b, 6 + n};
}

static void deliver_pending(void) {
  if (inbox_head == ninbox) inbox_head = ninbox = 0;
  for (int i = 0; i < npending; i++) {
    if (ninbox == MAX_PACKETS) {
      free(pending[i].bytes);
      dropped++;
    } else {
      inbox[ninbox++] = pending[i];
    }
  }
  npending = 0;
}

u32 w2c_env_os_file_write(struct w2c_env* env, u64 pp, u64 pl, u64 dp, u64 dl) {
  (void)env;
  if (!in_bounds(pp, pl) || !in_bounds(dp, dl) || dl > MAX_FILE_BYTES || !valid_path((const char*)at(pp), pl)) {
    refused++;
    return (u32)-1;
  }
  char path[257];
  memcpy(path, at(pp), pl);
  path[pl] = 0;
  File* f = find_file(path);
  if (!f) {
    if (nfiles == MAX_FILES) {
      refused++;
      return (u32)-1;
    }
    f = &files[nfiles++];
    strcpy(f->path, path);
    f->data = NULL;
  }
  free(f->data);
  f->data = malloc(dl ? dl : 1);
  memcpy(f->data, at(dp), dl);
  f->len = dl;
  file_writes++;
  return 0;
}

u32 w2c_env_os_file_read_request(struct w2c_env* env, u32 id, u64 pp, u64 pl) {
  (void)env;
  if (!in_bounds(pp, pl) || !valid_path((const char*)at(pp), pl)) {
    refused++;
    return (u32)-1;
  }
  char path[257];
  memcpy(path, at(pp), pl);
  path[pl] = 0;
  file_reads++;
  File* f = find_file(path);
  if (f)
    queue(KIND_FILE, id, 0, f->data, f->len);
  else
    queue(KIND_FILE, id, 1, NULL, 0);
  return 0;
}

u64 w2c_env_os_poll(struct w2c_env* env, u64 buf, u64 cap) {
  (void)env;
  if (inbox_head == ninbox) return 0;
  Packet p = inbox[inbox_head++];
  if (p.len > cap || !in_bounds(buf, p.len)) {
    free(p.bytes);
    dropped++;
    return (u64)-1;
  }
  memcpy(at(buf), p.bytes, p.len);
  free(p.bytes);
  return p.len;
}

/* ---- driver: the script of scripts/game_node.mjs ------------------------------------------------------------ */

static u64 str_in(const char* s) {
  u64 n = strlen(s);
  u64 p = w2c_app_mw_alloc(&g_app, n + 1, 1);
  memcpy(at(p), s, n + 1);
  return p;
}

static u32 frame(u64 app, f64 dt) {
  u32 r = w2c_app_app_frame(&g_app, app, dt);
  deliver_pending();
  return r;
}

#ifndef W2C_NO_MAIN /* shell/native/w2c_android.c includes this file for the imports and has its own entry point */
int main(int argc, char** argv) {
  int stats_frames = argc > 1 ? atoi(argv[1]) : 0;
  wasm_rt_init();
  static struct w2c_env env;
  u64 t0 = mono_ns();
  wasm2c_app_instantiate(&g_app, &env);
  u64 t_inst = mono_ns() - t0;

  u64 canvas = str_in("#canvas");
  u64 app = w2c_app_app_init(&g_app, canvas, 7, 640, 480);
  if (app == 0) {
    fprintf(stderr, "app_init returned 0\n");
    return 1;
  }
  if (w2c_app_app_game_hash(&g_app, app) != 0) {
    fprintf(stderr, "a game before app_set_mode\n");
    return 1;
  }
  if (w2c_app_app_set_mode(&g_app, app, 1) != 0) {
    fprintf(stderr, "app_set_mode failed\n");
    return 1;
  }
  const u32 KEY = 1, DOWN = 1, UP = 0;
  w2c_app_app_input(&g_app, app, KEY, 68, DOWN, 0, 0, 0); /* D */
  u64 buf = w2c_app_mw_alloc(&g_app, 4800 * 2 * 4, 16);
  double rms = 0;
  u64 t1 = mono_ns();
  for (int f = 0; f < 240; f++) {
    if (f == 10) w2c_app_app_input(&g_app, app, KEY, 32, DOWN, 0, 0, 0); /* Space */
    frame(app, 1.0 / 60);
    if (f == 10) {
      w2c_app_app_input(&g_app, app, KEY, 32, UP, 0, 0, 0);
      if (w2c_app_app_audio_render(&g_app, app, buf, 4800) != 0) {
        fprintf(stderr, "app_audio_render failed\n");
        return 1;
      }
      /* Sum in f64 in index order, like Array.reduce in game_node.mjs. */
      float* pcm = (float*)at(buf);
      for (int i = 0; i < 4800 * 2; i++) rms += (double)pcm[i] * (double)pcm[i];
      rms = sqrt(rms / (4800 * 2));
    }
  }
  u64 t_script = mono_ns() - t1;
  printf("{\"meshHash\":\"%llu\",\"hash\":\"%llu\",\"rmsAfterJump\":%.17g",
         (unsigned long long)w2c_app_app_mesh_hash(&g_app), (unsigned long long)w2c_app_app_game_hash(&g_app, app), rms);
  if (stats_frames > 0) {
    u64 t2 = mono_ns();
    for (int f = 0; f < stats_frames; f++) frame(app, 1.0 / 60);
    u64 t_stats = mono_ns() - t2;
    enum { SEGMENTS = 15, FIELDS = 6, COUNTERS = 6, CTR = 3 };
    u64 p = w2c_app_mw_alloc(&g_app, (SEGMENTS * FIELDS + COUNTERS * CTR) * 8, 16);
    u32 n = w2c_app_app_frame_stats(&g_app, app, p);
    printf(",\"statsFrames\":%u,\"stats\":[", n);
    for (int s = 0; s < SEGMENTS; s++) {
      printf(s ? ",[" : "[");
      for (int k = 0; k < FIELDS; k++) {
        u64 v;
        memcpy(&v, at(p + (u64)(s * FIELDS + k) * 8), 8);
        printf(k ? ",%llu" : "%llu", (unsigned long long)v);
      }
      printf("]");
    }
    printf("],\"statsWallNs\":%llu", (unsigned long long)t_stats);
  }
  if (argc > 2) {
    /* Draw mode (built with -DW2C_GPU against wgpu-native): capture the next drawn frame, write it as a binary PPM. */
    if (argc > 3) { /* the HUD's .lfont, as shell/web/app.ts hands it over (after the hash above, which node has without it) */
      FILE* ff = fopen(argv[3], "rb");
      if (!ff) {
        fprintf(stderr, "cannot open %s\n", argv[3]);
        return 1;
      }
      fseek(ff, 0, SEEK_END);
      long n = ftell(ff);
      fseek(ff, 0, SEEK_SET);
      u64 fp = w2c_app_mw_alloc(&g_app, (u64)n, 16);
      if (fread(at(fp), 1, (size_t)n, ff) != (size_t)n || w2c_app_app_load_font(&g_app, app, fp, (u64)n) != 0) {
        fprintf(stderr, "app_load_font failed\n");
        return 1;
      }
      fclose(ff);
      for (int f = 0; f < 2; f++) frame(app, 1.0 / 60);
    }
    u64 t3 = mono_ns();
    w2c_app_app_request_capture(&g_app, app);
    int f = 0;
    for (; f < 600 && w2c_app_app_capture_ptr(&g_app, app) == 0; f++) frame(app, 1.0 / 60);
    u64 cp = w2c_app_app_capture_ptr(&g_app, app);
    printf(",\"captureFrames\":%d,\"captureNs\":%llu", f, (unsigned long long)(mono_ns() - t3));
    if (cp) {
      u32 pitch = w2c_app_app_capture_pitch(&g_app, app), fmt = w2c_app_app_format(&g_app, app);
      int bgr = fmt == 27 || fmt == 28; /* BGRA8Unorm(Srgb) */
      FILE* o = fopen(argv[2], "wb");
      fprintf(o, "P6\n640 480\n255\n");
      u32 distinct = 0;
      static u8 seen[1 << 15];
      for (int y = 0; y < 480; y++)
        for (int x = 0; x < 640; x++) {
          u8* px = at(cp + (u64)y * pitch + (u64)x * 4);
          u8 rgb[3] = {px[bgr ? 2 : 0], px[1], px[bgr ? 0 : 2]};
          fwrite(rgb, 1, 3, o);
          u32 k = (rgb[0] >> 3) << 10 | (rgb[1] >> 3) << 5 | rgb[2] >> 3;
          if (!seen[k]) seen[k] = 1, distinct++;
        }
      fclose(o);
      printf(",\"captureFormat\":%u,\"capturePitch\":%u,\"captureColours15\":%u", fmt, pitch, distinct);
      w2c_app_app_capture_release(&g_app, app);
    }
  }
  printf(",\"instantiateNs\":%llu,\"scriptNs\":%llu,\"fileWrites\":%d,\"fileReads\":%d,\"refused\":%d,\"dropped\":%d}\n",
         (unsigned long long)t_inst, (unsigned long long)t_script, file_writes, file_reads, refused, dropped);
  wasm2c_app_free(&g_app);
  wasm_rt_free();
  return 0;
}
#endif
