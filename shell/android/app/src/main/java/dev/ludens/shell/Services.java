package dev.ludens.shell;

import android.app.Activity;
import java.nio.charset.StandardCharsets;

/**
 * The services of app/os_service.mojo (os_svc_available / os_svc_request): store, ads, Play Games and in-app review.
 * Requests come from the game thread; results go back to the native side as packets (w2c_android_os.c). Each service
 * is built lazily, on its first request or availability check, so a game that sells nothing never connects to Play
 * Billing or loads the ad SDK.
 */
final class Services {
    static final int SVC_STORE = 1, SVC_ADS = 2, SVC_GAMES = 3, SVC_REVIEW = 4;

    interface Sink {
        void bytes(int kind, int id, int status, byte[] data);

        default void result(int kind, int id, int status, String text) {
            bytes(kind, id, status, text.getBytes(StandardCharsets.UTF_8));
        }
    }

    private final Activity activity;
    private final Sink sink;
    private Billing billing;
    private AdsHost ads;
    private Games games;
    private ReviewHost review;

    Services(Activity activity, Sink sink) {
        this.activity = activity;
        this.sink = sink;
    }

    private synchronized Billing billing() {
        if (billing == null) billing = new Billing(activity, sink);
        return billing;
    }

    private synchronized AdsHost ads() {
        if (ads == null) ads = new AdsHost(activity, sink);
        return ads;
    }

    private synchronized Games games() {
        if (games == null) games = new Games(activity, sink);
        return games;
    }

    private synchronized ReviewHost review() {
        if (review == null) review = new ReviewHost(activity, sink);
        return review;
    }

    /** AVAIL_* of a service: 0 none, 1 connecting, 2 ready. */
    int available(int svc) {
        if (svc == SVC_STORE) return billing().availability();
        if (svc == SVC_ADS) return ads().availability();
        if (svc == SVC_GAMES) return games().availability();
        if (svc == SVC_REVIEW) return review().availability();
        return 0;
    }

    /** 0 queued, -5 no such service. */
    int request(int svc, int op, int id, byte[] data) {
        String text = new String(data, StandardCharsets.UTF_8);
        if (svc == SVC_STORE) billing().request(op, id, text);
        else if (svc == SVC_ADS) ads().request(op, id, text);
        else if (svc == SVC_GAMES) return games().request(op, id, data);
        else if (svc == SVC_REVIEW) review().request(op, id, text);
        else return -5;
        return 0;
    }
}
