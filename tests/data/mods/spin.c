/* Calls the API without end: stopped by the fuel limit. */
#include "mod_api.h"
LUDENS_EXPORT(on_tick) void on_tick(long long tick) {
    for (;;) ludens_get_var(1);
}
