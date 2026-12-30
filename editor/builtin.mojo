"""Built-in commands. They are plugins like any other: they conform to `editor.ext.Command` and nothing else
reaches them (ludens-engine #18)."""
from editor.ext import Command
from editor.state import BODY_FIELDS, Editor, with_field
from embed.scene_io import SceneBody, add_body_record, body_record, refresh_flags, restore_body, same_shape, write_body_record
from embed.world import EmbedWorld, unpack_body
from geometry.quat import Quat
from geometry.vec import Real, Vec3
from physics.islands import wake_islands
from physics.joints6 import JointKind
from std.collections import Dict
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
        ed.add_to_selection(hs)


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
        """duplicate_body <handle> <x> <y> <z> [<handle>|selection]...: a copy of a live body (shape, rotation, mass, every
        property; at rest) at a position, selected. The bodies named after it are copied too, each as far from the first
        copy as it is from the first body, and so is a joint between two of them. The editor's paste: one line, one undo step."""
        if len(args) < 4:
            raise Error("duplicate_body: expected <handle> <x> <y> <z> [<handle>|selection]...")
        var handle = _handle(args[0], "duplicate_body")
        if not ed.world.is_alive(handle):
            raise Error("duplicate_body: the handle is not a live body")
        var pos = Vec3(_real(args[1], "duplicate_body"), _real(args[2], "duplicate_body"), _real(args[3], "duplicate_body"), 0.0)
        var of: List[Int64] = [handle]
        var recs: List[SceneBody] = [body_record(ed.world, handle)]
        var at = Dict[Int, Int]()  # body slot -> which of the copied it is
        at[unpack_body(handle).index()] = 0
        for h in ed.bodies_of(args, 4, "duplicate_body"):
            var slot = unpack_body(h).index()
            if slot in at:
                continue  # named twice
            at[slot] = len(of)
            of.append(h)
            recs.append(body_record(ed.world, h))
        var first = recs[0].pos
        for i in range(len(recs)):
            recs[i].pos = pos if i == 0 else pos + (recs[i].pos - first)
            if not (isfinite(recs[i].pos[0]) and isfinite(recs[i].pos[1]) and isfinite(recs[i].pos[2])):
                raise Error("duplicate_body: a copy would be out of reach")
            recs[i].vel = Vec3(0.0, 0.0, 0.0, 0.0)
            recs[i].omega = Vec3(0.0, 0.0, 0.0, 0.0)
        ed.begin("duplicate_body")
        var copies = List[Int64]()
        for rec in recs:
            var h = add_body_record(ed.world, rec)
            ed.created(h)
            copies.append(h)
        for j in range(ed.world.joint_count() if len(of) > 1 else 0):
            var row = ed.world.scene.joint_row(j)  # with its limits, motor, spring and break thresholds
            var a = at.get(row.joint.a)
            var b = at.get(row.joint.b)
            if row.joint.kind == .broken or not a or not b:
                continue
            row.joint.a = unpack_body(copies[a.value()]).index()
            row.joint.b = unpack_body(copies[b.value()]).index()
            var made = ed.world.scene.add_joint(row.joint)
            ed.world.scene.set_joint_row(made, row)
            ed.created_joint(made)
        ed.commit()
        for i in range(len(of)):
            ed.copied(of[i], copies[i])
        ed.clear_selection()
        ed.add_to_selection(copies)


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
        """delete_body <handle|selection>...: remove the bodies and every joint that holds one, as one undo step (undo puts
        back each body with the same handle and its joints). The word `selection` is the editor's selection."""
        if len(args) < 1:
            raise Error("delete_body: expected <handle>... or selection")
        var hs = ed.bodies_of(args, 0, "delete_body")
        if len(hs) == 0:
            raise Error("delete_body: nothing is selected")
        ed.begin("delete_body")
        for handle in hs:
            if not ed.world.is_alive(handle):
                continue  # named twice
            var slot = unpack_body(handle).index()
            for j in range(ed.world.joint_count()):
                var rec = ed.world.joint_record(j)
                if rec.kind != .broken and (rec.a == slot or rec.b == slot):
                    ed.touch_joint(j)
                    ed.world.remove_joint(j)
            ed.touch(handle)
            ed.world.remove(handle)
        ed.commit()
        ed.prune_selection()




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
    raise Error("no field `" + field + "` (fields: " + BODY_FIELDS + ")")


def body_value(world: EmbedWorld, h: Int64, field: String) raises -> Float64:
    """`body_field` as the solver sees it: an unset friction (< 0) is the world's default friction."""
    var v = body_field(body_record(world, h), field)
    if field == "friction" and v < 0:
        return Float64(world.cfg.default_friction)
    return v


