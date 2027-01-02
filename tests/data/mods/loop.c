/* One way to never return per `on_tick` number: none of them calls the mod API. */
#include "mod_api.h"

static volatile int sink;
static char block[1 << 16];

__attribute__((noinline)) static int deep(int n) { return n <= 1 ? 1 : deep(n - 1) + deep(n - 2); }

LUDENS_EXPORT(on_tick) void on_tick(long long tick) {
    ludens_set_var(1, tick); /* dropped with the call */
    if (tick == 1) for (;;) { }
    if (tick > 100) for (;;) sink++; /* added to a game that runs already */
    if (tick == 2) for (;;) sink++;
    if (tick == 3) for (long long i = 1; i; i++) for (int j = 0; j < 10; j++) sink += (int)(i / (j + 1));
    if (tick == 4) sink = deep(60);
    if (tick == 5) for (int i = 0;; i++) __builtin_memset(block, i, sizeof block);
    if (tick == 6) for (int i = 0;; i++) __builtin_memcpy(block, block + 32768 + (i & 1), 32767);
}
