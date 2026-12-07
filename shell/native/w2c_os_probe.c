/* The os probe: app/os_probe.mojo through wasm2c as the module "osp", driving the host's file, clipboard and crash
 * imports the way the game does. Included by w2c_android.c (launch extra ludens_os_probe) and by w2c_os_probe_main.c
 * (scripts/w2c_host.py --os-probe, Linux). Two launches, each a separate process:
 *
 *   phase 1  write probe/a.bin (1000 bytes) and read it back in the same run; read a missing file; a path out of the
 *            storage is refused; the clipboard round trip; then arm a 40-byte crash context and trap inside the module:
 *            the host catches the trap and writes saves/crash/pending.
 *   phase 2  read probe/a.bin and saves/crash/pending again: both must have outlived the process.
 *
 * Each step runs once a frame (os_probe_step returns 1 when done) so asynchronous results, like the Android clipboard
 * on the UI thread, arrive between steps as they would between game frames. The result is one JSON line,
 * `LUDENS_OS {...}`, that scripts/android_apk.py and scripts/w2c_host.py read. */
#include "osp.h"

static w2c_osp g_osp;
static struct w2c_env g_osp_env;
static int os_phase, os_stage, os_wait, os_ok = 1;
static u64 obuf, opk; /* a 64 KiB buffer and a 1 MiB packet buffer in the probe's memory */
static char ojson[2048];
static size_t ojl;
static int got_a, got_missing, got_clip, a_equal, a_status = -1, missing_status = -1, clip_status = -1, clip_equal;
static int crash_status = -1, rep_len, crash_magic, crash_sum_ok, crash_ctx_ok;

static const char CLIP_TEXT[] = "ludens clipboard \xe5\x89\xaa\xe8\xb2\xbc\xe7\xb0\xbf \xc3\xa9";
#define CTX_LEN 40
#define A_LEN 1000

#define OJ(...) (ojl += (size_t)snprintf(ojson + ojl, sizeof ojson - ojl, __VA_ARGS__))
#define OSP(fn, ...) (g_mem = w2c_osp_memory(&g_osp), w2c_osp_p_##fn(&g_osp, ##__VA_ARGS__))

static u8* oat(u64 off) { return w2c_osp_memory(&g_osp)->data + off; }
static u8 a_byte(int i) { return (u8)(i * 7 + 3); }
static u8 ctx_byte(int i) { return (u8)(0xA0 ^ i); }

static u64 ostr(u64 off, const char* s) {
  memcpy(oat(off), s, strlen(s));
  return strlen(s);
}

static int os_probe_start(int phase) {
  os_phase = phase;
  wasm2c_osp_instantiate(&g_osp, &g_osp_env);
  g_mem = w2c_osp_memory(&g_osp);
  obuf = w2c_osp_mw_alloc(&g_osp, 64 << 10, 16);
  opk = w2c_osp_mw_alloc(&g_osp, 1 << 20, 16);
  OJ("{\"phase\":%d", phase);
  return obuf != 0 && opk != 0;
}

/* Every queued packet: file results by id, the clipboard text. */
static void os_take(void) {
  for (;;) {
    int64_t n = (int64_t)OSP(poll, opk, 1 << 20);
    if (n <= 0) return;
    u8* b = oat(opk);
    u32 id;
    memcpy(&id, b + 1, 4);
    int status = b[5];
    const u8* pl = b + 6;
    int64_t len = n - 6;
    if (b[0] == KIND_CLIPBOARD) {
      got_clip = 1, clip_status = status;
      clip_equal = status == 0 && len == (int64_t)strlen(CLIP_TEXT) && memcmp(pl, CLIP_TEXT, (size_t)len) == 0;
    } else if (id == 1 || id == 3) {
      got_a = 1, a_status = status, a_equal = status == 0 && len == A_LEN;
      for (int i = 0; a_equal && i < A_LEN; i++) a_equal = pl[i] == a_byte(i);
    } else if (id == 2) {
      got_missing = 1, missing_status = status;
    } else if (id == 4) {
      crash_status = status, rep_len = (int)len;
      if (status == 0 && len >= 8 + CTX_LEN + 12) {
        u32 magic;
        memcpy(&magic, pl, 4);
        crash_magic = magic == 0x5352434c;
        u64 h = 0xcbf29ce484222325ull, stored = 0;
        for (int64_t i = 0; i < len - 8; i++) h = (h ^ pl[i]) * 0x100000001b3ull;
        for (int i = 0; i < 8; i++) stored |= (u64)pl[len - 8 + i] << (8 * i);
        crash_sum_ok = h == stored;
        crash_ctx_ok = 1;
        for (int i = 0; i < CTX_LEN; i++) crash_ctx_ok &= pl[8 + i] == ctx_byte(i);
      }
    }
  }
}