def _write_records(mut ed: Editor, what: String, hs: List[Int64], recs: List[SceneBody]) raises:
    """Bodies `hs` become `recs`, as one undo step."""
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
                    if jr.kind != .broken and (jr.a == slot or jr.b == slot):
                        raise Error(what + ": joint " + String(j) + " holds body " + String(hs[i]))
                ed.world.remove(hs[i])
                restore_body(ed.world, hs[i], recs[i])
        refresh_flags(ed.world)
        wake_islands(ed.world.scene.bset, woken)
    except e:
        ed.abort()
        raise Error(what + ": " + String(e))
    ed.commit()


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
        recs.append(with_field(rec, field, value, what))
        values.append(Float64(value))
    if ed.playing:  # the running world changes; no undo step: stop puts the world back and offers to keep the values
        for i in range(len(hs)):
            ed.play_tune(hs[i], field, values[i], recs[i])
        return
    _write_records(ed, what, hs, recs)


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
        """keep_tuned: after `stop`, set every field and every table cell play changed to the last value play gave it
        (`set_body`, `table_set`), one undo step. Positions are kept like any other field. Refused while playing or when play changed nothing."""
        if len(args) != 0:
            raise Error("keep_tuned: takes no arguments")
        if ed.playing:
            raise Error("keep_tuned: stop first")
        if len(ed.kept) == 0 and len(ed.kept_cells) == 0:
            raise Error("keep_tuned: play changed no field")
        var cells = len(ed.kept_cells) > 0
        var tables = ed.tables_kept()  # refused before anything changes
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
            recs[at] = with_field(recs[at], kv.field, Real(kv.value), "keep_tuned")
        var steps = len(ed.order)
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
        if cells:
            ed.keep_tables(tables^, len(ed.order) > steps)
        ed.forget_kept()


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
        """resize_body <handle> <hx> <hy> <hz> (a box's half extents), <handle> <radius> (a sphere) or <handle> <radius>
        <half length> (a capsule, the half length without its round ends): the same body, same handle, pose, velocity and
        mass, with the new size. A body a joint holds is refused (the engine cannot take a body out from under a joint;
        delete the joint first)."""
        if len(args) < 2:
            raise Error("resize_body: expected <handle> <hx> <hy> <hz>, <handle> <radius> or <handle> <radius> <half length>")
        var handle = _handle(args[0], "resize_body")
        if not ed.world.is_alive(handle):
            raise Error("resize_body: the handle is not a live body")
        var rec = body_record(ed.world, handle)
        var want = 4 if rec.kind == .box else (2 if rec.kind == .sphere else 3)
        if len(args) != want:
            raise Error("resize_body: a " + ("box takes <hx> <hy> <hz>" if want == 4 else ("sphere takes <radius>" if want == 2 else "capsule takes <radius> <half length>")))
        var v = List[Real]()
        for i in range(1, len(args)):
            var x = _real(args[i], "resize_body")
            if not (x > 0):
                raise Error("resize_body: sizes must be > 0")
            v.append(x)
        rec.size = Vec3(v[0], v[1] if want > 2 else rec.size[1], v[2] if want == 4 else rec.size[2], 0.0)
        _write_records(ed, "resize_body", [handle], [rec^])


def _selected(ed: Editor, what: String) raises -> List[SceneBody]:
    """The records of the selected bodies, in the selection's order."""
    if len(ed.selection) == 0:
        raise Error(what + ": nothing is selected")
    var recs = List[SceneBody]()
    for h in ed.selection:
        recs.append(body_record(ed.world, h))
    return recs^


def middle(recs: List[SceneBody]) -> Vec3:
    """The mean of the bodies' positions: what a selection turns about and grows from. Of one body, its own position."""
    var sum = Vec3(0.0, 0.0, 0.0, 0.0)
    for r in recs:
        sum += r.pos
    return sum / Real(max(len(recs), 1))


def lowest(r: SceneBody) -> Real:
    """The height of the body's lowest point."""
    if r.kind == .sphere:
        return r.pos[1] - r.size[0]
    var out = r.pos[1]
    if r.kind == .capsule:
        return out - r.size[0] - r.size[1] * abs(r.rot.rotate(Vec3(0.0, 1.0, 0.0, 0.0))[1])
    for a in range(3):
        var v = Vec3(0.0, 0.0, 0.0, 0.0)
        v[a] = 1.0
        out -= r.size[a] * abs(r.rot.rotate(v)[1])
    return out


