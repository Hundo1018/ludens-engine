/* The os probe: app/os_probe.mojo through wasm2c as the module "osp", driving the host's file, clipboard and crash
 * imports the way the game does. Included by w2c_android.c (launch extra ludens_os_probe) and by w2c_os_probe_main.c
 * (scripts/w2c_host.py --os-probe, Linux). Two launches, each a separate process:
 *
 *   phase 1  write probe/a.bin (1000 bytes) and read it back in the same run; read a missing file; a path out of the
 *            storage is refused; the clipboard round trip; then arm a 40-byte crash context and trap inside the module:
 *            the host catches the trap and writes saves/crash/pending.
 *   phase 2  read probe/a.bin and saves/crash/pending again: both must have outlived the process.
 *   phase 3  (Android) the store and ads services: consent, a product query and a purchase answered by Play Billing,
 *            Google's test interstitial loaded, shown and closed.
 *   phase 4  (Android) Play Games and in-app review: sign in, an achievement, a leaderboard score, a saved game written
 *            and read back, Play's test review flow and the real one. Without a Play Games project id every Play Games
 *            request must be refused at once (-5); with one, each must be answered.
 *   phase 5  (Android, built with --permissions location_precise,notifications and the permissions granted by the
 *            script) the notification permission, a notification in 5 s, one scheduled and cancelled, location fixes
 *            (the script sends `adb emu geo fix`), then the share sheet.
 *
 * Each step runs once a frame (os_probe_step returns 1 when done) so asynchronous results, like the Android clipboard
 * on the UI thread, arrive between steps as they would between game frames. The result is one JSON line,
 * `LUDENS_OS {...}`, that scripts/android_apk.py and scripts/w2c_host.py read. */
#include "osp.h"

static w2c_osp g_osp;
static struct w2c_env g_osp_env;
static int os_phase, os_stage, os_wait, os_ok = 1;
static u64 obuf, opk; /* a 64 KiB buffer and a 1 MiB packet buffer in the probe's memory */
static char ojson[4096];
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

/* ---- phase 3: the store and ads services (app/os_service.mojo) against the host's real ones -------------------
 * The Play Billing answer depends on the device (no Play Store or no signed-in account: an error with the Billing
 * response name); the ad is Google's test interstitial, which always fills. Between `shown` and `closed` the host's
 * script (android_apk.py) takes a screenshot and closes the ad. */

static u64 sv;
static int sv_consent = -1, sv_query = -1, sv_purchase = -1, sv_load = -1, sv_show_err = -1, ad_shown, ad_closed;
static char sv_consent_text[64], sv_query_text[256], sv_purchase_text[256], sv_load_text[256], sv_show_text[256];
static int ad_shown_step, ad_closed_step;

static void sv_text(char* out, size_t cap, const u8* p, int64_t n) {
  size_t k = 0;
  for (int64_t i = 0; i < n && k + 1 < cap; i++) out[k++] = (p[i] == '"' || p[i] == '\\' || p[i] < 32) ? ' ' : (char)p[i];
  out[k] = 0;
}

static void sv_take(void) {
  for (int which = 0; which < 2; which++) {
    for (;;) {
      int n = which == 0 ? (int)OSP(st_poll, sv, opk, 1 << 20) : (int)OSP(ad_poll, sv, opk, 1 << 20);
      if (n < 6) break;
      u8* b = oat(opk);
      u32 id;
      memcpy(&id, b + 1, 4);
      int st = b[5];
      const u8* t = b + 6;
      int64_t len = n - 6;
      if (id == 51) sv_consent = st, sv_text(sv_consent_text, sizeof sv_consent_text, t, len);
      else if (id == 52) sv_query = st, sv_text(sv_query_text, sizeof sv_query_text, t, len);
      else if (id == 53) sv_purchase = st, sv_text(sv_purchase_text, sizeof sv_purchase_text, t, len);
      else if (id == 54) sv_load = st, sv_text(sv_load_text, sizeof sv_load_text, t, len);
      else if (id == 55) {
        if (st != 0) sv_show_err = st, sv_text(sv_show_text, sizeof sv_show_text, t, len);
        else if (len == 5 && memcmp(t, "shown", 5) == 0) ad_shown = 1, ad_shown_step = os_wait;
        else if (len == 6 && memcmp(t, "closed", 6) == 0) ad_closed = 1, ad_closed_step = os_wait;
      }
    }
  }
}

