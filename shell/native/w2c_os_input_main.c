/* The os_* directory list, open / save dialogs and text input / IME on Linux (scripts/w2c_host.py --os-input): the
 * same checks as tests/test_os_input.mjs, through the same module (app/os_input_probe.mojo through wasm2c as "oip"),
 * against w2c_host.c's imports with scripted backends in place of the shell's dialogs and text input. The directory
 * list runs twice: on the in-memory storage, then on disk under a directory (argv[1]).
 *
 *     os_input <files root>     prints `LUDENS_OS_INPUT {...}`, exits 0 when every check passed */
#define W2C_NO_MAIN
#include "w2c_host.c"
#include "oip.h"

static w2c_oip g_oip;
static struct w2c_env g_oip_env;
static u64 ibuf; /* 64 KiB in the probe's memory */
static int passed, failed;

static void check(int cond, const char* label) {
  cond ? passed++ : failed++;
  printf("  [%s] %s\n", cond ? "PASS" : "FAIL", label);
}

static u8* iat(u64 off) { return w2c_oip_memory(&g_oip)->data + off; }

/* A copy of s in the probe's memory. */
static u64 istr(const char* s) {
  size_t n = strlen(s);
  u64 p = w2c_oip_mw_alloc(&g_oip, n + 1, 1);
  memcpy(iat(p), s, n + 1);
  return p;
}

typedef struct {
  int kind, id, status;
  u8 payload[4096];
  int len;
} Pk;

/* The next queued packet; 0 when none. */
static int ipoll(Pk* pk) {
  int64_t n = (int64_t)w2c_env_os_poll(NULL, ibuf, 1 << 16);
  if (n <= 0) return 0;
  u8* b = iat(ibuf);
  u32 id;
  memcpy(&id, b + 1, 4);
  pk->kind = b[0], pk->id = (int)id, pk->status = b[5];
  pk->len = (int)(n - 6) < (int)sizeof pk->payload ? (int)(n - 6) : (int)sizeof pk->payload;
  memcpy(pk->payload, b + 6, (size_t)pk->len);
  return 1;
}

static int payload_is(const Pk* pk, const char* s) {
  return pk->len == (int)strlen(s) && memcmp(pk->payload, s, (size_t)pk->len) == 0;
}

/* ---- scripted dialogs: each call takes the next answer -------------------------------------------------------- */

enum { ANS_PICK, ANS_CANCEL, ANS_FAIL };
static int answers[16], nanswers, next_answer;
static char got_accept[129], got_name[257];
static u8 got_data[1024];
static u64 got_len;

static int fake_open(u32 id, const char* accept) {
  snprintf(got_accept, sizeof got_accept, "%s", accept);
  int a = answers[next_answer++];
  static const char body[] = "hello \xe4\xb8\xad\xe6\x96\x87"; /* hello 中文 */
  if (a == ANS_PICK) os_host_open_result(id, 0, "level 1.txt", (const u8*)body, sizeof body - 1);
  else os_host_open_result(id, a == ANS_CANCEL ? STATUS_CANCELLED : 2, NULL, NULL, 0);
  return 0;
}

static int fake_save(u32 id, const char* name, const u8* data, u64 n) {
  snprintf(got_name, sizeof got_name, "%s", name);
  got_len = n;
  memcpy(got_data, data, n < sizeof got_data ? n : sizeof got_data);
  int a = answers[next_answer++];
  os_host_save_result(id, a == ANS_PICK ? 0 : a == ANS_CANCEL ? STATUS_CANCELLED : 2, "chosen.bin");
  return 0;
}

static const OsDialogs FAKE_DIALOGS = {fake_open, fake_save};

/* ---- a text input that records its calls ---------------------------------------------------------------------- */

typedef struct {
  char what; /* 's' start, 'r' rect, 'e' end */
  float x, y, w, h;
} TiCall;
static TiCall ti[64];
static int nti;

static void ti_start(float x, float y, float w, float h) { ti[nti++] = (TiCall){'s', x, y, w, h}; }
static void ti_rect(float x, float y, float w, float h) { ti[nti++] = (TiCall){'r', x, y, w, h}; }
static void ti_end(void) { ti[nti++] = (TiCall){'e', 0, 0, 0, 0}; }
static const OsTextInput FAKE_TEXT_INPUT = {ti_start, ti_rect, ti_end};

