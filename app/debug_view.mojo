"""Visual-test modes for SceneRenderer (ludens-engine#80): a capture can count what the renderer knows and a picture cannot
tell apart.

  DebugView.flat  every colour-only item (material 0) is drawn magenta: the share of magenta pixels is the share of the frame
              drawn without a texture.
  DebugView.sky   the sky (material 3) is drawn as a colour-only magenta item, and the renderer turns fog and the linear
              workflow off for the frame: a sky pixel is then told from far ground that fog has faded to the horizon
              colour.

`debug_recolor` changes the items only; SceneRenderer.draw calls it after the frame's items are pushed and, for
DebugView.sky, overrides the atmosphere's fog and linear flags.
"""
from geometry.vec import Real, Vec3
from game.draw_item import DrawItem, MAT_COLOR, MAT_SKY


enum DebugView(Equatable, ImplicitlyCopyable, Writable):
    """What a visual test draws marked."""

    case none
    case flat
    case sky

comptime MARK = Vec3(Real(1.0), Real(0.0), Real(1.0), Real(0.0))


def debug_recolor(mut items: List[DrawItem], view: DebugView):
    if view == .flat:
        for i in range(len(items)):
            if items[i].material == MAT_COLOR:
                items[i].color = MARK
    elif view == .sky:
        for i in range(len(items)):
            if items[i].material == MAT_SKY:
                items[i].color = MARK
                items[i].material = MAT_COLOR
