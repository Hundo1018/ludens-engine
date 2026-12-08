package dev.ludens.shell;

import android.app.Activity;
import android.content.Intent;
import android.net.Uri;
import android.util.Log;
import com.android.billingclient.api.AcknowledgePurchaseParams;
import com.android.billingclient.api.BillingClient;
import com.android.billingclient.api.BillingClientStateListener;
import com.android.billingclient.api.BillingFlowParams;
import com.android.billingclient.api.BillingResult;
import com.android.billingclient.api.ConsumeParams;
import com.android.billingclient.api.PendingPurchasesParams;
import com.android.billingclient.api.ProductDetails;
import com.android.billingclient.api.Purchase;
import com.android.billingclient.api.QueryProductDetailsParams;
import com.android.billingclient.api.QueryPurchasesParams;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Collections;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/**
 * The store service of app/os_service.mojo on Google Play Billing (docs/store-ads.md). Requests come from the game
 * thread as text, results go back as KIND_STORE_* packets through {@link Services.Sink}. One-time products ("inapp") and
 * subscriptions ("subs": one product line per offer, bought with the offer's token; a change of plan replaces the old
 * purchase with SubscriptionProductReplacementParams, Billing 8.2 and later). Requests made before the connection is up
 * wait for it; a connection that fails answers every waiting request with STATUS_ERROR and the Billing response code's
 * name.
 */
final class Billing {
    static final int KIND_PRODUCTS = 25, KIND_PURCHASE = 26, KIND_FINISH = 27, KIND_OWNED = 28;
    static final int OK = 0, ERROR = 2, CANCELLED = 3, PENDING = 4, OWNED = 5;
    static final int OP_QUERY = 1, OP_PURCHASE = 2, OP_FINISH = 3, OP_OWNED = 4, OP_SUBSCRIBE = 5, OP_MANAGE = 6;

    private final Activity activity;
    private final Services.Sink sink;
    private final BillingClient client;
    private final Map<String, ProductDetails> details = new HashMap<>();
    private final ArrayDeque<Runnable> waiting = new ArrayDeque<>();
    private volatile int state; // 0 connecting, 1 ready, 2 unavailable
    private String failure = "";
    private int purchaseId = -1; // the request a running billing flow answers

    Billing(Activity activity, Services.Sink sink) {
        this.activity = activity;
        this.sink = sink;
        client = BillingClient.newBuilder(activity)
            .setListener(this::onPurchasesUpdated)
            .enablePendingPurchases(PendingPurchasesParams.newBuilder().enableOneTimeProducts().enablePrepaidPlans().build())
            .enableAutoServiceReconnection()
            .build();
        client.startConnection(new BillingClientStateListener() {
            @Override public void onBillingSetupFinished(BillingResult r) {
                synchronized (Billing.this) {
                    state = r.getResponseCode() == BillingClient.BillingResponseCode.OK ? 1 : 2;
                    failure = codeName(r);
                    Log.i("ludens", "billing setup: " + failure + " " + r.getDebugMessage());
                }
                drain();
            }
            @Override public void onBillingServiceDisconnected() {
                Log.i("ludens", "billing service disconnected");
            }
        });
    }

    /** AVAIL_PROMPT (1) while connecting, AVAIL_GRANTED (2) when connected, AVAIL_UNSUPPORTED (0) when it failed. */
    int availability() {
        return state == 1 ? 2 : state == 0 ? 1 : 0;
    }

    void request(int op, int id, String text) {
        Runnable r = () -> run(op, id, text);
        synchronized (this) {
            if (state == 0) {
                waiting.add(r);
                return;
            }
        }
        r.run();
    }

    private void drain() {
        List<Runnable> rs;
        synchronized (this) {
            rs = new ArrayList<>(waiting);
            waiting.clear();
        }
        for (Runnable r : rs) r.run();
    }

    private void run(int op, int id, String text) {
        int kind = op == OP_QUERY ? KIND_PRODUCTS : op == OP_PURCHASE || op == OP_SUBSCRIBE ? KIND_PURCHASE : op == OP_FINISH ? KIND_FINISH : KIND_OWNED;
        if (op == OP_MANAGE) {
            manage(text); // a web page of Play: works without a Billing connection
            return;
        }
        if (state != 1) {
            sink.result(kind, id, ERROR, failure.isEmpty() ? "BILLING_UNAVAILABLE" : failure);
            return;
        }
        switch (op) {
            case OP_QUERY: query(id, List.of(text.split("\n")), null); break;
            case OP_PURCHASE: purchase(id, text); break;
            case OP_FINISH: finish(id, text); break;
            case OP_OWNED: owned(id); break;
            case OP_SUBSCRIBE: subscribe(id, text); break;
            default: sink.result(kind, id, ERROR, "unknown op " + op);
        }
    }

