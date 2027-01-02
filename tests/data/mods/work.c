/* Ordinary work, with the kinds of code a compiler makes of it: a jump table, calls through a table, recursion, SIMD, moved blocks,
   divisions and square roots. Variable 1 is a number made from all of it. */
#include <wasm_simd128.h>

#include "mod_api.h"

static unsigned grid[64 * 64], copy[64 * 64];
static float pos[256];

static int add(int a, int b) { return a + b; }
static int mix(int a, int b) { return (a * 31) ^ b; }
static int part(int a, int b) { return b ? a / (b | 1) : a; }
static int (*volatile const ops[3])(int, int) = {add, mix, part};

static int walk(int n) { return n < 2 ? n : walk(n - 1) + walk(n - 2); }

LUDENS_EXPORT(on_tick) void on_tick(long long tick) {
    unsigned h = (unsigned)tick + 1;
    for (int i = 0; i < 64 * 64; i++) {
        h = h * 1664525u + 1013904223u;
        switch (h >> 29) {
            case 0: grid[i] = h; break;
            case 1: grid[i] = h >> 3; break;
            case 2: grid[i] = ~h; break;
            case 3: grid[i] = h % 977; break;
            case 4: grid[i] = (unsigned)ops[h % 3]((int)h, i); break;
            case 5: continue;
            case 6: grid[i] = (unsigned)__builtin_popcount(h); break;
            default: grid[i] = (unsigned)i; break;
        }
    }
    __builtin_memmove(copy + 1, grid, sizeof grid - 4);
    __builtin_memset(copy + 100, (int)tick, 1000);
    for (int i = 0; i < 256; i += 4) {
        v128_t p = wasm_f32x4_convert_u32x4(wasm_v128_load(copy + i));
        wasm_v128_store(pos + i, wasm_f32x4_sqrt(wasm_f32x4_div(p, wasm_f32x4_splat(3.0f))));
    }
    for (int i = 0; i < 64 * 64; i++) h = (h ^ copy[i]) * 16777619u;
    for (int i = 0; i < 256; i++) h = (h ^ (unsigned)(int)pos[i]) * 16777619u;
    ludens_set_var(1, (long long)h * (walk(15) + 1));
}