/* Trap inside the module with the crash context armed; the same catch as frame() in w2c_host.c. */
static void os_crash(void) {
  for (int i = 0; i < CTX_LEN; i++) oat(obuf)[i] = ctx_byte(i);
  int arm = (int)OSP(crash_arm, obuf, CTX_LEN);
  WASM_RT_SAVE_STACK_DEPTH();
  wasm_rt_trap_t t = (wasm_rt_trap_t)WASM_RT_SETJMP(g_wasm_rt_jmp_buf);
  if (t == WASM_RT_TRAP_NONE) {
    OSP(trap, 1);
    OJ(",\"crash\":{\"arm\":%d,\"trapped\":false}", arm);
    os_ok = 0;
    return;
  }
  int written = crash_capture(t);
  OJ(",\"crash\":{\"arm\":%d,\"trap\":\"%s\",\"written\":%d}", arm, wasm_rt_strerror(t), written);
  os_ok &= arm == 0 && t == WASM_RT_TRAP_UNREACHABLE && written;
}

/* One step; 1 when the probe is done and ojson holds the result. */
static int os_probe_step(void) {
  deliver_pending();
  os_take();
  os_wait++;
  if (os_phase == 1) {
    switch (os_stage) {
      case 0: {
        for (int i = 0; i < A_LEN; i++) oat(obuf + 256)[i] = a_byte(i);
        u64 pl = ostr(obuf, "probe/a.bin");
        int w = (int)OSP(file_write, obuf, pl, obuf + 256, A_LEN);
        u64 bl = ostr(obuf + 64, "../outside.bin");
        int bad = (int)OSP(file_write, obuf + 64, bl, obuf + 256, 4);
        int r1 = (int)OSP(file_request, 1, obuf, pl);
        u64 ml = ostr(obuf + 128, "probe/missing.bin");
        int r2 = (int)OSP(file_request, 2, obuf + 128, ml);
        u64 cl = ostr(obuf + 2048, CLIP_TEXT);
        int cw = (int)OSP(clip_write, obuf + 2048, cl);
        int cr = (int)OSP(clip_request);
        OJ(",\"write\":%d,\"outside\":%d,\"requests\":[%d,%d],\"clipWrite\":%d,\"clipRequest\":%d", w, bad, r1, r2, cw, cr);
        os_ok &= w == 0 && bad == -1 && r1 == 0 && r2 == 0;
        if (cw != 0 || cr != 0) got_clip = 1, clip_status = -1; /* no clipboard on this host */
        os_stage = 1, os_wait = 0;
        return 0;
      }
      case 1:
        if (!(got_a && got_missing && got_clip) && os_wait < 300) return 0;
        OJ(",\"read\":{\"status\":%d,\"equal\":%s},\"missing\":%d,\"clipboard\":{\"status\":%d,\"equal\":%s}", a_status,
           a_equal ? "true" : "false", missing_status, clip_status, clip_equal ? "true" : "false");
        os_ok &= a_equal && missing_status == 1;
        os_crash();
        os_stage = 2;
        return 1;
      default:
        return 1;
    }
  }
  switch (os_stage) {
    case 0: {
      u64 pl = ostr(obuf, "probe/a.bin");
      u64 cl = ostr(obuf + 64, "saves/crash/pending");
      int r1 = (int)OSP(file_request, 3, obuf, pl);
      int r2 = (int)OSP(file_request, 4, obuf + 64, cl);
      OJ(",\"requests\":[%d,%d]", r1, r2);
      os_stage = 1, os_wait = 0;
      return 0;
    }
    case 1:
      if (!(got_a && crash_status >= 0) && os_wait < 300) return 0;
      OJ(",\"read\":{\"status\":%d,\"equal\":%s},\"crashReport\":{\"status\":%d,\"bytes\":%d,\"magic\":%s,\"checksum\":%s,"
         "\"context\":%s}",
         a_status, a_equal ? "true" : "false", crash_status, rep_len, crash_magic ? "true" : "false",
         crash_sum_ok ? "true" : "false", crash_ctx_ok ? "true" : "false");
      os_ok &= a_equal && crash_magic && crash_sum_ok && crash_ctx_ok;
      os_stage = 2;
      return 1;
    default:
      return 1;
  }
}

/* The result line's text, closed; call once os_probe_step returned 1. */
static const char* os_probe_result(void) {
  OJ(",\"fileWrites\":%d,\"fileReads\":%d,\"fileErrors\":%d,\"refused\":%d,\"ok\":%s}", file_writes, file_reads, file_errors,
     refused, os_ok ? "true" : "false");
  return ojson;
}