    /**
     * Product details for `ids`, asked once per product type (one-time, then subscriptions: Play takes one type per
     * query); `then` (when not null) runs after they are cached instead of sending the result.
     */
    private void query(int id, List<String> ids, Runnable then) {
        List<QueryProductDetailsParams.Product> inapp = new ArrayList<>(), subs = new ArrayList<>();
        for (String p : ids) {
            inapp.add(QueryProductDetailsParams.Product.newBuilder().setProductId(p).setProductType(BillingClient.ProductType.INAPP).build());
            subs.add(QueryProductDetailsParams.Product.newBuilder().setProductId(p).setProductType(BillingClient.ProductType.SUBS).build());
        }
        client.queryProductDetailsAsync(QueryProductDetailsParams.newBuilder().setProductList(inapp).build(), (r, result) -> {
            if (r.getResponseCode() != BillingClient.BillingResponseCode.OK) {
                sink.result(then == null ? KIND_PRODUCTS : KIND_PURCHASE, id, ERROR, codeName(r));
                return;
            }
            List<ProductDetails> found = new ArrayList<>(result.getProductDetailsList());
            client.queryProductDetailsAsync(QueryProductDetailsParams.newBuilder().setProductList(subs).build(), (r2, result2) -> {
                if (r2.getResponseCode() == BillingClient.BillingResponseCode.OK) found.addAll(result2.getProductDetailsList());
                else if (r2.getResponseCode() != BillingClient.BillingResponseCode.FEATURE_NOT_SUPPORTED) {
                    sink.result(then == null ? KIND_PRODUCTS : KIND_PURCHASE, id, ERROR, codeName(r2));
                    return;
                }
                StringBuilder b = new StringBuilder();
                for (String want : ids) {
                    for (ProductDetails d : found) {
                        if (!d.getProductId().equals(want)) continue;
                        synchronized (details) { details.put(d.getProductId(), d); }
                        lines(b, d);
                    }
                }
                if (then != null) then.run();
                else sink.result(KIND_PRODUCTS, id, OK, b.toString());
            });
        });
    }

    /** The product lines of `d` (platform/store.mojo): one for a one-time product, one per offer of a subscription. */
    private static void lines(StringBuilder b, ProductDetails d) {
        ProductDetails.OneTimePurchaseOfferDetails o = d.getOneTimePurchaseOfferDetails();
        if (o != null) {
            if (b.length() > 0) b.append('\n');
            b.append(d.getProductId()).append('\t').append(d.getProductType()).append('\t').append(clean(o.getFormattedPrice()))
                .append('\t').append(o.getPriceAmountMicros()).append('\t').append(o.getPriceCurrencyCode()).append('\t')
                .append(clean(d.getName()));
        }
        List<ProductDetails.SubscriptionOfferDetails> offers = d.getSubscriptionOfferDetails();
        if (offers == null) return;
        for (ProductDetails.SubscriptionOfferDetails s : offers) {
            List<ProductDetails.PricingPhase> phases = s.getPricingPhases().getPricingPhaseList();
            if (phases.isEmpty()) continue;
            ProductDetails.PricingPhase last = phases.get(phases.size() - 1);
            StringBuilder ph = new StringBuilder();
            for (ProductDetails.PricingPhase p : phases) {
                if (ph.length() > 0) ph.append(',');
                ph.append(p.getPriceAmountMicros()).append(':').append(p.getBillingPeriod()).append(':').append(p.getBillingCycleCount())
                    .append(':').append(p.getRecurrenceMode());
            }
            if (b.length() > 0) b.append('\n');
            b.append(d.getProductId()).append('\t').append(d.getProductType()).append('\t').append(clean(last.getFormattedPrice()))
                .append('\t').append(last.getPriceAmountMicros()).append('\t').append(last.getPriceCurrencyCode()).append('\t')
                .append(clean(d.getName())).append('\t').append(clean(s.getBasePlanId())).append('\t')
                .append(s.getOfferId() == null ? "" : clean(s.getOfferId())).append('\t').append(clean(s.getOfferToken())).append('\t')
                .append(clean(last.getBillingPeriod())).append('\t').append(ph);
        }
    }

    private void purchase(int id, String product) {
        ProductDetails d;
        synchronized (details) { d = details.get(product); }
        if (d == null) {
            query(id, Collections.singletonList(product), () -> {
                ProductDetails got;
                synchronized (details) { got = details.get(product); }
                if (got == null) sink.result(KIND_PURCHASE, id, ERROR, "ITEM_UNAVAILABLE");
                else purchase(id, got);
            });
        } else {
            purchase(id, d);
        }
    }

