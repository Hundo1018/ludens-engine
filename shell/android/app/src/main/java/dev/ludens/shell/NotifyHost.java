package dev.ludens.shell;

import android.Manifest;
import android.app.Activity;
import android.app.AlarmManager;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.os.Build;
import android.os.SystemClock;
import java.util.ArrayList;
import java.util.List;

/**
 * Local notifications (platform/services.mojo SVC_NOTIFY): `key \t delay s \t title \t body` is shown by {@link
 * NotifyReceiver} after the delay, also when the game is closed. The alarm is inexact (AlarmManager.set: no exact-alarm
 * permission, Android may batch it by some minutes) and does not survive a restart of the phone. A key replaces the
 * notification scheduled under it. Android 13 and later ask the player for POST_NOTIFICATIONS, which the bundle must
 * declare: build with `--permissions notifications` (scripts/android_apk.py); without it every request answers
 * ERROR `not declared`.
 */
final class NotifyHost {
    static final int KIND_NOTIFY = 42;
    static final int OK = 0, ERROR = 2;
    static final int REQUEST_CODE = 1006; // the permission request (MainActivity.onRequestPermissionsResult)
    static final String CHANNEL = "ludens";

    private final Activity activity;
    private final Services.Sink sink;
    private final List<Runnable> waiting = new ArrayList<>(); // requests waiting for the permission answer
    private final List<Integer> waitingIds = new ArrayList<>();

    NotifyHost(Activity activity, Services.Sink sink) {
        this.activity = activity;
        this.sink = sink;
        NotificationManager nm = activity.getSystemService(NotificationManager.class);
        nm.createNotificationChannel(new NotificationChannel(CHANNEL, "Game", NotificationManager.IMPORTANCE_DEFAULT));
    }

    private boolean declared() {
        if (Build.VERSION.SDK_INT < 33) return true;
        try {
            String[] ps = activity.getPackageManager().getPackageInfo(activity.getPackageName(), PackageManager.GET_PERMISSIONS).requestedPermissions;
            if (ps != null) for (String p : ps) if (Manifest.permission.POST_NOTIFICATIONS.equals(p)) return true;
        } catch (PackageManager.NameNotFoundException e) {
            return false;
        }
        return false;
    }

    private boolean granted() {
        return Build.VERSION.SDK_INT < 33 || activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED;
    }

    /** AVAIL_GRANTED, AVAIL_PROMPT before the player answered, AVAIL_DENIED, AVAIL_UNSUPPORTED when not declared. */
    int availability() {
        if (!declared()) return 0;
        if (granted()) return 2;
        return activity.getSharedPreferences("ludens_perm", Context.MODE_PRIVATE).getBoolean("notify_asked", false)
            && !activity.shouldShowRequestPermissionRationale(Manifest.permission.POST_NOTIFICATIONS) ? 3 : 1;
    }

    int request(int op, int id, String text) {
        if (op < 1 || op > 3) return -3;
        if (op == 2) {
            cancel(text);
            sink.result(KIND_NOTIFY, id, OK, text);
            return 0;
        }
        if (!declared()) {
            sink.result(KIND_NOTIFY, id, ERROR, "not declared");
            return 0;
        }
        Runnable then = op == 3 ? () -> sink.result(KIND_NOTIFY, id, granted() ? OK : ERROR, granted() ? "granted" : "denied")
            : () -> schedule(id, text);
        if (granted()) {
            then.run();
            return 0;
        }
        synchronized (this) {
            waiting.add(then);
            waitingIds.add(id);
        }
        activity.getSharedPreferences("ludens_perm", Context.MODE_PRIVATE).edit().putBoolean("notify_asked", true).apply();
        activity.runOnUiThread(() -> activity.requestPermissions(new String[] {Manifest.permission.POST_NOTIFICATIONS}, REQUEST_CODE));
        return 0;
    }

    /** The player answered the permission prompt: run what waited for it. */
    void permissionAnswered() {
        List<Runnable> rs;
        synchronized (this) {
            rs = new ArrayList<>(waiting);
            waiting.clear();
            waitingIds.clear();
        }
        for (Runnable r : rs) r.run();
    }

    private PendingIntent pending(String key, String title, String body, int flags) {
        Intent i = new Intent(activity, NotifyReceiver.class).putExtra("key", key).putExtra("title", title).putExtra("body", body);
        return PendingIntent.getBroadcast(activity, key.hashCode(), i, flags | PendingIntent.FLAG_IMMUTABLE);
    }

    private void schedule(int id, String text) {
        String[] f = text.split("\t", -1);
        if (f.length < 3) {
            sink.result(KIND_NOTIFY, id, ERROR, "bad request");
            return;
        }
        if (!granted()) {
            sink.result(KIND_NOTIFY, id, ERROR, "denied");
            return;
        }
        long delay;
        try { delay = Long.parseLong(f[1]); } catch (NumberFormatException e) { delay = -1; }
        if (delay < 1) {
            sink.result(KIND_NOTIFY, id, ERROR, "bad delay");
            return;
        }
        AlarmManager am = activity.getSystemService(AlarmManager.class);
        am.set(AlarmManager.ELAPSED_REALTIME_WAKEUP, SystemClock.elapsedRealtime() + delay * 1000,
            pending(f[0], f[2], f.length > 3 ? f[3] : "", PendingIntent.FLAG_UPDATE_CURRENT));
        sink.result(KIND_NOTIFY, id, OK, f[0]);
    }

    private void cancel(String key) {
        PendingIntent p = pending(key, "", "", PendingIntent.FLAG_NO_CREATE);
        if (p != null) {
            activity.getSystemService(AlarmManager.class).cancel(p);
            p.cancel();
        }
        activity.getSystemService(NotificationManager.class).cancel(key, 0);
    }
}
