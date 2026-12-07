package dev.ludens.shell;

import android.app.Activity;
import android.content.Intent;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.os.Bundle;
import android.util.Log;
import com.google.android.gms.common.api.ApiException;
import com.google.android.gms.common.api.CommonStatusCodes;
import com.google.android.gms.games.GamesClientStatusCodes;
import com.google.android.gms.games.GamesSignInClient;
import com.google.android.gms.games.PlayGames;
import com.google.android.gms.games.PlayGamesSdk;
import com.google.android.gms.games.SnapshotsClient;
import com.google.android.gms.games.snapshot.Snapshot;
import com.google.android.gms.games.snapshot.SnapshotMetadataChange;
import com.google.android.gms.tasks.Task;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;

/**
 * The Play Games service of app/os_service.mojo (SVC_GAMES; docs/store-ads.md): sign in, achievements, leaderboard
 * scores and saved games on Play Games Services v2. Results go back as KIND_SIGN_IN, KIND_UNLOCK, KIND_STAT,
 * KIND_SAVE_WRITE and KIND_SAVE_READ packets, the kinds of the Identity, Achievements and CloudSave seams.
 *
 * The game's Play Games project id is the manifest's com.google.android.gms.games.APP_ID (build.gradle.kts, property
 * ludens.gamesAppId, from the Play Console). Without one the SDK is never started and the service is unsupported.
 */
final class Games {
    static final int KIND_SIGN_IN = 16, KIND_UNLOCK = 17, KIND_STAT = 18, KIND_SAVE_WRITE = 19, KIND_SAVE_READ = 20;
    static final int OK = 0, NOT_FOUND = 1, ERROR = 2;
    static final int OP_SIGN_IN = 1, OP_UNLOCK = 2, OP_STAT = 3, OP_SAVE = 4, OP_LOAD = 5, OP_SHOW = 6;
    static final int SHOW_REQUEST = 0x1d6e;

    private final Activity activity;
    private final Services.Sink sink;
    private final String appId;

    Games(Activity activity, Services.Sink sink) {
        this.activity = activity;
        this.sink = sink;
        this.appId = appId(activity);
        if (!appId.isEmpty()) {
            PlayGamesSdk.initialize(activity);
            Log.i("ludens", "play games sdk started, project " + appId);
        }
    }

    static String appId(Activity activity) {
        try {
            ApplicationInfo ai = activity.getPackageManager()
                    .getApplicationInfo(activity.getPackageName(), PackageManager.GET_META_DATA);
            Bundle md = ai.metaData;
            Object v = md == null ? null : md.get("com.google.android.gms.games.APP_ID");
            return v == null ? "" : v.toString().trim();
        } catch (PackageManager.NameNotFoundException e) {
            return "";
        }
    }

    /** AVAIL_GRANTED with a project id, AVAIL_UNSUPPORTED without one. */
    int availability() {
        return appId.isEmpty() ? 0 : 2;
    }

    /** 0 queued, -5 unsupported (no project id). */
    int request(int op, int id, byte[] data) {
        if (appId.isEmpty()) return -5;
        String text = new String(data, StandardCharsets.UTF_8);
        switch (op) {
            case OP_SIGN_IN: signIn(id, text); return 0;
            case OP_UNLOCK: unlock(id, text); return 0;
            case OP_STAT: stat(id, text); return 0;
            case OP_SAVE: save(id, data); return 0;
            case OP_LOAD: load(id, text); return 0;
            case OP_SHOW: show(text); return 0;
            default: return -3;
        }
    }

    static String reason(Exception e) {
        if (e instanceof ApiException) {
            int code = ((ApiException) e).getStatusCode();
            String name = GamesClientStatusCodes.getStatusCodeString(code);
            if (name == null || name.startsWith("unknown")) name = CommonStatusCodes.getStatusCodeString(code);
            return name + " " + code;
        }
        return e == null ? "failed" : e.getClass().getSimpleName() + ": " + e.getMessage();
    }

    private void signIn(int id, String serverClientId) {
        GamesSignInClient client = PlayGames.getGamesSignInClient(activity);
        client.isAuthenticated().addOnCompleteListener(t -> {
            if (t.isSuccessful() && t.getResult().isAuthenticated()) {
                signedIn(id, client, serverClientId);
                return;
            }
            // Not signed in automatically: the explicit sign in shows Play Games' own prompt.
            client.signIn().addOnCompleteListener(t2 -> {
                if (t2.isSuccessful() && t2.getResult().isAuthenticated()) signedIn(id, client, serverClientId);
                else sink.result(KIND_SIGN_IN, id, ERROR, t2.isSuccessful() ? "NOT_AUTHENTICATED" : reason(t2.getException()));
            });
        });
    }

