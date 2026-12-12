"""Built-in commands. They are plugins like any other: they conform to `editor.ext.Command` and nothing else
reaches them (ludens-engine #18)."""
from editor.ext import Command
from editor.state import Editor
from embed.world import unpack_body
from geometry.quat import Quat
from geometry.vec import Real, Vec3
from physics.joints6 import JOINT_BROKEN


struct MoveBody(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "move_body"

    @staticmethod
    def source() -> String:
        return "editor.builtin"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """move_body <handle> <x> <y> <z>: place a body at a position, keeping its rotation."""
        if len(args) != 4:
            raise Error("move_body: expected <handle> <x> <y> <z>, got " + String(len(args)) + " arguments")
        var handle = Int64(Int(args[0]))
        var pos = Vec3(Real(Float64(args[1])), Real(Float64(args[2])), Real(Float64(args[3])), 0.0)
        var rot = ed.world.state(handle).rot
        ed.begin("move_body")
        ed.touch(handle)
        ed.world.teleport(handle, pos, rot)
        ed.commit()


struct Play(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "play"

    @staticmethod
    def source() -> String:
        return "editor.builtin"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """play: keep a snapshot and let the world run (see `tick`, `stop`)."""
        if len(args) != 0:
            raise Error("play: takes no arguments")
        ed.play_begin()


struct Tick(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "tick"

    @staticmethod
    def source() -> String:
        return "editor.builtin"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """tick <n>: run n ticks while playing."""
        if len(args) != 1:
            raise Error("tick: expected <n>")
        var n = Int(args[0])
        if n < 0:
            raise Error("tick: n must be >= 0")
        ed.play_ticks(n)


struct Stop(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "stop"

    @staticmethod
    def source() -> String:
        return "editor.builtin"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """stop: restore the world to the moment `play` was called."""
        if len(args) != 0:
            raise Error("stop: takes no arguments")
        ed.play_stop()


struct Seek(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "seek"

    @staticmethod
    def source() -> String:
        return "editor.builtin"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """seek <frame>: while playing, put the world at that play frame (0 .. the furthest one reached), as it was when
        play passed it; ticks then go on from there."""
        if len(args) != 1:
            raise Error("seek: expected <frame>")
        ed.play_seek(Int(args[0]))


struct Select(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "select"

    @staticmethod
    def source() -> String:
        return "editor.builtin"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """select <handle> [add]: select a body (alone, or added to the selection)."""
        if len(args) < 1 or len(args) > 2 or (len(args) == 2 and args[1] != "add"):
            raise Error("select: expected <handle> [add]")
        ed.select(Int64(Int(args[0])), len(args) == 2)


struct Deselect(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "deselect"

    @staticmethod
    def source() -> String:
        return "editor.builtin"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """deselect: clear the selection (a click on empty space in the viewport)."""
        if len(args) != 0:
            raise Error("deselect: takes no arguments")
        ed.clear_selection()


def _real(text: String, what: String) raises -> Real:
    try:
        return Real(Float64(text))
    except:
        raise Error(what + ": `" + text + "` is not a number")


struct RotateBody(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "rotate_body"

    @staticmethod
    def source() -> String:
        return "editor.builtin"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """rotate_body <handle> <qx> <qy> <qz> <qw>: set a body's rotation (normalized), keeping its position."""
        if len(args) != 5:
            raise Error("rotate_body: expected <handle> <qx> <qy> <qz> <qw>, got " + String(len(args)) + " arguments")
        var handle = Int64(Int(args[0]))
        var q = Quat(_real(args[1], "rotate_body"), _real(args[2], "rotate_body"), _real(args[3], "rotate_body"), _real(args[4], "rotate_body"))
        var n = q.norm()
        if not (n > 1e-6):
            raise Error("rotate_body: the quaternion has no length")
        var pos = ed.world.state(handle).pos
        ed.begin("rotate_body")
        ed.touch(handle)
        ed.world.teleport(handle, pos, q.normalized())
        ed.commit()


struct AddBox(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "add_box"

    @staticmethod
    def source() -> String:
        return "editor.builtin"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """add_box <x> <y> <z> <hx> <hy> <hz> <mass>: a box (mass 0 = static) at a position, selected."""
        if len(args) != 7:
            raise Error("add_box: expected <x> <y> <z> <hx> <hy> <hz> <mass>")
        var v = List[Real]()
        for a in args:
            v.append(_real(a, "add_box"))
        if not (v[3] > 0 and v[4] > 0 and v[5] > 0) or not (v[6] >= 0):
            raise Error("add_box: half extents must be > 0 and mass >= 0")
        ed.begin("add_box")
        var h = ed.world.add_box(Vec3(v[0], v[1], v[2], 0.0), Vec3(v[3], v[4], v[5], 0.0), v[6], v[6] == 0)
        ed.created(h)
        ed.commit()
        ed.select(h)


struct AddSphere(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "add_sphere"

    @staticmethod
    def source() -> String:
        return "editor.builtin"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """add_sphere <x> <y> <z> <radius> <mass>: a sphere (mass 0 = static) at a position, selected."""
        if len(args) != 5:
            raise Error("add_sphere: expected <x> <y> <z> <radius> <mass>")
        var v = List[Real]()
        for a in args:
            v.append(_real(a, "add_sphere"))
        if not (v[3] > 0) or not (v[4] >= 0):
            raise Error("add_sphere: radius must be > 0 and mass >= 0")
        ed.begin("add_sphere")
        var h = ed.world.add_sphere(Vec3(v[0], v[1], v[2], 0.0), v[3], v[4], v[4] == 0)
        ed.created(h)
        ed.commit()
        ed.select(h)


struct DeleteBody(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "delete_body"

    @staticmethod
    def source() -> String:
        return "editor.builtin"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """delete_body <handle>: remove a body and every joint that holds it, as one undo step (undo puts back the body
        with the same handle and its joints)."""
        if len(args) != 1:
            raise Error("delete_body: expected <handle>")
        var handle = Int64(Int(args[0]))
        if not ed.world.is_alive(handle):
            raise Error("delete_body: the handle is not a live body")
        var slot = unpack_body(handle).index()
        ed.begin("delete_body")
        for j in range(ed.world.joint_count()):
            var rec = ed.world.joint_record(j)
            if rec.kind != JOINT_BROKEN and (rec.a == slot or rec.b == slot):
                ed.touch_joint(j)
                ed.world.remove_joint(j)
        ed.touch(handle)
        ed.world.remove(handle)
        ed.commit()
        ed.prune_selection()
