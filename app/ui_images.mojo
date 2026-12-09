"""UI images from a sprite atlas (#210): the HUD's `ImageAtlas` (ui/image.mojo) is the atlas's frames, so an image id is
a frame index and `atlas.frame_index("icon_coin")` names it.

    var atlas = parse_latlas(bytes)                         # scripts/assets/pack_atlas.py
    hud.set_images(device, image_atlas_of(atlas), atlas.pixels)
    list.image(Rect(8, 8, 32, 32), atlas.frame_index("icon_coin"))

`ui/` imports only the standard library, so the conversion lives here, in the host."""
from game.sprite_atlas import SpriteAtlas
from ui.image import ImageAtlas


def image_atlas_of(atlas: SpriteAtlas, linear: Bool = False) -> ImageAtlas:
    """One image per frame, same index, same pixel rectangle. `linear` samples with filtering (smooth art scaled by
    non-integer factors); the default, nearest, keeps pixel art sharp."""
    var out = ImageAtlas(atlas.width, atlas.height, linear)
    for i in range(len(atlas.frames)):
        var f = atlas.frames[i]
        _ = out.add(Float32(f.x), Float32(f.y), Float32(f.w), Float32(f.h))
    return out^
