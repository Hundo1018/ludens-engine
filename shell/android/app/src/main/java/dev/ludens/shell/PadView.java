package dev.ludens.shell;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.view.MotionEvent;
import android.view.View;
import java.util.HashMap;
import java.util.Map;

/**
 * Draws a VirtualPad over the game and feeds it every touch (shell/web/vpad_view.ts for Android). It takes all
 * touches: a finger on no control turns the camera, as on the web canvas. Colours and sizes are the web view's.
 */
final class PadView extends View {
    private final VirtualPad pad;
    private final float dp;
    private final Paint ring = new Paint(Paint.ANTI_ALIAS_FLAG), fill = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint knob = new Paint(Paint.ANTI_ALIAS_FLAG), text = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Map<Integer, String> stickOf = new HashMap<>();
    private final Mouse mouse;
    Runnable captureChanged; // set by MainActivity: pointer capture began or ended
    private Touch raw; // the game wants every finger (app_touch_input): no pad, each finger goes here

    /** One finger's change for app_touch: 0 up, 1 down, 2 move, 3 cancel (ui/gesture.mojo TOUCH_*), window px. */
    interface Touch {
        void touch(int id, int action, float x, float y);
    }

    /** Raw fingers to `t` instead of the pad (null: the pad again). Fingers held on the pad are let go. */
    void setRawTouch(Touch t) {
        if (t != null) {
            pad.release();
            stickOf.clear();
        }
        raw = t;
        invalidate();
    }

    // Every finger of the event, as the web shell sends pointer events (shell/web/app.ts attachInput's touchSend).
    private void rawEvent(MotionEvent e) {
        int act = e.getActionMasked(), i = e.getActionIndex();
        switch (act) {
            case MotionEvent.ACTION_DOWN:
            case MotionEvent.ACTION_POINTER_DOWN:
                raw.touch(e.getPointerId(i), 1, e.getX(i), e.getY(i));
                break;
            case MotionEvent.ACTION_MOVE:
                for (int k = 0; k < e.getPointerCount(); k++) raw.touch(e.getPointerId(k), 2, e.getX(k), e.getY(k));
                break;
            case MotionEvent.ACTION_UP:
            case MotionEvent.ACTION_POINTER_UP:
                raw.touch(e.getPointerId(i), 0, e.getX(i), e.getY(i));
                break;
            case MotionEvent.ACTION_CANCEL:
                for (int k = 0; k < e.getPointerCount(); k++) raw.touch(e.getPointerId(k), 3, e.getX(k), e.getY(k));
                break;
            default:
                break;
        }
    }

    /** A real mouse (Chromebook, DeX, a USB mouse): pointer position in window px, GLFW buttons, wheel. */
    interface Mouse {
        void move(float x, float y);
        void button(int glfwButton, boolean down, float x, float y);
        void scroll(float dy);
    }

    PadView(Context c, VirtualPad pad, Mouse mouse) {
        super(c);
        this.pad = pad;
        this.mouse = mouse;
        dp = c.getResources().getDisplayMetrics().density;
        ring.setStyle(Paint.Style.STROKE);
        ring.setStrokeWidth(2 * dp);
        text.setColor(0xD9FFFFFF);
        text.setTextAlign(Paint.Align.CENTER);
        text.setTextSize(14 * dp);
        text.setFakeBoldText(true);
    }

    // Centre of a control placed from the edges, in px. A NaN edge is unused.
    private float cx(VirtualPad.Placement at, float r) {
        return !Float.isNaN(at.left) ? (at.left * dp + r) : (getWidth() - at.right * dp - r);
    }

    private float cy(VirtualPad.Placement at, float r) {
        return !Float.isNaN(at.top) ? (at.top * dp + r) : (getHeight() - at.bottom * dp - r);
    }

    // The zone that takes a stick's finger hangs from the stick's corner: 46 % of the width, 60 % of the height.
    private boolean inZone(VirtualPad.StickSpec s, float x, float y) {
        boolean xin = !Float.isNaN(s.at.left) ? x < 0.46f * getWidth() : x > 0.54f * getWidth();
        boolean yin = !Float.isNaN(s.at.top) ? y < 0.6f * getHeight() : y > 0.4f * getHeight();
        return xin && yin;
    }

    // MotionEvent button bits -> GLFW mouse buttons (left 0, right 1, middle 2), as BUTTONS in shell/web/keys.ts.
    private static final int[][] MOUSE_BUTTONS = {
        {MotionEvent.BUTTON_PRIMARY, 0}, {MotionEvent.BUTTON_SECONDARY, 1}, {MotionEvent.BUTTON_TERTIARY, 2}};
    private int mouseHeld;
    private boolean shown = true;

    /** Draw the pad or not (a gamepad or keyboard in use hides it). Touches work either way and show it again. */
    void setPadShown(boolean on) {
        if (on == shown) return;
        shown = on;
        invalidate();
    }

