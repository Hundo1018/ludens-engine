/* A mod for the demo game (docs/mods.md "On the page"): every second jump drops a crate, and the camera moves back a
   little each second. Variables: 1 ticks run, 2 jumps heard, 3 all impacts mixed into one number, 4 refused commands. */
#include "mod_api.h"

enum { JUMP = 1, IMPACT = 2 }; /* game/demo_mode.mojo MOD_EVENT_* */

static const char crate[] = "spawn crate", cheat[] = "god";
static char camera[] = "cam.distance 10";

LUDENS_EXPORT(on_load) void on_load(void) { ludens_set_var(3, 1469598103934665603LL); }

LUDENS_EXPORT(on_tick) void on_tick(long long tick) {
    ludens_set_var(1, ludens_get_var(1) + 1);
    for (int i = 0; i < ludens_event_count(); i++) {
        if (ludens_event_kind(i) == JUMP) {
            long long n = ludens_get_var(2) + 1;
            ludens_set_var(2, n);
            if (n % 2 == 0) ludens_command(crate, sizeof crate - 1);
        } else if (ludens_event_kind(i) == IMPACT) {
            ludens_set_var(3, (ludens_get_var(3) ^ ludens_event_value(i, 0)) * 1099511628211LL);
        }
    }
    if (tick % 60 == 59) {
        camera[14] = (char)('0' + tick / 60 % 10);
        ludens_command(camera, sizeof camera - 1);
    }
    if (tick == 90) ludens_command(cheat, sizeof cheat - 1); /* the demo does not offer it to mods */
}
