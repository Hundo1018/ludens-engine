package dev.ludens.shell;

import android.app.Activity;

/**
 * The store and ads services of app/os_service.mojo (os_svc_available / os_svc_request): requests from the game
 * thread, results back to the native side as KIND_STORE_* / KIND_ADS_* packets (w2c_android_os.c). Built lazily, on
 * the first request or availability check, so a game that sells nothing never connects to Play Billing or loads the
 * ad SDK.
 */
final class Services {
    static final int SVC_STORE = 1, SVC_ADS = 2;

    interface Sink {
        void result(int kind, int id, int status, String text);
    }

    private final Activity activity;
    private final Sink sink;
    private Billing billing;
    private AdsHost ads;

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

    /** AVAIL_* of a service: 0 none, 1 connecting, 2 ready. */
    int available(int svc) {
        if (svc == SVC_STORE) return billing().availability();
        if (svc == SVC_ADS) return ads().availability();
        return 0;
    }

    /** 0 queued, -5 no such service. */
    int request(int svc, int op, int id, String text) {
        if (svc == SVC_STORE) billing().request(op, id, text);
        else if (svc == SVC_ADS) ads().request(op, id, text);
        else return -5;
        return 0;
    }
}
