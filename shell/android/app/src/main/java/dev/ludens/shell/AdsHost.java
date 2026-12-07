package dev.ludens.shell;

import android.app.Activity;
import android.util.Log;
import android.view.Gravity;
import android.view.ViewGroup;
import android.widget.FrameLayout;
import androidx.annotation.NonNull;
import com.google.android.gms.ads.AdListener;
import com.google.android.gms.ads.AdRequest;
import com.google.android.gms.ads.AdSize;
import com.google.android.gms.ads.AdView;
import com.google.android.gms.ads.FullScreenContentCallback;
import com.google.android.gms.ads.LoadAdError;
import com.google.android.gms.ads.MobileAds;
import com.google.android.gms.ads.interstitial.InterstitialAd;
import com.google.android.gms.ads.interstitial.InterstitialAdLoadCallback;
import com.google.android.gms.ads.rewarded.RewardedAd;
import com.google.android.gms.ads.rewarded.RewardedAdLoadCallback;
import com.google.android.ump.ConsentInformation;
import com.google.android.ump.ConsentRequestParameters;
import com.google.android.ump.UserMessagingPlatform;

/**
 * The ads service of app/os_service.mojo on Google AdMob, with Google's User Messaging Platform for consent
 * (docs/store-ads.md). Every SDK call runs on the UI thread, as the SDK requires; results go back as KIND_ADS_*
 * packets. The app id is the manifest's com.google.android.gms.ads.APPLICATION_ID (build.gradle.kts, property
 * ludens.admobAppId; Google's test app id by default).
 */
final class AdsHost {
    static final int KIND_CONSENT = 29, KIND_LOAD = 30, KIND_SHOW = 31;
    static final int OK = 0, ERROR = 2;
    static final int OP_CONSENT = 1, OP_LOAD = 2, OP_SHOW = 3, OP_BANNER = 4, OP_HIDE = 5;
    static final int INTERSTITIAL = 1, REWARDED = 2;

    private final Activity activity;
    private final Services.Sink sink;
    private volatile boolean started;
    private InterstitialAd interstitial;
    private RewardedAd rewarded;
    private AdView banner;

    AdsHost(Activity activity, Services.Sink sink) {
        this.activity = activity;
        this.sink = sink;
        new Thread(() -> {
            MobileAds.initialize(activity, status -> {
                started = true;
                Log.i("ludens", "ads sdk started");
            });
        }, "ludens-ads-init").start();
    }

    /** AVAIL_GRANTED once the SDK has started, AVAIL_PROMPT before. */
    int availability() {
        return started ? 2 : 1;
    }

    void request(int op, int id, String text) {
        activity.runOnUiThread(() -> {
            try {
                run(op, id, text);
            } catch (RuntimeException e) {
                Log.w("ludens", "ads request failed", e);
                sink.result(op == OP_CONSENT ? KIND_CONSENT : op == OP_SHOW ? KIND_SHOW : KIND_LOAD, id, ERROR, String.valueOf(e));
            }
        });
    }

    private void run(int op, int id, String text) {
        String[] f = text.split("\t", -1);
        switch (op) {
            case OP_CONSENT: consent(id); break;
            case OP_LOAD: load(id, Integer.parseInt(f[0]), f.length > 1 ? f[1] : ""); break;
            case OP_SHOW: show(id, Integer.parseInt(f[0])); break;
            case OP_BANNER: banner(id, f[0], f.length > 1 && "1".equals(f[1])); break;
            case OP_HIDE: hideBanner(); break;
            default: sink.result(KIND_LOAD, id, ERROR, "unknown op " + op);
        }
    }

    private void consent(int id) {
        ConsentInformation info = UserMessagingPlatform.getConsentInformation(activity);
        info.requestConsentInfoUpdate(activity, new ConsentRequestParameters.Builder().build(),
            () -> UserMessagingPlatform.loadAndShowConsentFormIfRequired(activity, err -> {
                if (err != null) Log.w("ludens", "consent form: " + err.getMessage());
                sink.result(KIND_CONSENT, id, OK, (info.canRequestAds() ? 1 : 0) + "\t" + info.getConsentStatus());
            }),
            err -> sink.result(KIND_CONSENT, id, ERROR, err.getErrorCode() + " " + clean(err.getMessage())));
    }

