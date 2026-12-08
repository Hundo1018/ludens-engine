/* Sets a variable, then at tick 5 writes 64 MiB past its own memory: the write traps, and the variable set in the same
   call must not stick. */
#include "mod_api.h"

LUDENS_EXPORT(on_tick) void on_tick(long long tick) {
    ludens_set_var(1, tick);
    if (tick == 5) {
        volatile int *far = (volatile int *)0x4000000;
        *far = 42;
    }
}