static void compose(const char* s, u32 cursor) { os_host_text_event(TEXT_COMPOSE, cursor, s, strlen(s)); }
static void commit(const char* s) { os_host_text_event(TEXT_COMMIT, 0, s, strlen(s)); }

static u64 field;
/* One frame of the probe's text field: results made since the last frame are delivered first, as between frames. */
static int tf_frame(float x, float y, int down) {
  deliver_pending();
  return (int)w2c_oip_p_tf_frame(&g_oip, field, x, y, (u32)down);
}
static int tf_get(int shown, char* out) {
  u32 n = shown ? w2c_oip_p_tf_shown(&g_oip, field, ibuf, 4096) : w2c_oip_p_tf_text(&g_oip, field, ibuf, 4096);
  memcpy(out, iat(ibuf), n);
  out[n] = 0;
  return (int)n;
}

/* ---- the directory list, on whichever storage is set ---------------------------------------------------------- */

static void dir_checks(const char* where) {
  char label[160];
  Pk pk;
  u64 p = istr("saves");
  snprintf(label, sizeof label, "%s: dir list of saves/ is queued", where);
  check(w2c_oip_p_dir(&g_oip, 1, p, 5) == 0, label);
  deliver_pending();
  int got = ipoll(&pk);
  snprintf(label, sizeof label, "%s: saves/ lists a.bin, b.bin and the directory old/, sorted", where);
  check(got && pk.kind == KIND_DIR && pk.id == 1 && pk.status == 0 && payload_is(&pk, "a.bin\nb.bin\nold/"), label);
  w2c_oip_p_dir(&g_oip, 2, p, 0);
  deliver_pending();
  got = ipoll(&pk);
  snprintf(label, sizeof label, "%s: \"\" lists the storage's root", where);
  check(got && pk.status == 0 && payload_is(&pk, "saves/\nsettings.txt"), label);
  p = istr("nothing");
  w2c_oip_p_dir(&g_oip, 3, p, 7);
  deliver_pending();
  got = ipoll(&pk);
  snprintf(label, sizeof label, "%s: a directory that does not exist: status 1", where);
  check(got && pk.status == 1, label);
  static const char* bad[] = {"../", "/", "a/../b", "/etc", "saves/"};
  int refused_n = 0;
  for (int i = 0; i < 5; i++) {
    u64 bp = istr(bad[i]);
    refused_n += (int)w2c_oip_p_dir(&g_oip, 4, bp, strlen(bad[i])) == -1;
  }
  snprintf(label, sizeof label, "%s: 5 directory paths that leave the storage or are malformed are refused", where);
  check(refused_n == 5, label);
}

static void put_file(const char* path, u8 v) {
  u64 p = istr(path), d = w2c_oip_mw_alloc(&g_oip, 1, 1);
  *iat(d) = v;
  w2c_env_os_file_write(NULL, p, strlen(path), d, 1);
}

