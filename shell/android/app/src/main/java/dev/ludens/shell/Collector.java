package dev.ludens.shell;

import android.content.Context;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.os.Bundle;
import android.util.Log;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicLong;

/**
 * The telemetry collector (#147, docs/telemetry.md): an HTTPS (or, for a test through `adb reverse`, http://127.0.0.1)
 * URL that every message the module sends is POSTed to as application/octet-stream, one request per message, as
 * shell/web/telemetry_host.mjs does. The URL comes from the launch extra ludens_collector or the manifest's meta-data
 * dev.ludens.collector; with neither there is no collector and the module never asks for consent. At most 16 posts are
 * in flight; a 17th is refused (-4, the module keeps the batch and tries again a period later). No cookies, no
 * credentials: the request carries the bytes and nothing else.
 */
final class Collector {
    static final int MAX_IN_FLIGHT = 16;
    static final int MAX_MESSAGE = 8 << 20;

    final String url;
    private final ExecutorService pool = Executors.newSingleThreadExecutor(r -> new Thread(r, "ludens-collector"));
    private final AtomicInteger inFlight = new AtomicInteger();
    final AtomicLong sent = new AtomicLong(), ok = new AtomicLong(), failed = new AtomicLong();

    private Collector(String url) { this.url = url; }

    /** The collector for this launch: `extra` when given, otherwise the manifest's meta-data; null with neither. */
    static Collector from(Context c, String extra) {
        String u = extra;
        if (u == null || u.isEmpty()) {
            try {
                ApplicationInfo ai = c.getPackageManager().getApplicationInfo(c.getPackageName(), PackageManager.GET_META_DATA);
                Bundle md = ai.metaData;
                u = md == null ? null : md.getString("dev.ludens.collector");
            } catch (PackageManager.NameNotFoundException e) {
                u = null;
            }
        }
        if (u == null || u.isEmpty()) return null;
        if (!u.startsWith("https://") && !u.startsWith("http://127.0.0.1") && !u.startsWith("http://localhost")) {
            Log.w("ludens", "collector " + u + " refused: https only (http only to this device, for adb reverse)");
            return null;
        }
        Log.i("ludens", "collector " + u);
        return new Collector(u);
    }

    /** 0 posted, -4 with MAX_IN_FLIGHT posts in flight, -3 empty or too large. */
    int post(byte[] data) {
        if (data == null || data.length == 0 || data.length > MAX_MESSAGE) return -3;
        if (inFlight.incrementAndGet() > MAX_IN_FLIGHT) {
            inFlight.decrementAndGet();
            return -4;
        }
        sent.incrementAndGet();
        pool.execute(() -> {
            HttpURLConnection h = null;
            try {
                h = (HttpURLConnection) new URL(url).openConnection();
                h.setRequestMethod("POST");
                h.setDoOutput(true);
                h.setUseCaches(false);
                h.setConnectTimeout(10000);
                h.setReadTimeout(10000);
                h.setRequestProperty("Content-Type", "application/octet-stream");
                h.setFixedLengthStreamingMode(data.length);
                try (OutputStream o = h.getOutputStream()) { o.write(data); }
                int code = h.getResponseCode();
                try (InputStream in = code < 400 ? h.getInputStream() : h.getErrorStream()) {
                    if (in != null) while (in.read() >= 0) { }
                }
                if (code >= 200 && code < 300) ok.incrementAndGet();
                else { failed.incrementAndGet(); Log.w("ludens", "collector answered " + code); }
            } catch (Exception e) {
                failed.incrementAndGet();
                Log.w("ludens", "collector post failed: " + e);
            } finally {
                if (h != null) h.disconnect();
                inFlight.decrementAndGet();
            }
        });
        return 0;
    }
}
