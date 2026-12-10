"""2D lights (#218): an ambient colour plus point and spot lights that shade the sprites and tiles of the draw layers
marked lit (`DrawLayers.set_lit`). The sprite pass (app/sprite_pass.mojo) does this per pixel on the GPU; `light_at`
is the same arithmetic on the CPU, the reference the lavapipe test compares the frame against.

At a world point p, for each light: d = |p - light|, falloff = clamp(1 - d / radius, 0, 1)^2, cone = smoothstep(
cos_outer, cos_inner, dot(direction, (p - light) / d)) for a spot (1 for a point light), and the light adds colour x
intensity x falloff x cone. The sum plus the ambient colour multiplies the texel and the sprite's tint; alpha is not
changed. Nothing is clamped before the frame's 8-bit store, so lights above 1 brighten.

Normal maps: on an atlas with a normal map page (`SpriteAtlas.normals`, `.latlas` v2), each light's term is also
multiplied by max(0, dot(n, normalize(light x - p x, light y - p y, height))), n the texel's normal turned with the
sprite (its angle, and mirrored on x / y when the sprite is flipped). `height` is how far above the page the light
is, in world units (default 1). Mesh parts take the normal as drawn in the atlas, not turned with their bones.
`light_at(..., nx, ny, nz)` is the CPU reference with a normal; without one the formula is the one above.

Shadows: `occluders` are line segments in world units (`add_segment`, `add_box`; a tilemap's walls via
game/tilemap.mojo `solid_rects`). A light with `shadows` set adds nothing at a point when the segment from the point to
the light crosses an occluder (hard shadows; a point inside a box is in its shadow, so keep walls on a layer that is
not lit, or do not add their boxes). At most `OCCLUDERS_MAX` segments reach the GPU; the rest are counted in
`occluders_dropped`. A light tests the segments only at pixels it reaches (inside its radius and cone), every segment
there, so the cost is (lights reaching the pixel) x segments.

Off means off: with `enabled` False, or on a layer that is not lit, the pass draws with the unlit pipelines, whose
shader is the one from before lights existed, so the frame is the same bytes (tests/sprites_native.mojo checks it).
At most `LIGHTS2D_MAX` lights reach the GPU per frame; the rest are counted in `dropped`.

GPU layout (vec4<f32> elements of the lights buffer): [0] ambient r, g, b, light count; then per light
(x, y, 1 / radius, intensity), (r, g, b, cos_outer), (direction x, direction y, cos_inner, height); from element
`SHADOW_BASE` (after room for LIGHTS2D_MAX lights): (segment count, 0, 0, 0), LIGHTS2D_MAX / 4 elements of shadow
flags (1 or 0, light i in element i / 4, component i % 4), then one (x0, y0, x1, y1) per segment. Directions and cosines are
computed here once, from ludens-core geometry/trig.mojo, so the shader does no trigonometry."""
from geometry.trig import cos as tcos, sin as tsin

comptime LIGHTS2D_MAX = 64
comptime LIGHT2D_FLOATS = 12  # three vec4 per light
comptime OCCLUDERS_MAX = 512
comptime SHADOW_BASE = 1 + 3 * LIGHTS2D_MAX  # vec4 element of the segment count
comptime LIGHTS2D_VEC4S = SHADOW_BASE + 1 + LIGHTS2D_MAX // 4 + OCCLUDERS_MAX  # the whole buffer