int main(int argc, char** argv) {
  if (argc != 2) {
    fprintf(stderr, "usage: os_input <files root>\n");
    return 2;
  }
  wasm_rt_init();
  wasm2c_oip_instantiate(&g_oip, &g_oip_env);
  g_mem = w2c_oip_memory(&g_oip);
  ibuf = w2c_oip_mw_alloc(&g_oip, 1 << 16, 16);
  Pk pk;

  /* ---- no dialogs and no text input (a host without them): -1 */
  u64 q = istr(".txt");
  check((int)w2c_oip_p_open(&g_oip, 1, q, 4) == -1 && (int)w2c_oip_p_ti_start(&g_oip, 0, 0, 1, 1) == -1,
        "without dialogs or text input the calls return -1");
  g_dialogs = &FAKE_DIALOGS;
  g_text_input = &FAKE_TEXT_INPUT;

  /* ---- directory list: in memory, then on disk with the same files and a left-over .tmp */
  put_file("saves/a.bin", 1);
  put_file("saves/b.bin", 2);
  put_file("saves/old/c.bin", 3);
  put_file("settings.txt", 4);
  dir_checks("memory");
  g_files_root = argv[1];
  put_file("saves/a.bin", 1);
  put_file("saves/b.bin", 2);
  put_file("saves/old/c.bin", 3);
  put_file("settings.txt", 4);
  char tmp[1024];
  snprintf(tmp, sizeof tmp, "%s/saves/z.bin.tmp", argv[1]);
  FILE* tf = fopen(tmp, "wb");
  if (tf) fclose(tf);
  dir_checks("disk");
  g_files_root = NULL;

  /* ---- open dialog */
  answers[nanswers++] = ANS_PICK;
  u64 p = istr(".txt,.json");
  check(w2c_oip_p_open(&g_oip, 10, p, 10) == 0, "open dialog with accept .txt,.json is queued");
  deliver_pending();
  int got = ipoll(&pk);
  int nl = got ? pk.payload[0] | pk.payload[1] << 8 : 0;
  check(got && pk.kind == KIND_OPEN && pk.id == 10 && pk.status == 0 && nl == 11 && memcmp(pk.payload + 2, "level 1.txt", 11) == 0 &&
            pk.len - 2 - nl == 12 && memcmp(pk.payload + 2 + nl, "hello \xe4\xb8\xad\xe6\x96\x87", 12) == 0 &&
            strcmp(got_accept, ".txt,.json") == 0,
        "the picked file comes back as [name length][name][bytes]");
  answers[nanswers++] = ANS_CANCEL;
  w2c_oip_p_open(&g_oip, 11, p, 10);
  deliver_pending();
  got = ipoll(&pk);
  check(got && pk.kind == KIND_OPEN && pk.id == 11 && pk.status == STATUS_CANCELLED, "a cancelled open dialog: status 3");
  answers[nanswers++] = ANS_FAIL;
  w2c_oip_p_open(&g_oip, 12, p, 10);
  deliver_pending();
  got = ipoll(&pk);
  check(got && pk.status == 2, "an open dialog that fails: status 2");
  p = istr("txt");
  check((int)w2c_oip_p_open(&g_oip, 13, p, 3) == -1, "an accept list without dots is refused");
  check(valid_accept("", 0) && valid_accept(".png", 4) && !valid_accept(".png;.exe", 9) && !valid_accept("*", 1) &&
            !valid_accept(".png,", 5),
        "valid_accept: empty or .ext lists only");

  /* ---- save dialog */
  u64 dp = w2c_oip_mw_alloc(&g_oip, 500, 1);
  for (int i = 0; i < 500; i++) iat(dp)[i] = (u8)(i * 11);
  answers[nanswers++] = ANS_PICK;
  p = istr("export.bin");
  check(w2c_oip_p_save(&g_oip, 20, p, 10, dp, 500) == 0, "save dialog for export.bin is queued");
  deliver_pending();
  got = ipoll(&pk);
  check(got && pk.kind == KIND_SAVE_AS && pk.id == 20 && pk.status == 0 && payload_is(&pk, "chosen.bin"),
        "the name the user saved under comes back");
  int intact = strcmp(got_name, "export.bin") == 0 && got_len == 500;
  for (int i = 0; intact && i < 500; i++) intact = got_data[i] == (u8)(i * 11);
  check(intact, "the dialog got the suggested name and the 500 bytes intact");
  answers[nanswers++] = ANS_CANCEL;
  w2c_oip_p_save(&g_oip, 21, p, 10, dp, 4);
  deliver_pending();
  got = ipoll(&pk);
  check(got && pk.status == STATUS_CANCELLED, "a cancelled save dialog: status 3");
  static const char* badn[] = {"dir/x.bin", "../x", "", "a\\b"};
  int refused_n = 0;
  for (int i = 0; i < 4; i++) {
    u64 bp = istr(badn[i]);
    refused_n += (int)w2c_oip_p_save(&g_oip, 22, bp, strlen(badn[i]), dp, 4) == -1;
  }
  check(refused_n == 4 && valid_name("a.bin", 5) && !valid_name("a/b", 3), "a suggested name must be one file name: 4 refused");
  deliver_pending();
  check(!ipoll(&pk), "nothing else is queued");

  /* ---- text input and IME through a ui/ text field (app/os_text.mojo, ui/immediate.mojo) */
  char s[256];
  field = w2c_oip_p_tf_new(&g_oip);
  check(tf_frame(300, 600, 0) == 0 && nti == 0, "no field focused: no text input call");
  tf_frame(30, 50, 0);
  tf_frame(30, 50, 1);
  check(tf_frame(30, 50, 0) == 0 && nti == 1 && ti[0].what == 's', "a click on the field opens text input once (os_text_input_start)");
  check(fabsf(ti[0].x - 24) < 1e-4f && ti[0].y == 40 && ti[0].h == 32, "...at the caret: x 24 (field x 20 + 4), y 40, 32 tall");
  check(tf_frame(300, 600, 0) == 0 && nti == 1, "a steady caret makes no further call");
  compose("\xe3\x84\x93", 1); /* ㄓ */
  tf_frame(300, 600, 0);
  tf_get(1, s);
  int shown_ok = strcmp(s, "\xe3\x84\x93") == 0;
  tf_get(0, s);
  check(shown_ok && s[0] == 0, "composition \xe3\x84\x93 is shown, the value is still empty");
  compose("\xe3\x84\x93\xe3\x84\xa8\xe3\x84\xa5", 3); /* ㄓㄨㄥ */
  tf_frame(300, 600, 0);
  tf_get(1, s);
  check(strcmp(s, "\xe3\x84\x93\xe3\x84\xa8\xe3\x84\xa5") == 0, "composition update \xe3\x84\x93\xe3\x84\xa8\xe3\x84\xa5 replaces it");
  commit("\xe4\xb8\xad"); /* 中 */
  tf_frame(300, 600, 0);
  tf_get(0, s);
  int text_ok = strcmp(s, "\xe4\xb8\xad") == 0;
  tf_get(1, s);
  check(text_ok && strcmp(s, "\xe4\xb8\xad") == 0, "commit \xe4\xb8\xad: the value is \xe4\xb8\xad and no composition is left");
  int rects_only = nti >= 2;
  for (int i = 1; i < nti; i++) rects_only &= ti[i].what == 'r';
  char lbl[160];
  snprintf(lbl, sizeof lbl, "the caret moved: the candidate window follows (%d os_text_input_rect calls, last x %.1f)", nti - 1,
           ti[nti - 1].x);
  check(rects_only && ti[nti - 1].x > 24, lbl);
  compose("w", 1);
  compose("wen", 2);
  tf_frame(300, 600, 0);
  tf_get(1, s);
  check(strcmp(s, "\xe4\xb8\xadwen") == 0, "pinyin composition wen after \xe4\xb8\xad (two events in one frame: the last wins)");
  float caret_mid = w2c_oip_p_tf_caret_x(&g_oip, field);
  compose("wen", 3);
  tf_frame(300, 600, 0);
  check(w2c_oip_p_tf_caret_x(&g_oip, field) > caret_mid, "the caret moves inside the composition with its cursor");
  commit("\xe6\x96\x87"); /* 文 */
  tf_frame(300, 600, 0);
  tf_get(0, s);
  check(strcmp(s, "\xe4\xb8\xad\xe6\x96\x87") == 0, "commit \xe6\x96\x87: the value is \xe4\xb8\xad\xe6\x96\x87");
  compose("x", 1);
  os_host_text_event(TEXT_CANCEL, 0, NULL, 0);
  tf_frame(300, 600, 0);
  tf_get(0, s);
  text_ok = strcmp(s, "\xe4\xb8\xad\xe6\x96\x87") == 0;
  tf_get(1, s);
  check(text_ok && strcmp(s, "\xe4\xb8\xad\xe6\x96\x87") == 0, "a cancelled composition leaves the value");
  commit("ab");
  tf_frame(300, 600, 0);
  tf_get(0, s);
  check(strcmp(s, "\xe4\xb8\xad\xe6\x96\x87" "ab") == 0, "plain typing arrives as a commit");
  int before = nti;
  tf_frame(500, 500, 1); /* a press outside: the screen drops focus at the end of this frame */
  int ends = 0;
  int r = tf_frame(300, 600, 0);
  for (int i = before; i < nti; i++) ends += ti[i].what == 'e';
  check(r == 1 && ti[nti - 1].what == 'e' && ends == 1 && w2c_oip_p_tf_active(&g_oip, field) == 0 && !text_active,
        "focus leaves the field: the next frame closes text input once (os_text_input_end)");
  check(text_events == 10, "the host counted 10 text events");

  printf("LUDENS_OS_INPUT {\"passed\":%d,\"failed\":%d,\"dir_lists\":%d,\"dialogs_opened\":%d,\"text_events\":%d,"
         "\"text_input_calls\":%d,\"refused\":%d,\"dropped\":%d}\n",
         passed, failed, dir_lists, dialogs_opened, text_events, nti, refused, dropped);
  printf("os_input: %d / %d checks\n", passed, passed + failed);
  return failed ? 1 : 0;
}
