"""Native / wasm64 parity probe for the editor command layer (ludens-engine #11): the GUI / CLI test of
tests/editor_command.mojo, and the float <-> text round trip the command arguments go through, with the values where a
formatter or a parser most often differs between builds (subnormals, the largest double, 2^53 + 1, 0.1 + 0.2, -0) and
text a parser must refuse or saturate. Command text is part of the determinism: a value that formats or parses
differently on wasm64 moves a body to a different place.

`main` prints the numbers for the native build; `editor_parity_run` is exported for wasm64 (scripts/editor_same.py
compares them)."""
from editor.builtin import MoveBody
from editor.entry import cli_run, gui_move_body
from editor.state import Editor
from embed.world import EmbedWorld
from geometry.vec import Real, Vec3

comptime N_OUT = 11


def _world(mut handles: List[Int64]) raises -> EmbedWorld:
    var w = EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0))
    handles.append(w.add_box(Vec3(0.0, -1.0, 0.0, 0.0), Vec3(20.0, 1.0, 20.0, 0.0), 0.0, True))
    for i in range(4):
        var x = Real(i) * 1.2 - 1.8
        handles.append(w.add_box(Vec3(x, Real(2 + i) * 1.1, 0.0, 0.0), Vec3(0.5, 0.5, 0.5, 0.0), 1.0, False))
    return w^


def _ticks(mut w: EmbedWorld, n: Int) raises:
    for _ in range(n):
        for _ in range(w.ticks_due(1.0 / 60.0)):
            w.physics_tick()


def _fnv(h: UInt64, v: UInt64) -> UInt64:
    var x = h
    for k in range(8):
        x = (x ^ ((v >> UInt64(8 * k)) & 0xFF)) * 0x100000001B3
    return x


def _fnv_text(h: UInt64, s: String) -> UInt64:
    var x = h
    for b in s.as_bytes():
        x = (x ^ UInt64(b)) * 0x100000001B3
    return _fnv(x, UInt64(s.byte_length()))


def _bits(v: Float64) -> UInt64:
    return UInt64(v.to_bits())


def _argv(handle: Int64, x: String, y: String, z: String) -> List[String]:
    var a = List[String]()
    a.append("move_body")
    a.append(String(handle))
    a.append(x)
    a.append(y)
    a.append(z)
    return a^


def run(res: Pointer[UInt64, MutAnyOrigin]) raises:
    # 1. the same move through the GUI entry and the CLI entry, then 120 ticks; a control 1e-7 away
    var ha = List[Int64]()
    var hb = List[Int64]()
    var hc = List[Int64]()
    var gui = Editor(_world(ha))
    var cli = Editor(_world(hb))
    var off = Editor(_world(hc))
    gui_move_body[MoveBody](gui, ha[3], Vec3(0.7, 3.0, -0.3, 0.0))
    cli_run[MoveBody](cli, _argv(hb[3], "0.7", "3.0", "-0.3"))
    cli_run[MoveBody](off, _argv(hc[3], "0.7000001", "3.0", "-0.3"))
    res.unsafe_offset(0)[] = gui.world.hash()
    res.unsafe_offset(1)[] = cli.world.hash()
    res.unsafe_offset(2)[] = off.world.hash()
    _ticks(gui.world, 120)
    _ticks(cli.world, 120)
    res.unsafe_offset(3)[] = gui.world.hash()
    res.unsafe_offset(4)[] = cli.world.hash()

    # 2. a pose that is not exact in decimal, through the text, against a direct teleport
    var h1 = List[Int64]()
    var h2 = List[Int64]()
    var via_text = Editor(_world(h1))
    var direct = _world(h2)
    var p = Vec3(Real(1.0 / 3.0), Real(2.0 / 7.0), Real(-0.1), 0.0)
    gui_move_body[MoveBody](via_text, h1[2], p)
    direct.teleport(h2[2], p, direct.state(h2[2]).rot)
    res.unsafe_offset(5)[] = via_text.world.hash()
    res.unsafe_offset(6)[] = direct.hash()

    # 3. format then parse: the text of each value and the bits it parses back to; mismatches counted
    var values: List[Float64] = [0.0, -0.0, 5e-324, 2.2250738585072014e-308, 2.225073858507201e-308, 1.7976931348623157e308,
        -1.7976931348623157e308, 0.1, 0.2, 0.1 + 0.2, 1.0 / 3.0, 2.0 / 7.0, 123456789.123456789, 9007199254740993.0, 1e23,
        8.98846567431158e307, 3.4028234663852886e38, 1.401298464324817e-45, -1e-7, 4.9406564584124654e-324, 1e-310,
        Float64(Real(0.7)), Float64(Real(1.0 / 3.0)), 6.02214076e23, 299792458.0, -273.15]
    var fh: UInt64 = 0xCBF29CE484222325
    var mismatches: UInt64 = 0
    for v in values:
        var s = String(v)
        var back = Float64(s)
        fh = _fnv(_fnv_text(fh, s), _bits(back))
        if _bits(back) != _bits(v):
            mismatches += 1
    res.unsafe_offset(7)[] = fh
    res.unsafe_offset(8)[] = mismatches

    # 4. text a parser must refuse, saturate or round: the bits it gives, or a marker when it raises
    var texts: List[String] = ["1e400", "-1e400", "1e-400", "-1e-400", "nan", "-nan", "inf", "-inf", "Infinity", "  1.5",
        "1.5  ", "1.5x", "", "+3", ".5", "5.", "1_000", "0x10", "1e", "e5", "--1", "0.30000000000000004441",
        "2.4703282292062327e-324", "2.4703282292062328e-324", "179769313486231580793728971405303415079934132710037826936173778980444968292764750946649017977587207096330286416692887910946555547851940402630657488671505820681908902000708383676273854845817711531764475730270069855571366959622842914819860834936475292719074168444365510704342711559699508093042880177904174497791.9999",
        "000000000000000000000000000000000000000001"]
    var zeros = String()
    for _ in range(400):
        zeros += "0"
    texts.append("1" + zeros)  # 1e400 written out: past the largest double
    texts.append("0." + zeros + "1")  # 1e-401 written out: below the smallest subnormal
    var ph: UInt64 = 0xCBF29CE484222325
    var refused: UInt64 = 0
    for t in texts:
        try:
            ph = _fnv(_fnv_text(ph, t), _bits(Float64(t)))
        except:
            ph = _fnv(_fnv_text(ph, t), 0xDEAD)
            refused += 1
    res.unsafe_offset(9)[] = ph
    res.unsafe_offset(10)[] = refused


@export
def editor_parity_run(out_ptr: UInt64) abi("C") -> Int32:
    try:
        run(Pointer[UInt64, MutAnyOrigin](unsafe_from_address=Int(out_ptr)))
        return 0
    except e:
        print("editor_parity_run:", e)
        return -1


def main() raises:
    var buf = List[UInt64](length=N_OUT, fill=0)
    run(Pointer[UInt64, MutAnyOrigin](unsafe_from_address=Int(buf.unsafe_ptr())))
    var line = String("editor_parity")
    for i in range(N_OUT):
        line += " " + String(buf[i])
    print(line)