#define TEST_INTERSTITIAL "ca-app-pub-3940256099942544/1033173712"

static int os_probe_services(void) {
  if (os_stage == 0) {
    sv = OSP(sv_new);
    u64 q = ostr(obuf, "ludens_test_coins");
    OJ(",\"storeAvail\":%d,\"adsAvail\":%d", (int)OSP(st_avail, sv), (int)OSP(ad_avail, sv));
    int rc = (int)OSP(ad_consent, sv, 51);
    int rq = (int)OSP(st_query, sv, 52, obuf, q);
    int rp = (int)OSP(st_purchase, sv, 53, obuf, q);
    OJ(",\"requests\":[%d,%d,%d]", rc, rq, rp);
    os_stage = 1, os_wait = 0;
    return 0;
  }
  sv_take();
  if (os_stage == 1) {
    if ((sv_consent < 0 || sv_query < 0 || sv_purchase < 0) && os_wait < 1800) return 0;
    u64 u = ostr(obuf, TEST_INTERSTITIAL);
    OJ(",\"loadRequest\":%d", (int)OSP(ad_load, sv, 54, 1, obuf, u));
    os_stage = 2, os_wait = 0;
    return 0;
  }
  if (os_stage == 2) {
    if (sv_load < 0 && os_wait < 1800) return 0;
    if (sv_load == 0) OJ(",\"showRequest\":%d", (int)OSP(ad_show, sv, 55, 1));
    os_stage = 3, os_wait = 0;
    return 0;
  }
  if (os_stage == 3) {
    if (sv_load == 0 && !ad_closed && sv_show_err < 0 && os_wait < 3600) {
#ifdef __ANDROID__
      if (ad_shown && ad_shown_step == os_wait) __android_log_print(ANDROID_LOG_INFO, "ludens", "LUDENS_AD_SHOWN");
#endif
      return 0;
    }
    OJ(",\"consent\":{\"status\":%d,\"text\":\"%s\"},\"query\":{\"status\":%d,\"text\":\"%s\"},"
       "\"purchase\":{\"status\":%d,\"text\":\"%s\"},\"load\":{\"status\":%d,\"text\":\"%s\"},"
       "\"show\":{\"shown\":%d,\"closed\":%d,\"error\":\"%s\",\"stepsOnScreen\":%d}",
       sv_consent, sv_consent_text, sv_query, sv_query_text, sv_purchase, sv_purchase_text, sv_load, sv_load_text,
       ad_shown, ad_closed, sv_show_text, ad_closed ? ad_closed_step - ad_shown_step : -1);
    /* Billing: an answer (any status) must come back; the test ad must load, show and close. */
    os_ok &= sv_consent >= 0 && sv_query >= 0 && sv_purchase >= 0 && sv_load == 0 && ad_shown && ad_closed;
    os_stage = 4;
    return 1;
  }
  return 1;
}

/* ---- phase 4: Play Games (OsIdentity, OsAchievements, OsSavedGames) and in-app review (OsReview) -------------- */

#define GM_N 7 /* sign in, unlock, stat, save, load, fake review, review: ids 61 to 67 */
static int gm_req[GM_N], gm_status[GM_N] = {-1, -1, -1, -1, -1, -1, -1}, gm_len[GM_N], gm_save_equal = -1;
static char gm_text[GM_N][160];
static const char* GM_NAME[GM_N] = {"signIn", "unlock", "stat", "save", "load", "fakeReview", "review"};
#define GM_SAVE_LEN 1000