    private void purchase(int id, ProductDetails d) {
        if (BillingClient.ProductType.SUBS.equals(d.getProductType())) {
            sink.result(KIND_PURCHASE, id, ERROR, "DEVELOPER_ERROR: a subscription needs subscribe");
            return;
        }
        launch(id, BillingFlowParams.newBuilder().setProductDetailsParamsList(Collections.singletonList(
            BillingFlowParams.ProductDetailsParams.newBuilder().setProductDetails(d).build())).build());
    }

    /** `product \t offer_token \t old_product \t old_token \t mode` (app/os_service.mojo op 5). */
    private void subscribe(int id, String text) {
        String[] f = text.split("\t", -1);
        if (f.length != 5) {
            sink.result(KIND_PURCHASE, id, ERROR, "subscribe needs 5 fields");
            return;
        }
        Runnable go = () -> {
            ProductDetails d;
            synchronized (details) { d = details.get(f[0]); }
            List<ProductDetails.SubscriptionOfferDetails> offers = d == null ? null : d.getSubscriptionOfferDetails();
            boolean known = false;
            if (offers != null) for (ProductDetails.SubscriptionOfferDetails o : offers) known |= o.getOfferToken().equals(f[1]);
            if (!known) {
                sink.result(KIND_PURCHASE, id, ERROR, "ITEM_UNAVAILABLE");
                return;
            }
            BillingFlowParams.ProductDetailsParams.Builder pd = BillingFlowParams.ProductDetailsParams.newBuilder().setProductDetails(d).setOfferToken(f[1]);
            BillingFlowParams.Builder flow = BillingFlowParams.newBuilder();
            if (!f[3].isEmpty()) {
                int mode;
                try { mode = Integer.parseInt(f[4]); } catch (NumberFormatException e) { mode = 0; }
                pd.setSubscriptionProductReplacementParams(BillingFlowParams.ProductDetailsParams.SubscriptionProductReplacementParams.newBuilder()
                    .setOldProductId(f[2]).setReplacementMode(mode).build());
                flow.setSubscriptionUpdateParams(BillingFlowParams.SubscriptionUpdateParams.newBuilder().setOldPurchaseToken(f[3]).build());
            }
            launch(id, flow.setProductDetailsParamsList(Collections.singletonList(pd.build())).build());
        };
        boolean cached;
        synchronized (details) { cached = details.containsKey(f[0]); }
        if (cached) go.run();
        else query(id, Collections.singletonList(f[0]), go);
    }

    /** Play's page where the player cancels or changes a subscription. No result. */
    private void manage(String product) {
        Uri u = Uri.parse("https://play.google.com/store/account/subscriptions?sku=" + Uri.encode(product) + "&package="
            + Uri.encode(activity.getPackageName()));
        activity.runOnUiThread(() -> {
            try {
                activity.startActivity(new Intent(Intent.ACTION_VIEW, u));
            } catch (RuntimeException e) {
                Log.w("ludens", "manage subscription: " + e);
            }
        });
    }

    private void launch(int id, BillingFlowParams p) {
        activity.runOnUiThread(() -> {
            synchronized (this) {
                if (purchaseId >= 0) {
                    sink.result(KIND_PURCHASE, id, ERROR, "another purchase is running");
                    return;
                }
                purchaseId = id;
            }
            BillingResult r = client.launchBillingFlow(activity, p);
            if (r.getResponseCode() != BillingClient.BillingResponseCode.OK) answer(r, null);
        });
    }

    private void onPurchasesUpdated(BillingResult r, List<Purchase> purchases) {
        answer(r, purchases);
    }

    /** The result of the running billing flow, or id 0 packets for purchases nobody asked for right now. */
    private void answer(BillingResult r, List<Purchase> purchases) {
        int id;
        synchronized (this) {
            id = purchaseId;
            purchaseId = -1;
        }
        int code = r.getResponseCode();
        if (code == BillingClient.BillingResponseCode.OK && purchases != null) {
            for (Purchase p : purchases) {
                boolean pending = p.getPurchaseState() == Purchase.PurchaseState.PENDING;
                sink.result(KIND_PURCHASE, Math.max(id, 0), pending ? PENDING : OK, line(p));
                id = 0;
            }
            return;
        }
        if (id < 0) id = 0;
        int status = code == BillingClient.BillingResponseCode.USER_CANCELED ? CANCELLED
            : code == BillingClient.BillingResponseCode.ITEM_ALREADY_OWNED ? OWNED : ERROR;
        sink.result(KIND_PURCHASE, id, status, codeName(r));
    }

