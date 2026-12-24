package dev.ludens.shell;

import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Intent;
import android.content.res.Configuration;
import android.os.Build;
import android.os.Bundle;
import android.util.Log;
import android.view.InputDevice;
import android.view.KeyEvent;
import android.view.MotionEvent;
import android.view.ViewGroup;
import android.view.WindowManager;
import androidx.activity.OnBackPressedCallback;
import androidx.core.graphics.Insets;
import androidx.core.view.ViewCompat;
import androidx.core.view.WindowCompat;
import androidx.core.view.WindowInsetsCompat;
import androidx.core.view.WindowInsetsControllerCompat;
import com.google.androidgamesdk.GameActivity;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.Locale;

/**
 * The game's activity: GameActivity (the window, the native thread, keys and gamepads go to w2c_android.c) plus what
 * the web shell does in the page: the screen without system bars, the on-screen pad (PadView), a real mouse, the back
 * button as Escape, and the safe area, text size and language the HUD uses (app_set_ui).
 *
 * Launched with the boolean extra {@code ludens_script}, the native side first replays scripts/game_node.mjs's 240
 * frames and logs the hashes for CI (scripts/android_apk.py --run). With the string extra {@code ludens_ws} it opens a
 * WebSocket to that URL for the game's net_send / net_poll (the web shell's {@code ?ws=}); with the int extra
 * {@code ludens_os_probe} the native side runs the os probe (files, clipboard, crash report) instead of the game.
 * With the boolean extra {@code ludens_restore} the game loads its autosave (written by app_suspend in onPause, #199).
 */
public class MainActivity extends GameActivity {
    static {
        System.loadLibrary("ludens"); // before onCreate, so nativeConfig can run first; GameActivity loads it again
    }

    // app_input kinds (shell/web/keys.ts EV) and two of the host's own: a camera turn by (x, y) dp, and its end.
    static final int EV_KEY = 1, EV_MOUSE_BUTTON = 2, EV_CURSOR_POS = 3, EV_SCROLL = 4, EV_AXIS = 5;
    static final int LOOK = 100, LOOK_END = 101;
    static final int UP = 0, DOWN = 1, KEY_ESCAPE = 256;
    // shell/web/pad.ts: on-screen pad buttons are key codes 400 + 20 * device + button, device 3.
    static final int VPAD_DEVICE = 3;
    static int vpadButton(int b) { return 400 + 20 * VPAD_DEVICE + b; }

    static native void nativeConfig(boolean script, boolean probe);
    static native void nativeDevice(int kind, int id, int a, int b, float x, float y);
    static native void nativeInput(int kind, int key, int action, float x, float y);
    static native void nativeUi(float textScale, float left, float top, float right, float bottom, int zh);
    static native void nativeOsProbe(int phase);
    static native void nativeRestore(boolean restore);
    static native void nativeClip(byte[] text);
    static native void nativeNet(int kind, byte[] data);
    static native void nativeNetConnecting();
    static native void nativeSvc(int kind, int id, int status, byte[] text);
    static native void nativeKeyboard(float height);
    static native void nativeTouch(int id, int action, float x, float y);
    static native void nativeConsole(String line, int frame);

    private PadView padView;
    private Haptics haptics;
    private Device device;
    private Insets cutout = Insets.NONE;
    private WebSocket socket;
    private Services services;
    private Pickers pickers;
    private TextInputView textInput;
    private TouchScript touchScript; // extra ludens_touch (a base64 touch script): played into padView, a frame at a time
    private Collector collector; // #147: where telemetry and crash reports go (extra ludens_collector or manifest meta-data)

