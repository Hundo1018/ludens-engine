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
 * the web host's Promise callbacks), net_* (no socket: send -1, poll 0, like net_host.mjs without ?ws), os_tel_* and
 * os_random (#147: the collector is a directory, LUDENS_COLLECTOR_DIR; /dev/urandom).
 *
 * Crash reports (#147, docs/telemetry.md): a wasm trap in app_frame and a fault signal in the host's own code (SIGSEGV,
 * SIGBUS, SIGILL, SIGFPE, SIGABRT) both write the report the module armed, with the native stack: built with
 * -DWASM_RT_TRAP_HANDLER=ludens_trap_handler (scripts/w2c_host.py, the Android CMakeLists) wasm2c's runtime calls
 * ludens_trap_handler on a trap, which walks the stack (_Unwind_Backtrace) before the longjmp back to frame().
 */
#ifndef _GNU_SOURCE
#define _GNU_SOURCE /* dladdr, Dl_info */
#endif
#include <dirent.h>
#include <dlfcn.h>
#include <errno.h>
#include <signal.h>
#include <ucontext.h>
#include <stdint.h>
#include <unwind.h>
#include <fcntl.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <sys/stat.h>
#include <unistd.h>

#include "app.h"
#include "asset_worker.h"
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

enum { KIND_CLIPBOARD = 1, KIND_FILE = 2, KIND_ASSET = 7, MAX_FILES = 64, MAX_PACKETS = 256, MAX_FILE_BYTES = 64 << 20 };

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

static AssetWorker g_pack; /* the packed files, read on background threads (asset_worker.h) */

/* os_asset_request(id, name_ptr, name_len, offset, length) -> 0 queued, -1 the pack has no such file. KIND_ASSET: status 0 with the file's
 * bytes, 1 it is gone, 2 it could not be read whole. `name` is looked up in the pack's index, so it can reach nothing else. */
u32 w2c_env_os_asset_request(struct w2c_env* env, u32 id, u64 np, u64 nl, u64 offset, u64 length) {
  (void)env;
  char name[300];
  if (!in_bounds(np, nl) || nl == 0 || nl >= sizeof name || memchr(at(np), 0, nl)) {
    refused++;
    return (u32)-1;
  }
  memcpy(name, at(np), nl);
  name[nl] = 0;
  return asset_request(&g_pack, id, name, 6, offset, length) == 0 ? 0 : (u32)-1;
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
  /* the rest of the finished files waits for the next frame, nothing is dropped; some room is left for other results */
  for (AssetJob* j; ninbox < MAX_PACKETS - 32 && (j = asset_take(&g_pack)); free(j)) {
    if (!j->bytes) j->bytes = malloc(6);
    j->bytes[0] = KIND_ASSET;
    memcpy(j->bytes + 1, &j->id, 4); /* little-endian host */
    j->bytes[5] = (u8)j->status;
    inbox[ninbox++] = (Packet){j->bytes, 6 + j->n};
  }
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

/* ---- os_dir_list_request, the open / save dialogs and text input (ludens-engine #8; os_host.mjs has the web side) ----
 *
 *   os_dir_list_request(id, path_ptr, path_len)   -> 0 queued, -1 invalid path ("" is the storage's root). KIND_DIR:
 *       status 0 with the names joined by "\n" in byte order, a directory with a trailing "/"; 1 not found; 2 error.
 *       On disk a `<name>.tmp` left by an interrupted write is not listed.
 *   os_file_open_dialog(id, accept_ptr, accept_len) -> 0 queued, -1 no dialog here or a bad accept list. KIND_OPEN:
 *       status 0 with [name length u16 LE][name][bytes]; 3 cancelled; 2 error or larger than MAX_FILE_BYTES.
 *   os_file_save_dialog(id, name_ptr, name_len, data_ptr, data_len) -> 0 queued, -1 no dialog here, a bad name (one
 *       file name) or too large. KIND_SAVE_AS: status 0 with the name saved as; 3 cancelled; 2 error.
 *   os_text_input_start / _rect (x, y, w, h: the caret in canvas pixels) / os_text_input_end -> 0, -1 no text input.
 *       KIND_TEXT (id 0): status 0 commit (UTF-8), 1 composition ([cursor u32 LE in code points][UTF-8]), 2 cancelled.
 *
 * The dialogs and the text input are a shell's own (g_dialogs, g_text_input; NULL: the calls return -1). A shell hands
 * the results back with os_host_open_result / os_host_save_result / os_host_text_event on the game thread, or, from
 * another thread, as whole packets through its own locked queue (Android: MainActivity.nativeSvc). A game never gets a
 * path from a dialog: only the bytes of the file the user picked, or the name it saved under. */

enum { KIND_DIR = 3, KIND_OPEN = 4, KIND_SAVE_AS = 5, KIND_TEXT = 6, STATUS_CANCELLED = 3 };
enum { TEXT_COMMIT = 0, TEXT_COMPOSE = 1, TEXT_CANCEL = 2 };

typedef struct {
  /* Start a picker; 0 when started, the answer comes later through os_host_open_result / os_host_save_result. */
  int (*open)(u32 id, const char* accept);
  int (*save)(u32 id, const char* name, const u8* data, u64 n);
} OsDialogs;

typedef struct {
  void (*start)(float x, float y, float w, float h);
  void (*rect)(float x, float y, float w, float h);
  void (*end)(void);
} OsTextInput;

static const OsDialogs* g_dialogs;
static const OsTextInput* g_text_input;
static int dir_lists, dialogs_opened, text_events, text_active;

/* One file name: a path without '/'. */
static int valid_name(const char* p, u64 n) { return valid_path(p, n) && memchr(p, '/', n) == NULL; }

/* "" or ".ext[,.ext...]", each extension 1..16 letters or digits, at most 128 bytes (os_host.mjs validAccept). */
static int valid_accept(const char* a, u64 n) {
  if (n > 128) return 0;
  u64 i = 0;
  while (i < n) {
    if (a[i++] != '.') return 0;
    u64 s = i;
    while (i < n && ((a[i] >= 'a' && a[i] <= 'z') || (a[i] >= 'A' && a[i] <= 'Z') || (a[i] >= '0' && a[i] <= '9'))) i++;
    if (i == s || i - s > 16) return 0;
    if (i < n && a[i++] != ',') return 0;
    if (i == n && a[n - 1] == ',') return 0;
  }
  return 1;
}

static int cmp_names(const void* a, const void* b) { return strcmp(*(char* const*)a, *(char* const*)b); }

/* names (malloc'd, unique, sorted) joined by "\n" into one packet. */
static void queue_names(u32 id, char** names, int n) {
  qsort(names, (size_t)n, sizeof *names, cmp_names);
  u64 total = 0;
  for (int i = 0; i < n; i++) total += strlen(names[i]) + 1;
  u8* out = malloc(total + 1);
  u64 at_ = 0;
  for (int i = 0; i < n; i++) {
    if (i) out[at_++] = '\n';
    size_t l = strlen(names[i]);
    memcpy(out + at_, names[i], l);
    at_ += l;
    free(names[i]);
  }
  queue(KIND_DIR, id, 0, out, at_);
  free(out);
}

static int has_name(char** names, int n, const char* s) {
  for (int i = 0; i < n; i++)
    if (strcmp(names[i], s) == 0) return 1;
  return 0;
}

/* The in-memory storage: the next segment of every file under `dir` ("" the root). -1 when nothing is under it. */
static int memory_list(const char* dir, char** names, int cap) {
  size_t dl = strlen(dir);
  int n = 0, found = dl == 0;
  for (int i = 0; i < nfiles && n < cap; i++) {
    const char* p = files[i].path;
    if (dl && (strncmp(p, dir, dl) != 0 || p[dl] != '/')) continue;
    found = 1;
    const char* rest = p + (dl ? dl + 1 : 0);
    const char* slash = strchr(rest, '/');
    size_t l = slash ? (size_t)(slash - rest) : strlen(rest);
    char* s = malloc(l + 2);
    memcpy(s, rest, l);
    if (slash) s[l++] = '/';
    s[l] = 0;
    if (has_name(names, n, s))
      free(s);
    else
      names[n++] = s;
  }
  return found ? n : -1;
}

/* On disk under g_files_root: -1 not found, -2 error. */
static int disk_list(const char* dir, char** names, int cap) {
  char full[1024];
  if (snprintf(full, sizeof full, "%s%s%s", g_files_root, *dir ? "/" : "", dir) >= (int)sizeof full) return -2;
  DIR* d = opendir(full);
  if (!d) return errno == ENOENT || errno == ENOTDIR ? -1 : -2;
  int n = 0;
  struct dirent* e;
  while ((e = readdir(d)) && n < cap) {
    const char* nm = e->d_name;
    size_t l = strlen(nm);
    if (!strcmp(nm, ".") || !strcmp(nm, "..") || (l > 4 && !strcmp(nm + l - 4, ".tmp"))) continue;
    char child[1300];
    snprintf(child, sizeof child, "%s/%s", full, nm);
    struct stat st;
    if (stat(child, &st) != 0) continue;
    char* s = malloc(l + 2);
    memcpy(s, nm, l);
    if (S_ISDIR(st.st_mode)) s[l++] = '/';
    s[l] = 0;
    names[n++] = s;
  }
  closedir(d);
  return n;
}

u32 w2c_env_os_dir_list_request(struct w2c_env* env, u32 id, u64 pp, u64 pl) {
  (void)env;
  if (!in_bounds(pp, pl) || (pl && !valid_path((const char*)at(pp), pl))) {
    refused++;
    return (u32)-1;
  }
  char dir[257];
  memcpy(dir, at(pp), pl);
  dir[pl] = 0;
  dir_lists++;
  enum { CAP = 4096 };
  char** names = malloc(CAP * sizeof *names);
  int n = g_files_root ? disk_list(dir, names, CAP) : memory_list(dir, names, CAP);
  if (n < 0) {
    queue(KIND_DIR, id, n == -1 ? 1 : 2, NULL, 0);
    if (n == -2) file_errors++;
  } else {
    queue_names(id, names, n);
  }
  free(names);
  return 0;
}

u32 w2c_env_os_file_open_dialog(struct w2c_env* env, u32 id, u64 ap, u64 al) {
  (void)env;
  if (!g_dialogs || !in_bounds(ap, al) || !valid_accept((const char*)at(ap), al)) {
    refused++;
    return (u32)-1;
  }
  char accept[129];
  memcpy(accept, at(ap), al);
  accept[al] = 0;
  if (g_dialogs->open(id, accept) != 0) {
    refused++;
    return (u32)-1;
  }
  dialogs_opened++;
  return 0;
}

u32 w2c_env_os_file_save_dialog(struct w2c_env* env, u32 id, u64 np, u64 nl, u64 dp, u64 dl) {
  (void)env;
  if (!g_dialogs || !in_bounds(np, nl) || !in_bounds(dp, dl) || dl > MAX_FILE_BYTES || !valid_name((const char*)at(np), nl)) {
    refused++;
    return (u32)-1;
  }
  char name[257];
  memcpy(name, at(np), nl);
  name[nl] = 0;
  if (g_dialogs->save(id, name, at(dp), dl) != 0) {
    refused++;
    return (u32)-1;
  }
  dialogs_opened++;
  return 0;
}

/* The answer to an open dialog: status 0 with the picked file's name and bytes, STATUS_CANCELLED, or 2. A file over
 * MAX_FILE_BYTES is answered with 2, as on the web. */
static Packet os_open_packet(u32 id, int status, const char* name, const u8* data, u64 n) {
  size_t nl = name ? strlen(name) : 0;
  if (status == 0 && (n > MAX_FILE_BYTES || nl > 0xFFFF)) status = 2;
  u64 pl = status == 0 ? 2 + nl + n : 0;
  u8* b = malloc(6 + pl + 1);
  b[0] = KIND_OPEN;
  memcpy(b + 1, &id, 4);
  b[5] = (u8)status;
  if (pl) {
    b[6] = (u8)(nl & 255), b[7] = (u8)(nl >> 8);
    memcpy(b + 8, name, nl);
    if (n) memcpy(b + 8 + nl, data, n);
  }
  return (Packet){b, 6 + pl};
}

static void os_host_open_result(u32 id, int status, const char* name, const u8* data, u64 n) {
  queue_packet(os_open_packet(id, status, name, data, n));
}

static void os_host_save_result(u32 id, int status, const char* saved_as) {
  queue(KIND_SAVE_AS, id, (u8)status, (const u8*)saved_as, status == 0 && saved_as ? strlen(saved_as) : 0);
}

/* A text input event packet: TEXT_COMMIT with the text, TEXT_COMPOSE with the cursor (code points) and the text,
 * TEXT_CANCEL. */
static Packet os_text_packet(int type, u32 cursor, const char* text, u64 n) {
  u64 pl = type == TEXT_COMMIT ? n : type == TEXT_COMPOSE ? 4 + n : 0;
  u8* b = malloc(6 + pl + 1);
  u32 zero = 0;
  b[0] = KIND_TEXT;
  memcpy(b + 1, &zero, 4);
  b[5] = (u8)type;
  if (type == TEXT_COMMIT && n) memcpy(b + 6, text, n);
  if (type == TEXT_COMPOSE) {
    memcpy(b + 6, &cursor, 4);
    if (n) memcpy(b + 10, text, n);
  }
  return (Packet){b, 6 + pl};
}

static void os_host_text_event(int type, u32 cursor, const char* text, u64 n) {
  text_events++;
  queue_packet(os_text_packet(type, cursor, text, n));
}

u32 w2c_env_os_text_input_start(struct w2c_env* env, f32 x, f32 y, f32 w, f32 h) {
  (void)env;
  if (!g_text_input) return (u32)-1;
  text_active = 1;
  g_text_input->start(x, y, w, h);
  return 0;
}

u32 w2c_env_os_text_input_rect(struct w2c_env* env, f32 x, f32 y, f32 w, f32 h) {
  (void)env;
  if (!g_text_input) return (u32)-1;
  g_text_input->rect(x, y, w, h);
  return 0;
}

u32 w2c_env_os_text_input_end(struct w2c_env* env) {
  (void)env;
  if (!g_text_input) return (u32)-1;
  text_active = 0;
  g_text_input->end();
  return 0;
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

/* ---- os_tel_*, os_random (#147, app/os_telemetry.mojo) ----------------------------------------------------------
 * The collector is a directory (LUDENS_COLLECTOR_DIR): each message the module sends is written there as NNNNN.bin, in
 * order, the bytes a collector server would receive. Unset: no collector (os_tel_collector 0, sends -1), so the
 * module never asks for consent. The Android shell defines W2C_HOST_TELEMETRY and posts to a URL instead. */
enum { TEL_MAX_MESSAGE = 8 << 20 };
#ifndef W2C_HOST_TELEMETRY
static u32 tel_seq;
u32 w2c_env_os_tel_collector(struct w2c_env* env, u64 buf, u64 cap) {
  (void)env;
  const char* d = getenv("LUDENS_COLLECTOR_DIR");
  if (!d || !*d) return 0;
  u64 n = strlen(d);
  if (n > cap || !in_bounds(buf, n)) return (u32)-1;
  memcpy(at(buf), d, n);
  return (u32)n;
}

u32 w2c_env_os_tel_send(struct w2c_env* env, u64 ptr, u64 len) {
  (void)env;
  const char* d = getenv("LUDENS_COLLECTOR_DIR");
  if (!d || !*d) return (u32)-1;
  if (len == 0 || len > TEL_MAX_MESSAGE || !in_bounds(ptr, len)) return (u32)-3;
  /* the next free number, so a later launch adds to what the one before it sent instead of writing over it */
  char path[1024];
  int fd = -1;
  for (int tries = 0; fd < 0 && tries < 100000; tries++) {
    snprintf(path, sizeof path, "%s/%05u.bin", d, tel_seq++);
    fd = open(path, O_WRONLY | O_CREAT | O_EXCL, 0644);
    if (fd < 0 && errno != EEXIST) return (u32)-1;
  }
  if (fd < 0) return (u32)-1;
  u64 w = 0;
  while (w < len) {
    ssize_t r = write(fd, at(ptr) + w, (size_t)(len - w));
    if (r <= 0) break;
    w += (u64)r;
  }
  close(fd);
  return w == len ? 0 : (u32)-1;
}
#endif

u32 w2c_env_os_random(struct w2c_env* env, u64 ptr, u64 len) {
  (void)env;
  if (!in_bounds(ptr, len)) return (u32)-1;
  int fd = open("/dev/urandom", O_RDONLY);
  if (fd < 0) return (u32)-1;
  u64 got = 0;
  while (got < len) {
    ssize_t r = read(fd, at(ptr) + got, (size_t)(len - got));
    if (r <= 0) break;
    got += (u64)r;
  }
  close(fd);
  return got == len ? 0 : (u32)-1;
}

/* ---- the native stack of a crash ------------------------------------------------------------------------------
 * Program counters from _Unwind_Backtrace, innermost first. In the report each is a frame with func_index 0xffffffff
 * (not a wasm index), `offset` its address minus the load address of the object that holds it (dladdr), `file` that
 * object's name and `name` its symbol when the dynamic symbol table has one. wasm2c's functions are static, so their
 * names come afterwards from the unstripped binary: `python3 scripts/native_stack.py <report> <binary>` (its symbol table)
 * names each frame, and a wasm2c name w2c_app_f<N> or the module's own function name gives the wasm function. */
enum { MAX_STACK = 64 };
static uintptr_t g_stack[MAX_STACK];
static int g_stack_n;
struct unwind_acc {
  uintptr_t* pcs;
  int n, cap;
};
static _Unwind_Reason_Code unwind_one(struct _Unwind_Context* c, void* arg) {
  struct unwind_acc* u = (struct unwind_acc*)arg;
  uintptr_t pc = (uintptr_t)_Unwind_GetIP(c);
  if (pc == 0) return _URC_NO_REASON;
  if (u->n >= u->cap) return _URC_END_OF_STACK;
  u->pcs[u->n++] = pc;
  return _URC_NO_REASON;
}
static int capture_stack(uintptr_t* pcs, int cap) {
  struct unwind_acc u = {pcs, 0, cap};
  _Unwind_Backtrace(unwind_one, &u);
  return u.n;
}

#ifdef WASM_RT_TRAP_HANDLER
/* With WASM_RT_TRAP_HANDLER, wasm-rt-impl.c leaves the jump buffer to the embedder: frame() sets it, the handler jumps. */
WASM_RT_THREAD_LOCAL wasm_rt_jmp_buf g_wasm_rt_jmp_buf;
void WASM_RT_TRAP_HANDLER(wasm_rt_trap_t code) {
  g_stack_n = capture_stack(g_stack, MAX_STACK);
  WASM_RT_LONGJMP(g_wasm_rt_jmp_buf, code);
}
#endif

/* ---- os_crash_arm and the crash report (app/os_crash.mojo, shell/web/crash_host.mjs) ----------------------------
 * The module tells where its packed crash context lies. When a call into it traps, frame() catches the trap and
 * crash_capture() copies those bytes without calling into the module and writes the report in the format of
 * platform/crash_report.mojo (encodeCrash in crash_host.mjs) to saves/crash/pending: the module sends it on the next
 * launch. wasm2c gives no wasm stack: the report has the trap's name and the native stack (above), whose wasm2c
 * function names give the wasm functions. Not armed: nothing is written. */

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

/* One native frame of the report: func_index, offset, line, column, file, name (platform/crash_report.mojo). */
static u64 put_frame(u8* b, u64 k, uintptr_t pc) {
  Dl_info info;
  memset(&info, 0, sizeof info);
  const char* file = "";
  const char* name = "";
  uintptr_t base = 0;
  if (dladdr((void*)pc, &info)) {
    base = (uintptr_t)info.dli_fbase;
    if (info.dli_fname) {
      const char* slash = strrchr(info.dli_fname, '/');
      file = slash ? slash + 1 : info.dli_fname;
    }
    if (info.dli_sname) name = info.dli_sname;
  }
  u64 fl = strlen(file), nl = strlen(name);
  if (fl > 256) fl = 256;
  if (nl > 256) nl = 256;
  if (b) {
    put_le(b, &k, 0xffffffffu, 4);
    put_le(b, &k, (u64)(pc - base) & 0xffffffffu, 4);
    put_le(b, &k, 0, 4);
    put_le(b, &k, 0, 4);
    put_le(b, &k, fl, 2);
    memcpy(b + k, file, fl), k += fl;
    put_le(b, &k, nl, 2);
    memcpy(b + k, name, nl), k += nl;
    return k;
  }
  return k + 4 + 4 + 4 + 4 + 2 + fl + 2 + nl;
}

/* The report bytes for `reason` and the stack `pcs` (malloc'd), or NULL when not armed or the context lies outside the
 * memory. */
static u8* crash_report_stack(const char* reason, const uintptr_t* pcs, int npcs, u64* out_n) {
  if (!crash_mem || crash_len == 0 || crash_ptr > crash_mem->size || crash_len > crash_mem->size - crash_ptr) return NULL;
  u64 rl = strlen(reason);
  if (rl > 1024) rl = 1024;
  if (npcs > MAX_STACK) npcs = MAX_STACK;
  u64 n = 8 + crash_len + 2 + rl + 2, k = 0;
  for (int i = 0; i < npcs; i++) n = put_frame(NULL, n, pcs[i]);
  u8* b = malloc(n + 8);
  put_le(b, &k, 0x5352434c, 4); /* "LCRS" */
  put_le(b, &k, 1, 2);          /* format */
  put_le(b, &k, 0, 2);
  memcpy(b + k, crash_mem->data + crash_ptr, crash_len), k += crash_len;
  put_le(b, &k, rl, 2);
  memcpy(b + k, reason, rl), k += rl;
  put_le(b, &k, (u64)npcs, 2);
  for (int i = 0; i < npcs; i++) k = put_frame(b, k, pcs[i]);
  u64 h = 0xcbf29ce484222325ull;
  for (u64 i = 0; i < n; i++) h = (h ^ b[i]) * 0x100000001b3ull;
  put_le(b, &k, h, 8);
  *out_n = k;
  return b;
}

static u8* crash_report(const char* reason, u64* out_n) { return crash_report_stack(reason, NULL, 0, out_n); }

/* Write the report for `reason` with the stack `pcs` where the os_* storage keeps files. 1 when written. */
static int crash_write(const char* reason, const uintptr_t* pcs, int npcs) {
  u64 n;
  u8* b = crash_report_stack(reason, pcs, npcs, &n);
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

/* Write the report for trap `t`, with the stack the trap handler took (none without WASM_RT_TRAP_HANDLER). */
static int crash_capture(wasm_rt_trap_t t) {
  char reason[128];
  snprintf(reason, sizeof reason, "wasm trap: %s", wasm_rt_strerror(t));
  int n = g_stack_n;
  g_stack_n = 0;
  return crash_write(reason, g_stack, n);
}

/* ---- fault signals (#147) -------------------------------------------------------------------------------------
 * fault_handlers_save_system() before wasm_rt_init() keeps the handlers the system had (on Android the one that writes
 * the tombstone); install_fault_handlers() after it puts fault_handler in front of wasm2c's.
 *
 * SIGSEGV / SIGBUS inside a wasm memory's reservation: wasm2c's guard-page trap; it goes to wasm2c's handler, which
 * traps, and frame() writes the report. Any other SIGSEGV, SIGBUS, SIGILL, SIGFPE or SIGABRT writes the armed report
 * with the reason "signal SIGSEGV at 0x..." (plus the wasm address when it lies above the memory's base or up to 2^40
 * below it: a native build without bounds checks, scripts/w2c_host.py drop_range_check, faults there on an out-of-bounds
 * wasm access; "at (nil) (general protection, no address)" for an x86-64 general protection fault) and the native stack. Then:
 *   inside app_frame (g_in_frame), SIGSEGV / SIGBUS: wasm2c's handler traps back to frame(), which keeps this report
 *     and stops the app as for any trap;
 *   otherwise: the system's handler runs (the process ends as it would have, with its usual crash dump).
 * The report is built with malloc and written with stdio from the handler: not async-signal-safe, so a fault inside
 * malloc itself can deadlock instead of writing (the same trade-off as a first-party crash reporter without a separate
 * process). */
static struct sigaction g_old_sig[32], g_sys_sig[32];
static int g_sys_saved;
static const int FAULT_SIGNALS[] = {SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGABRT};
static volatile sig_atomic_t g_in_fault, g_in_frame, g_fault_this_frame, g_fault_sig;
static int g_faults_written;

static const char* sig_name(int sig) {
  switch (sig) {
    case SIGSEGV: return "SIGSEGV";
    case SIGBUS: return "SIGBUS";
    case SIGILL: return "SIGILL";
    case SIGFPE: return "SIGFPE";
    case SIGABRT: return "SIGABRT";
  }
  return "signal";
}

static int in_wasm_reservation(const void* addr) {
  wasm_rt_memory_t* m = w2c_app_memory(&g_app);
  if (!m || !m->data) return 0;
  uintptr_t a = (uintptr_t)addr, lo = (uintptr_t)m->data;
  return a >= lo && a - lo < ((uintptr_t)1 << 34); /* 16 GiB: past any guard region wasm2c reserves for memory64 */
}

/* The program counter of the faulting instruction from the signal's context, 0 where this file does not know the layout. */
static uintptr_t fault_pc(void* uctx) {
  if (!uctx) return 0;
  ucontext_t* uc = (ucontext_t*)uctx;
#if defined(__x86_64__)
  return (uintptr_t)uc->uc_mcontext.gregs[REG_RIP];
#elif defined(__aarch64__)
  return (uintptr_t)uc->uc_mcontext.pc;
#else
  (void)uc;
  return 0;
#endif
}

static void fault_handlers_save_system(void) {
  for (unsigned i = 0; i < sizeof FAULT_SIGNALS / sizeof FAULT_SIGNALS[0]; i++)
    sigaction(FAULT_SIGNALS[i], NULL, &g_sys_sig[FAULT_SIGNALS[i]]);
  g_sys_saved = 1;
}

static void fault_handler(int sig, siginfo_t* si, void* uctx) {
  int memsig = sig == SIGSEGV || sig == SIGBUS;
  int wasm2c_has = (g_old_sig[sig].sa_flags & SA_SIGINFO) && g_old_sig[sig].sa_sigaction;
  if (memsig && si && in_wasm_reservation(si->si_addr) && wasm2c_has) {
    g_old_sig[sig].sa_sigaction(sig, si, uctx);
    return;
  }
  if (!g_in_fault) {
    g_in_fault = 1;
    char reason[200];
    wasm_rt_memory_t* m = w2c_app_memory(&g_app);
    uintptr_t a = si ? (uintptr_t)si->si_addr : 0, lo = m ? (uintptr_t)m->data : 0;
    /* a wasm address is the host address less the base mod 2^64: one above the base, or up to 2^40 below it (the
       console's crash loads 2^64 - 2^36) */
    if (memsig && lo && a && (a >= lo || lo - a <= ((uintptr_t)1 << 40)))
      snprintf(reason, sizeof reason, "signal %s at %p (wasm address %#llx)", sig_name(sig), (void*)a,
               (unsigned long long)(a - lo));
#ifdef SI_KERNEL
    else if (sig == SIGSEGV && si && si->si_code == SI_KERNEL && !a)
      /* x86-64: a general protection fault (a non-canonical address, #444) gives no address */
      snprintf(reason, sizeof reason, "signal %s at (nil) (general protection, no address)", sig_name(sig));
#endif
    else
      snprintf(reason, sizeof reason, "signal %s at %p", sig_name(sig), (void*)a);
    uintptr_t pcs[MAX_STACK];
    int n = capture_stack(pcs, MAX_STACK);
    /* start at the faulting instruction: drop this handler's own frame and the kernel's signal return frame */
    uintptr_t fpc = fault_pc(uctx);
    for (int i = 0; fpc && i < n; i++) {
      if (pcs[i] == fpc || pcs[i] == fpc + 1) {
        memmove(pcs, pcs + i, (size_t)(n - i) * sizeof pcs[0]);
        n -= i;
        break;
      }
    }
    int w = crash_write(reason, pcs, n);
    g_faults_written += w;
    g_fault_this_frame = g_in_frame && w;
    g_fault_sig = sig;
#ifdef __ANDROID__
    __android_log_print(ANDROID_LOG_ERROR, "ludens", "LUDENS_FAULT {\"signal\":\"%s\",\"frames\":%d,\"written\":%d,\"inFrame\":%d}", sig_name(sig), n, w, (int)g_in_frame);
#else
    fprintf(stderr, "LUDENS_FAULT {\"signal\":\"%s\",\"frames\":%d,\"written\":%d,\"inFrame\":%d}\n", sig_name(sig), n, w, (int)g_in_frame);
#endif
    if (g_in_frame && memsig && wasm2c_has) {
      g_in_fault = 0;
      g_old_sig[sig].sa_sigaction(sig, si, uctx); /* wasm2c traps: longjmp back to frame() */
      return;
    }
  }
  /* the default action: re-raise with the system's handler (its crash dump on Android) */
  struct sigaction dfl;
  memset(&dfl, 0, sizeof dfl);
  dfl.sa_handler = SIG_DFL;
  sigaction(sig, g_sys_saved ? &g_sys_sig[sig] : &dfl, NULL);
  raise(sig);
}

/* The handler runs on the alternate signal stack (a stack overflow leaves none other). wasm2c's runtime installs one of
 * SIGSTKSZ bytes (8 KiB with the conda sysroot): too small for _Unwind_Backtrace's first call, snprintf and stdio, and
 * the handler then faults on it and the process dies without a report (seen: every SIGSEGV of the fault phase after a
 * launch). install_fault_handlers() puts a 256 KiB one in its place on the calling thread, which must be the thread that
 * runs the module. */
enum { FAULT_ALT_STACK = 256 << 10 };

static void install_fault_handlers(void) {
  static void* alt;
  if (!alt && (alt = malloc(FAULT_ALT_STACK)) != NULL) {
    stack_t ss;
    memset(&ss, 0, sizeof ss);
    ss.ss_sp = alt;
    ss.ss_size = FAULT_ALT_STACK;
    if (sigaltstack(&ss, NULL) != 0) free(alt), alt = NULL;
  }
  for (unsigned i = 0; i < sizeof FAULT_SIGNALS / sizeof FAULT_SIGNALS[0]; i++) {
    int sig = FAULT_SIGNALS[i];
    struct sigaction sa;
    memset(&sa, 0, sizeof sa);
    sa.sa_sigaction = fault_handler;
    sa.sa_flags = SA_SIGINFO | SA_ONSTACK;
    sigemptyset(&sa.sa_mask);
    sigaction(sig, &sa, &g_old_sig[sig]);
  }
}

/* ---- driver: the script of scripts/game_node.mjs ------------------------------------------------------------ */

static u64 str_in(const char* s) {
  u64 n = strlen(s);
  u64 p = w2c_app_mw_alloc(&g_app, n + 1, 1);
  memcpy(at(p), s, n + 1);
  return p;
}

/* #12: the packed assets of `ludens pack`, handed to the module as shell/web/app.ts does: assets/index.txt has one
 * `<name> <file> <bytes>` line per asset; a `.lmesh` goes through app_load_mesh, a `.lsound` / `.mp3` / `.flac` through
 * app_load_audio as `<name>.<kind>` (a clip or stream named after the asset); another kind goes to
 * app_load_asset under the same name when the game wants it (GameMode.wants_asset) and is else counted as skipped.
 * The game hears of a file it does not want at the start (app_list_asset) and may ask for it later (os_asset_request); `later`
 * reads it then, on a worker thread (asset_worker.h).
 * `read` returns the file as a module buffer (mw_alloc, freed here) or 0. A file whose size is not the line's, or that the
 * module refuses, counts as failed. Returns 0 when there is no index. */
typedef u64 (*PackRead)(void* ctx, const char* path, u64* len);
typedef struct { int meshes, sounds, assets, skipped, failed; } PackCount;

static int load_pack(u64 app, void* ctx, PackRead read, AssetRead later, PackCount* c) {
  asset_stop(&g_pack); /* a second activity of the same process */
  g_pack.read = later, g_pack.ctx = ctx;
  u64 ln, lp = read(ctx, "index.txt", &ln);
  if (!lp) return 0;
  char* list = malloc(ln + 1);
  memcpy(list, at(lp), ln);
  list[ln] = 0;
  w2c_app_mw_free(&g_app, lp);
  char* save = NULL;
  for (char* line = strtok_r(list, "\n", &save); line; line = strtok_r(NULL, "\n", &save)) {
    char name[256], file[256];
    unsigned long long want;
    if (sscanf(line, "%255s %255s %llu", name, file, &want) != 3 || strchr(file, '/') || file[0] == '.') {
      c->failed++;
      continue;
    }
    const char* dot = strrchr(file, '.');
    const char* kind = dot ? dot + 1 : "";
    int mesh = strcmp(kind, "lmesh") == 0;
    int sound = strcmp(kind, "lsound") == 0 || strcmp(kind, "mp3") == 0 || strcmp(kind, "flac") == 0;
    char label[300];
    snprintf(label, sizeof label, mesh ? "%s" : "%s.%s", name, kind);
    u64 np = str_in(label);
    if (!mesh && !sound && (int32_t)w2c_app_app_wants_asset(&g_app, app, np, strlen(label)) != 1) {
      c->skipped++;
      asset_add(&g_pack, label, file, want);
      w2c_app_app_list_asset(&g_app, app, np, strlen(label), want);
      w2c_app_mw_free(&g_app, np);
      continue;
    }
    if (strcmp(kind, "mp3") == 0 || strcmp(kind, "flac") == 0) { /* a long one is read in pieces while it plays (#142) */
      int how = (int32_t)w2c_app_app_list_stream(&g_app, app, np, strlen(label), want);
      if (how <= 0) {
        if (how == 0) asset_add(&g_pack, label, file, want), c->sounds++;
        else c->failed++;
        w2c_app_mw_free(&g_app, np);
        continue;
      }
    }
    u64 dn, dp = read(ctx, file, &dn);
    if (!dp || dn != want) {
      c->failed++;
      if (dp) w2c_app_mw_free(&g_app, dp);
      w2c_app_mw_free(&g_app, np);
      continue;
    }
    int ok = mesh ? (int32_t)w2c_app_app_load_mesh(&g_app, app, np, strlen(label), dp, dn) >= 0
             : sound ? w2c_app_app_load_audio(&g_app, app, np, strlen(label), dp, dn) == 0
                     : w2c_app_app_load_asset(&g_app, app, np, strlen(label), dp, dn) == 0;
    if (!ok) c->failed++;
    else if (mesh) c->meshes++;
    else if (sound) c->sounds++;
    else c->assets++;
    w2c_app_mw_free(&g_app, np), w2c_app_mw_free(&g_app, dp);
  }
  free(list);
  return 1;
}

/* What stopped the module: a fault signal this frame names itself (wasm2c turns a SIGSEGV outside its guard pages into
 * "Call stack exhausted", which is not what happened), otherwise wasm2c's trap. */
static const char* trap_name(wasm_rt_trap_t t) {
  return g_fault_this_frame ? sig_name(g_fault_sig) : wasm_rt_strerror(t);
}

/* One frame. A trap inside it is caught here: the crash report is written, g_trap is set, and the module must not be
 * called again (its state is wherever the trap left it). */
static u32 frame(u64 app, f64 dt) {
  /* wasm_rt_impl_try() without the exception unwind target: the module uses no wasm exceptions, and that runtime file
   * (wasm-rt-exceptions-impl.c) is not linked. */
  WASM_RT_SAVE_STACK_DEPTH();
  wasm_rt_trap_t t = (wasm_rt_trap_t)WASM_RT_SETJMP(g_wasm_rt_jmp_buf);
  if (t != WASM_RT_TRAP_NONE) {
    g_in_frame = 0;
    g_trap = t;
    /* a fault in this frame already wrote its report (signal, address, the stack at the fault): keep that one */
    int written = g_fault_this_frame ? 1 : crash_capture(t);
#ifdef __ANDROID__
    __android_log_print(ANDROID_LOG_ERROR, "ludens", "trap in app_frame: %s; crash report %s", trap_name(t),
                        written ? "written" : "not written (not armed)");
    return (u32)-1;
#else
    fprintf(stderr, "trap in app_frame: %s; crash report %s\n", trap_name(t), written ? "written" : "not written");
    exit(70);
#endif
  }
  g_in_frame = 1, g_fault_this_frame = 0;
  u32 r = w2c_app_app_frame(&g_app, app, dt);
  g_in_frame = 0;
  deliver_pending();
  return r;
}

#ifndef W2C_NO_MAIN /* shell/native/w2c_android.c includes this file for the imports and has its own entry point */
/* LUDENS_TOUCH_SCRIPT=<file>: a module that wants raw touches (build/editor.wasm, step 2 of the A2 editor plan) fed the
 * touch script's fingers through app_touch, one script frame per app_frame at 1/60 s, as scripts/touch_node.mjs does; prints
 * {"shell":"wasm2c","wants":..,"state":<app_state>}. scripts/w2c_host.py --touch compares its `touch` with node's. */
static int touch_main(u64 app, const char* path) {
  FILE* f = fopen(path, "rb");
  if (!f) {
    fprintf(stderr, "cannot open %s\n", path);
    return 1;
  }
  enum { MAX_EVENTS = 4096 };
  static int fr[MAX_EVENTS], id[MAX_EVENTS], ph[MAX_EVENTS];
  static double x[MAX_EVENTS], y[MAX_EVENTS], t[MAX_EVENTS];
  int n = 0, last = 0;
  char line[256];
  while (fgets(line, sizeof line, f) && n < MAX_EVENTS) {
    char* p = line;
    while (*p == ' ' || *p == '\t') p++;
    if (*p == '#' || *p == '\n' || *p == '\r' || *p == 0) continue;
    if (sscanf(p, "%d %d %d %lf %lf %lf", &fr[n], &id[n], &ph[n], &x[n], &y[n], &t[n]) != 6) {
      fprintf(stderr, "%s: bad line: %s", path, line);
      fclose(f);
      return 1;
    }
    last = fr[n++];
  }
  fclose(f);
  /* The window the fingers are in (LUDENS_TOUCH_WINDOW "w,h,px_per_dp,left,top,right,bottom"; default the A2 boards'
     844 x 390 at 1): the editor lays its controls out for it, so every shell that compares runs at the same one. */
  double win[7] = {844, 390, 1, 0, 0, 0, 0};
  const char* ws = getenv("LUDENS_TOUCH_WINDOW");
  if (ws && sscanf(ws, "%lf,%lf,%lf,%lf,%lf,%lf,%lf", &win[0], &win[1], &win[2], &win[3], &win[4], &win[5], &win[6]) != 7) {
    fprintf(stderr, "LUDENS_TOUCH_WINDOW: want w,h,px_per_dp,left,top,right,bottom: %s\n", ws);
    return 1;
  }
  w2c_app_app_resize(&g_app, app, (u32)win[0], (u32)win[1]);
  w2c_app_app_set_density(&g_app, app, (float)win[2]);
  w2c_app_app_set_ui(&g_app, app, 1, (float)win[3], (float)win[4], (float)win[5], (float)win[6], 0, 0);
  int frames = last + 30 > 240 ? last + 30 : 240;
  for (int fi = 0, k = 0; fi < frames; fi++) {
    for (; k < n && fr[k] == fi; k++) w2c_app_app_touch(&g_app, app, (u32)id[k], (u32)ph[k], x[k], y[k], t[k]);
    frame(app, 1.0 / 60);
  }
  u32 len = w2c_app_app_state(&g_app, app);
  u64 ptr = w2c_app_app_text_ptr(&g_app, app);
  printf("{\"shell\":\"wasm2c\",\"events\":%d,\"wants\":%u,\"state\":%.*s}\n", n, w2c_app_app_touch_input(&g_app, app),
         (int)len, (const char*)at(ptr));
  return 0;
}

static u64 read_pack_file(void* ctx, const char* name, u64* len) {
  char path[8192];
  snprintf(path, sizeof path, "%s/%s", (const char*)ctx, name);
  FILE* f = fopen(path, "rb");
  if (!f) return 0;
  fseek(f, 0, SEEK_END);
  long n = ftell(f);
  fseek(f, 0, SEEK_SET);
  u64 p = w2c_app_mw_alloc(&g_app, n > 0 ? (u64)n : 1, 16);
  size_t got = n > 0 ? fread(at(p), 1, (size_t)n, f) : 0;
  fclose(f);
  if (got != (size_t)(n > 0 ? n : 0)) {
    w2c_app_mw_free(&g_app, p);
    return 0;
  }
  *len = (u64)(n > 0 ? n : 0);
  return p;
}

/* LUDENS_TEL_PHASE (#147, scripts/w2c_host.py --telemetry): one launch of the telemetry check, with the files on disk under
 * LUDENS_FILES_ROOT and the collector LUDENS_COLLECTOR_DIR, so a second process sees what the first wrote.
 * Each phase but launch: 30 frames (the consent record is read), opt in (a granted record keeps its id), 120 frames, R
 * (a level end and start), 70 frames, then
 *   crash   the console's `crash`: a load at wasm address 2^64 - 2^36 (64 GiB below the base) in app_frame, a SIGSEGV
 *           (no bounds checks), then a trap back to frame(), which exits 70
 *   fault   a write to address 8 in this host's C: SIGSEGV, the system's handler, killed by the signal
 *   abort   abort(): SIGABRT
 *   launch  150 frames: the consent record is read and a report left by the run before is sent
 * Prints LUDENS_TEL <app_telemetry_info> at the end of a phase that ends normally (and before the crash). */
static void tel_info(u64 app) {
  u32 n = w2c_app_app_telemetry_info(&g_app, app);
  printf("LUDENS_TEL %.*s\n", (int)n, (const char*)at(w2c_app_app_text_ptr(&g_app, app)));
  fflush(stdout);
}

__attribute__((noinline)) static int telemetry_main(u64 app, const char* phase) {
  int is_launch = strcmp(phase, "launch") == 0;
  /* the consent record is read in the first frames; Send after it keeps the id a granted record already has */
  for (int f = 0; f < 30; f++) frame(app, 1.0 / 60);
  if (!is_launch) w2c_app_app_telemetry(&g_app, app, 1);
  for (int f = 0; f < 120; f++) frame(app, 1.0 / 60);
  if (is_launch) {
    tel_info(app);
    return 0;
  }
  w2c_app_app_input(&g_app, app, 1, 82, 1, 0, 0, 0); /* R: a restart, a level end and start */
  frame(app, 1.0 / 60);
  w2c_app_app_input(&g_app, app, 1, 82, 0, 0, 0, 0);
  for (int f = 0; f < 70; f++) frame(app, 1.0 / 60);
  tel_info(app);
  if (strcmp(phase, "crash") == 0) {
    u64 line = str_in("crash");
    if (w2c_app_app_console(&g_app, app, line, 5) != 0) {
      fprintf(stderr, "the console refused `crash`\n");
      return 1;
    }
    for (int f = 0; f < 5; f++) frame(app, 1.0 / 60); /* frame() exits 70 on the trap */
    fprintf(stderr, "no trap after `crash`\n");
    return 1;
  }
  if (strcmp(phase, "fault") == 0) {
    *(volatile int*)(uintptr_t)8 = 1;
    return 1;
  }
  if (strcmp(phase, "abort") == 0) abort();
  fprintf(stderr, "LUDENS_TEL_PHASE: crash, fault, abort or launch\n");
  return 2;
}

static int asset_delay_us; /* LUDENS_ASSET_DELAY_MS: every background read takes this much longer, for the tests */

static int read_pack_later(void* ctx, const char* file, u64 size, u64 from, u8* dst, u64 n) {
  char path[8192];
  snprintf(path, sizeof path, "%s/%s", (const char*)ctx, file);
  if (asset_delay_us) usleep((useconds_t)asset_delay_us);
  int fd = open(path, O_RDONLY);
  if (fd < 0) return errno == ENOENT ? ASSET_NOT_FOUND : ASSET_ERROR;
  struct stat st;
  int ok = fstat(fd, &st) == 0 && (u64)st.st_size == size;
  for (u64 got = 0; ok && got < n;) {
    ssize_t r = pread(fd, dst + got, (size_t)(n - got), (off_t)(from + got));
    if (r < 0 && errno == EINTR) continue;
    if (r <= 0) ok = 0;
    else got += (u64)r;
  }
  close(fd);
  return ok ? ASSET_OK : ASSET_ERROR;
}

/* LUDENS_STREAM_RUN=<frames>: app/shell_stream (or any module) paced at 60 frames a second, no input: prints each frame's start
 * and length in microseconds and the game's state() (scripts/stream_scene.py turns it into the numbers of docs/streaming.md). */
/* Run frames until the next one is captured and write it as a binary PPM; the frames that took, and how many 15-bit colours. */
static int capture_ppm(u64 app, const char* path, u32* colours, u32* format, u32* pitch_out) {
  w2c_app_app_request_capture(&g_app, app);
  int f = 0;
  for (; f < 600 && w2c_app_app_capture_ptr(&g_app, app) == 0; f++) frame(app, 1.0 / 60);
  u64 cp = w2c_app_app_capture_ptr(&g_app, app);
  *colours = 0;
  if (!cp) return f;
  u32 pitch = *pitch_out = w2c_app_app_capture_pitch(&g_app, app), fmt = *format = w2c_app_app_format(&g_app, app);
  int bgr = fmt == 27 || fmt == 28; /* BGRA8Unorm(Srgb) */
  FILE* o = fopen(path, "wb");
  if (o) {
    fprintf(o, "P6\n640 480\n255\n");
    static u8 seen[1 << 15];
    memset(seen, 0, sizeof seen);
    for (int y = 0; y < 480; y++)
      for (int x = 0; x < 640; x++) {
        u8* px = at(cp + (u64)y * pitch + (u64)x * 4);
        u8 rgb[3] = {px[bgr ? 2 : 0], px[1], px[bgr ? 0 : 2]};
        fwrite(rgb, 1, 3, o);
        u32 k = (rgb[0] >> 3) << 10 | (rgb[1] >> 3) << 5 | rgb[2] >> 3;
        if (!seen[k]) seen[k] = 1, ++*colours;
      }
    fclose(o);
  }
  w2c_app_app_capture_release(&g_app, app);
  return f;
}

/* LUDENS_MUSIC_RUN="<track> <loop start, -1 once> <frames of sound> <us between frames>": a packed track on the ambience bus,
 * 1600 frames of sound to a display frame, which hashes every sample that was heard (scripts/music_stream.py compares it with the
 * page's and with the file held whole). */
static int music_main(u64 app, const char* how) {
  char name[128];
  long long loop = -1, frames = 0;
  int pause = 0;
  if (sscanf(how, "%127s %lld %lld %d", name, &loop, &frames, &pause) != 4) return 1;
  enum { N = 1600 };
  u64 buf = w2c_app_mw_alloc(&g_app, N * 2 * 4, 16), sp = str_in(name);
  if ((int32_t)w2c_app_app_stream(&g_app, app, sp, strlen(name), 3, 1.0f, loop >= 0, loop >= 0 ? (u64)loop : 0) != 0) return 1;
  for (u32 bus = 1; bus <= 5; bus++) w2c_app_app_set_bus(&g_app, app, bus, 0, bus != 3); /* only the track is heard */
  u32 hash = 2166136261u;
  long long heard = 0;
  int silent = 0;
  u64 t0 = mono_ns();
  double start_ms = -1, worst = 0;
  while (heard < frames && silent < 20000) {
    frame(app, 1.0 / 60);
    u64 a = mono_ns();
    if (w2c_app_app_audio_render(&g_app, app, buf, N) != 0) return 1;
    double ms = (double)(mono_ns() - a) / 1e6;
    worst = ms > worst ? ms : worst;
    const u32* w = (const u32*)at(buf);
    int any = 0;
    for (int i = 0; i < 2 * N && !any; i++) any = (w[i] << 1) != 0;
    if (any || heard) {
      if (!heard) start_ms = (double)(a - t0) / 1e6;
      for (int i = 0; i < 2 * N; i++) hash = (hash ^ w[i]) * 16777619u, hash ^= hash >> 15;
      heard += N;
    } else {
      silent++;
    }
    if (pause) usleep((useconds_t)pause);
  }
  u32 n = w2c_app_app_stream_report(&g_app, app);
  printf("LUDENS_MUSIC {\"hash\":%u,\"heard\":%lld,\"startMs\":%.2f,\"worstMs\":%.3f,\"streams\":%.*s}\n", hash, heard, start_ms, worst, (int)n,
         (const char*)at(w2c_app_app_text_ptr(&g_app, app)));
  asset_stop(&g_pack);
  return 0;
}

static int stream_main(u64 app, int frames) {
  const char* scene = getenv("LUDENS_STREAM_SCENE");
  for (int pass = 0; scene && pass < 2; pass++) { /* first the scene that loads nothing, until the GPU has every pipeline */
    if (pass == 1)
      for (int f = 0; f < 60; f++) frame(app, 1.0 / 60);
    const char* name = pass == 0 ? "flat" : scene;
    u64 sp = str_in(name);
    if ((int32_t)w2c_app_app_configure(&g_app, app, 0, sp, strlen(name)) != 0) {
      fprintf(stderr, "app_configure(%s) failed\n", name);
      return 1;
    }
    w2c_app_mw_free(&g_app, sp);
  }
  u64* t = calloc((size_t)frames * 2, sizeof *t);
  u64 t0 = mono_ns(), due = t0;
  for (int f = 0; f < frames; f++) {
    u64 a = mono_ns();
    if (a < due) usleep((useconds_t)((due - a) / 1000));
    a = mono_ns();
    due = (a > due + 16666667u ? a : due) + 16666667u; /* a late frame is not caught up with a burst, as on a screen */
    frame(app, 1.0 / 60);
    t[2 * f] = a - t0, t[2 * f + 1] = mono_ns() - a;
  }
  printf("LUDENS_STREAM {\"frames\":[");
  for (int f = 0; f < frames; f++)
    printf("%s[%llu,%llu]", f ? "," : "", (unsigned long long)(t[2 * f] / 1000), (unsigned long long)(t[2 * f + 1] / 1000));
  free(t);
  u32 n = w2c_app_app_state(&g_app, app);
  printf("],\"hash\":\"%llu\",\"state\":%.*s}\n", (unsigned long long)w2c_app_app_game_hash(&g_app, app), (int)n,
         (const char*)at(w2c_app_app_text_ptr(&g_app, app)));
  u32 colours, format, pitch;
  if (getenv("LUDENS_STREAM_PPM")) capture_ppm(app, getenv("LUDENS_STREAM_PPM"), &colours, &format, &pitch);
  asset_stop(&g_pack);
  return 0;
}

int main(int argc, char** argv) {
  int stats_frames = argc > 1 ? atoi(argv[1]) : 0;
  fault_handlers_save_system();
  wasm_rt_init();
  install_fault_handlers();
  if (getenv("LUDENS_FILES_ROOT")) g_files_root = getenv("LUDENS_FILES_ROOT");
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
  /* the packed assets beside the executable (ludens build --target native puts them in assets/), or LUDENS_ASSETS */
  char pack_dir[4096];
  if (getenv("LUDENS_ASSETS")) {
    snprintf(pack_dir, sizeof pack_dir, "%s", getenv("LUDENS_ASSETS"));
  } else {
    snprintf(pack_dir, sizeof pack_dir, "%s", argv[0]);
    char* slash = strrchr(pack_dir, '/');
    if (slash) snprintf(slash + 1, sizeof pack_dir - (size_t)(slash + 1 - pack_dir), "assets");
    else snprintf(pack_dir, sizeof pack_dir, "assets");
  }
  PackCount packed = {0};
  if (getenv("LUDENS_ASSET_DELAY_MS")) asset_delay_us = 1000 * atoi(getenv("LUDENS_ASSET_DELAY_MS"));
  int has_pack = load_pack(app, pack_dir, read_pack_file, read_pack_later, &packed);
  if (getenv("LUDENS_STREAM_RUN")) return stream_main(app, atoi(getenv("LUDENS_STREAM_RUN")));
  if (getenv("LUDENS_MUSIC_RUN")) return music_main(app, getenv("LUDENS_MUSIC_RUN"));
  if (getenv("LUDENS_TOUCH_SCRIPT")) return touch_main(app, getenv("LUDENS_TOUCH_SCRIPT"));
  if (getenv("LUDENS_TEL_PHASE")) return telemetry_main(app, getenv("LUDENS_TEL_PHASE"));
  const u32 KEY = 1, DOWN = 1, UP = 0;
  /* LUDENS_NO_INPUT: the same frames with no keys, so the camera stays at the start (scripts/pack_frame.py draws the pack) */
  const int keys = getenv("LUDENS_NO_INPUT") == NULL;
  if (keys) w2c_app_app_input(&g_app, app, KEY, 68, DOWN, 0, 0, 0); /* D */
  u64 buf = w2c_app_mw_alloc(&g_app, 4800 * 2 * 4, 16);
  double rms = 0;
  u64 t1 = mono_ns();
  for (int f = 0; f < 240; f++) {
    if (f == 10 && keys) w2c_app_app_input(&g_app, app, KEY, 32, DOWN, 0, 0, 0); /* Space */
    frame(app, 1.0 / 60);
    if (f == 10) {
      if (keys) w2c_app_app_input(&g_app, app, KEY, 32, UP, 0, 0, 0);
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
  if (has_pack) /* scripts/game_node.mjs prints the same with LUDENS_ASSETS */
    printf(",\"packed\":{\"meshes\":%d,\"sounds\":%d,\"assets\":%d,\"skipped\":%d,\"failed\":%d},\"meshSceneHash\":\"%llu\"", packed.meshes,
           packed.sounds, packed.assets, packed.skipped, packed.failed, (unsigned long long)w2c_app_app_mesh_scene_hash(&g_app, app));
  if (stats_frames > 0) {
    u64 t2 = mono_ns();
    for (int f = 0; f < stats_frames; f++) frame(app, 1.0 / 60);
    u64 t_stats = mono_ns() - t2;
    /* The world hash after the stats frames too: scripts/game_node.mjs prints the same `hashAfterStats`. */
    printf(",\"hashAfterStats\":\"%llu\"", (unsigned long long)w2c_app_app_game_hash(&g_app, app));
    enum { SEGMENTS = 16, FIELDS = 6, COUNTERS = 7, CTR = 3 }; /* app/frame_stats.mojo SEGMENTS, STAT_FIELDS, COUNTERS, CTR_FIELDS */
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
    u32 distinct, fmt, pitch;
    int f = capture_ppm(app, argv[2], &distinct, &fmt, &pitch);
    printf(",\"captureFrames\":%d,\"captureNs\":%llu", f, (unsigned long long)(mono_ns() - t3));
    if (distinct) printf(",\"captureFormat\":%u,\"capturePitch\":%u,\"captureColours15\":%u", fmt, pitch, distinct);
  }
  printf(",\"instantiateNs\":%llu,\"scriptNs\":%llu,\"fileWrites\":%d,\"fileReads\":%d,\"refused\":%d,\"dropped\":%d}\n",
         (unsigned long long)t_inst, (unsigned long long)t_script, file_writes, file_reads, refused, dropped);
  wasm2c_app_free(&g_app);
  wasm_rt_free();
  return 0;
}
#endif
