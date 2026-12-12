/* Native host for build/app.wasm compiled ahead of time by wasm2c (probe for the shared native shell; see
 * docs/native-shell.md). The same .wasm the web shell loads is turned into C by wasm2c, compiled with clang and linked
 * with this file, wasm2c's runtime and the generated stubs (build/w2c/stubs.c, the imports this file does not define).
 *
 *     build/w2c/app_native [stats-frames [capture.ppm [font.lfont]]]   (capture: the -DW2C_GPU build only)
 *     env W2C_WIDTH, W2C_HEIGHT (canvas, default 640 x 480), W2C_SCENE (app_configure after app_set_mode)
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
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <sys/stat.h>
#include <unistd.h>

#include "app.h"
#include "wasm-rt-impl.h"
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

/* ---- net_*: no socket (the Android shell defines W2C_HOST_NET and has a WebSocket) ------------------------------ */

#ifndef W2C_HOST_NET
u32 w2c_env_net_send(struct w2c_env* env, u64 ptr, u64 len) {
  (void)env, (void)ptr, (void)len;
  return (u32)-1;
}

u64 w2c_env_net_poll(struct w2c_env* env, u64 buf, u64 cap) {
  (void)env, (void)buf, (void)cap;
  return 0;
}
#endif

/* ---- os_*: files in memory, or on disk under g_files_root; results queued -------------------------------------
 * g_files_root unset (the Linux test driver): files live in memory for the run, as in game_node.mjs. Set (the Android
 * shell sets the app's private files directory): each os path is a file under it, written to `<path>.tmp`, flushed
 * and renamed over the old one, so a kill mid-write leaves the previous version. */

enum { KIND_CLIPBOARD = 1, KIND_FILE = 2, MAX_FILES = 64, MAX_PACKETS = 256, MAX_FILE_BYTES = 64 << 20 };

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
static int file_writes, file_reads, refused, dropped, file_errors;
static const char* g_files_root;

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

/* A whole packet made elsewhere (malloc'd; the queue takes it, or frees it when full). */
static void queue_packet(Packet p) {
  if (npending == MAX_PACKETS) {
    free(p.bytes);
    dropped++;
    return;
  }
  pending[npending++] = p;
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

/* `root/path` into out; 0 when it does not fit. */
static int disk_path(char* out, size_t cap, const char* path) {
  int n = snprintf(out, cap, "%s/%s", g_files_root, path);
  return n > 0 && (size_t)n < cap - 8; /* room for ".tmp" */
}

/* Every directory above `full`, made when missing. */
static void make_parents(char* full) {
  for (char* c = full + strlen(g_files_root) + 1; *c; c++) {
    if (*c != '/') continue;
    *c = 0;
    mkdir(full, 0700);
    *c = '/';
  }
}

static int disk_write(const char* path, const u8* data, u64 n) {
  char full[1024], tmp[1032];
  if (!disk_path(full, sizeof full, path)) return -1;
  make_parents(full);
  snprintf(tmp, sizeof tmp, "%s.tmp", full);
  int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC, 0600);
  if (fd < 0) return -1;
  for (u64 done = 0; done < n;) {
    ssize_t w = write(fd, data + done, (size_t)(n - done));
    if (w <= 0 && errno != EINTR) {
      close(fd);
      unlink(tmp);
      return -1;
    }
    if (w > 0) done += (u64)w;
  }
  int ok = fsync(fd) == 0;
  ok = close(fd) == 0 && ok;
  if (!ok || rename(tmp, full) != 0) {
    unlink(tmp);
    return -1;
  }
  return 0;
}