static void gm_take(void) {
  for (int which = 0; which < 4; which++) {
    for (;;) {
      int n = which == 0   ? (int)OSP(gm_sign_in_poll, sv, opk, 1 << 20)
              : which == 1 ? (int)OSP(gm_ach_poll, sv, opk, 1 << 20)
              : which == 2 ? (int)OSP(gm_save_poll, sv, opk, 1 << 20)
                           : (int)OSP(rv_poll, sv, opk, 1 << 20);
      if (n < 6) break;
      u8* b = oat(opk);
      u32 id;
      memcpy(&id, b + 1, 4);
      if (id < 61 || id >= 61 + GM_N) continue;
      int k = (int)id - 61;
      gm_status[k] = b[5], gm_len[k] = n - 6;
      if (k == 4 && b[5] == 0) {
        gm_save_equal = gm_len[k] == GM_SAVE_LEN;
        for (int i = 0; gm_save_equal && i < GM_SAVE_LEN; i++) gm_save_equal = b[6 + i] == a_byte(i);
        snprintf(gm_text[k], sizeof gm_text[k], "%d bytes", gm_len[k]);
      } else {
        sv_text(gm_text[k], sizeof gm_text[k], b + 6, n - 6);
      }
    }
  }
}

static int os_probe_games(void) {
  if (os_stage == 0) {
    sv = OSP(sv_new);
    int avail = (int)OSP(gm_avail, sv), ravail = (int)OSP(rv_avail, sv);
    OJ(",\"gamesAvail\":%d,\"reviewAvail\":%d", avail, ravail);
    gm_req[0] = (int)OSP(gm_sign_in, sv, 61);
    u64 al = ostr(obuf, "CgkIludens_probe_ach");
    gm_req[1] = (int)OSP(gm_unlock, sv, 62, obuf, al);
    u64 bl = ostr(obuf + 64, "CgkIludens_probe_board");
    gm_req[2] = (int)OSP(gm_stat, sv, 63, obuf + 64, bl, (int64_t)1234);
    u64 sl = ostr(obuf + 128, "ludens-probe");
    for (int i = 0; i < GM_SAVE_LEN; i++) oat(obuf + 1024)[i] = a_byte(i);
    gm_req[3] = (int)OSP(gm_save, sv, 64, obuf + 128, sl, obuf + 1024, GM_SAVE_LEN);
    gm_req[4] = (int)OSP(gm_load, sv, 65, obuf + 128, sl);
    gm_req[5] = (int)OSP(rv_request, sv, 66, 1);
    gm_req[6] = (int)OSP(rv_request, sv, 67, 0);
    OJ(",\"requests\":[%d,%d,%d,%d,%d,%d,%d]", gm_req[0], gm_req[1], gm_req[2], gm_req[3], gm_req[4], gm_req[5], gm_req[6]);
    os_stage = 1, os_wait = 0;
    return 0;
  }
  gm_take();
  int waiting = 0;
  for (int k = 0; k < GM_N; k++) waiting |= gm_req[k] == 0 && gm_status[k] < 0;
  if (waiting && os_wait < 3600) return 0;
  for (int k = 0; k < GM_N; k++)
    OJ(",\"%s\":{\"request\":%d,\"status\":%d,\"text\":\"%s\"}", GM_NAME[k], gm_req[k], gm_status[k], gm_text[k]);
  OJ(",\"saveEqual\":%d", gm_save_equal);
  /* Every queued request was answered; the test review flow ends OK. Play Games: refused at once (-5) without a
   * project id, otherwise any answer (an emulator without a signed-in Play Games account answers with an error). */
  int ok = !waiting && gm_req[5] == 0 && gm_status[5] == 0 && gm_req[6] == 0;
  for (int k = 0; k < 5; k++) ok &= gm_req[k] == 0 || gm_req[k] == -5;
  os_ok &= ok;
  os_stage = 2;
  return 1;
}

/* ---- phase 5: share sheet, local notifications and location (platform/services.mojo SVC_SHARE / NOTIFY / LOCATION) */

#define K_SHARE 41
#define K_NOTIFY 42
#define K_LOCATION 43
#define DV_N 6 /* notify permission, notify schedule, schedule to cancel, cancel, location start, share: ids 71 to 76 */
static int dv_req[DV_N], dv_status[DV_N] = {-1, -1, -1, -1, -1, -1}, dv_fixes, dv_stop = -1;
static char dv_text[DV_N][160];
static const char* DV_NAME[DV_N] = {"notifyPermission", "notify", "notifyLater", "notifyCancel", "location", "share"};

