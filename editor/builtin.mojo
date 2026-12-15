"""Built-in commands. They are plugins like any other: they conform to `editor.ext.Command` and nothing else
reaches them (ludens-engine #18)."""
from editor.ext import Command
from editor.state import Editor, KeptValue
from embed.scene_io import BODY_BOX, BODY_SPHERE, SceneBody, add_body_record, body_record, refresh_flags, restore_body, same_shape, write_body_record
from embed.world import EmbedWorld, unpack_body
from geometry.quat import Quat
from geometry.vec import Real, Vec3
from physics.islands import wake_islands
from physics.joints6 import JOINT_BROKEN
from std.math import isfinite
from std.collections import Set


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
        """deselect [<handle>]: clear the selection (a tap on empty space), or take one body out of it."""
        if len(args) > 1:
            raise Error("deselect: expected nothing or <handle>")
        if len(args) == 0:
            ed.clear_selection()
            return
        var h = _handle(args[0], "deselect")
        var kept = List[Int64]()
        for s in ed.selection:
            if s != h:
                kept.append(s)
        ed.selection = kept^


struct SelectMany(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "select_many"

    @staticmethod
    def source() -> String:
        return "editor.builtin"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """select_many [add] <handle>...: select these bodies (instead of the selection, or added to it with `add`), in
        this order, each once. A box selection: the editor splits a long one into lines of at most 4096 bytes, the first
        without `add`. A handle that is not a live body refuses the whole line."""
        var start = 1 if len(args) > 0 and args[0] == "add" else 0
        var hs = List[Int64]()
        for i in range(start, len(args)):
            var h = _handle(args[i], "select_many")
            if not ed.world.is_alive(h):
                raise Error("select_many: `" + args[i] + "` is not a live body")
            hs.append(h)
        if start == 0:
            ed.clear_selection()
        var have = Set[Int64]()  # one lookup per handle: a box selection can name 10000
        for h in ed.selection:
            have.add(h)
        for h in hs:
            if h not in have:
                have.add(h)
                ed.selection.append(h)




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


comptime _BODY_FIELDS = "x y z mass static friction restitution gravity_scale lin_damping ang_damping"


def body_field(rec: SceneBody, field: String) raises -> Float64:
    """The value of one editable field of a body record (`static` as 1 or 0); the panel and `set_body` share it."""
    if field == "x":
        return Float64(rec.pos[0])
    if field == "y":
        return Float64(rec.pos[1])
    if field == "z":
        return Float64(rec.pos[2])
    if field == "mass":
        return Float64(rec.mass)
    if field == "static":
        return 1.0 if rec.is_static else 0.0
    if field == "friction":
        return Float64(rec.props.friction)
    if field == "restitution":
        return Float64(rec.props.restitution)
    if field == "gravity_scale":
        return Float64(rec.props.gravity_scale)
    if field == "lin_damping":
        return Float64(rec.props.lin_damping)
    if field == "ang_damping":
        return Float64(rec.props.ang_damping)
    raise Error("no field `" + field + "` (fields: " + _BODY_FIELDS + ")")


def body_value(world: EmbedWorld, h: Int64, field: String) raises -> Float64:
    """`body_field` as the solver sees it: an unset friction (< 0) is the world's default friction."""
    var v = body_field(body_record(world, h), field)
    if field == "friction" and v < 0:
        return Float64(world.cfg.default_friction)
    return v


def _with_field(rec: SceneBody, field: String, v: Real, what: String) raises -> SceneBody:
    var out = rec.copy()
    if field == "x":
        out.pos = Vec3(v, rec.pos[1], rec.pos[2], 0.0)
    elif field == "y":
        out.pos = Vec3(rec.pos[0], v, rec.pos[2], 0.0)
    elif field == "z":
        out.pos = Vec3(rec.pos[0], rec.pos[1], v, 0.0)
    elif field == "mass":
        if rec.is_static:
            raise Error(what + ": a static body has no mass (set static 0 first)")
        if not (v > 0):
            raise Error(what + ": mass must be > 0")
        out.mass = v
    elif field == "static":
        if v != 0 and v != 1:
            raise Error(what + ": static is 0 or 1")
        out.is_static = v == 1
        if out.is_static:
            out.mass = 0
            out.vel = Vec3(0.0, 0.0, 0.0, 0.0)
            out.omega = Vec3(0.0, 0.0, 0.0, 0.0)
        elif rec.is_static:
            out.mass = 1  # a static body made dynamic gets mass 1
    elif field == "gravity_scale":
        out.props.gravity_scale = v
    elif field == "friction" or field == "restitution" or field == "lin_damping" or field == "ang_damping":
        if v < 0:
            raise Error(what + ": " + field + " must be >= 0 (got " + String(v) + ")")
        if field == "friction":
            out.props.friction = v
        elif field == "restitution":
            if v > 1:
                raise Error(what + ": restitution must be <= 1 (got " + String(v) + ")")
            out.props.restitution = v
        elif field == "lin_damping":
            out.props.lin_damping = v
        else:
            out.props.ang_damping = v
    else:
        raise Error(what + ": no field `" + field + "` (fields: " + _BODY_FIELDS + ")")
    return out^


def _edit_bodies(mut ed: Editor, what: String, args: List[String], relative: Bool) raises:
    """`set_body` / `nudge_body`: one field of every body named (or of the selection), one undo step. Every value is
    checked before the first body changes; a refused value changes nothing."""
    if len(args) < 2:
        raise Error(what + ": expected <field> <value> [<handle>...]")
    var field = args[0]
    var v = _real(args[1], what)
    if relative and field == "static":
        raise Error(what + ": static is set, not nudged")
    var hs = List[Int64]()
    if len(args) == 2:
        for h in ed.selection:
            hs.append(h)
    else:
        for i in range(2, len(args)):
            hs.append(_handle(args[i], what))
    if len(hs) == 0:
        raise Error(what + ": no body named and nothing selected")
    if ed.playing and (field == "mass" or field == "static"):
        raise Error(what + ": " + field + " is set before play, not while playing")
    var recs = List[SceneBody]()
    var values = List[Float64]()
    for h in hs:
        if not ed.world.is_alive(h):
            raise Error(what + ": " + String(h) + " is not a live body")
        var rec = body_record(ed.world, h)
        var value = Real(body_value(ed.world, h, field) + Float64(v)) if relative else v
        recs.append(_with_field(rec, field, value, what))
        values.append(Float64(value))
    if ed.playing:  # the running world changes; no undo step: stop puts the world back and offers to keep the values
        for i in range(len(hs)):
            ed.play_tune(hs[i], field, values[i], recs[i])
        return
    ed.begin(what)
    try:
        var woken = List[Int]()  # one refresh and one wake pass for the batch (each walks every body)
        for i in range(len(hs)):
            ed.touch(hs[i])
            if same_shape(body_record(ed.world, hs[i]), recs[i]):
                write_body_record(ed.world, hs[i], recs[i], refresh=False, wake=False)
                woken.append(unpack_body(hs[i]).index())
            else:  # mass or static changed: the same handle, built again
                var slot = unpack_body(hs[i]).index()
                for j in range(ed.world.joint_count()):
                    var jr = ed.world.joint_record(j)
                    if jr.kind != JOINT_BROKEN and (jr.a == slot or jr.b == slot):
                        raise Error(what + ": joint " + String(j) + " holds body " + String(hs[i]))
                ed.world.remove(hs[i])
                restore_body(ed.world, hs[i], recs[i])
        refresh_flags(ed.world)
        wake_islands(ed.world.scene.bset, woken)
    except e:
        ed.abort()
        raise Error(what + ": " + String(e))
    ed.commit()


struct KeepTuned(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "keep_tuned"

    @staticmethod
    def source() -> String:
        return "editor.builtin"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """keep_tuned: after `stop`, set every field play changed to the last value play gave it (`set_body` each), one
        undo step. Positions are kept like any other field. Refused while playing or when play changed nothing."""
        if len(args) != 0:
            raise Error("keep_tuned: takes no arguments")
        if ed.playing:
            raise Error("keep_tuned: stop first")
        if len(ed.kept) == 0:
            raise Error("keep_tuned: play changed no field")
        var hs = List[Int64]()
        var recs = List[SceneBody]()
        for kv in ed.kept:
            if not ed.world.is_alive(kv.handle):
                raise Error("keep_tuned: " + String(kv.handle) + " is not a live body")
            var at = -1
            for j in range(len(hs)):
                if hs[j] == kv.handle:
                    at = j
            if at < 0:
                hs.append(kv.handle)
                recs.append(body_record(ed.world, kv.handle))
                at = len(hs) - 1
            recs[at] = _with_field(recs[at], kv.field, Real(kv.value), "keep_tuned")
        ed.begin("keep_tuned")
        try:
            var woken = List[Int]()
            for i in range(len(hs)):
                ed.touch(hs[i])
                write_body_record(ed.world, hs[i], recs[i], refresh=False, wake=False)
                woken.append(unpack_body(hs[i]).index())
            refresh_flags(ed.world)
            wake_islands(ed.world.scene.bset, woken)
        except e:
            ed.abort()
            raise Error("keep_tuned: " + String(e))
        ed.commit()
        ed.kept = List[KeptValue]()


struct SetBody(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "set_body"

    @staticmethod
    def source() -> String:
        return "editor.builtin"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """set_body <field> <value> [<handle>...]: set one field (x, y, z, mass, static 0/1, friction, restitution,
        gravity_scale, lin_damping, ang_damping) of these bodies, or of the selection when none is named; one undo
        step. The panel's edit of a multi-selection."""
        _edit_bodies(ed, "set_body", args, False)


struct NudgeBody(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "nudge_body"

    @staticmethod
    def source() -> String:
        return "editor.builtin"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """nudge_body <field> <delta> [<handle>...]: add `delta` to one numeric field of each body (each keeps its own
        value plus the delta), or of the selection; one undo step. The panel's - and + on a field."""
        _edit_bodies(ed, "nudge_body", args, True)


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
