"""Built-in commands. They are plugins like any other: they conform to `editor.ext.Command` and nothing else
reaches them (ludens-engine #18)."""
from editor.ext import Command
from editor.state import Editor
from embed.scene_io import BODY_BOX, BODY_SPHERE, add_body_record, body_record, restore_body
from embed.world import unpack_body
from geometry.quat import Quat
from geometry.vec import Real, Vec3
from physics.joints6 import JOINT_BROKEN
from std.math import isfinite


def _real(text: String, what: String) raises -> Real:
    """A finite number from a command argument; `nan`, `inf` and words are refused (a corrupted journal line)."""
    var v: Float64
    try:
        v = Float64(text)
    except:
        raise Error(what + ": `" + text + "` is not a number")
    if not isfinite(v):
        raise Error(what + ": `" + text + "` is not a finite number")
    return Real(v)


def _handle(text: String, what: String) raises -> Int64:
    try:
        return Int64(Int(text))
    except:
        raise Error(what + ": `" + text + "` is not a body handle")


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
        var handle = _handle(args[0], "move_body")
        if not ed.world.is_alive(handle):
            raise Error("move_body: the handle is not a live body")
        var pos = Vec3(_real(args[1], "move_body"), _real(args[2], "move_body"), _real(args[3], "move_body"), 0.0)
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
        var n: Int
        try:
            n = Int(args[0])
        except:
            raise Error("tick: `" + args[0] + "` is not a whole number")
        if n < 0 or n > 1_000_000:
            raise Error("tick: n must be 0 .. 1000000")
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
        var f: Int
        try:
            f = Int(args[0])
        except:
            raise Error("seek: `" + args[0] + "` is not a whole number")
        ed.play_seek(f)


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
        ed.select(_handle(args[0], "select"), len(args) == 2)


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
        var handle = _handle(args[0], "rotate_body")
        if not ed.world.is_alive(handle):
            raise Error("rotate_body: the handle is not a live body")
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


struct AddCapsule(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "add_capsule"

    @staticmethod
    def source() -> String:
        return "editor.builtin"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """add_capsule <x> <y> <z> <radius> <half_length> <mass>: an upright capsule (mass 0 = static), selected."""
        if len(args) != 6:
            raise Error("add_capsule: expected <x> <y> <z> <radius> <half_length> <mass>")
        var v = List[Real]()
        for a in args:
            v.append(_real(a, "add_capsule"))
        if not (v[3] > 0 and v[4] >= 0) or not (v[5] >= 0):
            raise Error("add_capsule: radius must be > 0, half length >= 0 and mass >= 0")
        ed.begin("add_capsule")
        var h = ed.world.add_capsule(Vec3(v[0], v[1], v[2], 0.0), v[3], v[4], v[5], v[5] == 0)
        ed.created(h)
        ed.commit()
        ed.select(h)


struct DuplicateBody(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "duplicate_body"

    @staticmethod
    def source() -> String:
        return "editor.builtin"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """duplicate_body <handle> <x> <y> <z>: a copy of a live body (shape, rotation, mass, every property; at rest) at
        a position, selected. The editor's paste: one line, one undo step."""
        if len(args) != 4:
            raise Error("duplicate_body: expected <handle> <x> <y> <z>")
        var handle = _handle(args[0], "duplicate_body")
        if not ed.world.is_alive(handle):
            raise Error("duplicate_body: the handle is not a live body")
        var pos = Vec3(_real(args[1], "duplicate_body"), _real(args[2], "duplicate_body"), _real(args[3], "duplicate_body"), 0.0)
        var rec = body_record(ed.world, handle)
        rec.pos = pos
        rec.vel = Vec3(0.0, 0.0, 0.0, 0.0)
        rec.omega = Vec3(0.0, 0.0, 0.0, 0.0)
        ed.begin("duplicate_body")
        var h = add_body_record(ed.world, rec)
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
        var handle = _handle(args[0], "delete_body")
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


struct ResizeBody(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "resize_body"

    @staticmethod
    def source() -> String:
        return "editor.builtin"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """resize_body <handle> <hx> <hy> <hz> (a box's half extents) or <handle> <radius> (a sphere): the same body, same
        handle, pose, velocity and mass, with the new size. A body a joint holds is refused (the engine cannot take a
        body out from under a joint; delete the joint first)."""
        if len(args) < 2:
            raise Error("resize_body: expected <handle> <hx> <hy> <hz> or <handle> <radius>")
        var handle = _handle(args[0], "resize_body")
        if not ed.world.is_alive(handle):
            raise Error("resize_body: the handle is not a live body")
        var rec = body_record(ed.world, handle)
        var want = 4 if rec.kind == BODY_BOX else (2 if rec.kind == BODY_SPHERE else 0)
        if want == 0:
            raise Error("resize_body: only boxes and spheres")
        if len(args) != want:
            raise Error("resize_body: a " + ("box takes <hx> <hy> <hz>" if want == 4 else "sphere takes <radius>"))
        var v = List[Real]()
        for i in range(1, len(args)):
            var x = _real(args[i], "resize_body")
            if not (x > 0):
                raise Error("resize_body: sizes must be > 0")
            v.append(x)
        var slot = unpack_body(handle).index()
        for j in range(ed.world.joint_count()):
            var jr = ed.world.joint_record(j)
            if jr.kind != JOINT_BROKEN and (jr.a == slot or jr.b == slot):
                raise Error("resize_body: joint " + String(j) + " holds this body")
        rec.size = Vec3(v[0], v[1], v[2], 0.0) if want == 4 else Vec3(v[0], rec.size[1], rec.size[2], 0.0)
        ed.begin("resize_body")
        ed.touch(handle)
        ed.world.remove(handle)
        restore_body(ed.world, handle, rec)
        ed.commit()