    @Override
    protected void onCreate(Bundle state) {
        nativeConfig(getIntent().getBooleanExtra("ludens_script", false), getIntent().getBooleanExtra("ludens_device_probe", false));
        String touch = getIntent().getStringExtra("ludens_touch");
        if (touch != null)
            touchScript = new TouchScript(new String(android.util.Base64.decode(touch, android.util.Base64.DEFAULT),
                java.nio.charset.StandardCharsets.UTF_8));
        haptics = new Haptics(this); // before super.onCreate: the game thread may ask for these as soon as it starts
        device = new Device(this);
        nativeOsProbe(getIntent().getIntExtra("ludens_os_probe", 0));
        nativeRestore(getIntent().getBooleanExtra("ludens_restore", false));
        nativeConsole(getIntent().getStringExtra("ludens_console"), getIntent().getIntExtra("ludens_console_frame", 0));
        collector = Collector.from(this, getIntent().getStringExtra("ludens_collector"));
        String ws = getIntent().getStringExtra("ludens_ws");
        if (ws != null) {
            nativeNetConnecting();
            socket = new WebSocket(ws, new WebSocket.Listener() {
                @Override public void open() { Log.i("ludens", "websocket open " + ws); nativeNet(0, null); }
                @Override public void message(byte[] data) { nativeNet(1, data); }
                @Override public void closed(String why) {
                    Log.i("ludens", "websocket closed: " + why);
                    nativeNet(2, why.getBytes(StandardCharsets.UTF_8));
                }
            });
        }
        services = new Services(this, MainActivity::nativeSvc);
        pickers = new Pickers(this, MainActivity::nativeSvc);
        super.onCreate(state);
        // Android 12+: take the splash screen's exit over and drop it at once. Left to the system, the exit animation moves
        // this window under a layer of its own; on a slow start (seen on the API 35 emulator) the window stayed under it
        // after the layer had left the screen: a black, untouchable game until it was left and opened again (#439).
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S)
            getSplashScreen().setOnExitAnimationListener(splash -> {
                splash.remove();
                Log.i("ludens", "splash screen removed");
            });
        WindowCompat.setDecorFitsSystemWindows(getWindow(), false);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        // the IME's inset is reported (nativeKeyboard) and the game moves its text field; the window itself stays put
        getWindow().setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE);
        hideBars();

        // shell/web/app.ts DEFAULT_PAD: a move stick, Jump, pause, restart, licenses (#370) and privacy (#147); a drag on no
        // control turns the camera, a short tap on no control clicks there (the consent and licenses screens' buttons).
        VirtualPad pad = new VirtualPad(
            Arrays.asList(new VirtualPad.StickSpec("move", 56, 0, 0, 1, new VirtualPad.Placement(36, Float.NaN, Float.NaN, 36))),
            Arrays.asList(
                new VirtualPad.ButtonSpec("jump", vpadButton(0), "Jump", 84, new VirtualPad.Placement(Float.NaN, 32, Float.NaN, 40)),
                new VirtualPad.ButtonSpec("pause", vpadButton(9), "II", 44, new VirtualPad.Placement(Float.NaN, 12, 12, Float.NaN)),
                new VirtualPad.ButtonSpec("restart", vpadButton(3), "R", 44, new VirtualPad.Placement(Float.NaN, 68, 12, Float.NaN)),
                new VirtualPad.ButtonSpec("licenses", vpadButton(8), "\u00a9", 44, new VirtualPad.Placement(Float.NaN, 124, 12, Float.NaN)),
                new VirtualPad.ButtonSpec("privacy", vpadButton(10), "i", 44, new VirtualPad.Placement(Float.NaN, 180, 12, Float.NaN))),
            true,
            new VirtualPad.Sink() {
                @Override public void key(int code, boolean down) {
                    Log.i("ludens", "pad key " + code + (down ? " down" : " up"));
                    nativeInput(EV_KEY, code, down ? DOWN : UP, 0, 0);
                }
                @Override public void look(float dx, float dy) { nativeInput(LOOK, 0, 0, dx, dy); }
                @Override public void lookEnd() { nativeInput(LOOK_END, 0, 0, 0, 0); }
                @Override public void axis(int axis, float value) { nativeInput(EV_AXIS, axis, VPAD_DEVICE, value, 0); }
                @Override public void tap(float x, float y) { // dp -> window px; up 50 ms later, as shell/web/app.ts does
                    float d = getResources().getDisplayMetrics().density, px = x * d, py = y * d;
                    nativeInput(EV_CURSOR_POS, 0, 0, px, py);
                    nativeInput(EV_MOUSE_BUTTON, 0, DOWN, px, py);
                    padView.postDelayed(() -> nativeInput(EV_MOUSE_BUTTON, 0, UP, px, py), 50);
                }
            });
        padView = new PadView(this, pad, new PadView.Mouse() {
            @Override public void move(float x, float y) { nativeInput(EV_CURSOR_POS, 0, 0, x, y); }
            @Override public void button(int b, boolean down, float x, float y) { nativeInput(EV_MOUSE_BUTTON, b, down ? DOWN : UP, x, y); }
            @Override public void scroll(float dy) { nativeInput(EV_SCROLL, 0, 0, 0, dy); }
        });
        padView.captureChanged = () -> device.pointerChanged(padView.hasPointerCapture());
        padView.setOnCapturedPointerListener((v, e) -> padView.onCaptured(e, new PadView.Mouse() {
            @Override public void move(float dx, float dy) { nativeDevice(Device.DE_POINTER_DELTA, 0, 0, 0, dx, dy); }
            @Override public void button(int b, boolean down, float x, float y) { }
            @Override public void scroll(float dy) { }
        }));
        addContentView(padView, new ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        textInput = new TextInputView(this, MainActivity::nativeSvc, (key, down) -> nativeInput(EV_KEY, key, down ? DOWN : UP, 0, 0));
        addContentView(textInput, new ViewGroup.LayoutParams(1, 1));
        ViewCompat.setOnApplyWindowInsetsListener(padView, (v, insets) -> {
            cutout = insets.getInsets(WindowInsetsCompat.Type.displayCutout());
            sendUi();
            // the on-screen keyboard (#17): window px it covers at the bottom, 0 when closed
            nativeKeyboard(insets.isVisible(WindowInsetsCompat.Type.ime()) ? insets.getInsets(WindowInsetsCompat.Type.ime()).bottom : 0);
            return insets;
        });

        // Back (the button or the edge swipe) is Escape: the demo game's pause (game/data/demo.actions).
        getOnBackPressedDispatcher().addCallback(this, new OnBackPressedCallback(true) {
            @Override public void handleOnBackPressed() {
                nativeInput(EV_KEY, KEY_ESCAPE, DOWN, 0, 0);
                nativeInput(EV_KEY, KEY_ESCAPE, UP, 0, 0);
            }
        });
        sendUi();
    }

    // Called by w2c_android.c on the game thread (os_dev_* haptics imports). Vibrator is thread-safe.
    int hapticCaps() { return haptics.caps(); }
    int hapticPattern(long[] onOff) { return haptics.pattern(onOff); }
    int hapticWave(long[] ms, int[] strength) { return haptics.wave(ms, strength); }
    int hapticRumble(int deviceId, int strong, int weak, int ms) { return haptics.rumble(deviceId, strong, weak, ms); }
    int hapticCancel() { return haptics.cancel(); }
    int hapticPlayed() { return haptics.played; }

    // Called by w2c_android_dev.c on the game thread (the other os_dev_* imports).
    int devPermState(int dev) { return device.permState(dev); }
    void devRequestPermission(int dev) { device.requestPermission(dev); }
    int devHasMic() { return device.hasMic(); }
    int devDisplayRotation() { return device.displayRotation(); }
    void devScreen(int id, int op, int arg) { device.screen(id, op, arg); }
    int devScreenState() { return device.screenFlags; }
    void devPointer(int id, int on) { device.pointer(id, on != 0, padView); }

    @Override
    public void onRequestPermissionsResult(int code, String[] perms, int[] results) {
        super.onRequestPermissionsResult(code, perms, results);
        device.permissionAnswered(code);
        if (services != null) services.permissionAnswered(code);
    }

    private void hideBars() {
        WindowInsetsControllerCompat c = WindowCompat.getInsetsController(getWindow(), getWindow().getDecorView());
        c.setSystemBarsBehavior(WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE);
        c.hide(WindowInsetsCompat.Type.systemBars());
    }

    // Safe area (the camera cutout) in window px, the system font size as the HUD's text scale, Chinese or not.
    private void sendUi() {
        Configuration cfg = getResources().getConfiguration();
        Locale l = cfg.getLocales().get(0);
        nativeUi(cfg.fontScale, cutout.left, cutout.top, cutout.right, cutout.bottom, "zh".equals(l.getLanguage()) ? 1 : 0);
    }

    @Override
    public void onConfigurationChanged(Configuration cfg) {
        super.onConfigurationChanged(cfg);
        sendUi();
    }

    @Override
    public void onWindowFocusChanged(boolean focus) {
        super.onWindowFocusChanged(focus);
        if (focus && (device == null || device.fullscreenWanted())) hideBars();
    }

    // A gamepad or a keyboard in use hides the on-screen pad; the next touch shows it again.
    @Override
    public boolean dispatchKeyEvent(KeyEvent e) {
        if (e.getKeyCode() != KeyEvent.KEYCODE_BACK) padView.setPadShown(false);
        return super.dispatchKeyEvent(e);
    }

    @Override
    public boolean dispatchGenericMotionEvent(MotionEvent e) {
        if (e.isFromSource(InputDevice.SOURCE_JOYSTICK)) padView.setPadShown(false);
        return super.dispatchGenericMotionEvent(e);
    }

    // ---- clipboard and network, called from the game thread (w2c_android_os.c) ----

    /** os_clipboard_write: the UTF-8 text onto the system clipboard, on the UI thread. */
    public void clipWrite(byte[] text) {
        String t = new String(text, StandardCharsets.UTF_8);
        runOnUiThread(() -> {
            ClipboardManager cm = getSystemService(ClipboardManager.class);
            if (cm != null) cm.setPrimaryClip(ClipData.newPlainText("ludens", t));
        });
    }

    /** os_clipboard_read_request: the clipboard's text (null when empty or not readable) to nativeClip, on the UI
     *  thread. Android 10 and later let only the app with the input focus read it. */
    public void clipRead() {
        runOnUiThread(() -> {
            byte[] out = null;
            try {
                ClipboardManager cm = getSystemService(ClipboardManager.class);
                ClipData d = cm == null ? null : cm.getPrimaryClip();
                CharSequence t = d == null || d.getItemCount() == 0 ? null : d.getItemAt(0).coerceToText(this);
                if (t != null) out = t.toString().getBytes(StandardCharsets.UTF_8);
            } catch (RuntimeException e) {
                Log.w("ludens", "clipboard read failed", e);
            }
            nativeClip(out);
        });
    }

    /** net_send: 0 when sent or queued until the socket opens, -1 with no socket or a closed one. */
    public int netSend(byte[] data) {
        WebSocket s = socket;
        return s == null ? -1 : s.send(data);
    }

    /** os_tel_collector (#147): the collector URL as UTF-8, or null with none (the module then never asks for consent). */
    public byte[] telCollector() {
        return collector == null ? null : collector.url.getBytes(StandardCharsets.UTF_8);
    }

    /** os_tel_send: 0 posted (on the collector's thread), -4 with 16 posts in flight, -1 with no collector. */
    public int telSend(byte[] data) {
        return collector == null ? -1 : collector.post(data);
    }

    /** os_svc_available (app/os_service.mojo): AVAIL_* of the store (1), ads (2), Play Games (3) or review (4) service. */
    public int svcAvailable(int svc) {
        return services.available(svc);
    }

    /** os_svc_request: 0 queued (the result comes back through nativeSvc), -5 no such service. */
    public int svcRequest(int svc, int op, int id, byte[] text) {
        return services.request(svc, op, id, text);
    }

    // ---- file pickers and text input, called from the game thread (w2c_android_os.c; #8) ----

    /** os_file_open_dialog: 0 when the picker opens (the result comes back through nativeSvc), -1 when one is open. */
    public int openDocument(int id, String accept) { return pickers.open(id, accept); }

    /** os_file_save_dialog: same, for a new document holding {@code data}. */
    public int createDocument(int id, String name, byte[] data) { return pickers.save(id, name, data); }

    /** os_text_input_start / _rect / _end: the soft keyboard and the IME's caret rectangle, in window px. */
    public void textInputStart(float x, float y, float w, float h) { runOnUiThread(() -> textInput.start(x, y, w, h)); }
    public void textInputRect(float x, float y, float w, float h) { runOnUiThread(() -> textInput.rect(x, y, w, h)); }
    public void textInputEnd() { runOnUiThread(() -> textInput.end()); }

    /** The game thread, once the game exists: whether it wants every finger (app_touch_input) instead of the pad. */
    public void rawTouch(boolean on) {
        runOnUiThread(() -> padView.setRawTouch(on ? (id, action, x, y) -> nativeTouch(id, action, x, y) : null));
    }

    /**
     * The game thread, before it steps frame {@code f} of a touch-script launch (extra ludens_touch): that frame's
     * fingers go into padView as MotionEvents on the UI thread, and this returns once they are queued for the game.
     * Returns the script's frame count, 0 without a script.
     */
    public int touchFrame(int f) {
        if (touchScript == null) return 0;
        java.util.concurrent.CountDownLatch done = new java.util.concurrent.CountDownLatch(1);
        runOnUiThread(() -> {
            try {
                touchScript.frame(f, padView);
            } finally {
                done.countDown();
            }
        });
        try {
            done.await(5, java.util.concurrent.TimeUnit.SECONDS);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
        return touchScript.frames;
    }

    @Override
    @SuppressWarnings("deprecation") // the pickers' startActivityForResult answers here
    protected void onActivityResult(int req, int code, Intent data) {
        if (pickers == null || !pickers.result(req, code, data)) super.onActivityResult(req, code, data);
    }

    @Override
    protected void onDestroy() {
        if (socket != null) socket.close();
        super.onDestroy();
    }
}
