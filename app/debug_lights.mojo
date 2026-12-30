"""The volumes the lights' shadow maps cover, as line segments (#314): the console's `debug lights`."""
from app.render_res import RenderResources
from game.debug_draw import LIGHT
from game.lines import LineDepth, LineList


def draw_lights(mut out: LineList, res: RenderResources) raises:
    """The sun's shadow volume (one box per cascade) and one box per tile of the shadow atlas: a spot or directional light has
    one, a point light six. They are the volumes of the frame drawn last: the renderer places them while it draws."""
    if res.shadow_on and len(res.sun_vps) >= 16 * res.sun_count:
        for i in range(res.sun_count):
            out.clip_box(res.sun_vp(i), LIGHT, 1.5, LineDepth.ghost)
    for k in range(res.tiles):
        out.clip_box(res.tile_vp(k), LIGHT, 1.5, LineDepth.ghost)
