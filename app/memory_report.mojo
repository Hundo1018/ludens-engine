"""wasm linear memory and what the assets in it take (ludens-engine #219): the F3 overlay's memory rows and
`app_memory_report`'s JSON.

The shell reads the module's memory size once a frame (`memory.buffer.byteLength` / 65536) and passes it with
`app_memory_pages(app, pages, grows)`, `grows` being how many frames the size went up in (a frame with two `memory.grow`
calls counts once: the size is read between frames). The asset categories are counted where the data is kept:

- `font`: the `.lfont` bytes the HUD holds (`app_load_font`).
- `audio`: the mixer's clips, interleaved stereo f32 (a mono `.lsound` of n samples is 8 n bytes), and what is held of the streams' files.
- `mesh`: the packed meshes the shell loaded (`app_load_mesh`, #12), as the module keeps them: the `.lmesh` arrays (4 bytes
  per float, 8 per index, 1 per active-edge flag) and, per renderer that holds them, the draw arrays (positions, normals,
  uv, u32 indices).
- "texture_gpu": the textures on the GPU: the game renderer's (`CTR_TEXTURE_BYTES`: its texture array, shadow and
  environment maps, frame targets, and the sprite atlases a game loads with `GameMode.sprite_atlases`), the photo-mode
  renderer's while it exists, and the HUD's image page (`GameMode.hud_images`). Not in linear memory, listed beside it.

`other` is linear memory minus font, audio and mesh: the code's data, the heap and the game's own state."""

comptime WASM_PAGE = 65536


struct MemoryReport(Copyable, Movable):
    var pages: Int
    var peak_pages: Int
    var grows: Int
    var font_bytes: Int
    var audio_bytes: Int
    var mesh_bytes: Int
    var texture_gpu_bytes: Int

    def __init__(out self):
        self.pages = 0
        self.peak_pages = 0
        self.grows = 0
        self.font_bytes = 0
        self.audio_bytes = 0
        self.mesh_bytes = 0
        self.texture_gpu_bytes = 0

    def set_pages(mut self, pages: Int, grows: Int):
        self.pages = pages
        self.peak_pages = max(self.peak_pages, pages)
        self.grows = grows

    def linear_bytes(self) -> Int:
        return self.pages * WASM_PAGE

    def other_bytes(self) -> Int:
        return max(0, self.linear_bytes() - self.font_bytes - self.audio_bytes - self.mesh_bytes)

    def json(self) -> String:
        return (
            String('{"pages":') + String(self.pages) + ',"peak_pages":' + String(self.peak_pages) + ',"grows":'
            + String(self.grows) + ',"linear_bytes":' + String(self.linear_bytes()) + ',"font":' + String(self.font_bytes)
            + ',"audio":' + String(self.audio_bytes) + ',"mesh":' + String(self.mesh_bytes) + ',"texture_gpu":' + String(self.texture_gpu_bytes) + ',"other":'
            + String(self.other_bytes()) + "}"
        )

    def lines(self) -> List[String]:
        """Rows for the F3 overlay; none until the shell has reported the memory size."""
        var out = List[String]()
        if self.pages == 0:
            return out^
        out.append(
            "memory MiB      " + _mib(self.linear_bytes()) + "  peak " + _mib(self.peak_pages * WASM_PAGE) + "  grows "
            + String(self.grows)
        )
        out.append("  font " + _mib(self.font_bytes) + "  audio " + _mib(self.audio_bytes) + "  mesh " + _mib(self.mesh_bytes) + "  gpu tex " + _mib(self.texture_gpu_bytes))
        return out^


def _mib(n: Int) -> String:
    """MiB with one decimal: 1572864 -> "1.5"."""
    var tenths = (n * 10 + 524288) // 1048576
    return String(tenths // 10) + "." + String(tenths % 10)
