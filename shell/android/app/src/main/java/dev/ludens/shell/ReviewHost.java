package dev.ludens.shell;

import android.app.Activity;
import android.content.pm.PackageManager;
import com.google.android.play.core.review.ReviewException;
import com.google.android.play.core.review.ReviewManager;
import com.google.android.play.core.review.ReviewManagerFactory;
import com.google.android.play.core.review.testing.FakeReviewManager;

/**
 * The review service of app/os_service.mojo (SVC_REVIEW; docs/store-ads.md): Google Play's in-app review. The result
 * is a KIND_REVIEW packet: OK `done` when the flow ran to its end (Play does not say whether the dialog showed or the
 * player rated), ERROR with Play's error code otherwise. The request text `fake` uses Play's test flow
 * (FakeReviewManager), which needs no Play Store and shows nothing.
 */
final class ReviewHost {
    static final int KIND_REVIEW = 40;
    static final int OK = 0, ERROR = 2;

    private final Activity activity;
    private final Services.Sink sink;

    ReviewHost(Activity activity, Services.Sink sink) {
        this.activity = activity;
        this.sink = sink;
    }

    /** AVAIL_GRANTED when the Play Store app is installed, AVAIL_UNSUPPORTED otherwise. */
    int availability() {
        try {
            activity.getPackageManager().getPackageInfo("com.android.vending", 0);
            return 2;
        } catch (PackageManager.NameNotFoundException e) {
            return 0;
        }
    }

    void request(int op, int id, String text) {
        ReviewManager m = "fake".equals(text) ? new FakeReviewManager(activity) : ReviewManagerFactory.create(activity);
        m.requestReviewFlow().addOnCompleteListener(t -> {
            if (!t.isSuccessful()) {
                Exception e = t.getException();
                String why = e instanceof ReviewException ? "review error " + ((ReviewException) e).getErrorCode()
                        : String.valueOf(e);
                sink.result(KIND_REVIEW, id, ERROR, why);
                return;
            }
            activity.runOnUiThread(() -> m.launchReviewFlow(activity, t.getResult()).addOnCompleteListener(t2 ->
                    sink.result(KIND_REVIEW, id, t2.isSuccessful() ? OK : ERROR, t2.isSuccessful() ? "done" : String.valueOf(t2.getException()))));
        });
    }
}
