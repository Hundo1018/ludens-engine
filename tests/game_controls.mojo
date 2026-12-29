"""The controls (game/controls.mojo): held keys become movement, edges become one-shot actions, the camera turns
only while the left button is held, by what the pointer moved after the press. Native only: `pixi run -e wasm test-game`."""
from game.action_map import InputFrame, key_code
from game.controls import Controls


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


def main() raises:
    var c = Check()
    var ctl = Controls()

    var k = InputFrame()
    k.hold(key_code("KeyW"))
    k.hold(key_code("KeyD"))
    var i = ctl.poll(k)
    c.ok(i.forward == 1 and i.right == 1 and not i.jump, "W + D: forward and right")

    k.hold(key_code("KeyS"))
    k.hold(key_code("KeyA"))
    i = ctl.poll(k)
    c.ok(i.forward == 0 and i.right == 0, "opposite keys cancel")

    var e = InputFrame()
    e.press(key_code("Space"))
    e.press(key_code("KeyP"))
    e.press(key_code("KeyR"))
    i = ctl.poll(e)
    c.ok(i.jump and i.pause and i.restart, "edges pass through")
    i = ctl.poll(InputFrame())
    c.ok(not i.jump and not i.pause and not i.restart, "an edge lasts one frame because the frame is rebuilt each time")

    # the first frame with movement counts (#379); what the pointer moved before the press does not
    var look = Controls()
    var m = InputFrame()
    m.mouse_down[0] = True
    m.mouse_edge[0] = True
    m.mouse_dx = 640
    m.mouse_dy = 360
    m.mouse_press_dx[0] = 640
    m.mouse_press_dy[0] = 360
    i = look.poll(m)
    c.ok(i.look_dx == 0 and i.look_dy == 0, "a pointer that jumps to where it presses is not a camera turn")
    m.mouse_dx = 645
    i = look.poll(m)
    c.ok(i.look_dx == 5 and i.look_dy == 0, "5 px on in the same frame is")
    m.mouse_edge[0] = False
    m.mouse_press_dx[0] = 0
    m.mouse_press_dy[0] = 0
    m.mouse_dx = 12
    m.mouse_dy = -4
    i = look.poll(m)
    c.ok(i.look_dx == 12 and i.look_dy == -4, "after that, a drag with the button held turns the camera")
    m.mouse_down[0] = False
    i = look.poll(m)
    c.ok(i.look_dx == 0 and i.look_dy == 0, "moving the pointer without the button does not turn it")

    var fresh = Controls()
    m.mouse_down[0] = True
    m.mouse_dx = 30
    i = fresh.poll(m)
    c.ok(i.look_dx == 30, "a fresh map's first frame of a drag turns the camera (a phone's first look drag)")

    print("game_controls:", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("game_controls: " + String(c.failed) + " checks failed")
