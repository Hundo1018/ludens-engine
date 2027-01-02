#!/usr/bin/env python3
"""Mutation checks for the input action map (ludens-engine #117), staged scenes (#165), quests as text (#161), bug reports (#156), debug drawing (#314) and a game's look (#321): break one behaviour at a time and confirm the test that covers it fails.

    pixi run -e wasm python3 scripts/mutation_check.py              # every mutation
    pixi run -e wasm python3 scripts/mutation_check.py dead-zone    # one, by name
    pixi run -e wasm python3 scripts/mutation_check.py --list

Each mutation replaces one exact string in one file, runs the named test command, expects a non-zero exit and at least one
`[FAIL]` line, and puts the file back (also on Ctrl-C). Exit 1 if a mutation is not caught or its text is not found."""
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
NATIVE = ["python3", "scripts/test_native.py", "action_map"]
DEMO = ["python3", "scripts/test_native.py", "demo_mode"]
SAVE = ["python3", "scripts/test_native.py", "game_save"]
INPUT_PATH = ["python3", "scripts/test_native.py", "input_path"]
STAGING = ["python3", "scripts/test_native.py", "staging_physics"]
QUEST = ["python3", "scripts/test_native.py", "quest_text"]
BUG = ["python3", "scripts/test_native.py", "bug_report"]
LINES = ["python3", "scripts/test_native.py", "lines"]
LINES_GPU = ["python3", "scripts/test_native.py", "lines_native"]
LOOK = ["python3", "scripts/test_native.py", "look"]
ENV = ["python3", "scripts/test_native.py", "env_map"]
ENV_GPU = ["python3", "scripts/test_native.py", "env_map_native"]
LOOK_GPU = ["python3", "scripts/test_native.py", "look_native"]
SOUND = ["python3", "scripts/test_audio.py", "sound_out"]
BUILD = ["bash", "scripts/build_wasm.sh"]
E2E = ["bash", "-c", "bash scripts/build_wasm.sh > /dev/null && python3 scripts/test_input.py"]
BUG_APP = ["bash", "-c", "bash scripts/build_wasm.sh > /dev/null && python3 scripts/test_bug_report_app.py"]