/* Status 0 with the bytes, 1 when there is no such file, 2 on any other failure. */
static int disk_read(const char* path, u8** data, u64* n) {
  char full[1024];
  *data = NULL, *n = 0;
  if (!disk_path(full, sizeof full, path)) return 2;
  int fd = open(full, O_RDONLY);
  if (fd < 0) return errno == ENOENT || errno == ENOTDIR ? 1 : 2;
  struct stat st;
  if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size > MAX_FILE_BYTES) {
    close(fd);
    return 2;
  }
  u8* b = malloc((size_t)st.st_size + 1);
  u64 got = 0;
  while (got < (u64)st.st_size) {
    ssize_t r = read(fd, b + got, (size_t)((u64)st.st_size - got));
    if (r < 0 && errno == EINTR) continue;
    if (r <= 0) break;
    got += (u64)r;
  }
  close(fd);
  if (got != (u64)st.st_size) {
    free(b);
    return 2;
  }
  *data = b, *n = got;
  return 0;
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
  if (g_files_root) {
    if (disk_write(path, at(dp), dl) != 0) {
      file_errors++;
      return (u32)-1;
    }
    file_writes++;
    return 0;
  }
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
  if (g_files_root) {
    u8* data;
    u64 n;
    int st = disk_read(path, &data, &n);
    if (st == 2) file_errors++;
    queue(KIND_FILE, id, (u8)st, data, n);
    free(data);
    return 0;
  }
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

/* ---- os_clipboard_*: no clipboard, both calls refused as in os_host.mjs without one (the Android shell defines
 * W2C_HOST_CLIPBOARD and uses the system clipboard) --------------------------------------------------------------- */

#ifndef W2C_HOST_CLIPBOARD
u32 w2c_env_os_clipboard_write(struct w2c_env* env, u64 ptr, u64 len) {
  (void)env, (void)ptr, (void)len;
  refused++;
  return (u32)-1;
}

u32 w2c_env_os_clipboard_read_request(struct w2c_env* env) {
  (void)env;
  refused++;
  return (u32)-1;
}
#endif

/* ---- os_svc_*: no store and no ads (the Android shell defines W2C_HOST_SVC: Play Billing and AdMob) ------------ */

#ifndef W2C_HOST_SVC
u32 w2c_env_os_svc_available(struct w2c_env* env, u32 svc) {
  (void)env, (void)svc;
  return 0;
}

u32 w2c_env_os_svc_request(struct w2c_env* env, u32 svc, u32 op, u32 id, u64 ptr, u64 len) {
  (void)env, (void)svc, (void)op, (void)id, (void)ptr, (void)len;
  refused++;
  return (u32)-5;
}
#endif

/* ---- os_crash_arm and the crash report (app/os_crash.mojo, shell/web/crash_host.mjs) ----------------------------
 * The module tells where its packed crash context lies. When a call into it traps, frame() catches the trap and
 * crash_capture() copies those bytes without calling into the module and writes the report in the format of
 * platform/crash_report.mojo (encodeCrash in crash_host.mjs) to saves/crash/pending: the module sends it on the next
 * launch. wasm2c gives no wasm stack, so the report has the trap's name and no frames. Not armed: nothing is written. */

#define CRASH_PATH "saves/crash/pending"
static wasm_rt_memory_t* crash_mem; /* the memory of the module that armed */
static u64 crash_ptr, crash_len;
static int crash_armed, crash_written;
static wasm_rt_trap_t g_trap; /* the trap that stopped the app, 0 while it runs */

u32 w2c_env_os_crash_arm(struct w2c_env* env, u64 ptr, u64 len) {
  (void)env;
  crash_mem = mem(), crash_ptr = ptr, crash_len = len;
  if (len > 0) crash_armed++;
  return 0;
}

static void put_le(u8* b, u64* at_, u64 v, int n) {
  for (int i = 0; i < n; i++) b[(*at_)++] = (u8)(v >> (8 * i));
}

/* The report bytes for `reason` (malloc'd), or NULL when not armed or the context lies outside the memory. */
static u8* crash_report(const char* reason, u64* out_n) {
  if (!crash_mem || crash_len == 0 || crash_ptr > crash_mem->size || crash_len > crash_mem->size - crash_ptr) return NULL;
  u64 rl = strlen(reason);
  if (rl > 1024) rl = 1024;
  u64 n = 8 + crash_len + 2 + rl + 2, k = 0;
  u8* b = malloc(n + 8);
  put_le(b, &k, 0x5352434c, 4); /* "LCRS" */
  put_le(b, &k, 1, 2);          /* format */
  put_le(b, &k, 0, 2);
  memcpy(b + k, crash_mem->data + crash_ptr, crash_len), k += crash_len;
  put_le(b, &k, rl, 2);
  memcpy(b + k, reason, rl), k += rl;
  put_le(b, &k, 0, 2); /* frames */
  u64 h = 0xcbf29ce484222325ull;
  for (u64 i = 0; i < n; i++) h = (h ^ b[i]) * 0x100000001b3ull;
  put_le(b, &k, h, 8);
  *out_n = k;
  return b;
}

