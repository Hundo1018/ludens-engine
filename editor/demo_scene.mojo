"""The scene `ludens new` writes and the editor GUI opens with: a floor and a stack of boxes and spheres over it."""
from editor.state import Editor, MaterialDef
from game.draw_item import MAT_COLOR, MAT_PBR, MAT_TRIPLANAR, MAT_UV
from embed.world import EmbedWorld
from geometry.vec import Real, Vec3

comptime DEMO_DT = 1.0 / 60.0


def demo() raises -> Editor:
    """A floor and a stack of boxes and spheres over it: enough to run, edit and compare."""
    var w = EmbedWorld(DEMO_DT, Vec3(0.0, -9.81, 0.0, 0.0))
    w.set_solver(8, 4)
    _ = w.add_box(Vec3(0.0, -1.0, 0.0, 0.0), Vec3(20.0, 1.0, 20.0, 0.0), 0.0, True)
    for i in range(4):
        _ = w.add_box(Vec3(Real(i % 2) * 1.2 - 0.6, 0.5 + Real(i) * 1.1, Real(i // 2) * 1.2 - 0.6, 0.0), Vec3(0.5, 0.5, 0.5, 0.0), 1.0, False)
    _ = w.add_sphere(Vec3(0.1, 6.0, 0.0, 0.0), 0.4, 2.0, False)
    _ = w.add_sphere(Vec3(-0.4, 8.0, 0.2, 0.0), 0.3, 1.0, False)
    return Editor(w^)


def material_grid(n: Int) raises -> Editor:
    """A floor and `n` static boxes in rows of 10, each with a material of its own (`m1` .. `mN`): the kinds in turn
    (color, uv, triplanar, pbr), colours and roughness spread over the range. The editor GUI opens it for
    `?scene=materials-<n>` (1..100): the scene the #16 measurements draw."""
    if n < 1 or n > 100:
        raise Error("materials-<n>: n is 1..100")
    var w = EmbedWorld(DEMO_DT, Vec3(0.0, -9.81, 0.0, 0.0))
    w.set_solver(8, 4)
    _ = w.add_box(Vec3(0.0, -1.0, 0.0, 0.0), Vec3(20.0, 1.0, 20.0, 0.0), 0.0, True)
    var hs = List[Int64]()
    for i in range(n):
        var x = Real(i % 10) * 1.4 - 6.3
        var z = Real(i // 10) * 1.4 - 6.3
        hs.append(w.add_box(Vec3(x, 0.5, z, 0.0), Vec3(0.5, 0.5, 0.5, 0.0), 0.0, True))
    var ed = Editor(w^)
    var kinds = List[Int]()
    kinds.append(MAT_COLOR)
    kinds.append(MAT_UV)
    kinds.append(MAT_TRIPLANAR)
    kinds.append(MAT_PBR)
    for i in range(n):
        var t = Float64(i) / Float64(max(n - 1, 1))
        var d = MaterialDef("m" + String(i + 1), kinds[i % 4], 0.2 + 0.7 * t, 0.9 - 0.6 * t, 0.3 + 0.4 * Float64(i % 3) / 2.0, t, Float64(i % 2), 1)
        ed.materials.add(d^)
        ed.materials.assign(hs[i], "m" + String(i + 1))
    return ed^