    private boolean onMouse(MotionEvent e) {
        float x = e.getX(), y = e.getY();
        int act = e.getActionMasked();
        if (act == MotionEvent.ACTION_SCROLL) {
            mouse.scroll(e.getAxisValue(MotionEvent.AXIS_VSCROLL));
            return true;
        }
        mouse.move(x, y);
        int now = act == MotionEvent.ACTION_CANCEL ? 0 : e.getButtonState();
        for (int[] b : MOUSE_BUTTONS) {
            boolean was = (mouseHeld & b[0]) != 0, is = (now & b[0]) != 0;
            if (was != is) mouse.button(b[1], is, x, y);
        }
        mouseHeld = now;
        return true;
    }

    @Override
    public void onPointerCaptureChange(boolean hasCapture) {
        if (captureChanged != null) captureChanged.run();
    }

    // While captured, a mouse gives relative moves (to the pointer delta) and its buttons (as clicks, unchanged).
    boolean onCaptured(MotionEvent e, Mouse delta) {
        delta.move(e.getX(), e.getY());
        int now = e.getButtonState();
        for (int[] b : MOUSE_BUTTONS) {
            boolean was = (mouseHeld & b[0]) != 0, is = (now & b[0]) != 0;
            if (was != is) mouse.button(b[1], is, 0, 0);
        }
        mouseHeld = now;
        return true;
    }

    @Override
    public boolean onGenericMotionEvent(MotionEvent e) {
        if (e.getToolType(0) == MotionEvent.TOOL_TYPE_MOUSE) return onMouse(e); // hover moves and the wheel
        return super.onGenericMotionEvent(e);
    }

    @Override
    public boolean onTouchEvent(MotionEvent e) {
        if (e.getToolType(0) == MotionEvent.TOOL_TYPE_MOUSE) return onMouse(e);
        if (raw != null) {
            rawEvent(e);
            return true;
        }
        shown = true;
        int act = e.getActionMasked(), i = e.getActionIndex();
        long now = e.getEventTime();
        switch (act) {
            case MotionEvent.ACTION_DOWN:
            case MotionEvent.ACTION_POINTER_DOWN: {
                int id = e.getPointerId(i);
                float x = e.getX(i), y = e.getY(i);
                if (!downOnButton(id, x, y) && !downOnStick(id, x, y, now)) pad.lookDown(id, x / dp, y / dp, now);
                break;
            }
            case MotionEvent.ACTION_MOVE:
                for (int k = 0; k < e.getPointerCount(); k++) pad.move(e.getPointerId(k), e.getX(k) / dp, e.getY(k) / dp);
                break;
            case MotionEvent.ACTION_UP:
            case MotionEvent.ACTION_POINTER_UP:
                pad.up(e.getPointerId(i), now, false);
                stickOf.remove(e.getPointerId(i));
                break;
            case MotionEvent.ACTION_CANCEL:
                pad.release();
                stickOf.clear();
                break;
            default:
                break;
        }
        invalidate();
        return true;
    }

    private boolean downOnButton(int id, float x, float y) {
        for (VirtualPad.ButtonSpec b : pad.buttons) {
            float r = b.size * dp / 2;
            if (Math.hypot(x - cx(b.at, r), y - cy(b.at, r)) <= r) return pad.buttonDown(b.id, id);
        }
        return false;
    }

    private boolean downOnStick(int id, float x, float y, long now) {
        for (VirtualPad.StickSpec s : pad.sticks) {
            if (inZone(s, x, y) && pad.stickDown(s.id, id, x / dp, y / dp, now)) {
                stickOf.put(id, s.id);
                return true;
            }
        }
        return false;
    }

    @Override
    protected void onDraw(Canvas c) {
        if (!shown || raw != null) return;
        for (VirtualPad.StickSpec s : pad.sticks) {
            VirtualPad.StickState st = pad.stick(s.id);
            float r = s.radius * dp;
            float x = st.active ? st.ox * dp : cx(s.at, r), y = st.active ? st.oy * dp : cy(s.at, r);
            fill.setColor(0x14FFFFFF);
            c.drawCircle(x, y, r, fill);
            ring.setColor(st.active ? 0x99FFFFFF : 0x59FFFFFF);
            c.drawCircle(x, y, r, ring);
            knob.setColor(0x73FFFFFF);
            c.drawCircle(x + st.dx * dp, y + st.dy * dp, r * 0.45f, knob);
        }
        for (VirtualPad.ButtonSpec b : pad.buttons) {
            float r = b.size * dp / 2, x = cx(b.at, r), y = cy(b.at, r);
            fill.setColor(pad.pressed(b.id) ? 0x66FFFFFF : 0x1FFFFFFF);
            c.drawCircle(x, y, r, fill);
            ring.setColor(0x59FFFFFF);
            c.drawCircle(x, y, r, ring);
            c.drawText(b.label, x, y - (text.descent() + text.ascent()) / 2, text);
        }
    }
}
