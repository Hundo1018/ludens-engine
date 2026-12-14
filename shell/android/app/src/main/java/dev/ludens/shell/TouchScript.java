package dev.ludens.shell;

import android.os.SystemClock;
import android.view.InputDevice;
import android.view.MotionEvent;
import android.view.View;
import java.util.ArrayList;
import java.util.List;

/**
 * A touch script (tests/data/touch/*.txt: {@code frame id phase x y t_ms [raw]}) played as real MotionEvents into a view,
 * one script frame per call, so the check goes through PadView's own touch handling and nativeTouch like a finger
 * (step 2 of the A2 editor plan, #10). Lines marked {@code raw} are left out: no touch screen sends them. The native
 * side asks for each frame before it steps the module (MainActivity.touchFrame), as scripts/touch_node.mjs does.
 */
final class TouchScript {
    private static final class Ev {
        final int frame, id, phase;
        final float x, y;

        Ev(int frame, int id, int phase, float x, float y) {
            this.frame = frame;
            this.id = id;
            this.phase = phase;
            this.x = x;
            this.y = y;
        }
    }

    private final List<Ev> events = new ArrayList<>();
    final int frames; // max(240, last frame + 30), as the other drivers
    private final List<int[]> ids = new ArrayList<>(); // fingers down, in the order they went down: {id}
    private final List<float[]> at = new ArrayList<>();
    private long downTime;
    private int next;

    TouchScript(String text) {
        int last = 0;
        for (String raw : text.split("\n")) {
            String line = raw.trim();
            if (line.isEmpty() || line.startsWith("#")) continue;
            String[] w = line.split("\\s+");
            if (w.length == 7 && w[6].equals("raw")) continue;
            if (w.length != 6) throw new IllegalArgumentException("touch script: " + line);
            Ev e = new Ev(Integer.parseInt(w[0]), Integer.parseInt(w[1]), Integer.parseInt(w[2]),
                Float.parseFloat(w[3]), Float.parseFloat(w[4]));
            events.add(e);
            last = e.frame;
        }
        frames = Math.max(240, last + 30);
    }

    private int index(int id) {
        for (int k = 0; k < ids.size(); k++) if (ids.get(k)[0] == id) return k;
        return -1;
    }

    private void send(View v, int action) {
        int n = ids.size();
        MotionEvent.PointerProperties[] props = new MotionEvent.PointerProperties[n];
        MotionEvent.PointerCoords[] coords = new MotionEvent.PointerCoords[n];
        for (int k = 0; k < n; k++) {
            props[k] = new MotionEvent.PointerProperties();
            props[k].id = ids.get(k)[0];
            props[k].toolType = MotionEvent.TOOL_TYPE_FINGER;
            coords[k] = new MotionEvent.PointerCoords();
            coords[k].x = at.get(k)[0];
            coords[k].y = at.get(k)[1];
            coords[k].pressure = 1;
            coords[k].size = 1;
        }
        MotionEvent e = MotionEvent.obtain(downTime, SystemClock.uptimeMillis(), action, n, props, coords, 0, 0, 1, 1, 0, 0,
            InputDevice.SOURCE_TOUCHSCREEN, 0);
        v.dispatchTouchEvent(e);
        e.recycle();
    }

    /** The script's events of frame {@code f}, in order, as MotionEvents into {@code v}. */
    void frame(int f, View v) {
        for (; next < events.size() && events.get(next).frame <= f; next++) {
            Ev e = events.get(next);
            int k = index(e.id);
            if (e.phase == 1) {
                if (k >= 0) continue;
                if (ids.isEmpty()) downTime = SystemClock.uptimeMillis();
                ids.add(new int[] {e.id});
                at.add(new float[] {e.x, e.y});
                int i = ids.size() - 1;
                send(v, i == 0 ? MotionEvent.ACTION_DOWN
                    : MotionEvent.ACTION_POINTER_DOWN | (i << MotionEvent.ACTION_POINTER_INDEX_SHIFT));
                continue;
            }
            if (k < 0) continue;
            float[] p = at.get(k);
            if (e.phase == 2 || p[0] != e.x || p[1] != e.y) { // a lift somewhere else moves there first, as Chrome does
                p[0] = e.x;
                p[1] = e.y;
                send(v, MotionEvent.ACTION_MOVE);
            }
            if (e.phase == 2) continue;
            if (e.phase == 3) {
                send(v, MotionEvent.ACTION_CANCEL);
                ids.clear();
                at.clear();
                continue;
            }
            send(v, ids.size() == 1 ? MotionEvent.ACTION_UP
                : MotionEvent.ACTION_POINTER_UP | (k << MotionEvent.ACTION_POINTER_INDEX_SHIFT));
            ids.remove(k);
            at.remove(k);
        }
    }
}
