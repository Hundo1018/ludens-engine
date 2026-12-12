package dev.ludens.shell;

import android.content.Context;
import android.graphics.Matrix;
import android.text.InputType;
import android.view.KeyEvent;
import android.view.View;
import android.view.inputmethod.BaseInputConnection;
import android.view.inputmethod.CursorAnchorInfo;
import android.view.inputmethod.EditorInfo;
import android.view.inputmethod.InputConnection;
import android.view.inputmethod.InputMethodManager;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;

/**
 * Text input and the IME for os_text_input_* (ludens-engine #8): a 1 x 1 view that takes the focus while a game's text
 * field has it, so the soft keyboard opens and the IME talks to this view's InputConnection. What the IME does becomes
 * the packets of shell/web/os_host.mjs's text input (KIND_TEXT, id 0): status 0 commit (UTF-8), 1 composition
 * ([cursor u32 LE in code points][UTF-8]), 2 composition cancelled. Edit keys the IME sends (Backspace, Delete, Enter,
 * arrows, Home, End) go to the game as key events, as a hardware keyboard's would. The caret rectangle from
 * os_text_input_rect is reported as CursorAnchorInfo, where the IME places its candidate window.
 *
 * Packets go out through {@code sink} (MainActivity.nativeSvc), from the UI thread; the game thread takes them at its
 * next frame.
 */
final class TextInputView extends View {
    static final int KIND_TEXT = 6, TEXT_COMMIT = 0, TEXT_COMPOSE = 1, TEXT_CANCEL = 2;
    // GLFW key codes (shell/web/keys.ts)
    static final int KEY_ENTER = 257, KEY_BACKSPACE = 259, KEY_DELETE = 261, KEY_RIGHT = 262, KEY_LEFT = 263, KEY_HOME = 268, KEY_END = 269;

    interface Sink { void packet(int kind, int id, int status, byte[] payload); }
    interface Keys { void key(int glfwKey, boolean down); }

    private final Sink sink;
    private final Keys keys;
    private final InputMethodManager imm;
    private String composing = "";
    private boolean active, anchorWanted;
    private float cx, cy, cw, ch;
    int events; // packets sent (logged by the device check)

    TextInputView(Context c, Sink sink, Keys keys) {
        super(c);
        this.sink = sink;
        this.keys = keys;
        imm = c.getSystemService(InputMethodManager.class);
        setFocusable(true);
        setFocusableInTouchMode(true);
    }

    // ---- from the game thread through MainActivity (posted to the UI thread there) ----

    void start(float x, float y, float w, float h) {
        active = true;
        cx = x; cy = y; cw = w; ch = h;
        composing = "";
        requestFocus();
        if (imm != null) {
            imm.restartInput(this);
            imm.showSoftInput(this, InputMethodManager.SHOW_IMPLICIT);
        }
    }

    void rect(float x, float y, float w, float h) {
        cx = x; cy = y; cw = w; ch = h;
        if (anchorWanted) sendAnchor();
    }

    void end() {
        if (!active) return;
        active = false;
        if (!composing.isEmpty()) cancelComposition();
        if (imm != null) imm.hideSoftInputFromWindow(getWindowToken(), 0);
        clearFocus();
    }

    // ---- packets ----

    private void commit(String s) {
        events++;
        sink.packet(KIND_TEXT, 0, TEXT_COMMIT, s.getBytes(StandardCharsets.UTF_8));
    }

    private void compose(String s, int cursor) {
        byte[] t = s.getBytes(StandardCharsets.UTF_8);
        ByteBuffer b = ByteBuffer.allocate(4 + t.length).order(ByteOrder.LITTLE_ENDIAN);
        b.putInt(cursor).put(t);
        events++;
        sink.packet(KIND_TEXT, 0, TEXT_COMPOSE, b.array());
    }

    private void cancelComposition() {
        composing = "";
        events++;
        sink.packet(KIND_TEXT, 0, TEXT_CANCEL, null);
    }

    private void tap(int glfwKey) {
        keys.key(glfwKey, true);
        keys.key(glfwKey, false);
    }

