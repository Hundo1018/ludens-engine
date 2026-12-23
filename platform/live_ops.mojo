"""Remote config and A/B buckets (docs/live-ops.md, issue #149). Standard library only.

Remote config is a signed text file the host fetches at startup (`shell/web/live_host.mjs`), checks with an Ed25519
public key built into the game, and hands to the module only when the signature holds; a missing, unsigned or
tampered file, or no network, leaves the module on its built-in values. `scripts/live_ops.py sign` makes the
signature. The text:

    ludens-config 1
    version 7                       # must be higher than the last config this install applied
    experiment shop_layout 3        # an A/B test with 3 buckets
    weapons.sword.damage = 14       # a data-table cell (#119), in the table file's own syntax

`RemoteConfig.parse` checks the shape only; game/remote_config.mojo applies the cells to a `Tuner`, all or none.

`ab_bucket(install_id, experiment, buckets)` gives an install the same bucket for an experiment on every start and on
every machine: FNV-1a 64 of the 16-byte install id (platform/telemetry.mojo) followed by the experiment name, modulo
the bucket count. A game records it with `Telemetry.set_tag(experiment_key, bucket)` so every telemetry batch carries
it."""
from platform.save_store import FNV_BASIS, fnv1a64

comptime CONFIG_HEADER = "ludens-config 1"
comptime CONFIG_OK = 0
comptime CONFIG_NOT_SIGNED = 1  # the host found no valid signature: built-in values
comptime CONFIG_BAD = 2  # the text does not parse: built-in values
comptime CONFIG_OLD = 3  # version not above the last applied one: keep what is applied


@fieldwise_init
struct Experiment(Copyable, Movable):
    var name: String
    var buckets: Int


@fieldwise_init
struct Override(Copyable, Movable):
    var table: String
    var entry: String
    var field: String
    var value: String  # the text after `=`, in the table file's syntax
    var line: Int


struct RemoteConfig(Copyable, Movable):
    var version: Int
    var experiments: List[Experiment]
    var overrides: List[Override]
    var errors: List[String]

    def __init__(out self):
        self.version = 0
        self.experiments = List[Experiment]()
        self.overrides = List[Override]()
        self.errors = List[String]()

    @staticmethod
    def parse(text: String) -> RemoteConfig:
        """Read a config text; `errors` names each bad line (`config:LINE: ...`). A config with errors must not be used."""
        var c = RemoteConfig()
        var n = 0
        var saw_header = False
        var saw_version = False
        for raw in text.split("\n"):
            n += 1
            var whole = String(raw)
            var hash = whole.find("#").or_else(-1)
            var cut = String(whole[byte=0:hash]) if hash >= 0 else whole
            var line = String(cut.strip())
            if line.byte_length() == 0:
                continue
            if not saw_header:
                if line != CONFIG_HEADER:
                    c.errors.append("config:" + String(n) + ": the first line must be `" + CONFIG_HEADER + "`")
                    return c^
                saw_header = True
                continue
            var eq = line.find("=").or_else(-1)
            if eq >= 0:
                var key = String(String(line[byte=0:eq]).strip())
                var value = String(String(line[byte = eq + 1 :]).strip())
                var parts = key.split(".")
                if len(parts) != 3 or value.byte_length() == 0:
                    c.errors.append("config:" + String(n) + ": want `table.entry.field = value`, got `" + line + "`")
                    continue
                c.overrides.append(Override(String(parts[0]), String(parts[1]), String(parts[2]), value, n))
                continue
            var words = line.split(" ")
            var w = List[String]()
            for x in words:
                if String(x).byte_length() > 0:
                    w.append(String(x))
            try:
                if w[0] == "version" and len(w) == 2:
                    c.version = Int(w[1])
                    saw_version = c.version > 0
                    if not saw_version:
                        c.errors.append("config:" + String(n) + ": version must be 1 or more")
                    continue
                if w[0] == "experiment" and len(w) == 3:
                    var b = Int(w[2])
                    if b < 2 or b > 100:
                        c.errors.append("config:" + String(n) + ": an experiment has 2 to 100 buckets, got " + w[2])
                        continue
                    for e in c.experiments:
                        if e.name == w[1]:
                            c.errors.append("config:" + String(n) + ": experiment `" + w[1] + "` twice")
                    c.experiments.append(Experiment(w[1], b))
                    continue
            except:
                c.errors.append("config:" + String(n) + ": not a whole number in `" + line + "`")
                continue
            c.errors.append("config:" + String(n) + ": unknown line `" + line + "`")
        if not saw_header:
            c.errors.append("config: empty")
        elif not saw_version and len(c.errors) == 0:
            c.errors.append("config: no `version` line")
        return c^

    def ok(self) -> Bool:
        return len(self.errors) == 0

    def buckets_of(self, experiment: String) -> Int:
        """The bucket count of an experiment this config runs, 0 when it runs none of that name."""
        for e in self.experiments:
            if e.name == experiment:
                return e.buckets
        return 0


def ab_bucket(install_id: List[UInt8], experiment: String, buckets: Int) -> Int:
    """The install's bucket in 0 ..< buckets: FNV-1a 64 of the install id then the name's bytes, modulo buckets."""
    if buckets <= 1:
        return 0
    var data = install_id.copy()
    data.append(0)  # separator: id `ab` + name `c` differs from id `a` + name `bc`
    for b in experiment.as_bytes():
        data.append(b)
    return Int(fnv1a64(data, 0, len(data), FNV_BASIS) % UInt64(buckets))
