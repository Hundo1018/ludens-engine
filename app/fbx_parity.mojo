"""FBX import, native against wasm64 (ludens-engine #153, scripts/fbx_same.py): the .lmesh of a file, and the plain .glb of it
(`core gltf-expand`), which also holds the skins and the clips. Native: `fbx_parity <file>` prints both hashes."""
from std.sys import argv
from editor.importer_fbx import read_fbx
from editor.importer_gltf import write_glb
from editor.importers import BuiltinImporters


def _hash(data: List[UInt8]) -> UInt64:
    var h: UInt64 = 0xCBF29CE484222325
    for b in data:
        h = (h ^ UInt64(b)) * 0x100000001B3
    return h


def run(data: List[UInt8]) raises -> Tuple[UInt64, UInt64]:
    var mesh = BuiltinImporters.import_file("a.fbx", data, "")
    return (_hash(mesh), _hash(write_glb(read_fbx(data))))


@export
def fbx_parity_run(data: UInt64, size: UInt64, result: UInt64) abi("C") -> Int32:
    try:
        var bytes = List[UInt8](capacity=Int(size))
        bytes.extend(Span(unsafe_ptr=Pointer[UInt8, MutAnyOrigin](unsafe_from_address=Int(data)), length=Int(size)))
        var h = run(bytes)
        var out = Pointer[UInt64, MutAnyOrigin](unsafe_from_address=Int(result))
        out[] = h[0]
        out.unsafe_offset(1)[] = h[1]
        return 0
    except e:
        print("fbx_parity_run:", e)
        return -1


def main() raises:
    for i in range(1, len(argv())):
        with open(String(argv()[i]), "r") as f:
            var h = run(f.read_bytes())
            print(h[0], h[1])