    private void finish(int id, String text) {
        int tab = text.indexOf('\t');
        String how = tab < 0 ? "" : text.substring(0, tab), token = tab < 0 ? "" : text.substring(tab + 1);
        if ("consume".equals(how)) {
            client.consumeAsync(ConsumeParams.newBuilder().setPurchaseToken(token).build(),
                (r, t) -> sink.result(KIND_FINISH, id, r.getResponseCode() == 0 ? OK : ERROR, r.getResponseCode() == 0 ? token : codeName(r)));
        } else if ("ack".equals(how)) {
            client.acknowledgePurchase(AcknowledgePurchaseParams.newBuilder().setPurchaseToken(token).build(),
                r -> sink.result(KIND_FINISH, id, r.getResponseCode() == 0 ? OK : ERROR, r.getResponseCode() == 0 ? token : codeName(r)));
        } else {
            sink.result(KIND_FINISH, id, ERROR, "finish needs consume or ack");
        }
    }

    /** One-time purchases not consumed, then active subscriptions (a cancelled one stays until its paid time ends). */
    private void owned(int id) {
        client.queryPurchasesAsync(QueryPurchasesParams.newBuilder().setProductType(BillingClient.ProductType.INAPP).build(), (r, list) -> {
            if (r.getResponseCode() != BillingClient.BillingResponseCode.OK) {
                sink.result(KIND_OWNED, id, ERROR, codeName(r));
                return;
            }
            List<Purchase> all = new ArrayList<>(list);
            client.queryPurchasesAsync(QueryPurchasesParams.newBuilder().setProductType(BillingClient.ProductType.SUBS).build(), (r2, subs) -> {
                if (r2.getResponseCode() == BillingClient.BillingResponseCode.OK) all.addAll(subs);
                else if (r2.getResponseCode() != BillingClient.BillingResponseCode.FEATURE_NOT_SUPPORTED) {
                    sink.result(KIND_OWNED, id, ERROR, codeName(r2));
                    return;
                }
                StringBuilder b = new StringBuilder();
                for (Purchase p : all) {
                    if (b.length() > 0) b.append('\n');
                    b.append(line(p));
                }
                sink.result(KIND_OWNED, id, OK, b.toString());
            });
        });
    }

    /** `product \t token \t order \t state \t acknowledged \t auto_renewing` (platform/store.mojo). */
    private static String line(Purchase p) {
        String order = p.getOrderId() == null ? "" : p.getOrderId();
        int state = p.getPurchaseState() == Purchase.PurchaseState.PENDING ? 2 : 1;
        return p.getProducts().get(0) + "\t" + p.getPurchaseToken() + "\t" + order + "\t" + state + "\t" + (p.isAcknowledged() ? 1 : 0)
            + "\t" + (p.isAutoRenewing() ? 1 : 0);
    }

    private static String clean(String s) {
        return s == null ? "" : s.replace('\t', ' ').replace('\n', ' ');
    }

    static String codeName(BillingResult r) {
        switch (r.getResponseCode()) {
            case BillingClient.BillingResponseCode.OK: return "OK";
            case BillingClient.BillingResponseCode.USER_CANCELED: return "USER_CANCELED";
            case BillingClient.BillingResponseCode.SERVICE_UNAVAILABLE: return "SERVICE_UNAVAILABLE";
            case BillingClient.BillingResponseCode.BILLING_UNAVAILABLE: return "BILLING_UNAVAILABLE";
            case BillingClient.BillingResponseCode.ITEM_UNAVAILABLE: return "ITEM_UNAVAILABLE";
            case BillingClient.BillingResponseCode.DEVELOPER_ERROR: return "DEVELOPER_ERROR";
            case BillingClient.BillingResponseCode.ERROR: return "ERROR";
            case BillingClient.BillingResponseCode.ITEM_ALREADY_OWNED: return "ITEM_ALREADY_OWNED";
            case BillingClient.BillingResponseCode.ITEM_NOT_OWNED: return "ITEM_NOT_OWNED";
            case BillingClient.BillingResponseCode.NETWORK_ERROR: return "NETWORK_ERROR";
            case BillingClient.BillingResponseCode.FEATURE_NOT_SUPPORTED: return "FEATURE_NOT_SUPPORTED";
            case BillingClient.BillingResponseCode.SERVICE_DISCONNECTED: return "SERVICE_DISCONNECTED";
            default: return "CODE_" + r.getResponseCode();
        }
    }
}
