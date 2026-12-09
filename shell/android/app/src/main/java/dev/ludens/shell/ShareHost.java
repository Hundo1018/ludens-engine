package dev.ludens.shell;

import android.app.Activity;
import android.content.ActivityNotFoundException;
import android.content.Intent;

/**
 * The share service (platform/services.mojo SVC_SHARE): Android's share sheet with the game's text. The request is
 * `title \t text \t url`. The chooser does not say which app the player picked or whether they sent anything, so the
 * answer is KIND_SHARE OK `opened` once it is up, ERROR when no app can take text.
 */
final class ShareHost {
    static final int KIND_SHARE = 41;
    static final int OK = 0, ERROR = 2;

    private final Activity activity;
    private final Services.Sink sink;

    ShareHost(Activity activity, Services.Sink sink) {
        this.activity = activity;
        this.sink = sink;
    }

    int availability() {
        return 2;
    }

    int request(int op, int id, String text) {
        if (op != 1) return -3;
        String[] f = text.split("\t", -1);
        String title = f.length > 0 ? f[0] : "", body = f.length > 1 ? f[1] : "", url = f.length > 2 ? f[2] : "";
        String all = url.isEmpty() ? body : body.isEmpty() ? url : body + "\n" + url;
        Intent send = new Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, all);
        if (!title.isEmpty()) send.putExtra(Intent.EXTRA_SUBJECT, title).putExtra(Intent.EXTRA_TITLE, title);
        activity.runOnUiThread(() -> {
            try {
                activity.startActivity(Intent.createChooser(send, title.isEmpty() ? null : title));
                sink.result(KIND_SHARE, id, OK, "opened");
            } catch (ActivityNotFoundException e) {
                sink.result(KIND_SHARE, id, ERROR, "unsupported");
            }
        });
        return 0;
    }
}
