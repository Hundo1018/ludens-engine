/* Counts ticks in variable 1, sums the first value of every kind-3 event into variable 2, and every 60 ticks asks the
   game for one coin. */
#include "mod_api.h"

static const char give[] = "give coins 1";

LUDENS_EXPORT(on_load) void on_load(void) { ludens_set_var(3, 1); }

LUDENS_EXPORT(on_tick) void on_tick(long long tick) {
    ludens_set_var(1, ludens_get_var(1) + 1);
    long long sum = ludens_get_var(2);
    for (int i = 0; i < ludens_event_count(); i++)
        if (ludens_event_kind(i) == 3) sum += ludens_event_value(i, 0);
    ludens_set_var(2, sum);
    if (tick % 60 == 59) ludens_command(give, sizeof give - 1);
}
