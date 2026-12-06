/* wasm2c host for build/bench.wasm (app/bench.mojo, the B3 bench): the same scenes scripts/bench.py runs under node
 * and as a native Mojo build, here as the .wasm compiled ahead of time (scripts/w2c_host.py --bench).
 *
 *     build/w2c/bench/app_native   ->  one JSON line {"1000": [physics_ns, gather_ns, hash], "10000": [...]}
 */
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include "app.h"

struct w2c_env {
  int unused;
};

static w2c_app g_app;

u64 w2c_env_host_now_ns(struct w2c_env* env) {
  (void)env;
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (u64)ts.tv_sec * 1000000000ull + (u64)ts.tv_nsec;
}

void w2c_env_host_write(struct w2c_env* env, u32 fd, u64 ptr, u64 n) {
  (void)env;
  wasm_rt_memory_t* m = w2c_app_memory(&g_app);
  if (ptr <= m->size && n <= m->size - ptr) {
    ssize_t r = write(fd == 2 ? 2 : 1, m->data + ptr, (size_t)n);
    (void)r;
  }
}

int main(void) {
  static const int sizes[][2] = {{1000, 30}, {10000, 10}}; /* bodies, frames: scripts/bench.py SIZES */
  wasm_rt_init();
  static struct w2c_env env;
  wasm2c_app_instantiate(&g_app, &env);
  u64 p = w2c_app_mw_alloc(&g_app, 24, 16);
  printf("{");
  for (int i = 0; i < 2; i++) {
    if (w2c_app_bench_run(&g_app, (u32)sizes[i][0], (u32)sizes[i][1], p) != 0) {
      fprintf(stderr, "bench_run failed\n");
      return 1;
    }
    u64 v[3];
    memcpy(v, w2c_app_memory(&g_app)->data + p, sizeof v);
    printf("%s\"%d\": [%llu, %llu, \"%llu\"]", i ? ", " : "", sizes[i][0], (unsigned long long)v[0],
           (unsigned long long)v[1], (unsigned long long)v[2]);
  }
  printf("}\n");
  wasm2c_app_free(&g_app);
  wasm_rt_free();
  return 0;
}
