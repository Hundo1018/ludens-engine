"""Action contexts, triggers, analog hysteresis, look invert and sensitivity, per-action input buffers, and their profile rows
(#197, docs/input.md). Every case is a synthetic input sequence. Native only: `pixi run -e wasm test-game`."""
from game.action_map import ActionMap, InputFrame, key_code
from game.controls import Controls
from game.game_input import PointerState

comptime MAP = """ludens-actions 1
context gameplay
context menu over=gameplay block=move,look,fire
context console block=*
action move stick
action look look sensitivity=2.0
action fire button buffer_ms=80
action sprint button trigger=hold hold_ms=200
action dodge button trigger=double window_ms=250
action crouch button trigger=toggle
action brake button press=0.55 release=0.45
action confirm button context=menu
bind move.up key:KeyW
bind look mouse:drag0
bind fire key:KeyF
bind sprint key:ShiftLeft
bind dodge key:Space
bind crouch key:KeyC
bind brake pad:a5
bind confirm key:Enter
"""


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


def held(key: String) -> InputFrame:
    var f = InputFrame()
    f.hold(key_code(key))
    return f^


def pressed(key: String) -> InputFrame:
    var f = InputFrame()
    f.press(key_code(key))
    return f^


def axis5(v: Float64) -> InputFrame:
    var f = InputFrame()
    f.set_axis(0, 5, v)
    return f^


def trace(mut m: ActionMap, name: String, frames: List[InputFrame]) -> String:
    """One letter per frame: P pressed (and down), D down, R released, . nothing."""
    var out = String()
    for i in range(len(frames)):
        m.update(frames[i])
        if m.pressed(name):
            out += "P"
        elif m.released(name):
            out += "R"
        elif m.down(name):
            out += "D"
        else:
            out += "."
    return out^


