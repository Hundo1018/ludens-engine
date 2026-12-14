package dev.ludens.shell;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

/** shell/android's VirtualPad (plain Java, no Android classes) under the JDK: the tap rules vpad.ts has, so the two pads
 *  agree. Run by scripts/test_virtualpad_java.py. */
public final class VirtualPadTest {
    static int passed, failed;

    static void ok(boolean cond, String label) {
        if (cond) passed++; else failed++;
        System.out.println("  [" + (cond ? "PASS" : "FAIL") + "] " + label);
    }

    public static void main(String[] args) {
        List<String> log = new ArrayList<>();
        VirtualPad.Sink sink = new VirtualPad.Sink() {
            public void key(int code, boolean down) { log.add((down ? "+" : "-") + code); }
            public void look(float dx, float dy) { log.add("look"); }
            public void lookEnd() { log.add("end"); }
            public void axis(int axis, float value) { log.add("a" + axis + "=" + value); }
            public void tap(float x, float y) { log.add("tap " + (int) x + "," + (int) y); }
        };
        VirtualPad.Placement at = new VirtualPad.Placement(36, Float.NaN, Float.NaN, 36);
        VirtualPad pad = new VirtualPad(Arrays.asList(new VirtualPad.StickSpec("move", 56, 0.2f, 0, 1, at)),
            new ArrayList<>(), true, sink);

        // a short tap on the stick's zone (the consent screen's Send is drawn there): a tap at its start, no axis
        pad.stickDown("move", 1, 220, 270, 1000);
        pad.move(1, 224, 272); // 4.5 dp: inside TAP_DP and the dead zone
        pad.up(1, 1080, false);
        ok(String.join(" ", log).equals("tap 220,270"), "a short tap on the stick's zone is a tap at its start: " + log);
        log.clear();
        pad.stickDown("move", 2, 220, 270, 2000);
        pad.up(2, 2300, false); // longer than TAP_MS
        pad.stickDown("move", 3, 220, 270, 3000);
        pad.move(3, 240, 270); // 20 dp: a push of the stick
        pad.move(3, 220, 270); // and back
        pad.up(3, 3100, false);
        pad.stickDown("move", 4, 220, 270, 4000);
        pad.up(4, 4050, true);
        pad.stickDown("move", 5, 220, 270); // no time: never a tap
        pad.up(5, 0, false);
        ok(log.stream().noneMatch(e -> e.startsWith("tap")),
            "a long press, a push that came back, a cancelled touch and an untimed touch are not taps: " + log);
        log.clear();
        // the look area keeps its rule
        pad.lookDown(6, 500, 100, 5000);
        pad.up(6, 5100, false);
        ok(String.join(" ", log).equals("end tap 500,100"), "a short tap on no control: look ends, then a tap: " + log);

        System.out.println("VirtualPadTest: " + passed + " / " + (passed + failed) + " checks");
        System.exit(failed == 0 ? 0 : 1);
    }
}
