"""A curve asset: Catmull-Rom control points (ludens-engine #19, engine 17.36).

The data model is a list of `Vec3` control points through which `geometry.spline.CatmullRom[3]` (centripetal)
passes. This file has what is not a command: the byte format of a curve asset (little-endian, a count then 3 x f32
per point, "LDCV" magic, FNV-1a 64 checksum) and sampling, which calls the engine's own evaluation so a preview is
the engine's curve and not a copy of it."""
from diag.bytes import fnv1a, peek, put, take
from geometry.spline import CatmullRom
from geometry.vec import Real, Vec3

comptime CURVE_MAGIC = 0x5643444C  # "LDCV"
comptime _TRUNCATED: StaticString = "curve: truncated"


enum CurveOp(Equatable, ImplicitlyCopyable, Writable):
    """What one `CurveStep` did."""

    case insert  # CurveStep.op: a point inserted at idx
    case move  # point idx moved from before to after
    case remove  # point idx removed


@fieldwise_init
struct CurveStep(Copyable, Movable):
    """One undoable curve edit. op 0 = a point inserted at `idx` (`after`), 1 = point `idx` moved, 2 = point `idx`
    removed (`before`). `key` != 0 lets consecutive moves of the same point merge into one step (a drag)."""
    var op: CurveOp
    var idx: Int
    var before: Vec3
    var after: Vec3
    var key: Int


def curve_to_bytes(points: List[Vec3]) -> List[UInt8]:
    var out = List[UInt8]()
    put(out, UInt32(CURVE_MAGIC))
    put(out, UInt32(len(points)))
    for p in points:
        for c in range(3):
            put(out, Float32(p[c]))
    put(out, fnv1a(out))
    return out^


def curve_from_bytes(data: List[UInt8]) raises -> List[Vec3]:
    if len(data) < 16:
        raise Error(_TRUNCATED)
    var at = 0
    if Int(take[DType.uint32](data, at, _TRUNCATED)) != CURVE_MAGIC:
        raise Error("curve: not a curve asset")
    var n = Int(take[DType.uint32](data, at, _TRUNCATED))
    if n < 0 or len(data) != 8 + 12 * n + 8:
        raise Error("curve: length does not match the point count")
    if peek[DType.uint64](data, len(data) - 8).value() != fnv1a(Span(data)[: len(data) - 8]):
        raise Error("curve: checksum mismatch")
    var out = List[Vec3]()
    for i in range(n):
        var comps = List[Real]()
        for _ in range(3):
            comps.append(Real(take[DType.float32](data, at, _TRUNCATED)))
        out.append(Vec3(comps[0], comps[1], comps[2], 0))
    return out^


def sample_curve(points: List[Vec3], n: Int) raises -> List[Vec3]:
    """`n` points evenly spaced in the spline parameter from the first control point to the last. At least two
    control points and n >= 2."""
    if len(points) < 2:
        raise Error("curve: needs at least 2 control points")
    if n < 2:
        raise Error("curve: needs at least 2 samples")
    var c = CatmullRom[3](points.copy())
    var out = List[Vec3]()
    var tmax = c.domain_max()
    for i in range(n):
        out.append(c.eval(tmax * Real(i) / Real(n - 1)))
    return out^