struct PullSide(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "pull_side"

    @staticmethod
    def source() -> String:
        return "editor.builtin"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """pull_side <handle> <x|y|z|-x|-y|-z> <metres>: that side of a box (its own axes) moves out by this much, or in
        when negative; the opposite side stays where it is. Of a capsule x is the thickness, which leaves its whole length,
        and y an end; a sphere has no sides. The mass stays. A body a joint holds is refused, as by `resize_body`."""
        if len(args) != 3:
            raise Error("pull_side: expected <handle> <x|y|z|-x|-y|-z> <metres>")
        var handle = _handle(args[0], "pull_side")
        if not ed.world.is_alive(handle):
            raise Error("pull_side: the handle is not a live body")
        var back = args[1].startswith("-")
        var axis = args[1].replace("-", "") if back else args[1].copy()
        if args[1].byte_length() != (2 if back else 1) or (axis != "x" and axis != "y" and axis != "z"):
            raise Error("pull_side: expected x, y, z, -x, -y or -z")
        var a = 0 if axis == "x" else (1 if axis == "y" else 2)
        var half = _real(args[2], "pull_side") / 2
        var rec = body_record(ed.world, handle)
        if rec.kind == .sphere or (rec.kind == .capsule and a == 2):
            raise Error("pull_side: this shape has no such side")
        rec.size[a] += half
        if rec.kind == .capsule and a == 0:
            rec.size[1] -= half
        for i in range(2 if rec.kind == .capsule else 3):
            if not (rec.size[i] > 0 and isfinite(rec.size[i])):
                raise Error("pull_side: a size must be > 0 and finite")
        var way = Vec3(0.0, 0.0, 0.0, 0.0)
        way[a] = -half if back else half
        rec.pos += rec.rot.rotate(way)
        _write_records(ed, "pull_side", [handle], [rec^])


struct MoveSelection(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "move_selection"

    @staticmethod
    def source() -> String:
        return "editor.builtin"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """move_selection <dx> <dy> <dz>: every selected body moves by this much; one undo step. What the scene's move
        handles send."""
        if len(args) != 3:
            raise Error("move_selection: expected <dx> <dy> <dz>")
        var by = Vec3(_real(args[0], "move_selection"), _real(args[1], "move_selection"), _real(args[2], "move_selection"), 0.0)
        var recs = _selected(ed, "move_selection")
        for i in range(len(recs)):
            recs[i].pos += by
        _write_records(ed, "move_selection", ed.selection.copy(), recs)


struct TurnSelection(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "turn_selection"

    @staticmethod
    def source() -> String:
        return "editor.builtin"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """turn_selection <x|y|z> <degrees>: the selected bodies turn together about that world axis through their middle
        (`middle`); one undo step. What the scene's turn handles send."""
        if len(args) != 2 or (args[0] != "x" and args[0] != "y" and args[0] != "z"):
            raise Error("turn_selection: expected <x|y|z> <degrees>")
        var axis = Vec3(0.0, 0.0, 0.0, 0.0)
        axis[0 if args[0] == "x" else (1 if args[0] == "y" else 2)] = 1.0
        var turn = Quat.from_axis_angle(axis, Real(Float64(_real(args[1], "turn_selection")) * 0.017453292519943295))
        var recs = _selected(ed, "turn_selection")
        var c = middle(recs)
        for i in range(len(recs)):
            recs[i].rot = (turn * recs[i].rot).normalized()
            if len(recs) > 1:
                recs[i].pos = c + turn.rotate(recs[i].pos - c)
        _write_records(ed, "turn_selection", ed.selection.copy(), recs)


struct ScaleSelection(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "scale_selection"

    @staticmethod
    def source() -> String:
        return "editor.builtin"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """scale_selection <factor>: the selected bodies become this many times as large, and as far apart; the
        height of the lowest point stays, so that what stands on a floor still does. Masses stay. One undo step; a body a joint holds is refused, as by `resize_body`."""
        if len(args) != 1:
            raise Error("scale_selection: expected <factor>")
        var f = _real(args[0], "scale_selection")
        if not (f > 0):
            raise Error("scale_selection: the factor must be > 0")
        var recs = _selected(ed, "scale_selection")
        var c = middle(recs)
        c[1] = lowest(recs[0])
        for r in recs:
            c[1] = min(c[1], lowest(r))
        for i in range(len(recs)):
            recs[i].size = recs[i].size * f
            if not (recs[i].size[0] > 0 and isfinite(recs[i].size[0]) and isfinite(recs[i].size[1]) and isfinite(recs[i].size[2])):
                raise Error("scale_selection: a size must be > 0 and finite")
            recs[i].pos = c + (recs[i].pos - c) * f
        _write_records(ed, "scale_selection", ed.selection.copy(), recs)
