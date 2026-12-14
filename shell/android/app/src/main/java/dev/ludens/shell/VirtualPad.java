package dev.ludens.shell;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * Virtual pad core: the parts of shell/web/vpad.ts that the web shell's DEFAULT_PAD uses (sticks sending two axes,
 * buttons, a drag on no control turning the camera), with the same dead zone and the same events. Not ported: sticks
 * as four keys and the look tap key (a short tap on no control or on a stick's zone is a click instead: Sink.tap). State and events only; PadView draws it. Distances are in dp, the CSS pixels of
 * the web version.
 */
final class VirtualPad {
    interface Sink {
        void key(int code, boolean down);
        void look(float dx, float dy); // camera turn in dp; (0, 0) is never sent
        void lookEnd();
        void axis(int axis, float value);
        /** A short tap that started on no control and did not move (TAP_DP, TAP_MS), at its start in dp: the shell
         *  turns it into a click there, so screens drawn by the game (consent, licenses) take a finger (#147). */
        default void tap(float x, float y) { }
    }

    /** Distance in dp from the named edges; NaN = not placed from that edge. */
    static final class Placement {
        final float left, right, top, bottom;
        Placement(float left, float right, float top, float bottom) {
            this.left = left; this.right = right; this.top = top; this.bottom = bottom;
        }
    }

    static final class StickSpec {
        final String id; final float radius, dead; final int axisX, axisY; final Placement at;
        StickSpec(String id, float radius, float dead, int axisX, int axisY, Placement at) {
            this.id = id; this.radius = radius; this.dead = dead; this.axisX = axisX; this.axisY = axisY; this.at = at;
        }
    }

    static final class ButtonSpec {
        final String id, label; final int key; final float size; final Placement at;
        ButtonSpec(String id, int key, String label, float size, Placement at) {
            this.id = id; this.key = key; this.label = label; this.size = size; this.at = at;
        }
    }

    static final class StickState {
        boolean active; float ox, oy, dx, dy, x, y;
    }

    static final float DIAGONAL = (float) Math.sin(Math.PI / 8);
    static final long TAP_MS = 250;
    static final float TAP_DP = 10;

    final List<StickSpec> sticks;
    final List<ButtonSpec> buttons;
    final boolean look;
    private final Sink sink;
    private final Map<Integer, Object[]> owner = new HashMap<>(); // pointer -> {kind, id or look state}
    private final Map<String, StickState> stickState = new HashMap<>();
    private final Map<String, Integer> stickPointer = new HashMap<>();
    private final Map<String, Set<Integer>> buttonPointers = new HashMap<>();
    private final Set<Integer> held = new HashSet<>();
    private Integer looking = null;

    VirtualPad(List<StickSpec> sticks, List<ButtonSpec> buttons, boolean look, Sink sink) {
        this.sticks = sticks; this.buttons = buttons; this.look = look; this.sink = sink;
        for (StickSpec s : sticks) stickState.put(s.id, new StickState());
        for (ButtonSpec b : buttons) buttonPointers.put(b.id, new HashSet<>());
    }

    /** vpad.ts stickVector: offset clamped to the radius, and the vector it stands for. */
    static float[] stickVector(float dx, float dy, float radius, float dead) {
        float len = (float) Math.hypot(dx, dy);
        if (len > radius) { dx = dx / len * radius; dy = dy / len * radius; }
        float held = Math.min(len, radius), mag = held / radius;
        if (held == 0 || mag <= dead) return new float[] {dx, dy, 0, 0};
        float out = (mag - dead) / (1 - dead);
        return new float[] {dx, dy, dx / held * out, dy / held * out};
    }

    StickState stick(String id) { return stickState.get(id); }
    boolean pressed(String id) { return !buttonPointers.get(id).isEmpty(); }

    boolean stickDown(String id, int pointer, float x, float y) { return stickDown(id, pointer, x, y, Long.MIN_VALUE); }

    /** With `now`, a short tap that does not move the finger (TAP_DP, TAP_MS) is also Sink.tap at the finger, as vpad.ts:
     *  a screen's button drawn over the stick's zone (the consent screen's Send) takes a finger there. */
    boolean stickDown(String id, int pointer, float x, float y, long now) {
        if (stickPointer.containsKey(id) || owner.containsKey(pointer)) return false;
        stickPointer.put(id, pointer);
        StickState s = new StickState();
        s.active = true; s.ox = x; s.oy = y;
        stickState.put(id, s);
        owner.put(pointer, new Object[] {"stick", id, now, new boolean[] {false}});
        return true;
    }

    boolean buttonDown(String id, int pointer) {
        if (owner.containsKey(pointer)) return false;
        buttonPointers.get(id).add(pointer);
        owner.put(pointer, new Object[] {"button", id});
        sync();
        return true;
    }

    boolean lookDown(int pointer, float x, float y, long now) {
        if (!look || looking != null || owner.containsKey(pointer)) return false;
        looking = pointer;
        owner.put(pointer, new Object[] {"look", new float[] {x, y, x, y, 0}, now});
        return true;
    }

    void move(int pointer, float x, float y) {
        Object[] o = owner.get(pointer);
        if (o == null) return;
        if (o[0].equals("stick")) {
            String id = (String) o[1];
            StickSpec spec = spec(id);
            StickState s = stickState.get(id);
            float[] v = stickVector(x - s.ox, y - s.oy, spec.radius, spec.dead);
            if (Math.hypot(x - s.ox, y - s.oy) > TAP_DP) ((boolean[]) o[3])[0] = true;
            boolean changed = v[2] != s.x || v[3] != s.y;
            s.dx = v[0]; s.dy = v[1]; s.x = v[2]; s.y = v[3];
            if (changed) { emitAxes(spec, s.x, s.y); sync(); }
        } else if (o[0].equals("look")) {
            float[] l = (float[]) o[1]; // x0, y0, x, y, far
            float dx = x - l[2], dy = y - l[3];
            l[2] = x; l[3] = y;
            if (Math.hypot(x - l[0], y - l[1]) > TAP_DP) l[4] = 1;
            if (dx != 0 || dy != 0) sink.look(dx, dy);
        }
    }

    void up(int pointer, long now, boolean cancelled) {
        Object[] o = owner.remove(pointer);
        if (o == null) return;
        if (o[0].equals("stick")) {
            String id = (String) o[1];
            StickState s = stickState.get(id);
            boolean moved = s.x != 0 || s.y != 0;
            long t0 = (Long) o[2];
            boolean shortTap = !cancelled && !((boolean[]) o[3])[0] && t0 != Long.MIN_VALUE && now - t0 <= TAP_MS;
            float ox = s.ox, oy = s.oy;
            stickPointer.remove(id);
            stickState.put(id, new StickState());
            if (moved) emitAxes(spec(id), 0, 0);
            sync();
            if (shortTap) sink.tap(ox, oy);
        } else if (o[0].equals("button")) {
            buttonPointers.get((String) o[1]).remove(pointer);
            sync();
        } else {
            looking = null;
            sink.lookEnd();
            float[] l = (float[]) o[1];
            if (!cancelled && l[4] == 0 && now - (Long) o[2] <= TAP_MS) sink.tap(l[0], l[1]);
        }
    }

    void release() {
        boolean wasLooking = looking != null;
        owner.clear();
        looking = null;
        for (StickSpec spec : sticks) {
            StickState s = stickState.get(spec.id);
            if (s.x != 0 || s.y != 0) emitAxes(spec, 0, 0);
            stickPointer.remove(spec.id);
            stickState.put(spec.id, new StickState());
        }
        for (Set<Integer> p : buttonPointers.values()) p.clear();
        sync();
        if (wasLooking) sink.lookEnd();
    }

    private StickSpec spec(String id) {
        for (StickSpec s : sticks) if (s.id.equals(id)) return s;
        throw new IllegalArgumentException(id);
    }

    private void emitAxes(StickSpec spec, float x, float y) {
        if (spec.axisX < 0) return;
        sink.axis(spec.axisX, x);
        sink.axis(spec.axisY, y);
    }

    // Keys are held by the pad as a whole, so a stick and a button on the same key do not release each other.
    private void sync() {
        Set<Integer> wanted = new HashSet<>();
        for (ButtonSpec b : buttons) if (!buttonPointers.get(b.id).isEmpty()) wanted.add(b.key);
        for (Integer k : new ArrayList<>(held)) if (!wanted.contains(k)) { held.remove(k); sink.key(k, false); }
        for (Integer k : wanted) if (!held.contains(k)) { held.add(k); sink.key(k, true); }
    }
}
