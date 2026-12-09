package dev.ludens.shell;

import android.Manifest;
import android.app.Activity;
import android.content.Context;
import android.content.pm.PackageManager;
import android.location.Location;
import android.location.LocationListener;
import android.location.LocationManager;
import android.os.Build;
import android.os.Looper;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;

/**
 * Location (platform/services.mojo SVC_LOCATION) from Android's LocationManager, not Google Play services: `coarse`
 * asks for ACCESS_COARSE_LOCATION, `precise` for ACCESS_FINE_LOCATION too. Each fix is a KIND_LOCATION packet with the
 * start request's id, `lat \t lon \t accuracy \t altitude \t time ms`, about once a second while it moves. The bundle
 * must declare the permissions: build with `--permissions location` (scripts/android_apk.py); without it a start
 * answers ERROR `not declared`.
 */
final class LocationHost implements LocationListener {
    static final int KIND_LOCATION = 43;
    static final int OK = 0, ERROR = 2;
    static final int REQUEST_CODE = 1007;

    private final Activity activity;
    private final Services.Sink sink;
    private final LocationManager lm;
    private int id = -1; // the running start request
    private boolean precise;

    LocationHost(Activity activity, Services.Sink sink) {
        this.activity = activity;
        this.sink = sink;
        this.lm = activity.getSystemService(LocationManager.class);
    }

    private boolean declared() {
        try {
            String[] ps = activity.getPackageManager().getPackageInfo(activity.getPackageName(), PackageManager.GET_PERMISSIONS).requestedPermissions;
            if (ps != null) for (String p : ps) if (Manifest.permission.ACCESS_COARSE_LOCATION.equals(p)) return true;
        } catch (PackageManager.NameNotFoundException e) {
            return false;
        }
        return false;
    }

    private boolean granted() {
        String p = precise ? Manifest.permission.ACCESS_FINE_LOCATION : Manifest.permission.ACCESS_COARSE_LOCATION;
        return activity.checkSelfPermission(p) == PackageManager.PERMISSION_GRANTED;
    }

    int availability() {
        if (!declared() || lm == null) return 0;
        if (activity.checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED) return 2;
        return activity.getSharedPreferences("ludens_perm", Context.MODE_PRIVATE).getBoolean("location_asked", false)
            && !activity.shouldShowRequestPermissionRationale(Manifest.permission.ACCESS_COARSE_LOCATION) ? 3 : 1;
    }

    int request(int op, int rid, String text) {
        if (op == 2) {
            activity.runOnUiThread(this::stop);
            return 0;
        }
        if (op != 1) return -3;
        if (!declared() || lm == null) {
            sink.result(KIND_LOCATION, rid, ERROR, "not declared");
            return 0;
        }
        activity.runOnUiThread(() -> {
            stop();
            id = rid;
            precise = "precise".equals(text);
            if (granted()) {
                begin();
                return;
            }
            activity.getSharedPreferences("ludens_perm", Context.MODE_PRIVATE).edit().putBoolean("location_asked", true).apply();
            String[] ps = precise ? new String[] {Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION}
                : new String[] {Manifest.permission.ACCESS_COARSE_LOCATION};
            activity.requestPermissions(ps, REQUEST_CODE);
        });
        return 0;
    }

    /** The player answered (on the UI thread). */
    void permissionAnswered() {
        if (id < 0) return;
        if (granted()) begin();
        else {
            sink.result(KIND_LOCATION, id, ERROR, "denied");
            id = -1;
        }
    }

    private void begin() {
        List<String> providers = new ArrayList<>();
        if (Build.VERSION.SDK_INT >= 31 && lm.hasProvider(LocationManager.FUSED_PROVIDER)) providers.add(LocationManager.FUSED_PROVIDER);
        else {
            if (precise && lm.isProviderEnabled(LocationManager.GPS_PROVIDER)) providers.add(LocationManager.GPS_PROVIDER);
            if (lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER)) providers.add(LocationManager.NETWORK_PROVIDER);
            if (providers.isEmpty() && lm.isProviderEnabled(LocationManager.GPS_PROVIDER)) providers.add(LocationManager.GPS_PROVIDER);
        }
        if (providers.isEmpty()) {
            sink.result(KIND_LOCATION, id, ERROR, "unavailable");
            id = -1;
            return;
        }
        try {
            Location best = null;
            for (String p : providers) {
                Location l = lm.getLastKnownLocation(p);
                if (l != null && (best == null || l.getTime() > best.getTime())) best = l;
                lm.requestLocationUpdates(p, 1000L, 0f, this, Looper.getMainLooper());
            }
            if (best != null) onLocationChanged(best);
        } catch (SecurityException e) {
            sink.result(KIND_LOCATION, id, ERROR, "denied");
            id = -1;
        }
    }

    private void stop() {
        if (lm != null) lm.removeUpdates(this);
        id = -1;
    }

    @Override
    public void onLocationChanged(Location l) {
        if (id < 0) return;
        String fix = String.format(Locale.ROOT, "%.7f\t%.7f\t%.1f\t%.1f\t%d", l.getLatitude(), l.getLongitude(),
            l.hasAccuracy() ? l.getAccuracy() : 0f, l.hasAltitude() ? l.getAltitude() : 0.0, l.getTime());
        sink.result(KIND_LOCATION, id, OK, fix);
    }

    @Override public void onProviderEnabled(String provider) {}
    @Override public void onProviderDisabled(String provider) {}
}
