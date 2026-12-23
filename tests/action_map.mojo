# tier: unit
"""The action map (game/action_map.mojo, ludens-engine #117): parsing with line-numbered errors, analog sticks through a
radial dead zone and a response curve, physical key codes, rebinding with conflict detection, a profile saved to a file
and restored by a fresh map, the input buffer window, and prompt keys. Standard library plus the game's own files; native only:
`pixi run -e wasm test-game`."""
from game.action_map import (
    ActionMap, InputDevice, InputBuffer, InputFrame, Slot, VPAD_DEVICE, key_code, key_name, pad_button_key,
    parse_source, shape_stick, label_key,
)
from game.controls import Controls
from game.demo_actions import DEMO_ACTIONS_TEXT
from game.input_strings import input_localizer, prompt_text
from std.math import sqrt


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


def near(a: Float64, b: Float64) -> Bool:
    return abs(a - b) < 1.0e-9


def parse_fails(text: String, contains: String) -> Bool:
    try:
        _ = ActionMap.parse(text)
    except e:
        return contains in String(e)
    return False


def demo() raises -> ActionMap:
    return ActionMap.parse(DEMO_ACTIONS_TEXT)


def main() raises:
    var c = Check()

    # --- the editor's keys (step 9): the web table (shell/web/keys.ts) has the same codes
    c.ok(key_code("Delete") == 261 and key_code("F5") == 294 and key_code("MetaLeft") == 343, "Delete 261, F5 294, MetaLeft 343 (GLFW codes)")
    c.ok(key_name(261) == "Delete" and key_name(294) == "F5" and key_name(343) == "MetaLeft", "and back to their names")
    c.ok(key_code("Home") == 268 and key_code("End") == 269 and key_name(268) == "Home" and key_name(269) == "End", "Home 268 and End 269, as in shell/web/keys.ts")

    # --- the asset: the file on disk is the text the game embeds, and it parses
    var m = demo()
    c.ok(len(m.actions) == 7, "the demo map has 7 actions: move, look, jump, pause, restart, licenses, privacy")
    c.ok(near(m.buffer_ms("jump"), 100.0) and near(m.actions[m.index("move").value()].deadzone, 0.2), "buffer_ms and deadzone come from the asset (100 and 0.2)")
    var on_disk = String()
    with open("game/data/demo.actions", "r") as f:
        on_disk = f.read()
    c.ok(on_disk == DEMO_ACTIONS_TEXT, "game/demo_actions.mojo embeds game/data/demo.actions byte for byte")

    # --- errors name the line
    c.ok(parse_fails("nope\n", "1: the first row must be"), "a wrong header is refused")
    c.ok(parse_fails("ludens-actions 1\naction jump button\nbind jump key:Banana\n", "3: `Banana` is not a key name"), "an unknown key names line 3")
    c.ok(parse_fails("ludens-actions 1\nbind jump key:Space\n", "2: `jump` is not an action"), "a bind before its action is refused")
    c.ok(parse_fails("ludens-actions 1\naction move stick\nbind move.x key:KeyA\n", "3: slot `x` takes an axis"), "a key on an analog slot is refused")
    c.ok(parse_fails("ludens-actions 1\naction a button\naction a button\n", "3: action `a` is defined twice"), "a duplicate action is refused")
    c.ok(parse_fails("ludens-actions 1\naction s stick deadzone=1\n", "2: deadzone"), "a dead zone of 1 is refused")

    # --- physical key codes: a binding is a position name, never the character on the keycap
    var i = Controls()
    var f = InputFrame()
    f.hold(key_code("KeyW"))  # on an AZERTY board the key labelled Z sends code KeyW (DOM KeyboardEvent.code), the same GLFW 87
    var intent = i.poll(f)
    c.ok(key_code("KeyW") == 87 and intent.forward == 1, "the key at W's position moves forward (AZERTY sends KeyW for the key labelled Z)")
    f = InputFrame()
    f.hold(key_code("KeyZ"))  # on AZERTY this is the key labelled W; QWERTY's Z position is not a move key
    intent = i.poll(f)
    c.ok(intent.forward == 0 and intent.right == 0, "the key at Z's position does nothing by default")

    # --- digital movement is what it was: unit steps, two keys are (1, 1), opposite keys cancel
    f = InputFrame()
    f.hold(key_code("KeyW"))
    f.hold(key_code("KeyD"))
    intent = i.poll(f)
    c.ok(intent.forward == 1 and intent.right == 1, "W + D: forward 1 and right 1, not normalised")
    f.hold(key_code("KeyS"))
    f.hold(key_code("KeyA"))
    intent = i.poll(f)
    c.ok(intent.forward == 0 and intent.right == 0, "opposite keys cancel")

    # --- analog: dead zone and curve, checked against hand-computed values
    var s0 = shape_stick(0.1, 0.1, 0.2, 1.0)
    c.ok(s0[0] == 0.0 and s0[1] == 0.0, "(0.1, 0.1) has length 0.141, inside the 0.2 dead zone: zero")
    var s1 = shape_stick(0.6, 0.0, 0.2, 1.0)
    c.ok(near(s1[0], 0.5) and s1[1] == 0.0, "0.6 with dead zone 0.2: (0.6 - 0.2) / 0.8 = 0.5")
    var s2 = shape_stick(0.6, 0.0, 0.2, 2.0)
    c.ok(near(s2[0], 0.25), "the same with curve 2: 0.5 ^ 2 = 0.25")
    var d = 0.3 / sqrt(2.0)
    var s3 = shape_stick(d * 2.0, d * 2.0, 0.2, 1.0)  # a diagonal of length 0.6: direction kept, length 0.5
    c.ok(near(s3[0], 0.5 / sqrt(2.0)) and near(s3[1], 0.5 / sqrt(2.0)), "a diagonal keeps its direction: the dead zone is radial, not per axis")
    var s4 = shape_stick(1.0, 1.0, 0.2, 1.0)
    c.ok(near(s4[0], 1.0 / sqrt(2.0)) and near(s4[1], 1.0 / sqrt(2.0)), "a corner (1, 1) is clamped to length 1")
    # --- an axis fed through the real map: pad left stick, y is down in the pad API and forward in the intent
    f = InputFrame()
    f.set_axis(0, 0, 0.6)
    f.set_axis(0, 1, 0.0)
    intent = i.poll(f)
    c.ok(near(Float64(intent.right), 0.5) and intent.forward == 0, "pad axis 0 = 0.6 is right = 0.5")
    f = InputFrame()
    f.set_axis(0, 1, -1.0)
    intent = i.poll(f)
    c.ok(near(Float64(intent.forward), 1.0), "pad axis 1 = -1 (stick up) is forward = 1")
    f = InputFrame()
    f.set_axis(0, 0, 0.14)
    f.set_axis(0, 1, 0.14)
    intent = i.poll(f)
    c.ok(intent.forward == 0 and intent.right == 0, "a stick resting at (0.14, 0.14), length 0.198, is inside the dead zone: no drift")
    f = InputFrame()
    f.set_axis(VPAD_DEVICE, 0, -1.0)
    intent = i.poll(f)
    c.ok(near(Float64(intent.right), -1.0), "the on-screen pad's stick (device 3) moves left")
    f = InputFrame()
    f.set_axis(1, 0, 1.0)  # the second gamepad
    intent = i.poll(f)
    c.ok(near(Float64(intent.right), 1.0), "a second gamepad works too")

    # --- gamepad buttons arrive as key codes
    f = InputFrame()
    f.press(pad_button_key(0, 0))
    intent = i.poll(f)
    c.ok(intent.jump, "pad button 0 jumps")
    f = InputFrame()
    f.press(pad_button_key(1, 0))
    intent = i.poll(f)
    c.ok(intent.jump, "button 0 of the second gamepad jumps")
    f = InputFrame()
    f.press(pad_button_key(3, 0))
    intent = i.poll(f)
    c.ok(intent.jump, "the on-screen pad's button 0 jumps")
    f = InputFrame()
    f.hold(pad_button_key(0, 12))
    intent = i.poll(f)
    c.ok(intent.forward == 1, "d-pad up (button 12) moves forward")

    f = InputFrame()
    f.press(420)  # the wire number itself (shell/web/pad.ts): 400 + 20 * 1 + 0
    intent = i.poll(f)
    c.ok(intent.jump, "key code 420 is button 0 of the second gamepad")
    f = InputFrame()
    f.press(460)  # 400 + 20 * 3 + 0
    intent = i.poll(f)
    c.ok(intent.jump, "key code 460 is button 0 of the on-screen pad")
    f = InputFrame()
    f.press(409)  # button 9 of the first gamepad: Start, which pauses
    intent = i.poll(f)
    c.ok(intent.pause and not intent.jump, "key code 409 is gamepad button 9 (pause), not a jump")

    # --- edges: one frame, whatever is held after
    f = InputFrame()
    f.press(key_code("Space"))
    intent = i.poll(f)
    c.ok(intent.jump and intent.jump_buffer_ms == 100, "Space jumps and carries the demo map's 100 ms window")
    var windowed = Controls(ActionMap.parse("ludens-actions 1\naction jump button buffer_ms=100\nbind jump key:Space\n"))
    intent = windowed.poll(f)
    c.ok(intent.jump and intent.jump_buffer_ms == 100, "a map with buffer_ms=100 puts 100 ms in the Intent")
    f = InputFrame()
    f.hold(key_code("Space"))
    intent = i.poll(f)
    c.ok(not intent.jump, "held Space is not another jump")
    f = InputFrame()
    f.tap(key_code("Space"))
    intent = i.poll(f)
    c.ok(intent.jump, "a press and release inside one frame still jumps")

    # --- rebinding with conflicts
    var r = demo()
    var key_k = parse_source("key:KeyK")
    var none = r.rebind("jump", Slot.main, key_k)
    c.ok(len(none) == 0, "jump to K: no conflict")
    var f2 = InputFrame()
    f2.press(key_code("KeyK"))
    r.update(f2)
    c.ok(r.pressed("jump"), "K now jumps")
    f2 = InputFrame()
    f2.press(key_code("Space"))
    r.update(f2)
    c.ok(not r.pressed("jump"), "Space no longer jumps (the keyboard binding was replaced)")
    f2 = InputFrame()
    f2.press(pad_button_key(0, 0))
    r.update(f2)
    c.ok(r.pressed("jump"), "the gamepad binding of jump is untouched")
    var clash = r.rebind("restart", Slot.main, parse_source("key:KeyK"))
    c.ok(len(clash) == 1 and clash[0] == "jump.main", "restart to K reports the conflict with jump.main")
    c.ok(r.prompt_source("restart", Slot.main, InputDevice.key) == "input.key.key_r", "a refused rebind changes nothing: restart keeps R")
    f2 = InputFrame()
    f2.press(key_code("KeyR"))
    r.update(f2)
    c.ok(r.pressed("restart"), "R still restarts after the refused rebind")
    var taken = r.rebind("restart", Slot.main, parse_source("key:KeyK"), True)
    c.ok(len(taken) == 0, "with take = True restart gets K")
    f2 = InputFrame()
    f2.press(key_code("KeyK"))
    r.update(f2)
    c.ok(r.pressed("restart") and not r.pressed("jump") and not r.has_binding("jump", Slot.main, InputDevice.key), "K now restarts and no longer jumps; jump has no keyboard key")
    var inside = r.rebind("move", Slot.up, parse_source("key:KeyS"))
    c.ok(len(inside) == 1 and inside[0] == "move.down", "up to S conflicts with the same action's down slot")
    var wrong = False
    try:
        _ = r.rebind("move", Slot.x, parse_source("key:KeyJ"))
    except e:
        wrong = True
    c.ok(wrong, "a key on the analog slot x raises")
    r.reset()
    f2 = InputFrame()
    f2.press(key_code("Space"))
    r.update(f2)
    c.ok(r.pressed("jump"), "reset puts the default back")

    # --- a profile: rebind, save to a file, start over, load, check
    var p = demo()
    c.ok(p.profile() == "ludens-profile 1\n", "a map on its defaults has an empty profile")
    _ = p.rebind("jump", Slot.main, parse_source("key:KeyJ"))
    _ = p.rebind("move", Slot.up, parse_source("key:KeyI"))
    var text = p.profile()
    with open("build/test_actions_profile.txt", "w") as out:
        out.write(text)
    var restarted = demo()  # a new process: defaults again
    var saved = String()
    with open("build/test_actions_profile.txt", "r") as inp:
        saved = inp.read()
    var problems = restarted.load_profile(saved)
    c.ok(len(problems) == 0, "the saved profile loads with no problems")
    var f3 = InputFrame()
    f3.press(key_code("KeyJ"))
    f3.hold(key_code("KeyI"))
    restarted.update(f3)
    c.ok(restarted.pressed("jump") and restarted.y("move") == 1, "after the restart J jumps and I moves forward")
    f3 = InputFrame()
    f3.hold(key_code("KeyW"))
    restarted.update(f3)
    c.ok(restarted.y("move") == 0, "W no longer moves: the profile replaced that slot's keyboard keys")
    c.ok(restarted.profile() == text, "saving again gives the same text")
    var bad_map = demo()
    var bad = bad_map.load_profile("ludens-profile 1\nset jump.main key:KeyQ\nset nothing.main key:KeyX\nset move.up key:KeyS\nset pause.main key:Nope\nset restart key:KeyT\n")
    c.ok(len(bad) == 3, "three bad rows are reported (unknown action, a taken key, an unknown key name); got " + String(len(bad)))
    var ok_rows = demo()
    _ = ok_rows.load_profile("ludens-profile 1\nset jump.main key:KeyQ\nset nothing.main key:KeyX\nset restart key:KeyT\n")
    c.ok(ok_rows.prompt_source("jump", Slot.main, InputDevice.key) == "input.key.key_q" and ok_rows.prompt_source("restart", Slot.main, InputDevice.key) == "input.key.key_t", "the good rows around a bad one still apply")
    var garbage_map = demo()
    c.ok(len(garbage_map.load_profile("garbage\n")) == 1, "a file with the wrong header is one problem and changes nothing")

    # --- take, save, restart: a profile whose row takes a control from a slot whose own row follows it
    var tk = demo()
    var took = tk.rebind("jump", Slot.main, parse_source("key:KeyP"), True)  # KeyP is pause's default key
    c.ok(len(took) == 0, "jump takes KeyP from pause")
    var tk_text = tk.profile()
    var tk_fresh = demo()
    var tk_problems = tk_fresh.load_profile(tk_text)
    c.ok(len(tk_problems) == 0, "the profile after a take loads with no problems (" + String(len(tk_problems)) + ")")
    c.ok(tk_fresh.prompt_source("jump", Slot.main, InputDevice.key) == "input.key.key_p", "after the restart jump is on P")
    c.ok(tk_fresh.prompt_source("pause", Slot.main, InputDevice.key) == "input.key.escape", "and pause keeps Escape, without P")
    var tk_f = InputFrame()
    tk_f.press(key_code("KeyP"))
    tk_fresh.update(tk_f)
    c.ok(tk_fresh.pressed("jump") and not tk_fresh.pressed("pause"), "P jumps and does not pause after the restart")
    c.ok(tk_fresh.profile() == tk_text, "and saves back to the same text")
    # a swap: two takes in a row, then a restart
    var sw = demo()
    _ = sw.rebind("jump", Slot.main, parse_source("key:KeyR"), True)  # jump takes R from restart
    _ = sw.rebind("restart", Slot.main, parse_source("key:Space"), True)  # restart takes Space from nothing (jump left it)
    var sw_fresh = demo()
    c.ok(len(sw_fresh.load_profile(sw.profile())) == 0 and sw_fresh.profile() == sw.profile(), "two takes in a row restore too")
    # a hand-edited profile that really conflicts: two rows set the same key; the later row loses and its slot is back to its defaults
    var clash_map = demo()
    var clash_problems = clash_map.load_profile("ludens-profile 1\nset jump.main key:KeyJ\nset restart.main key:KeyJ\n")
    c.ok(len(clash_problems) == 1 and clash_problems[0].startswith("3:"), "two rows with one key: the later is named and skipped")
    c.ok(clash_map.prompt_source("jump", Slot.main, InputDevice.key) == "input.key.key_j" and clash_map.prompt_source("restart", Slot.main, InputDevice.key) == "input.key.key_r", "the first keeps J and the second is back on R")

    # --- a button bound to an axis reads every gamepad, like a stick does
    var trig = ActionMap.parse("ludens-actions 1\naction fire button\nbind fire pad:a4\n")
    var tf = InputFrame()
    tf.set_axis(1, 4, 0.9)  # the second gamepad's trigger
    trig.update(tf)
    c.ok(trig.pressed("fire") and trig.down("fire"), "a trigger on the second gamepad presses a button bound to pad:a4")
    tf = InputFrame()
    tf.set_axis(1, 4, 0.3)
    trig.update(tf)
    c.ok(trig.released("fire") and not trig.down("fire"), "below the threshold it is released")

    # --- the input buffer
    var b = InputBuffer()
    b.press(100.0)
    b.age(16.0)
    c.ok(b.live(), "a press 16 ms ago is pending")
    for _ in range(5):
        b.age(16.0)
    c.ok(b.live(), "96 ms after the press it is still pending")
    b.age(16.0)
    c.ok(not b.live() and not b.take(), "112 ms after the press it has expired")
    b.press(100.0)
    c.ok(b.take() and not b.take(), "take answers once per press")
    var b0 = InputBuffer()
    b0.press(0.0)
    c.ok(b0.take(), "a press with no window is pending in its own frame")
    b0.press(0.0)
    b0.age(16.0)
    c.ok(not b0.take(), "and is gone in the next")

    # --- prompts: the key to show per device, and its text from a string table
    var loc = input_localizer()
    var pm = demo()
    c.ok(prompt_text(pm, loc, "jump", Slot.main, InputDevice.key) == "Space", "prompt(jump, keyboard) = Space")
    c.ok(prompt_text(pm, loc, "jump", Slot.main, InputDevice.pad) == "A", "prompt(jump, gamepad) = A")
    c.ok(prompt_text(pm, loc, "jump", Slot.main, InputDevice.vpad) == "Jump", "prompt(jump, on-screen pad) = Jump")
    c.ok(prompt_text(pm, loc, "move", Slot.up, InputDevice.key) == "W", "prompt(move up, keyboard) = W")
    _ = pm.rebind("jump", Slot.main, parse_source("key:KeyJ"))
    c.ok(prompt_text(pm, loc, "jump", Slot.main, InputDevice.key) == "J", "after a rebind the prompt shows J")
    pm.key_labels.append("KeyJ=Ü")
    c.ok(prompt_text(pm, loc, "jump", Slot.main, InputDevice.key) == "Ü", "a layout label from the shell replaces the position name")
    c.ok(prompt_text(pm, loc, "pause", Slot.main, InputDevice.pad) == "Start", "prompt(pause, gamepad) = Start")
    c.ok(loc.missing_keys == 0, "no string key was missing")
    c.ok(len(loc.validate()) == 0, "the string table validates (context notes, maximum lengths)")
    c.ok(label_key(parse_source("-pad:a1")) == "input.pad.a1n", "a negated axis has its own label key")

    print("action_map:", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("action_map: " + String(c.failed) + " checks failed")
