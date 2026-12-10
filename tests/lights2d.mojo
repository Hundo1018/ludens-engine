"""2D lights on the CPU (#218, game/lights2d.mojo): falloff, spot cone, ambient, the GPU packing, the 64-light cap, normal-map shading, shadows from occluder segments.
The lavapipe frame against these numbers is tests/lights2d_native.mojo."""
from game.lights2d import LIGHTS2D_MAX, Light2D, Lights2D, OCCLUDERS_MAX, SHADOW_BASE, blocked, light_at


struct Check:
    var passed: Int
    var failed: Int

    def __init__(out self):
        self.passed = 0
        self.failed = 0

    def ok(mut self, cond: Bool, label: String):
        if cond:
            self.passed += 1
            print("  [PASS]", label)
        else:
            self.failed += 1
            print("  [FAIL]", label)


def sl_only() -> Lights2D:
    var l = Lights2D()
    l.set_ambient(0.0, 0.0, 0.0)
    l.lights.append(Light2D(3.0, 0.0, 100.0))
    return l^


def near(a: Float32, b: Float64, tol: Float64 = 1e-6) -> Bool:
    return abs(Float64(a) - b) <= tol


def main() raises:
    var ck = Check()
    print("lights2d")
    var l = Lights2D()
    l.set_ambient(0.1, 0.2, 0.3)
    var at = light_at(l, 5.0, 5.0)
    ck.ok(near(at[0], 0.1) and near(at[1], 0.2) and near(at[2], 0.3), "no lights: the ambient colour")
    l.lights.append(Light2D(0.0, 0.0, 4.0, 1.0, 0.5, 0.25, 2.0))
    var c = light_at(l, 0.0, 0.0)
    ck.ok(near(c[0], 2.1) and near(c[1], 1.2) and near(c[2], 0.8), "at the light: ambient + colour x intensity (2.1, 1.2, 0.8)")
    var h = light_at(l, 2.0, 0.0)
    ck.ok(near(h[0], 0.1 + 2.0 * 0.25), "half the radius: falloff (1 - 1/2)^2 = 1/4")
    var e = light_at(l, 0.0, 4.5)
    ck.ok(near(e[0], 0.1), "past the radius: ambient only")
    var sp = Lights2D()
    sp.set_ambient(0.0, 0.0, 0.0)
    var s = Light2D(0.0, 0.0, 100.0)
    s.spot(0.0, 0.2, 0.5)
    sp.lights.append(s)
    var inside = light_at(sp, 10.0, 0.0)
    var edge = light_at(sp, 10.0, 10.0)  # 45 degrees, outside 0.5 rad (28.6 degrees)
    var mid = light_at(sp, 10.0, 3.5)  # atan(0.35) = 0.337 rad: between inner and outer
    print("    spot: on axis", inside[0], " at 0.337 rad", mid[0], " at 45 degrees", edge[0])
    ck.ok(near(inside[0], 0.81) and near(edge[0], 0.0) and mid[0] > 0.0 and mid[0] < inside[0], "spot: full on its axis, none outside the outer angle, partial between")
    var back = light_at(sp, -10.0, 0.0)
    ck.ok(near(back[0], 0.0), "spot: nothing behind it")
    var packed = List[Float32]()
    l.pack(packed)
    ck.ok(len(packed) == SHADOW_BASE * 4 + 4 + LIGHTS2D_MAX and packed[3] == 1.0 and packed[6] == Float32(0.25) and packed[11] == Float32(-2.0), "pack: header + 12 floats; 1/radius; a point light's cos outer -2")
    var many = Lights2D()
    for i in range(70):
        many.lights.append(Light2D(Float64(i), 0.0, 1.0))
    var off = Light2D(0.0, 0.0, 1.0)
    off.on = False
    many.lights.append(off)
    var mp = List[Float32]()
    many.pack(mp)
    ck.ok(mp[3] == Float32(LIGHTS2D_MAX) and many.dropped == 6 and len(mp) == SHADOW_BASE * 4 + 4 + LIGHTS2D_MAX, "70 lights on, 1 off: 64 packed, 6 dropped, the off one not counted")
    ck.ok(packed[15] == Float32(1.0), "pack: the light's height (default 1) in the last float of its third vec4")
    # normals: a light 3 units to the right at height 1, on a flat normal and on one turned towards it
    var nl = Lights2D()
    nl.set_ambient(0.0, 0.0, 0.0)
    nl.lights.append(Light2D(3.0, 0.0, 100.0))
    var flat = light_at(nl, 0.0, 0.0, 0.0, 0.0, 1.0)
    var plain = light_at(nl, 0.0, 0.0)
    var toward = light_at(nl, 0.0, 0.0, 0.6, 0.0, 0.8)
    var away = light_at(nl, 0.0, 0.0, -0.6, 0.0, 0.8)
    var lam_flat = Float32(1.0) / Float32(10.0) ** 0.5
    var lam_toward = (Float32(0.6) * 3.0 + Float32(0.8)) / Float32(10.0) ** 0.5
    ck.ok(near(flat[0], Float64(plain[0] * lam_flat), 1e-5) and near(toward[0], Float64(plain[0] * lam_toward), 1e-5), "normal map: the term times n . l (flat 0.316, turned towards the light 0.822)")
    ck.ok(near(away[0], 0.0), "normal map: a normal facing away from the light gets none of it (n . l clamped at 0)")
    # shadows: a wall from (1, -1) to (1, 1) between the point at the origin and a light at (3, 0)
    var sh = Lights2D()
    sh.set_ambient(0.0, 0.0, 0.0)
    var sl = Light2D(3.0, 0.0, 100.0)
    sl.shadows = True
    sh.lights.append(sl)
    sh.lights.append(Light2D(3.0, 0.0, 100.0))  # the same light without shadows
    sh.add_segment(1.0, -1.0, 1.0, 1.0)
    var behind = light_at(sh, 0.0, 0.0)
    var beside = light_at(sh, 0.0, 3.0)
    var one = light_at(sl_only(), 0.0, 0.0)
    ck.ok(near(behind[0], Float64(one[0]), 1e-6) and near(beside[0], 2.0 * Float64(light_at(sl_only(), 0.0, 3.0)[0]), 1e-6), "shadows: behind the wall only the light without shadows reaches; beside it both")
    ck.ok(blocked(sh, 0.0, 0.0, 3.0, 0.0) and not blocked(sh, 2.0, 0.0, 3.0, 0.0) and not blocked(sh, 0.0, 1.5, 3.0, 1.5), "blocked: through the wall yes; between wall and light, and past its end, no")
    var bx = Lights2D()
    bx.add_box(0.0, 0.0, 1.0, 1.0)
    var sp2 = List[Float32]()
    sl.shadows = True
    bx.lights.append(sl)
    bx.pack(sp2)
    var sb = SHADOW_BASE * 4
    ck.ok(bx.segment_count() == 4 and sp2[sb] == 4.0 and sp2[sb + 4] == 1.0 and sp2[sb + 5] == 0.0 and sp2[sb + 4 + LIGHTS2D_MAX + 2] == 1.0 and len(sp2) == sb + 4 + LIGHTS2D_MAX + 16, "pack: segment count, the light's shadow flag, the box's 4 segments")
    var lots = Lights2D()
    for i in range(OCCLUDERS_MAX + 3):
        lots.add_segment(Float64(i), 0.0, Float64(i), 1.0)
    var lp = List[Float32]()
    lots.pack(lp)
    ck.ok(lots.occluders_dropped == 3 and lp[SHADOW_BASE * 4] == Float32(OCCLUDERS_MAX), "515 segments: 512 packed, 3 counted as dropped")
    print("lights2d:", ck.passed, "passed,", ck.failed, "failed")
    if ck.failed:
        raise Error("lights2d failed")