struct Light2D(Copyable, ImplicitlyCopyable, Movable):
    var x: Float64
    var y: Float64
    var radius: Float64  # world units where the light reaches 0
    var r: Float32
    var g: Float32
    var b: Float32
    var intensity: Float32
    var angle: Float64  # spot direction, radians counter-clockwise from +x
    var inner: Float64  # spot half-angles, radians: full light inside `inner`, none outside `outer`
    var outer: Float64  # >= pi: a point light
    var height: Float64  # above the page, world units; only normal-mapped atlases use it
    var shadows: Bool  # occluders block it
    var on: Bool

    def __init__(out self, x: Float64, y: Float64, radius: Float64, r: Float32 = 1.0, g: Float32 = 1.0, b: Float32 = 1.0,
                 intensity: Float32 = 1.0):
        """A point light."""
        self.x = x
        self.y = y
        self.radius = radius
        self.r = r
        self.g = g
        self.b = b
        self.intensity = intensity
        self.angle = 0.0
        self.inner = 4.0
        self.outer = 4.0
        self.height = 1.0
        self.shadows = False
        self.on = True

    def spot(mut self, angle: Float64, inner: Float64, outer: Float64):
        """Make it a spot pointing at `angle`, full inside `inner`, fading to nothing at `outer` (half-angles)."""
        self.angle = angle
        self.inner = min(inner, outer - 1e-4)  # inner == outer would divide by zero in the cone
        self.outer = outer


struct Lights2D(Copyable, Movable):
    var enabled: Bool
    var ambient_r: Float32
    var ambient_g: Float32
    var ambient_b: Float32
    var lights: List[Light2D]
    var dropped: Int  # lights past LIGHTS2D_MAX in the last pack
    var occluders: List[Float64]  # x0, y0, x1, y1 per segment, world units
    var occluders_dropped: Int  # segments past OCCLUDERS_MAX in the last pack

    def __init__(out self):
        self.enabled = False
        self.ambient_r = 1.0
        self.ambient_g = 1.0
        self.ambient_b = 1.0
        self.lights = List[Light2D]()
        self.dropped = 0
        self.occluders = List[Float64]()
        self.occluders_dropped = 0

    def add_segment(mut self, x0: Float64, y0: Float64, x1: Float64, y1: Float64):
        self.occluders.append(x0)
        self.occluders.append(y0)
        self.occluders.append(x1)
        self.occluders.append(y1)

    def add_box(mut self, x0: Float64, y0: Float64, x1: Float64, y1: Float64):
        """The four edges of an axis-aligned box (a wall tile, a crate)."""
        self.add_segment(x0, y0, x1, y0)
        self.add_segment(x1, y0, x1, y1)
        self.add_segment(x1, y1, x0, y1)
        self.add_segment(x0, y1, x0, y0)

    def segment_count(self) -> Int:
        return len(self.occluders) // 4

    def set_ambient(mut self, r: Float32, g: Float32, b: Float32):
        self.ambient_r = r
        self.ambient_g = g
        self.ambient_b = b

    def pack(mut self, mut out: List[Float32]):
        """The GPU layout (module docstring) into `out`, replacing its contents; at most LIGHTS2D_MAX lights that are on."""
        out.clear()
        out.append(self.ambient_r)
        out.append(self.ambient_g)
        out.append(self.ambient_b)
        out.append(0.0)
        var n = 0
        self.dropped = 0
        var flags = List[Float32](length=LIGHTS2D_MAX, fill=0.0)
        for i in range(len(self.lights)):
            ref l = self.lights[i]
            if not l.on or l.radius <= 0.0:
                continue
            if n == LIGHTS2D_MAX:
                self.dropped += 1
                continue
            var c = _cone(l)
            out.append(Float32(l.x))
            out.append(Float32(l.y))
            out.append(Float32(1.0 / l.radius))
            out.append(l.intensity)
            out.append(l.r)
            out.append(l.g)
            out.append(l.b)
            out.append(c[2])
            out.append(c[0])
            out.append(c[1])
            out.append(c[3])
            out.append(Float32(l.height))
            flags[n] = 1.0 if l.shadows else 0.0
            n += 1
        out[3] = Float32(n)
        while len(out) < SHADOW_BASE * 4:
            out.append(0.0)
        var ns = min(self.segment_count(), OCCLUDERS_MAX)
        self.occluders_dropped = self.segment_count() - ns
        out.append(Float32(ns))
        out.append(0.0)
        out.append(0.0)
        out.append(0.0)
        for f in flags:
            out.append(f)
        for i in range(ns * 4):
            out.append(Float32(self.occluders[i]))


