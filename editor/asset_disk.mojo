"""Sources from disk for the asset commands (ludens-engine #12, editor step 6a), natively only: `ludens-core script`,
`cmd` and a session call `load_source` before an `asset_import` line runs. It reads `<root><path>` (the scene's
directory), checks that the bytes have the SHA-256 the line names, keeps them in the editor's shelf, and keeps the
`<path>.import` sidecar as the source's settings, as `ludens import` does. The editor module (the page) does not import
this module, so it links no file system; there the bytes come from the file picker."""
from editor.assets import sha256
from editor.shelf import check_asset_path
from editor.state import Editor


def load_source(mut ed: Editor, argv: List[String]) raises:
    """For `asset_import <path> <sha256>` (argv as the command gets it, name first): read and check the source. Any other
    line is left alone; a malformed one is left for the command to refuse."""
    if len(argv) != 3 or argv[0] != "asset_import" or ed.shelf.root.byte_length() == 0:
        return
    var path = argv[1]
    check_asset_path(path, "asset_import")  # never read outside the project
    var data = List[UInt8]()
    try:
        with open(ed.shelf.root + path, "r") as f:
            data = f.read_bytes()
    except e:
        raise Error("asset_import: cannot read `" + ed.shelf.root + path + "`: " + String(e))
    var got = sha256(data)
    if got != argv[2]:
        raise Error("asset_import: `" + ed.shelf.root + path + "` has SHA-256 " + got + ", the line says " + argv[2])
    _ = ed.shelf.put_blob(data^)
    try:
        with open(ed.shelf.root + path + ".import", "r") as f:
            ed.shelf.set_sidecar(path, f.read())
    except:
        ed.shelf.set_sidecar(path, String())
