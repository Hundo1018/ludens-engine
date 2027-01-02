/* asset_worker.h without a module (scripts/test_asset_worker.py builds it plain and with ThreadSanitizer): every request is
 * answered once with its own bytes, a slow disk does not hold up the asking thread, stopping in the middle is safe. */
#define _GNU_SOURCE
#include "asset_worker.h"
#include <stdio.h>
#include <time.h>
#include <unistd.h>

static int fails, checks, delay_us;
#define OK(c, ...) (checks++, (c) ? 0 : (fails++, printf("  [FAIL] "), printf(__VA_ARGS__), printf("\n")))

static double now_ms(void) {
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1e3 + t.tv_nsec / 1e6;
}

static int fake_read(void* ctx, const char* file, uint64_t size, uint64_t at, uint8_t* dst, uint64_t n) {
  (void)ctx;
  int k = atoi(file);
  if (k >= 100000) { /* a file for parts: byte i is i / 7 */
    for (uint64_t i = 0; i < n; i++) dst[i] = (uint8_t)((at + i) / 7);
    return at + n <= size ? ASSET_OK : ASSET_ERROR;
  }
  if (delay_us) usleep((useconds_t)delay_us);
  if (k % 97 == 13) return ASSET_NOT_FOUND;
  if (k % 97 == 14) return ASSET_ERROR;
  memset(dst, k & 255, n);
  return ASSET_OK;
}

static void fill(AssetWorker* w, int n) {
  w->read = fake_read;
  for (int i = n - 1; i >= 0; i--) { /* not in name order */
    char name[32], file[32];
    snprintf(name, sizeof name, "a%d.bin", i), snprintf(file, sizeof file, "%d", i);
    asset_add(w, name, file, (uint64_t)(i % 5000)); /* empty files too */
  }
}

