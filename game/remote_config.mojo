"""Remote config cells into a data table (docs/live-ops.md, issue #149): all of a config's cells for one table, or none.

`platform/live_ops.mojo` reads the signed text; this module queues its `table.entry.field = value` cells on the game's
`Tuner` (game/tuning.mojo), so they are checked against the schema exactly as a live edit is and take effect at the
next tick boundary. If any cell for the table is wrong (no such entry or field, a value out of range), none is queued
and the game stays on its built-in values."""
from game.tuning import Tuner
from platform.live_ops import RemoteConfig


def apply_config(mut tuner: Tuner, cfg: RemoteConfig) raises -> List[String]:
    """Queue every cell of `cfg` that names `tuner`'s table. Returns the errors; when there is one, nothing is queued
    (the queue is as it was). Cells for other tables are left for their own tuner. A config with parse errors queues
    nothing and returns those errors."""
    if not cfg.ok():
        return cfg.errors.copy()
    var before = len(tuner.queue)
    var errors = List[String]()
    var name = tuner.table.schema.table
    for o in cfg.overrides:
        if o.table != name:
            continue
        try:
            tuner.set(o.entry, o.field, o.value)
        except e:
            errors.append("config:" + String(o.line) + ": " + String(e))
    if len(errors) > 0:
        while len(tuner.queue) > before:
            _ = tuner.queue.pop()
    return errors^