    private void sendAnchor() {
        if (imm == null) return;
        int[] at = new int[2];
        getLocationOnScreen(at); // the view sits at the window's origin: canvas px are this view's local px
        Matrix m = new Matrix();
        m.setTranslate(at[0], at[1]);
        CursorAnchorInfo info = new CursorAnchorInfo.Builder()
            .setMatrix(m)
            .setInsertionMarkerLocation(cx, cy, cy + ch * 0.8f, cy + ch, CursorAnchorInfo.FLAG_HAS_VISIBLE_REGION)
            .build();
        imm.updateCursorAnchorInfo(this, info);
    }

    // ---- the IME ----

    @Override public boolean onCheckIsTextEditor() { return active; }

    @Override
    public InputConnection onCreateInputConnection(EditorInfo out) {
        out.inputType = InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS;
        out.imeOptions = EditorInfo.IME_FLAG_NO_FULLSCREEN | EditorInfo.IME_FLAG_NO_EXTRACT_UI | EditorInfo.IME_ACTION_DONE;
        return new Connection();
    }

    @Override
    public boolean onKeyPreIme(int code, KeyEvent e) {
        // Back while composing drops the composition; the keyboard closes as usual.
        if (code == KeyEvent.KEYCODE_BACK && e.getAction() == KeyEvent.ACTION_UP && !composing.isEmpty()) cancelComposition();
        return super.onKeyPreIme(code, e);
    }

    private static int glfwKey(int code) {
        switch (code) {
            case KeyEvent.KEYCODE_DEL: return KEY_BACKSPACE;
            case KeyEvent.KEYCODE_FORWARD_DEL: return KEY_DELETE;
            case KeyEvent.KEYCODE_ENTER: case KeyEvent.KEYCODE_NUMPAD_ENTER: return KEY_ENTER;
            case KeyEvent.KEYCODE_DPAD_LEFT: return KEY_LEFT;
            case KeyEvent.KEYCODE_DPAD_RIGHT: return KEY_RIGHT;
            case KeyEvent.KEYCODE_MOVE_HOME: return KEY_HOME;
            case KeyEvent.KEYCODE_MOVE_END: return KEY_END;
            default: return 0;
        }
    }

    /** The code point count of s, and a cursor in UTF-16 units of s as code points. */
    private static int codePoints(String s, int utf16) {
        return s.codePointCount(0, Math.max(0, Math.min(utf16, s.length())));
    }

    private final class Connection extends BaseInputConnection {
        Connection() { super(TextInputView.this, false); }

        @Override
        public boolean setComposingText(CharSequence text, int newCursorPosition) {
            composing = text.toString();
            if (composing.isEmpty()) {
                cancelComposition();
                return true;
            }
            // newCursorPosition > 0: relative to the end of the text, <= 0: to its start (InputConnection's rule)
            int at = newCursorPosition > 0 ? composing.length() + newCursorPosition - 1 : newCursorPosition;
            compose(composing, codePoints(composing, at));
            return true;
        }

        @Override
        public boolean commitText(CharSequence text, int newCursorPosition) {
            composing = "";
            if (text.length() > 0) commit(text.toString());
            return true;
        }

        @Override
        public boolean finishComposingText() {
            // the composition stays as typed text
            if (!composing.isEmpty()) {
                String s = composing;
                composing = "";
                commit(s);
            }
            return true;
        }

        @Override
        public boolean deleteSurroundingText(int before, int after) {
            for (int i = 0; i < before; i++) tap(KEY_BACKSPACE);
            for (int i = 0; i < after; i++) tap(KEY_DELETE);
            return true;
        }

        @Override
        public boolean sendKeyEvent(KeyEvent e) {
            int k = glfwKey(e.getKeyCode());
            if (k != 0) {
                keys.key(k, e.getAction() == KeyEvent.ACTION_DOWN);
                return true;
            }
            if (e.getAction() == KeyEvent.ACTION_DOWN && e.getUnicodeChar() != 0) commit(new String(Character.toChars(e.getUnicodeChar())));
            return true;
        }

        @Override
        public boolean performEditorAction(int action) {
            tap(KEY_ENTER);
            return true;
        }

        @Override
        public boolean requestCursorUpdates(int mode) {
            anchorWanted = (mode & InputConnection.CURSOR_UPDATE_MONITOR) != 0;
            if ((mode & InputConnection.CURSOR_UPDATE_IMMEDIATE) != 0) sendAnchor();
            return true;
        }
    }
}
