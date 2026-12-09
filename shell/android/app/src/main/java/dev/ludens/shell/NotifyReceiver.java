package dev.ludens.shell;

import android.app.Notification;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;

/** Shows a notification NotifyHost scheduled; tapping it opens the game. Runs without the game process being up. */
public final class NotifyReceiver extends BroadcastReceiver {
    @Override
    public void onReceive(Context ctx, Intent in) {
        String key = in.getStringExtra("key");
        Intent open = new Intent(ctx, MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP);
        PendingIntent tap = PendingIntent.getActivity(ctx, 0, open, PendingIntent.FLAG_IMMUTABLE);
        Notification n = new Notification.Builder(ctx, NotifyHost.CHANNEL)
            .setSmallIcon(R.drawable.ic_notify)
            .setContentTitle(in.getStringExtra("title"))
            .setContentText(in.getStringExtra("body"))
            .setContentIntent(tap)
            .setAutoCancel(true)
            .build();
        try {
            ctx.getSystemService(NotificationManager.class).notify(key, 0, n);
        } catch (SecurityException e) {
            // the permission was taken back after the notification was scheduled: nothing is shown
        }
    }
}
