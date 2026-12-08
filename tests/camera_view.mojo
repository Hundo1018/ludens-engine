"""The camera view (game/camera_view.mojo): what lands where on screen.
Native only: `pixi run -e wasm test-game`."""
from game.camera_view import View
from geometry.quat import Quat
from geometry.vec import Real, Vec3, cross, dot, length
from procedural.camera_math import CameraPose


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


def main() raises:
    var c = Check()
    # at the origin, identity rotation: looks along -z, +x is right, +y is up; 90 degree vertical field of view
    var cam = CameraPose(Vec3(0.0, 0.0, 0.0, 0.0), Quat(0.0, 0.0, 0.0, 1.0), 1.5707963, 2.0, 0.1, 100.0)
    var v = View(cam, 2.0)
    var ahead = v.project(Vec3(0.0, 0.0, -10.0, 0.0))
    c.ok(abs(ahead.x) < 1e-4 and abs(ahead.y) < 1e-4 and ahead.w > 9.9 and ahead.on_screen(), "a point straight ahead lands in the centre")
    var right = v.project(Vec3(5.0, 0.0, -10.0, 0.0))
    c.ok(right.x / right.w > 0.24 and right.x / right.w < 0.26, "5 m right at 10 m with aspect 2 and a 90 degree field: x = 0.25 (" + String(right.x / right.w) + ")")
    var up = v.project(Vec3(0.0, 5.0, -10.0, 0.0))
    c.ok(up.y / up.w > 0.49 and up.y / up.w < 0.51, "5 m up at 10 m: y = 0.5 (" + String(up.y / up.w) + ")")
    c.ok(not v.project(Vec3(0.0, 0.0, 10.0, 0.0)).on_screen(), "a point behind the camera is not on screen")
    c.ok(not v.project(Vec3(0.0, 0.0, -200.0, 0.0)).on_screen(), "a point beyond the far plane is not on screen")
    c.ok(not v.project(Vec3(50.0, 0.0, -10.0, 0.0)).on_screen(), "a point far to the side is not on screen")
    var nearp = v.project(Vec3(0.0, 0.0, -0.1, 0.0))
    var farp = v.project(Vec3(0.0, 0.0, -100.0, 0.0))
    c.ok(abs(nearp.z) < 1e-4 and abs(farp.z - farp.w) < 1e-3, "the near plane maps to z = 0 and the far plane to z = w")

    # unproject: the ray through the pixel a point lands on passes through the point (perspective and orthographic, turned camera)
    var turned = CameraPose(Vec3(3.0, 4.0, 5.0, 0.0), Quat(0.1, 0.3, -0.05, 0.95).normalized(), 1.0, 16.0 / 9.0, 0.1, 100.0)
    var worst_p = Real(0)
    var worst_o = Real(0)
    var pts = List[Vec3]()
    pts.append(Vec3(2.0, 3.0, -4.0, 0.0))
    pts.append(Vec3(-1.0, 6.0, -8.0, 0.0))
    pts.append(Vec3(4.5, 2.0, 0.0, 0.0))
    pts.append(Vec3(0.0, 0.0, -20.0, 0.0))
    var vp = View(turned, Real(16.0 / 9.0))
    var vo = View.orthographic(turned, 6.0, Real(16.0 / 9.0))
    var seen = 0
    for p in pts:
        var sp = vp.screen(p, 1280.0, 720.0)
        if sp[2]:
            seen += 1
            var r = vp.unproject(sp[0], sp[1], 1280.0, 720.0)
            worst_p = max(worst_p, length(cross(p - r.origin, r.dir)))  # distance of p from the ray's line
        var so = vo.screen(p, 1280.0, 720.0)
        var ro = vo.unproject(so[0], so[1], 1280.0, 720.0)
        worst_o = max(worst_o, length(cross(p - ro.origin, ro.dir)))
    c.ok(seen >= 2, "at least two of the points are on screen in the perspective view (" + String(seen) + ")")
    c.ok(worst_p < 1e-4, "perspective: unproject(screen(p)) passes through p (largest distance " + String(worst_p) + " m)")
    c.ok(worst_o < 1e-4, "orthographic: unproject(screen(p)) passes through p (largest distance " + String(worst_o) + " m)")
    var centre = v.unproject(Real(640), Real(360), Real(1280), Real(720))
    c.ok(abs(centre.dir[2] + 1.0) < 1e-6 and abs(centre.dir[0]) < 1e-6, "the centre pixel looks straight ahead")
    var corner = v.unproject(Real(1280), Real(0), Real(1280), Real(720))
    c.ok(corner.dir[0] > 0 and corner.dir[1] > 0, "the top-right pixel looks right and up")
    var down = CameraPose(Vec3(0.0, 10.0, 0.0, 0.0), Quat(-0.7071068, 0.0, 0.0, 0.7071068), 1.0, 1.0, 0.1, 100.0)
    var vd = View(down, 1.0)
    var g = vd.unproject(Real(100), Real(100), Real(200), Real(200))
    var t = g.hit_plane(Vec3(0.0, 0.0, 0.0, 0.0), Vec3(0.0, 1.0, 0.0, 0.0))
    c.ok(abs(t - 10.0) < 1e-3 and abs(g.at(t)[1]) < 1e-4, "a camera 10 m up looking down: the centre ray meets the ground at t = 10 (" + String(t) + ")")

    print("camera_view:", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("camera_view: " + String(c.failed) + " checks failed")
