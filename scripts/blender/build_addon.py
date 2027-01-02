#!/usr/bin/env python3
"""Pack the Blender add-on (#153): scripts/blender/ludens_export plus the engine scripts it runs, as one .zip to install.

    pixi run -e wasm build-blender-addon [OUT.zip]        default build/ludens_export.zip

The same sources give the same bytes: fixed times, sorted names."""
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
ADDON = ROOT / "scripts/blender/ludens_export"
SHARED = ("convert_glb.py", "validate.py")


def build(out: Path) -> Path:
    files = {p.name: p.read_bytes() for p in ADDON.iterdir() if p.is_file()}
    for name in SHARED:
        files[name] = (ROOT / "scripts/assets" / name).read_bytes()
    files["LICENSE"] = (ROOT / "LICENSE").read_bytes()
    # inside the package the scripts are its modules, not files beside each other on the path
    alone, packed = b"import convert_glb  # noqa: E402\n", b"from . import convert_glb\n"
    if files["validate.py"].count(alone) != 1:
        raise SystemExit("build_addon: validate.py no longer has the import line this script rewrites")
    files["validate.py"] = files["validate.py"].replace(alone, packed)
    out.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
        for name in sorted(files):
            z.writestr(zipfile.ZipInfo(name, (1980, 1, 1, 0, 0, 0)), files[name], zipfile.ZIP_DEFLATED)
    return out


if __name__ == "__main__":
    print(build(Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / "build/ludens_export.zip"))
