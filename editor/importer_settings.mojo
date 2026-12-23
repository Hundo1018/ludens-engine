"""Import settings (ludens-engine #12): the `key = value` text of an asset's `<source>.import` sidecar, shared by the
built-in importers (editor/importers.mojo, editor/importer_simcache.mojo). An importer reads the keys it knows and raises
on any other, naming the line, so a typo is not silently ignored."""


@fieldwise_init
struct Setting(Copyable, Movable):
    var key: String
    var value: String
    var line: Int


def parse_settings(text: String) raises -> List[Setting]:
    """`key = value` lines; `#` starts a comment, blank lines are ignored, a key appears once. An error names its line."""
    var out = List[Setting]()
    var lines = text.split("\n")
    for i in range(len(lines)):
        var raw = String(lines[i])
        var hash = raw.find("#").or_else(-1)
        var cut = String(raw[byte=:hash]) if hash >= 0 else raw
        var line = String(cut.strip())
        if line.byte_length() == 0:
            continue
        var eq = line.find("=").or_else(-1)
        if eq < 0:
            raise Error("settings line " + String(i + 1) + ": expected `key = value`, got `" + line + "`")
        var key = String(line[byte=:eq].strip())
        var value = String(line[byte = eq + 1 :].strip())
        for k in range(len(out)):
            if out[k].key == key:
                raise Error("settings line " + String(i + 1) + ": `" + key + "` again (first on line " + String(out[k].line) + ")")
        out.append(Setting(key, value, i + 1))
    return out^


def setting_number(st: Setting, lo: Float64, hi: Float64) raises -> Float64:
    var v: Float64
    try:
        v = Float64(st.value)
    except:
        raise Error("settings line " + String(st.line) + ": `" + st.key + "` must be a number, got `" + st.value + "`")
    if not (v >= lo and v <= hi):
        raise Error("settings line " + String(st.line) + ": `" + st.key + "` = " + st.value + " is outside " + String(lo) + " .. " + String(hi))
    return v


def no_settings(text: String, kind: String) raises:
    """Importers that take no settings: any key is an error that names its line."""
    var sts = parse_settings(text)
    if len(sts) > 0:
        raise Error("settings line " + String(sts[0].line) + ": " + kind + " takes no import settings (got `" + sts[0].key + "`)")