int main(void) {
  enum { N = 4096 };
  static AssetWorker w;
  static int seen[N];
  OK(asset_request(&w, 1, "a1.bin", 6, 0, 0) == -1, "no pack: refused");
  OK(asset_take(&w) == NULL, "no pack: nothing to take");
  asset_stop(&w);
  fill(&w, N);
  const char* bad[] = {"", "a4096.bin", "../a1.bin", "/etc/passwd", "a1", "a1.bin/", "1"};
  for (size_t i = 0; i < sizeof bad / sizeof *bad; i++) OK(asset_request(&w, 9, bad[i], 6, 0, 0) == -1, "refused: \"%s\"", bad[i]);
  int got = 0, sent = 0;
  double t0 = now_ms();
  while (got < N) {
    for (int k = 0; k < 50 && sent < N; k++, sent++) {
      char name[32];
      snprintf(name, sizeof name, "a%d.bin", sent);
      OK(asset_request(&w, (uint32_t)sent, name, 6, 0, 0) == 0, "%s queued", name);
    }
    for (AssetJob* j; (j = asset_take(&w));) {
      int k = (int)j->id, want = k % 97 == 13 ? ASSET_NOT_FOUND : k % 97 == 14 ? ASSET_ERROR : ASSET_OK;
      OK(j->status == want, "%d: status %d", k, j->status);
      OK(j->n == (want ? 0 : (uint64_t)(k % 5000)), "%d: %llu bytes", k, (unsigned long long)j->n);
      int same = 1;
      for (uint64_t i = 0; i < j->n; i++) same &= j->bytes[6 + i] == (k & 255);
      OK(same, "%d: its own bytes", k);
      seen[k]++, got++;
      free(j->bytes), free(j);
    }
    if (now_ms() - t0 > 30000) break;
  }
  for (int i = 0; i < N; i++) OK(seen[i] == 1, "%d answered %d times", i, seen[i]);
  /* a slow disk: asking and taking stay short, whatever the files take */
  asset_stop(&w);
  w.read = fake_read; /* the largest file that is brought, and one byte more */
  asset_add(&w, "most.bin", "1", ASSET_MAX), asset_add(&w, "over.bin", "1", ASSET_MAX + 1ull), asset_add(&w, "huge.bin", "1", 1ull << 62);
  const char* sizes[] = {"most.bin", "over.bin", "huge.bin"};
  for (int i = 0; i < 3; i++) asset_request(&w, (uint32_t)i, sizes[i], 6, 0, 0);
  for (got = 0; got < 3 && now_ms() - t0 < 40000;) {
    AssetJob* j = asset_take(&w);
    if (!j) {
      usleep(1000);
      continue;
    }
    OK(j->id == 0 ? j->status == ASSET_OK && j->n == ASSET_MAX : j->status == ASSET_ERROR && !j->bytes && j->n == 0, "%s: status %d", sizes[j->id], j->status);
    got++, free(j->bytes), free(j);
  }
  OK(got == 3, "%d of 3 sizes answered", got);
  asset_stop(&w);
  fill(&w, N);
  /* parts of a large file (music, #142): each its own bytes, wherever they are; nothing past the end */
  asset_stop(&w);
  enum { LONG = 10000019, PART = 65536 };
  w.read = fake_read;
  asset_add(&w, "long.mp3", "100000", LONG), asset_add(&w, "huge.mp3", "100001", 1ull << 40);
  OK(asset_request(&w, 1, "long.mp3", 6, LONG, 1) == -1 && asset_request(&w, 1, "long.mp3", 6, LONG - 9, 10) == -1, "past the end: refused");
  OK(asset_request(&w, 1, "long.mp3", 6, ~0ull, 2) == -1 && asset_request(&w, 1, "long.mp3", 6, 2, ~0ull) == -1, "a sum that overflows: refused");
  OK(asset_request(&w, 1, "long.mp3", 6, 5, 0) == -1, "a whole file from byte 5: refused");
  int parts = 0;
  for (uint64_t at = 0; at < LONG; at += PART, parts++)
    OK(asset_request(&w, (uint32_t)parts, "long.mp3", 6, at, LONG - at < PART ? LONG - at : PART) == 0, "part %d queued", parts);
  OK(asset_request(&w, (uint32_t)parts, "huge.mp3", 6, (1ull << 40) - 10, 10) == 0, "the end of a file of 1 TiB");
  for (got = 0, t0 = now_ms(); got <= parts && now_ms() - t0 < 20000;) {
    AssetJob* j = asset_take(&w);
    if (!j) {
      usleep(200);
      continue;
    }
    uint64_t at = j->id == (uint32_t)parts ? (1ull << 40) - 10 : (uint64_t)j->id * PART;
    int same = j->status == ASSET_OK && j->n == (j->id == (uint32_t)parts ? 10 : LONG - at < PART ? LONG - at : PART);
    for (uint64_t i = 0; same && i < j->n; i++) same = j->bytes[6 + i] == (uint8_t)((at + i) / 7);
    OK(same, "part %u: its own bytes", j->id);
    got++, free(j->bytes), free(j);
  }
  OK(got == parts + 1, "%d of %d parts answered", got, parts + 1);
  /* a part goes before the whole files that wait */
  asset_stop(&w);
  fill(&w, 64);
  asset_add(&w, "long.mp3", "100000", LONG);
  delay_us = 5000;
  for (int i = 0; i < 64; i++) asset_request(&w, (uint32_t)i, "a5.bin", 6, 0, 0);
  asset_request(&w, 999, "long.mp3", 6, 0, 10);
  int before = 0;
  for (int found = 0; !found;) {
    AssetJob* j = asset_take(&w);
    if (!j) {
      usleep(200);
      continue;
    }
    if (j->id == 999) found = 1;
    else before++;
    free(j->bytes), free(j);
  }
  OK(before <= 2 * ASSET_WORKERS, "%d whole files were read before a part", before);
  asset_stop(&w);
  fill(&w, N);
  delay_us = 20000;
  double worst = 0;
  for (int i = 0; i < 40; i++) {
    double a = now_ms();
    asset_request(&w, (uint32_t)i, "a100.bin", 6, 0, 0);
    AssetJob* j = asset_take(&w);
    double ms = now_ms() - a;
    worst = ms > worst ? ms : worst;
    if (j) free(j->bytes), free(j);
    usleep(1000);
  }
  OK(worst < 15, "asking and taking took %.2f ms while every read took 20 ms", worst);
  double a = now_ms();
  asset_stop(&w); /* with reads under way and requests waiting */
  double stop_ms = now_ms() - a;
  OK(stop_ms < 200, "stopping took %.1f ms", stop_ms);
  for (int r = 0; r < 50; r++) { /* start, ask, stop at once */
    delay_us = r % 3 * 100;
    fill(&w, 8);
    for (int i = 0; i < 8; i++) asset_request(&w, (uint32_t)i, "a3.bin", 0, 0, 0);
    if (r % 2) usleep(200);
    asset_stop(&w);
  }
  printf("asset_worker: %d / %d checks; worst ask + take %.3f ms with 20 ms reads; stop %.1f ms\n", checks - fails, checks, worst, stop_ms);
  return fails != 0;
}
