"""`editor.draft.merge_scenes` on three files, for `scripts/check_draft_merge.py` (it compares with `ludens merge`).

    draft_merge_cli BASE OURS THEIRS    prints `conflicts N` then, with N = 0, the merged rows `path = value`."""
from std.sys import argv

from editor.draft import merge_scenes, resolve


def _read(path: String) raises -> String:
    with open(path, "r") as f:
        return f.read()


def main() raises:
    var a = argv()
    if len(a) != 4:
        raise Error("usage: draft_merge_cli BASE OURS THEIRS")
    var m = merge_scenes(_read(String(a[1])), _read(String(a[2])), _read(String(a[3])))
    print("conflicts", len(m.conflicts))
    if len(m.conflicts) == 0:
        var none = List[Bool]()
        print(resolve(m, none), end="")
