package dev.ludens.shell;

import android.content.Context;
import android.hardware.input.InputManager;
import android.os.Build;
import android.os.CombinedVibration;
import android.os.VibrationEffect;
import android.os.Vibrator;
import android.os.VibratorManager;
import android.util.Log;
import android.view.InputDevice;

/**
 * The phone's vibration motor and the gamepads' rumble motors, for the os_dev_* haptics imports (w2c_android.c calls
 * these through MainActivity on the game thread). Numbers follow platform/haptics.mojo: HAP_VIBRATE 1, HAP_RUMBLE 2,
 * HAP_AMPLITUDE 4; results 0 ok, -3 invalid, -5 unsupported. The arguments are checked again here.
 */
final class Haptics {
    static final int HAP_VIBRATE = 1, HAP_RUMBLE = 2, HAP_AMPLITUDE = 4;
    static final int OK = 0, INVALID = -3, UNSUPPORTED = -5;
    static final int MAX_MS = 5000, MAX_STEPS = 32;

    private final Vibrator phone;
    private final InputManager input;
    int played; // vibrations handed to the system

    Haptics(Context c) {
        Vibrator v;
        if (Build.VERSION.SDK_INT >= 31) {
            v = ((VibratorManager) c.getSystemService(Context.VIBRATOR_MANAGER_SERVICE)).getDefaultVibrator();
        } else {
            v = (Vibrator) c.getSystemService(Context.VIBRATOR_SERVICE);
        }
        phone = v;
        input = (InputManager) c.getSystemService(Context.INPUT_SERVICE);
    }

    int caps() {
        int caps = 0;
        if (phone != null && phone.hasVibrator()) {
            caps |= HAP_VIBRATE;
            if (phone.hasAmplitudeControl()) caps |= HAP_AMPLITUDE;
        }
        for (int id : input.getInputDeviceIds()) if (padVibrates(InputDevice.getDevice(id))) caps |= HAP_RUMBLE;
        return caps;
    }

    private static boolean padVibrates(InputDevice d) {
        if (d == null) return false;
        if (Build.VERSION.SDK_INT >= 31) return d.getVibratorManager().getVibratorIds().length > 0;
        return d.getVibrator().hasVibrator();
    }

    /** On / off milliseconds starting with "on" (navigator.vibrate's pattern). */
    int pattern(long[] onOff) {
        if (phone == null || !phone.hasVibrator()) return UNSUPPORTED;
        if (onOff.length < 1 || onOff.length > MAX_STEPS) return INVALID;
        long[] timings = new long[onOff.length + 1]; // Android's waveform starts with a wait
        for (int i = 0; i < onOff.length; i++) {
            if (onOff[i] < 0 || onOff[i] > MAX_MS) return INVALID;
            timings[i + 1] = onOff[i];
        }
        phone.vibrate(VibrationEffect.createWaveform(timings, -1));
        played++;
        Log.i("ludens", "vibrate pattern of " + onOff.length + " entries");
        return OK;
    }

    /** Steps of (ms, strength 0..255); 0 is off. Only on a motor with amplitude control. */
    int wave(long[] ms, int[] strength) {
        if (phone == null || !phone.hasVibrator() || !phone.hasAmplitudeControl()) return UNSUPPORTED;
        if (ms.length < 1 || ms.length > MAX_STEPS || ms.length != strength.length) return INVALID;
        for (int i = 0; i < ms.length; i++) {
            if (ms[i] < 0 || ms[i] > MAX_MS || strength[i] < 0 || strength[i] > 255) return INVALID;
        }
        phone.vibrate(VibrationEffect.createWaveform(ms, strength, -1));
        played++;
        Log.i("ludens", "vibrate wave of " + ms.length + " steps");
        return OK;
    }

    /** Gamepad rumble: on two motors (strong, weak) where the pad has them, else the strongest on its one motor. */
    int rumble(int deviceId, int strong, int weak, int ms) {
        if (deviceId < 0) return (caps() & HAP_RUMBLE) != 0 ? INVALID : UNSUPPORTED;
        InputDevice d = InputDevice.getDevice(deviceId);
        if (!padVibrates(d)) return INVALID;
        if (strong < 0 || strong > 255 || weak < 0 || weak > 255 || ms < 1 || ms > MAX_MS) return INVALID;
        if (Build.VERSION.SDK_INT >= 31) {
            VibratorManager vm = d.getVibratorManager();
            int[] ids = vm.getVibratorIds();
            if (ids.length >= 2) {
                CombinedVibration.ParallelCombination c = CombinedVibration.startParallel();
                if (strong > 0) c.addVibrator(ids[0], VibrationEffect.createOneShot(ms, strong));
                if (weak > 0) c.addVibrator(ids[1], VibrationEffect.createOneShot(ms, weak));
                if (strong > 0 || weak > 0) vm.vibrate(c.combine());
            } else {
                int s = Math.max(strong, weak);
                if (s > 0) vm.vibrate(CombinedVibration.createParallel(VibrationEffect.createOneShot(ms, s)));
            }
        } else {
            int s = Math.max(strong, weak);
            if (s > 0) d.getVibrator().vibrate(VibrationEffect.createOneShot(ms, s));
        }
        played++;
        return OK;
    }

    int cancel() {
        if (caps() == 0) return UNSUPPORTED;
        if (phone != null) phone.cancel();
        for (int id : input.getInputDeviceIds()) {
            InputDevice d = InputDevice.getDevice(id);
            if (!padVibrates(d)) continue;
            if (Build.VERSION.SDK_INT >= 31) d.getVibratorManager().cancel();
            else d.getVibrator().cancel();
        }
        return OK;
    }
}