def _cone(l: Light2D) -> Tuple[Float32, Float32, Float32, Float32]:
    """(direction x, direction y, cos outer, cos inner); a point light gets cos -2 / -1, which every direction passes."""
    if l.outer >= 3.14159265:
        return (Float32(1.0), Float32(0.0), Float32(-2.0), Float32(-1.0))
    var a = Float32(l.angle)
    return (tcos(a), tsin(a), tcos(Float32(l.outer)), tcos(Float32(l.inner)))


def _smoothstep(e0: Float32, e1: Float32, x: Float32) -> Float32:
    var t = (x - e0) / (e1 - e0)
    t = Float32(0.0) if t < 0.0 else (Float32(1.0) if t > 1.0 else t)
    return t * t * (3.0 - 2.0 * t)


def light_at(lights: Lights2D, x: Float64, y: Float64) -> Tuple[Float32, Float32, Float32]:
    """The light multiplier at a world point, as the sprite pass's lit shader computes it (Float32)."""
    return _light(lights, x, y, False, 0.0, 0.0, 1.0)


def light_at(lights: Lights2D, x: Float64, y: Float64, nx: Float32, ny: Float32, nz: Float32) -> Tuple[Float32, Float32, Float32]:
    """The same at a texel of a normal-mapped atlas whose world-space normal is (nx, ny, nz), unit length."""
    return _light(lights, x, y, True, nx, ny, nz)


def blocked(lights: Lights2D, px: Float32, py: Float32, lx: Float32, ly: Float32) -> Bool:
    """Whether the segment from (px, py) to the light at (lx, ly) crosses one of the first OCCLUDERS_MAX occluders, in
    Float32 as the shader computes it: t in (0, 1) along the ray, u in [0, 1] along the segment."""
    var d1x = lx - px
    var d1y = ly - py
    for k in range(min(lights.segment_count(), OCCLUDERS_MAX)):
        var ax = Float32(lights.occluders[4 * k])
        var ay = Float32(lights.occluders[4 * k + 1])
        var d2x = Float32(lights.occluders[4 * k + 2]) - ax
        var d2y = Float32(lights.occluders[4 * k + 3]) - ay
        var den = d1x * d2y - d1y * d2x
        if den == 0.0:
            continue
        var apx = ax - px
        var apy = ay - py
        var t = (apx * d2y - apy * d2x) / den
        var u = (apx * d1y - apy * d1x) / den
        if t > 0.0 and t < 1.0 and u >= 0.0 and u <= 1.0:
            return True
    return False


def _light(lights: Lights2D, x: Float64, y: Float64, normals: Bool, nx: Float32, ny: Float32, nz: Float32) -> Tuple[Float32, Float32, Float32]:
    var r = lights.ambient_r
    var g = lights.ambient_g
    var b = lights.ambient_b
    var n = 0
    for i in range(len(lights.lights)):
        ref l = lights.lights[i]
        if not l.on or l.radius <= 0.0:
            continue
        if n == LIGHTS2D_MAX:
            break
        n += 1
        var dx = Float32(x) - Float32(l.x)
        var dy = Float32(y) - Float32(l.y)
        var d = (dx * dx + dy * dy) ** 0.5
        var f = 1.0 - d * Float32(1.0 / l.radius)
        f = Float32(0.0) if f < 0.0 else (Float32(1.0) if f > 1.0 else f)
        f = f * f
        var c = _cone(l)
        var cone = Float32(1.0)
        if d > 0.0:
            cone = _smoothstep(c[2], c[3], (c[0] * dx + c[1] * dy) / d)
        if f * cone > 0.0 and l.shadows and lights.segment_count() > 0 and blocked(lights, Float32(x), Float32(y), Float32(l.x), Float32(l.y)):
            continue
        var k = l.intensity * f * cone
        if normals:
            var lz = Float32(l.height)
            var ll = (dx * dx + dy * dy + lz * lz) ** 0.5
            var nl = Float32(0.0)
            if ll > 0.0:
                nl = (-dx * nx - dy * ny + lz * nz) / ll
            k *= nl if nl > 0.0 else Float32(0.0)
        r += l.r * k
        g += l.g * k
        b += l.b * k
    return (r, g, b)