# name: (file, old, new, test command, what the test must report)
MUTATIONS = {
    "dead-zone": ("game/action_map.mojo", "var t = (m - deadzone) / span if span > 0.0 else 1.0", "var t = m", NATIVE, "dead zone is not subtracted"),
    "radial": ("game/action_map.mojo", "var m = sqrt(x * x + y * y)\n    if m <= deadzone", "var m = abs(x) if abs(x) > abs(y) else abs(y)\n    if m <= deadzone", NATIVE, "dead zone per axis, not radial"),
    "curve": ("game/action_map.mojo", "var out = pow(t, curve) if curve != 1.0 else t", "var out = t", NATIVE, "the response curve is ignored"),
    "conflict": ("game/action_map.mojo", "                if sb.b.same_source(b):\n                    var nm", "                if False:\n                    var nm", NATIVE, "conflicts are never reported"),
    "profile-apply": ("game/action_map.mojo", "            self.actions[ai].bindings = kept^\n        return problems^", "        return problems^", NATIVE, "load_profile applies nothing"),
    "profile-write": ("game/action_map.mojo", "                if now != was:", "                if False:", NATIVE, "profile() writes nothing"),
    "pad-button": ("game/action_map.mojo", "return PAD_BUTTON_BASE + PAD_BUTTON_STRIDE * device + button", "return PAD_BUTTON_BASE + button", NATIVE, "device offset of a pad button is lost"),
    "buffer": ("game/action_map.mojo", "self.left_ms = window_ms if window_ms > 0.0 else 0.0", "self.left_ms = 0.0", NATIVE, "the buffer window is ignored"),
    "demo-buffer": ("game/demo_mode.mojo", "self.jump_buffer.press(Float64(intent.jump_buffer_ms))", "self.jump_buffer.press(0.0)", DEMO, "the demo game ignores the window"),
    "save-buffer": ("game/demo_mode.mojo", "        self.jump_buffer.left_ms = left_ms\n", "", SAVE, "a save drops the pending jump press"),
    "migrate-bytes": ("game/demo_mode.mojo", "        for _ in range(9):\n            out.append(0)\n", "        for _ in range(8):\n            out.append(0)\n", SAVE, "the 1 -> 2 migration inserts 8 bytes, not 9"),
    "axis-sign": ("game/data/demo.actions", "bind move.y -pad:a1", "bind move.y pad:a1", NATIVE, "stick up moves backward"),
    "profile-restore": ("app/profile.mojo", "self.problems = len(actions.load_profile(text))", "self.problems = 0", E2E, "the app never applies the saved profile"),
    "profile-save": ("app/main.mojo", "        _ = a[].profile.save(a[].controls.actions.profile())\n        return 0", "        return 0", E2E, "the app never saves the profile"),
    "press-offset": ("app/controls.mojo", "self.press_dx[k] = input.mouse_dx", "self.press_dx[k] = 0.0", INPUT_PATH, "a tap far from the last one turns the camera"),
    "bug-dt": ("game/bug_report.mojo", "_ = loop.advance_input(game, f.input, f.dt)", "_ = loop.advance_input(game, f.input, 1.0 / 60.0)", BUG, "the replay ignores the recorded frame times"),
    "bug-clock": ("game/bug_report.mojo", "    loop.set_loop_clock(report.clock)\n", "", BUG, "the time left over at the snapshot is lost"),
    "bug-vars": ("game/bug_report.mojo", "    for v in report.vars:\n        run_line(game, v)\n", "", BUG, "a console variable older than the window is lost"),
    "bug-vars-reset": ("game/bug_report.mojo", "    for v in report.vars_before:\n        run_line(game, v)\n", "", BUG, "a console variable set before the last reset is lost"),
    "bug-tail": ("game/bug_report.mojo", "    for c in report.tail:\n        run_line(game, c)\n", "", BUG, "what ran after the last frame is lost"),
    "bug-failed": ("game/bug_report.mojo", "while frames.left > (1 if report.error.byte_length() > 0 else 0):", "while frames.left > 0:", BUG, "a failed report runs into the failed frame"),
    "bug-held-input": ("app/main.mojo", "        a[].touches.release_all()\n    elif on == 0:", "    elif on == 0:", BUG_APP, "a finger stays down while the game is held"),
    "bug-autosave": ("app/main.mojo", "        if self.bug.loaded:\n            return False\n", "", BUG_APP, "an opened report overwrites the player's autosave"),
    "staging-stop": ("game/staging.mojo", "                if not b.release:  # a", "                if False:  # a", STAGING, "a kinematic body drifts on after its tracks end"),
    "staging-events": ("game/staging.mojo", "        for e in fired:\n            self.events.append(StageEvent(i, .sequence, e.event, self.tick_no))", "        for e in fired:\n            if not self.fast:\n                self.events.append(StageEvent(i, .sequence, e.event, self.tick_no))", STAGING, "a skip drops the events that change the world"),
    "staging-sounds": ("game/staging.mojo", "            if not self.fast:\n                self.events.append(StageEvent(i, .sound", "            if True:\n                self.events.append(StageEvent(i, .sound", STAGING, "skipped ticks play their sounds"),
    "staging-line": ("game/staging.mojo", "        for i in self.until:\n            if not self.ended[i]:\n                return False\n        return True", "        return self.done()", STAGING, "skipping a line skips the scene"),
    "line-width": ("app/line_pass.mojo", "clamp(in.size.y + 0.5 - d, 0.0, 1.0)", "clamp(in.size.y + 1.5 - d, 0.0, 1.0)", LINES_GPU, "lines are 2 px too wide"),
    "line-near": ("app/line_pass.mojo", "  va = va + whole * t0;", "  va = va;", LINES_GPU, "a line from behind the camera is not cut"),
    "line-bias": ("app/line_pass.mojo", "let z = max(v.z * (1.0 - pull), near);", "let z = max(v.z * 0.999, near);", LINES_GPU, "a line on a floor loses half its width"),
    "line-hidden": ("app/line_pass.mojo", "CullMode.none, False, DepthTest.greater, samples,", "CullMode.none, False, DepthTest.always, samples,", LINES_GPU, "the visible part of a ghost line is drawn twice"),
    "line-group": ("app/line_pass.mojo", "rpass.draw(UInt32(6), n2, UInt32(0), n0 + n1)", "rpass.draw(UInt32(6), n2, UInt32(0), n0)", LINES_GPU, "lines on top start at the wrong segment"),
    "debug-removed": ("game/debug_draw.mojo", "            if sc.bset.is_removed(i):\n                continue\n", "", LINES, "a removed body is drawn"),
    "debug-shared-edge": ("game/debug_draw.mojo", "                    if key not in seen:", "                    if True:", LINES, "an edge of two triangles is drawn twice"),
    "debug-compound-turn": ("game/debug_draw.mojo", "pos + rot.rotate(cs.kid_pos[k])", "pos + cs.kid_pos[k]", LINES, "a compound's children do not turn with it"),
    "debug-atomic": ("game/lines.mojo", "        var next = self\n        var i = 0", "        self._set_all(False)\n        var next = self\n        var i = 0", LINES, "a refused line changes what is on"),
    "line-finite": ("game/lines.mojo", "ok = ok and isfinite(a[k]) and isfinite(b[k])", "ok = ok and isfinite(a[k])", LINES, "an end that is no number is kept"),
    "env-mirror": ("game/env_map.mojo", "atan2(Float64(d[0]), Float64(-d[2]))", "atan2(Float64(-d[0]), Float64(-d[2]))", ENV, "the photo is mirrored left to right"),
    "env-old-runs": ("game/hdr_image.mojo", "            shift += 8\n", "", ENV, "a long old run is read short"),
    "env-exposure": ("game/hdr_image.mojo", "            exposure *= e\n", "            exposure = e\n", ENV, "only the last EXPOSURE counts"),
    "env-blur": ("game/env_map.mojo", "    var a = rough * rough\n", "    var a = rough\n", ENV, "reflections blurrier than the lights' highlights"),
    "env-weight": ("game/env_map.mojo", "l[3]) * l[2]", "l[3])", ENV, "the blurred levels are darker or brighter than the photo"),
    "env-sky": ("app/wgsl.mojo", "  if lights.env_top.w > 1.5 { return env_photo(wpos - cam.eye.xyz, 0.0); }\n", "", ENV_GPU, "the sky stays a gradient"),
    "env-dropped": ("app/render_res.mojo", "        self._drop_env_map()\n        for k in range(9):", "        for k in range(9):", ENV_GPU, "a photo taken back stays in memory"),
    "env-restart": ("game/look.mojo", "            swap(next.env_map, self.env_map)\n", "", ENV_GPU, "a restart loses the photo"),
    "env-lean": ("app/wgsl.mojo", "mix(r, n, q * q)", "r", ENV_GPU, "rough metal glows at its rim"),
    "env-ambient": ("app/wgsl.mojo", "  if lights.env_top.w > 1.5 { return env_photo(n, lights.env_hor.w); }\n", "", ENV_GPU, "a small sun lights the side turned away from it"),
    "look-lights-kept": ("app/look_apply.mojo", "if len(points) + len(r.res.points) > 0:", "if len(points) > 0:", LOOK_GPU, "lamps that are gone stay lit"),
    "look-sun-kept": ("app/look_apply.mojo", "            r.res.reset_sun(device)\n", "", LOOK_GPU, "a sun taken back goes on shining"),
    "look-again": ("app/look_apply.mojo", "            self.rev = look.rev\n", "", LOOK_GPU, "every table is uploaded every frame"),
    "look-box": ("app/look_apply.mojo", "sun_shadow_vp(to_sun, b.centre, b.half_extent, b.depth), True)\n            self.cascades = None", "sun_shadow_vp(to_sun, b.centre, b.half_extent, b.depth), True)", LOOK_GPU, "the same cascades after a box do not come back"),
    "look-fits": ("app/look_apply.mojo", " or Int(r.textures.layers) < look.texture_layers()", "", LOOK_GPU, "a layer the renderer has no room for"),
    "look-small-texture": ("game/look.mojo", "((y // 2) * side + x // 2) * 4", "((y % side) * side + x % side) * 4", LOOK, "a smaller texture is tiled, not enlarged"),
    "sound-waits": ("app/sound_apply.mojo", "            m.music.request(id.value(), out.layers)\n            out.music_asked = False\n            out.layers_asked = False", "            m.music.request(id.value(), out.layers)\n        out.music_asked = False\n        out.layers_asked = False", SOUND, "music asked for before its file never starts"),
    "sound-ended": ("app/sound_apply.mojo", "Bool(id) and m.streams[id.value()].playing", "Bool(id)", SOUND, "a stream that ended counts as playing"),
    "look-taken-back": ("app/look_apply.mojo", "(held.atmosphere and not look.atmosphere) or ", "", LOOK_GPU, "the old scene's sky stays after a restart"),
    "look-no-pass": ("app/look_apply.mojo", "comptime if P.SHADOW:", "comptime if True:", LOOK_GPU, "a shadow no pass draws darkens the sun"),
    "look-nan": ("app/look_apply.mojo", "    if isfinite(v):\n", "    if True:\n", LOOK_GPU, "a post number that is not finite reaches the shader"),
    "look-after": ("game/look.mojo", "        self.sun_rev += rev\n", "", LOOK, "a new Look inside `look` is taken for the old one"),
    "sound-back": ("app/sound_apply.mojo", "            m.set_bus_db(b, was.bus_db[b].value())\n", "            pass\n", SOUND, "a restart keeps the old game's bus levels"),
    "sound-layer-page": ("app/sound_apply.mojo", "        elif out.layers_asked and m.music.current >= 0:", "        elif False:", SOUND, "a layer of the page's own track is ignored"),
    "axis-event": ("app/controls.mojo", "f.axes[d * MAX_AXES + a] = input.get_axis(Int32(d), Int32(a))", "f.axes[d * MAX_AXES + a] = 0.0", INPUT_PATH, "axes never reach the map"),
    "quest-next": ("game/quest_text.mojo", "st.next = i + 1 if i + 1 < len(stages) else -1", "st.next = -1", QUEST, "a stage ends the quest instead of going on"),
    "quest-branch": ("game/quest_text.mojo", "stages[j.stage].branches.append(Branch(j.objective, to))", "stages[j.stage].branches.append(Branch(j.objective, -1))", QUEST, "every branch ends the quest"),
    "quest-key": ("game/quest_text.mojo", "if key == auto and _split_key(t) == \"\" else", "if key == auto else", QUEST, "a text that ends like a key loses its end on the round trip"),
    "quest-marker": ("game/quest_text.mojo", "(\" @\" + String(o.marker) if o.marker >= 0 else String())", "String()", QUEST, "write drops the map marker"),
}