/* Write the report for trap `t` where the os_* storage keeps files. 1 when written. */
static int crash_capture(wasm_rt_trap_t t) {
  char reason[128];
  snprintf(reason, sizeof reason, "wasm trap: %s", wasm_rt_strerror(t));
  u64 n;
  u8* b = crash_report(reason, &n);
  if (!b) return 0;
  int ok;
  if (g_files_root) {
    ok = disk_write(CRASH_PATH, b, n) == 0;
  } else {
    File* f = find_file(CRASH_PATH);
    if (!f && nfiles < MAX_FILES) f = &files[nfiles++], strcpy(f->path, CRASH_PATH), f->data = NULL;
    if ((ok = f != NULL)) free(f->data), f->data = b, f->len = n, b = NULL;
  }
  free(b);
  crash_written += ok;
  return ok;
}

/* ---- driver: the script of scripts/game_node.mjs ------------------------------------------------------------ */

static u64 str_in(const char* s) {
  u64 n = strlen(s);
  u64 p = w2c_app_mw_alloc(&g_app, n + 1, 1);
  memcpy(at(p), s, n + 1);
  return p;
}

/* One frame. A trap inside it is caught here: the crash report is written, g_trap is set, and the module must not be
 * called again (its state is wherever the trap left it). */
static u32 frame(u64 app, f64 dt) {
  /* wasm_rt_impl_try() without the exception unwind target: the module uses no wasm exceptions, and that runtime file
   * (wasm-rt-exceptions-impl.c) is not linked. */
  WASM_RT_SAVE_STACK_DEPTH();
  wasm_rt_trap_t t = (wasm_rt_trap_t)WASM_RT_SETJMP(g_wasm_rt_jmp_buf);
  if (t != WASM_RT_TRAP_NONE) {
    g_trap = t;
    int written = crash_capture(t);
#ifdef __ANDROID__
    __android_log_print(ANDROID_LOG_ERROR, "ludens", "trap in app_frame: %s; crash report %s", wasm_rt_strerror(t),
                        written ? "written" : "not written (not armed)");
    return (u32)-1;
#else
    fprintf(stderr, "trap in app_frame: %s; crash report %s\n", wasm_rt_strerror(t), written ? "written" : "not written");
    exit(70);
#endif
  }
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

  /* W2C_WIDTH / W2C_HEIGHT: the canvas (default 640 x 480); W2C_SCENE: a scene for app_configure after app_set_mode
   * (`?scene=` in the web shell), e.g. the editor's materials-100 for the #16 pixel comparison. */
  u32 cw = getenv("W2C_WIDTH") ? (u32)atoi(getenv("W2C_WIDTH")) : 640, ch = getenv("W2C_HEIGHT") ? (u32)atoi(getenv("W2C_HEIGHT")) : 480;
  u64 canvas = str_in("#canvas");
  u64 app = w2c_app_app_init(&g_app, canvas, 7, cw, ch);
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
  if (getenv("W2C_SCENE")) {
    const char* scene = getenv("W2C_SCENE");
    if (w2c_app_app_configure(&g_app, app, 0, str_in(scene), strlen(scene)) != 0) {
      fprintf(stderr, "app_configure(0, %s) failed\n", scene);
      return 1;
    }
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
      fprintf(o, "P6\n%u %u\n255\n", cw, ch);
      u32 distinct = 0;
      static u8 seen[1 << 15];
      for (u32 y = 0; y < ch; y++)
        for (u32 x = 0; x < cw; x++) {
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