    private void load(int id, int format, String unit) {
        AdRequest req = new AdRequest.Builder().build();
        if (format == INTERSTITIAL) {
            InterstitialAd.load(activity, unit, req, new InterstitialAdLoadCallback() {
                @Override public void onAdLoaded(@NonNull InterstitialAd ad) {
                    interstitial = ad;
                    sink.result(KIND_LOAD, id, OK, "");
                }
                @Override public void onAdFailedToLoad(@NonNull LoadAdError e) {
                    sink.result(KIND_LOAD, id, ERROR, e.getCode() + " " + clean(e.getMessage()));
                }
            });
        } else if (format == REWARDED) {
            RewardedAd.load(activity, unit, req, new RewardedAdLoadCallback() {
                @Override public void onAdLoaded(@NonNull RewardedAd ad) {
                    rewarded = ad;
                    sink.result(KIND_LOAD, id, OK, "");
                }
                @Override public void onAdFailedToLoad(@NonNull LoadAdError e) {
                    sink.result(KIND_LOAD, id, ERROR, e.getCode() + " " + clean(e.getMessage()));
                }
            });
        } else {
            sink.result(KIND_LOAD, id, ERROR, "format " + format);
        }
    }

    private FullScreenContentCallback events(int id) {
        return new FullScreenContentCallback() {
            @Override public void onAdShowedFullScreenContent() { sink.result(KIND_SHOW, id, OK, "shown"); }
            @Override public void onAdDismissedFullScreenContent() { sink.result(KIND_SHOW, id, OK, "closed"); }
            @Override public void onAdFailedToShowFullScreenContent(@NonNull com.google.android.gms.ads.AdError e) {
                sink.result(KIND_SHOW, id, ERROR, e.getCode() + " " + clean(e.getMessage()));
            }
        };
    }

    private void show(int id, int format) {
        if (format == INTERSTITIAL && interstitial != null) {
            InterstitialAd ad = interstitial;
            interstitial = null;
            ad.setFullScreenContentCallback(events(id));
            ad.show(activity);
        } else if (format == REWARDED && rewarded != null) {
            RewardedAd ad = rewarded;
            rewarded = null;
            ad.setFullScreenContentCallback(events(id));
            ad.show(activity, item -> sink.result(KIND_SHOW, id, OK, "reward\t" + item.getAmount() + "\t" + clean(item.getType())));
        } else {
            sink.result(KIND_SHOW, id, ERROR, "not loaded");
        }
    }

    private void banner(int id, String unit, boolean top) {
        hideBanner();
        AdView v = new AdView(activity);
        v.setAdSize(AdSize.BANNER);
        v.setAdUnitId(unit);
        v.setAdListener(new AdListener() {
            @Override public void onAdLoaded() { sink.result(KIND_LOAD, id, OK, ""); }
            @Override public void onAdFailedToLoad(@NonNull LoadAdError e) {
                sink.result(KIND_LOAD, id, ERROR, e.getCode() + " " + clean(e.getMessage()));
            }
        });
        FrameLayout.LayoutParams lp = new FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT,
            ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.CENTER_HORIZONTAL | (top ? Gravity.TOP : Gravity.BOTTOM));
        activity.addContentView(v, lp);
        banner = v;
        v.loadAd(new AdRequest.Builder().build());
    }

    private void hideBanner() {
        if (banner == null) return;
        ViewGroup parent = (ViewGroup) banner.getParent();
        if (parent != null) parent.removeView(banner);
        banner.destroy();
        banner = null;
    }

    private static String clean(String s) {
        return s == null ? "" : s.replace('\t', ' ').replace('\n', ' ');
    }
}
