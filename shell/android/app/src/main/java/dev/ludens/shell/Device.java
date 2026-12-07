package dev.ludens.shell;

import android.Manifest;
import android.content.Context;
import android.content.SharedPreferences;
import android.content.pm.ActivityInfo;
import android.content.pm.PackageManager;
import android.os.Build;
import android.view.Surface;
import android.view.View;
import android.view.WindowManager;
import androidx.core.view.WindowCompat;
import androidx.core.view.WindowInsetsCompat;
import androidx.core.view.WindowInsetsControllerCompat;

/**
 * The parts of the device imports that need the activity (w2c_android_dev.c calls these through MainActivity on the
 * game thread; answers go back with MainActivity.nativeDevice): run-time permissions for the camera and microphone,
 * the screen (system bars, keep on, orientation) and pointer capture. Numbers are platform/device.mojo's.
 */
final class Device {
    static final int DEV_CAMERA = 5, DEV_MIC = 6;
    static final int PROMPT = 1, GRANTED = 2, DENIED = 3;
    static final int DE_PERMISSION = 1, DE_SCREEN = 2, DE_POINTER = 3, DE_POINTER_DELTA = 4;
    static final int F_FULLSCREEN = 1, F_WAKE = 2, F_ORIENT = 4;

    private final MainActivity act;
    private final SharedPreferences asked;
    private final int startOrientation;
    volatile int screenFlags = F_FULLSCREEN | F_WAKE; // the shell starts without bars and keeps the screen on
    private int pointerId; // the request waiting for a capture change, 0 = none

    Device(MainActivity act) {
        this.act = act;
        asked = act.getSharedPreferences("ludens_device", Context.MODE_PRIVATE);
        startOrientation = act.getRequestedOrientation();
    }

    private static String permission(int dev) {
        return dev == DEV_CAMERA ? Manifest.permission.CAMERA : Manifest.permission.RECORD_AUDIO;
    }

    /** GRANTED, PROMPT (never asked, or Android will ask again) or DENIED (asked and Android will not show it again). */
    int permState(int dev) {
        String p = permission(dev);
        if (act.checkSelfPermission(p) == PackageManager.PERMISSION_GRANTED) return GRANTED;
        if (!asked.getBoolean(p, false)) return PROMPT;
        return act.shouldShowRequestPermissionRationale(p) ? PROMPT : DENIED;
    }

    void requestPermission(int dev) {
        act.runOnUiThread(() -> {
            asked.edit().putBoolean(permission(dev), true).apply();
            act.requestPermissions(new String[] {permission(dev)}, dev);
        });
    }

    void permissionAnswered(int requestCode) {
        if (requestCode == DEV_CAMERA || requestCode == DEV_MIC) MainActivity.nativeDevice(DE_PERMISSION, 0, requestCode, 0, 0, 0);
    }

    int hasMic() {
        return act.getPackageManager().hasSystemFeature(PackageManager.FEATURE_MICROPHONE) ? 1 : 0;
    }

    int displayRotation() {
        int r = Build.VERSION.SDK_INT >= 30 ? act.getDisplay().getRotation()
            : ((WindowManager) act.getSystemService(Context.WINDOW_SERVICE)).getDefaultDisplay().getRotation();
        return r == Surface.ROTATION_90 ? 90 : r == Surface.ROTATION_180 ? 180 : r == Surface.ROTATION_270 ? 270 : 0;
    }

    /** op: 1 bars off, 2 bars on, 3 lock orientation (arg 1 portrait, 2 landscape, 3 any), 4 unlock, 5 keep on, 6 not. */
    void screen(int id, int op, int arg) {
        act.runOnUiThread(() -> {
            boolean ok = true;
            View decor = act.getWindow().getDecorView();
            WindowInsetsControllerCompat c = WindowCompat.getInsetsController(act.getWindow(), decor);
            switch (op) {
                case 1:
                    c.setSystemBarsBehavior(WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE);
                    c.hide(WindowInsetsCompat.Type.systemBars());
                    screenFlags |= F_FULLSCREEN;
                    break;
                case 2:
                    c.show(WindowInsetsCompat.Type.systemBars());
                    screenFlags &= ~F_FULLSCREEN;
                    break;
                case 3:
                    act.setRequestedOrientation(arg == 1 ? ActivityInfo.SCREEN_ORIENTATION_SENSOR_PORTRAIT
                        : arg == 2 ? ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
                        : ActivityInfo.SCREEN_ORIENTATION_FULL_SENSOR);
                    screenFlags |= F_ORIENT;
                    break;
                case 4:
                    act.setRequestedOrientation(startOrientation);
                    screenFlags &= ~F_ORIENT;
                    break;
                case 5:
                    act.getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
                    screenFlags |= F_WAKE;
                    break;
                case 6:
                    act.getWindow().clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
                    screenFlags &= ~F_WAKE;
                    break;
                default:
                    ok = false;
            }
            MainActivity.nativeDevice(DE_SCREEN, id, op, ok ? 1 : 0, 0, 0);
        });
    }

    boolean fullscreenWanted() { return (screenFlags & F_FULLSCREEN) != 0; }

    /** Pointer capture (the web's pointer lock); the answer comes from onPointerCaptureChange. */
    void pointer(int id, boolean on, View v) {
        act.runOnUiThread(() -> {
            if (on == v.hasPointerCapture()) {
                MainActivity.nativeDevice(DE_POINTER, id, on ? 1 : 0, 0, 0, 0);
                return;
            }
            pointerId = id;
            if (on) {
                v.setFocusable(true);
                v.setFocusableInTouchMode(true);
                v.requestFocus();
                v.requestPointerCapture();
                // No capture change within 500 ms: refused (the web's pointerlockerror).
                v.postDelayed(() -> {
                    if (pointerId == id && !v.hasPointerCapture()) {
                        pointerId = 0;
                        MainActivity.nativeDevice(DE_POINTER, id, 0, 1, 0, 0);
                    }
                }, 500);
            } else {
                v.releasePointerCapture();
            }
        });
    }

    void pointerChanged(boolean captured) {
        int id = pointerId;
        pointerId = 0;
        MainActivity.nativeDevice(DE_POINTER, id, captured ? 1 : 0, 0, 0, 0);
    }
}