def run(cmd: list[str]) -> tuple[int, str]:
    p = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, check=False)
    return p.returncode, p.stdout + p.stderr


def main(argv: list[str]) -> int:
    if "--list" in argv:
        for name, (path, _, _, _, what) in MUTATIONS.items():
            print(f"{name:14} {path}: {what}")
        return 0
    names = argv or list(MUTATIONS)
    bad = 0
    for name in names:
        if name not in MUTATIONS:
            sys.exit(f"mutation_check: no mutation {name!r}; --list shows them")
        path, old, new, cmd, what = MUTATIONS[name]
        f = ROOT / path
        original = f.read_text()
        if original.count(old) != 1:
            print(f"[ERROR] {name}: the text to mutate occurs {original.count(old)} times in {path}")
            bad += 1
            continue
        try:
            f.write_text(original.replace(old, new))
            if path.endswith(".actions"):
                run(["python3", "scripts/gen_actions.py"])  # the tests read the embedded copy
            rc, out = run(cmd)
        finally:
            f.write_text(original)
            if cmd is E2E or cmd is BUG_APP:
                run(BUILD)  # build/app.wasm must not stay mutated
        fails = [l.strip() for l in out.splitlines() if "[FAIL]" in l]
        if path.endswith(".actions"):
            run(["python3", "scripts/gen_actions.py"])  # keep the embedded copy in step with the restored file
        if rc != 0 and fails:
            print(f"[caught] {name} ({what}): {len(fails)} failing checks, first: {fails[0]}")
        else:
            print(f"[MISSED] {name} ({what}): exit {rc}, {len(fails)} failing checks")
            bad += 1
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