def main() raises:
    var c = Check()

    # ---- hold: 200 ms at 60 Hz is 12 frames after the press frame
    var m = ActionMap.parse(MAP)
    var seq = List[InputFrame]()
    seq.append(pressed("ShiftLeft"))
    for _ in range(13):
        seq.append(held("ShiftLeft"))
    seq.append(InputFrame())
    var t = trace(m, "sprint", seq)
    c.ok(t == "............PDR", "hold 200 ms: down from the 13th frame held, released on let go (" + t + ")")
    var short = List[InputFrame]()
    short.append(pressed("ShiftLeft"))
    for _ in range(5):
        short.append(held("ShiftLeft"))
    short.append(InputFrame())
    t = trace(m, "sprint", short)
    c.ok(t == ".......", "a 100 ms tap never reaches hold (" + t + ")")

    # ---- double: second press within 250 ms (15 frames); a slow second press starts a new first press
    var d = List[InputFrame]()
    d.append(pressed("Space"))
    d.append(InputFrame())
    d.append(InputFrame())
    d.append(pressed("Space"))
    d.append(held("Space"))
    d.append(InputFrame())
    t = trace(m, "dodge", d)
    c.ok(t == "...PDR", "double: the second press 3 frames later is the action (" + t + ")")
    var slow = List[InputFrame]()
    slow.append(pressed("Space"))
    for _ in range(16):
        slow.append(InputFrame())
    slow.append(pressed("Space"))
    slow.append(InputFrame())
    slow.append(pressed("Space"))
    t = trace(m, "dodge", slow)
    c.ok(t == "...................P", "double: 17 frames (283 ms) apart is two first presses; the third press pairs with the second (" + t + ")")

    # ---- toggle
    var tg = List[InputFrame]()
    tg.append(pressed("KeyC"))
    tg.append(InputFrame())
    tg.append(InputFrame())
    tg.append(pressed("KeyC"))
    tg.append(InputFrame())
    t = trace(m, "crouch", tg)
    c.ok(t == "PDDR.", "toggle: on at the first press, off at the second (" + t + ")")

    # ---- hysteresis: on above 0.55, off below 0.45; between them it keeps its state
    var hy = List[InputFrame]()
    hy.append(axis5(0.50))
    hy.append(axis5(0.56))
    hy.append(axis5(0.50))
    hy.append(axis5(0.46))
    hy.append(axis5(0.44))
    hy.append(axis5(0.50))
    t = trace(m, "brake", hy)
    c.ok(t == ".PDDR.", "hysteresis 0.55 / 0.45: 0.50 does not press, 0.50 and 0.46 keep it held, 0.44 lets go (" + t + ")")
    var one = ActionMap.parse("ludens-actions 1\naction b button\nbind b pad:a5\n")
    var hz = List[InputFrame]()
    hz.append(axis5(0.50))
    hz.append(axis5(0.51))
    hz.append(axis5(0.50))
    t = trace(one, "b", hz)
    c.ok(t == ".PR", "without press= / release= the single threshold 0.5 is as before (" + t + ")")

    # ---- look: sensitivity 2 from the map, invert_y from the player
    var lk = InputFrame()
    lk.mouse_down[0] = True
    lk.mouse_dx = 1.0
    m.update(lk)  # primes the pointer
    lk.mouse_dx = 3.0
    lk.mouse_dy = -2.0
    m.update(lk)
    c.ok(m.x("look") == 6.0 and m.y("look") == -4.0, "sensitivity 2: (3, -2) px turns (6, -4)")
    m.set_option("look", "invert_y", "on")
    m.update(lk)
    c.ok(m.x("look") == 6.0 and m.y("look") == 4.0, "invert_y on: (6, 4)")

    # ---- contexts: the menu blocks move and fire, confirm lives only in the menu; a key held at the push is ignored until let go
    var cx = ActionMap.parse(MAP)
    c.ok(cx.context() == "gameplay", "the first declared context is at the bottom")
    cx.update(held("KeyW"))
    c.ok(cx.y("move") == 1.0, "gameplay: W moves")
    cx.update(pressed("Enter"))
    c.ok(not cx.pressed("confirm"), "gameplay: Enter does not confirm (confirm is a menu action)")
    var f1 = InputFrame()
    f1.press(key_code("KeyF"))
    cx.update(f1)
    c.ok(cx.pressed("fire"), "gameplay: F fires")
    cx.push_context("menu")
    var f2 = InputFrame()
    f2.hold(key_code("KeyF"))
    f2.hold(key_code("KeyW"))
    f2.press(key_code("Enter"))
    cx.update(f2)
    c.ok(cx.y("move") == 0.0 and not cx.down("fire") and cx.released("fire"), "menu: move and fire blocked; fire, held at the push, is released")
    c.ok(cx.pressed("confirm"), "menu: Enter confirms")
    c.ok(cx.down("crouch") == False and cx.context() == "menu", "menu: an action the menu does not block still reads (crouch not pressed)")
    var f3 = InputFrame()
    f3.hold(key_code("KeyF"))
    cx.update(f3)
    _ = cx.pop_context()
    cx.update(f3)
    c.ok(not cx.down("fire") and not cx.pressed("fire"), "back in gameplay with F still held from the menu: no fire until F is let go")
    cx.update(InputFrame())
    cx.update(pressed("KeyF"))
    c.ok(cx.pressed("fire"), "a fresh F press fires again")
    cx.push_context("console")
    cx.update(pressed("KeyC"))
    c.ok(not cx.pressed("crouch") and not cx.pressed("confirm"), "console (block=*): nothing under it reads")
    _ = cx.pop_context()
    c.ok(not cx.pop_context(), "the bottom context cannot be popped")
    var raised = False
    try:
        cx.push_context("nowhere")
    except:
        raised = True
    c.ok(raised, "an unknown context raises")
    var over = False
    var lone = ActionMap.parse("ludens-actions 1\ncontext a\ncontext b\ncontext c over=b\naction x button\nbind x key:KeyX\n")
    try:
        lone.push_context("c")
    except:
        over = True
    c.ok(over, "a context pushed without its over= context live raises")

    # ---- per-action buffer through GameInput: a fire press 3 frames before the game can act is taken once
    var ctl = Controls(ActionMap.parse(MAP))
    var none = PointerState()
    var inp = ctl.poll_input(pressed("KeyF"), none)
    ctl.apply(inp)
    var got = 0
    for k in range(6):
        var g = ctl.poll_input(InputFrame(), none)
        if k == 2 and g.take("fire"):
            got += 1
        if k > 2 and g.take("fire"):
            got += 10
        ctl.apply(g)
    c.ok(got == 1, "buffer_ms=80: a press is taken 3 frames (50 ms) later, once (" + String(got) + ")")
    inp = ctl.poll_input(pressed("KeyF"), none)
    ctl.apply(inp)
    var late = False
    for _ in range(5):
        var g = ctl.poll_input(InputFrame(), none)
        late = g.take("fire")
        ctl.apply(g)
    c.ok(not late, "5 frames (83 ms) later the 80 ms window is over")
    var ctx_in = ctl.poll_input(InputFrame(), none)
    ctx_in.push_context("menu")
    ctl.apply(ctx_in)
    c.ok(ctl.poll_input(InputFrame(), none).context == "menu", "GameInput.push_context takes effect after the step")

    # ---- profile: player settings round trip; an old profile with no settings still loads; bad values are skipped
    var p = ActionMap.parse(MAP)
    p.set_option("sprint", "toggle", "on")
    p.set_option("look", "invert_y", "on")
    p.set_option("look", "sensitivity", "1.5")
    var text = p.profile()
    c.ok(text == "ludens-profile 1\nset look.invert_y on\nset look.sensitivity 1.5\nset sprint.trigger toggle\n", "profile writes the settings that differ: " + text.replace("\n", " | "))
    var q = ActionMap.parse(MAP)
    var probs = q.load_profile(text)
    c.ok(len(probs) == 0 and q.profile() == text, "a second map reads it back to the same profile")
    var old = ActionMap.parse(MAP)
    probs = old.load_profile("ludens-profile 1\nset fire.main key:KeyG\n")
    c.ok(len(probs) == 0 and old.profile() == "ludens-profile 1\nset fire.main key:KeyG\n", "an old profile (bindings only) loads as before")
    probs = old.load_profile("ludens-profile 1\nset look.invert_y maybe\nset sprint.trigger sometimes\nset look.sensitivity 99\n")
    c.ok(len(probs) == 3, "three bad setting rows are skipped and named (" + String(len(probs)) + ")")
    q.update(pressed("ShiftLeft"))
    c.ok(q.pressed("sprint") and q.down("sprint"), "the loaded toggle setting acts: one tap turns sprint on")
    q.reset_options()
    c.ok(q.profile() == "ludens-profile 1\n", "reset_options gives the map's settings back")

    # ---- replay: the same sequence through a fresh map gives the same per-frame states, bit for bit
    var runs = List[String]()
    for _ in range(2):
        var r = ActionMap.parse(MAP)
        var s = String()
        for k in range(120):
            var f = InputFrame()
            if k % 7 == 0:
                f.press(key_code("KeyC"))
            if k % 11 < 6:
                f.hold(key_code("ShiftLeft"))
            if k % 13 == 0 or k % 13 == 4:
                f.press(key_code("Space"))
            f.set_axis(0, 5, Float64(k % 10) / 10.0)
            r.update(f)
            s += String(Int(r.down("crouch"))) + String(Int(r.down("sprint"))) + String(Int(r.pressed("dodge"))) + String(Int(r.down("brake")))
        runs.append(s^)
    c.ok(runs[0] == runs[1] and runs[0].byte_length() == 480, "toggle, hold, double and hysteresis replay bit for bit over 120 frames")

    print("input_triggers:", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("input_triggers: " + String(c.failed) + " checks failed")