static void dv_take(void) {
  static const int kinds[3] = {K_SHARE, K_NOTIFY, K_LOCATION};
  for (int which = 0; which < 3; which++) {
    for (;;) {
      int n = (int)OSP(svc_poll, sv, kinds[which], opk, 1 << 20);
      if (n < 6) break;
      u8* b = oat(opk);
      u32 id;
      memcpy(&id, b + 1, 4);
      if (id < 71 || id >= 71 + DV_N) continue;
      int k = (int)id - 71;
      if (k == 4 && b[5] == 0) dv_fixes++;
      if (dv_status[k] < 0 || k == 4) dv_status[k] = b[5], sv_text(dv_text[k], sizeof dv_text[k], b + 6, n - 6);
    }
  }
}

static int dv_send(int k, int svc, int op, const char* text) {
  u64 l = ostr(obuf + 256 * (u64)k, text);
  return dv_req[k] = (int)OSP(svc_request, svc, op, 71 + k, obuf + 256 * (u64)k, l);
}

static int os_probe_devices(void) {
  if (os_stage == 0) {
    sv = OSP(sv_new);
    OJ(",\"shareAvail\":%d,\"notifyAvail\":%d,\"locationAvail\":%d", (int)OSP(svc_avail, 5), (int)OSP(svc_avail, 6),
       (int)OSP(svc_avail, 7));
    dv_send(0, 6, 3, "");
    dv_send(1, 6, 1, "ludens-probe\t5\tLudens probe\tnotification from os probe phase 5");
    dv_send(2, 6, 1, "ludens-probe-later\t600\tLudens probe later\tcancelled before it is shown");
    dv_send(4, 7, 1, "precise");
#ifdef __ANDROID__
    __android_log_print(ANDROID_LOG_INFO, "ludens", "LUDENS_LOCATION_STARTED");
#endif
    os_stage = 1, os_wait = 0;
    return 0;
  }
  dv_take();
  if (os_stage == 1) {
    if ((dv_status[0] < 0 || dv_status[1] < 0 || dv_status[2] < 0 || dv_fixes < 2) && os_wait < 3600) return 0;
    dv_send(3, 6, 2, "ludens-probe-later");
    dv_stop = (int)OSP(svc_request, 7, 2, 75, obuf, 0);
    os_stage = 2, os_wait = 0;
    return 0;
  }
  if (os_stage == 2) {
    if (dv_status[3] < 0 && os_wait < 600) return 0;
    dv_send(5, 5, 1, "Ludens probe\tshared from os probe phase 5\thttps://example.com/ludens");
    os_stage = 3, os_wait = 0;
    return 0;
  }
  if (dv_status[5] < 0 && os_wait < 600) return 0;
  OJ(",\"requests\":[%d,%d,%d,%d,%d,%d],\"locationStop\":%d,\"fixes\":%d", dv_req[0], dv_req[1], dv_req[2], dv_req[3],
     dv_req[4], dv_req[5], dv_stop, dv_fixes);
  for (int k = 0; k < DV_N; k++) OJ(",\"%s\":{\"status\":%d,\"text\":\"%s\"}", DV_NAME[k], dv_status[k], dv_text[k]);
  /* Everything accepted and answered OK: the permission granted, both schedules, the cancel, at least two fixes, the
   * share sheet opened. The script checks that the first notification was posted and the cancelled one was not. */
  int ok = dv_stop == 0 && dv_fixes >= 2;
  for (int k = 0; k < DV_N; k++) ok &= dv_req[k] == 0 && dv_status[k] == 0;
  os_ok &= ok;
  os_stage = 4;
  return 1;
}

/* One step; 1 when the probe is done and ojson holds the result. */
static int os_probe_step(void) {
  deliver_pending();
  os_wait++;
  if (os_phase == 3) return os_probe_services();
  if (os_phase == 4) return os_probe_games();
  if (os_phase == 5) return os_probe_devices();
  os_take();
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
