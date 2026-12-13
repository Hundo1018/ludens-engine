"""The scene `ludens new` writes and the editor module opens with: a floor and a stack of boxes and spheres over it."""
from editor.state import Editor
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