    private void signedIn(int id, GamesSignInClient client, String serverClientId) {
        PlayGames.getPlayersClient(activity).getCurrentPlayer().addOnCompleteListener(t -> {
            if (!t.isSuccessful()) {
                sink.result(KIND_SIGN_IN, id, ERROR, reason(t.getException()));
                return;
            }
            String player = t.getResult().getPlayerId();
            if (serverClientId.isEmpty()) {
                sink.result(KIND_SIGN_IN, id, OK, player);
                return;
            }
            client.requestServerSideAccess(serverClientId, false).addOnCompleteListener(t2 -> {
                if (t2.isSuccessful()) sink.result(KIND_SIGN_IN, id, OK, player + "\t" + t2.getResult());
                else sink.result(KIND_SIGN_IN, id, ERROR, reason(t2.getException()));
            });
        });
    }

    private void unlock(int id, String achievement) {
        PlayGames.getAchievementsClient(activity).unlockImmediate(achievement).addOnCompleteListener(t ->
                sink.result(KIND_UNLOCK, id, t.isSuccessful() ? OK : ERROR, t.isSuccessful() ? achievement : reason(t.getException())));
    }

    private void stat(int id, String text) {
        int tab = text.indexOf('\t');
        String board = tab < 0 ? text : text.substring(0, tab);
        long score;
        try {
            score = Long.parseLong(text.substring(tab + 1));
        } catch (NumberFormatException e) {
            sink.result(KIND_STAT, id, ERROR, "bad score");
            return;
        }
        PlayGames.getLeaderboardsClient(activity).submitScoreImmediate(board, score).addOnCompleteListener(t ->
                sink.result(KIND_STAT, id, t.isSuccessful() ? OK : ERROR, t.isSuccessful() ? board : reason(t.getException())));
    }

    private void save(int id, byte[] data) {
        int nl = 0;
        while (nl < data.length && data[nl] != '\n') nl++;
        if (nl == data.length) {
            sink.result(KIND_SAVE_WRITE, id, ERROR, "no slot");
            return;
        }
        String slot = new String(data, 0, nl, StandardCharsets.UTF_8);
        byte[] bytes = Arrays.copyOfRange(data, nl + 1, data.length);
        SnapshotsClient snaps = PlayGames.getSnapshotsClient(activity);
        snaps.open(slot, true, SnapshotsClient.RESOLUTION_POLICY_MOST_RECENTLY_MODIFIED).addOnCompleteListener(t -> {
            if (!t.isSuccessful() || t.getResult().isConflict()) {
                sink.result(KIND_SAVE_WRITE, id, ERROR, t.isSuccessful() ? "conflict" : reason(t.getException()));
                return;
            }
            Snapshot s = t.getResult().getData();
            s.getSnapshotContents().writeBytes(bytes);
            Task<?> c = snaps.commitAndClose(s, SnapshotMetadataChange.EMPTY_CHANGE);
            c.addOnCompleteListener(t2 ->
                    sink.result(KIND_SAVE_WRITE, id, t2.isSuccessful() ? OK : ERROR, t2.isSuccessful() ? slot : reason(t2.getException())));
        });
    }

    private void load(int id, String slot) {
        SnapshotsClient snaps = PlayGames.getSnapshotsClient(activity);
        snaps.open(slot, false, SnapshotsClient.RESOLUTION_POLICY_MOST_RECENTLY_MODIFIED).addOnCompleteListener(t -> {
            if (!t.isSuccessful()) {
                Exception e = t.getException();
                boolean missing = e instanceof ApiException
                        && ((ApiException) e).getStatusCode() == GamesClientStatusCodes.SNAPSHOT_NOT_FOUND;
                if (missing) sink.bytes(KIND_SAVE_READ, id, NOT_FOUND, new byte[0]);
                else sink.result(KIND_SAVE_READ, id, ERROR, reason(e));
                return;
            }
            if (t.getResult().isConflict()) {
                sink.result(KIND_SAVE_READ, id, ERROR, "conflict");
                return;
            }
            Snapshot s = t.getResult().getData();
            try {
                byte[] bytes = s.getSnapshotContents().readFully();
                snaps.discardAndClose(s);
                sink.bytes(KIND_SAVE_READ, id, OK, bytes);
            } catch (java.io.IOException e) {
                sink.result(KIND_SAVE_READ, id, ERROR, reason(e));
            }
        });
    }

    private void show(String leaderboard) {
        Task<Intent> t = leaderboard.isEmpty()
                ? PlayGames.getAchievementsClient(activity).getAchievementsIntent()
                : PlayGames.getLeaderboardsClient(activity).getLeaderboardIntent(leaderboard);
        t.addOnSuccessListener(intent -> activity.startActivityForResult(intent, SHOW_REQUEST))
                .addOnFailureListener(e -> Log.w("ludens", "play games screen: " + reason(e)));
    }
}
