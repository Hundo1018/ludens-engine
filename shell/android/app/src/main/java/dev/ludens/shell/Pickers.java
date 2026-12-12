package dev.ludens.shell;

import android.app.Activity;
import android.content.ContentResolver;
import android.content.Intent;
import android.database.Cursor;
import android.net.Uri;
import android.provider.OpenableColumns;
import android.util.Log;
import android.webkit.MimeTypeMap;
import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Locale;

/**
 * os_file_open_dialog and os_file_save_dialog (ludens-engine #8) on the Storage Access Framework: ACTION_OPEN_DOCUMENT
 * and ACTION_CREATE_DOCUMENT, so the app needs no storage permission and the game never sees a path or a URI, only the
 * picked file's display name and bytes, or the display name it was saved under (shell/web/os_host.mjs's packets):
 *
 *   KIND_OPEN (4):    status 0 with [name length u16 LE][name][bytes]; 3 cancelled; 2 error or over 64 MiB
 *   KIND_SAVE_AS (5): status 0 with the name saved as; 3 cancelled; 2 error
 *
 * One picker at a time (Android shows one): a second request while one is open is refused (-1). The accept list
 * (".png,.json") becomes MIME types where Android knows the extension; the picker cannot filter by extension, so an
 * unknown one widens the filter to every type. Files are read and written on a background thread.
 */
final class Pickers {
    static final int KIND_OPEN = 4, KIND_SAVE_AS = 5, STATUS_CANCELLED = 3, STATUS_ERROR = 2;
    static final int REQ_OPEN = 0x4C01, REQ_SAVE = 0x4C02;
    static final int MAX_FILE_BYTES = 64 << 20; // w2c_host.c MAX_FILE_BYTES

    private final Activity activity;
    private final TextInputView.Sink sink;
    private int pendingId = -1, pendingReq;
    private byte[] pendingData;

    Pickers(Activity activity, TextInputView.Sink sink) {
        this.activity = activity;
        this.sink = sink;
    }

    static String[] mimeTypes(String accept) {
        ArrayList<String> out = new ArrayList<>();
        if (accept.isEmpty()) return new String[0];
        for (String ext : accept.split(",")) {
            String m = MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext.substring(1).toLowerCase(Locale.ROOT));
            if (m == null) return new String[0]; // unknown: every type
            if (!out.contains(m)) out.add(m);
        }
        return out.toArray(new String[0]);
    }

    /** From the game thread: 0 when the picker will open, -1 when one is already open. */
    synchronized int open(int id, String accept) {
        if (pendingId >= 0) return -1;
        pendingId = id;
        pendingReq = REQ_OPEN;
        String[] types = mimeTypes(accept);
        activity.runOnUiThread(() -> {
            Intent i = new Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*");
            if (types.length > 0) i.putExtra(Intent.EXTRA_MIME_TYPES, types);
            start(i, REQ_OPEN);
        });
        return 0;
    }

    /** From the game thread: 0 when the picker will open, -1 when one is already open. */
    synchronized int save(int id, String name, byte[] data) {
        if (pendingId >= 0) return -1;
        pendingId = id;
        pendingReq = REQ_SAVE;
        pendingData = data;
        int dot = name.lastIndexOf('.');
        String m = dot > 0 ? MimeTypeMap.getSingleton().getMimeTypeFromExtension(name.substring(dot + 1).toLowerCase(Locale.ROOT)) : null;
        String type = m != null ? m : "application/octet-stream";
        activity.runOnUiThread(() -> {
            Intent i = new Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType(type)
                .putExtra(Intent.EXTRA_TITLE, name);
            start(i, REQ_SAVE);
        });
        return 0;
    }

    @SuppressWarnings("deprecation") // startActivityForResult: the result comes back through MainActivity.onActivityResult
    private void start(Intent i, int req) {
        try {
            activity.startActivityForResult(i, req);
        } catch (RuntimeException e) { // no app handles the intent
            Log.w("ludens", "file picker failed to open", e);
            finish(req, STATUS_ERROR, null);
        }
    }

    private void finish(int req, int status, byte[] payload) {
        int id;
        synchronized (this) {
            if (pendingId < 0 || pendingReq != req) return;
            id = pendingId;
            pendingId = -1;
            pendingData = null;
        }
        sink.packet(req == REQ_OPEN ? KIND_OPEN : KIND_SAVE_AS, id, status, payload);
    }

    /** From MainActivity.onActivityResult. True when the request was a picker's. */
    boolean result(int req, int code, Intent data) {
        if (req != REQ_OPEN && req != REQ_SAVE) return false;
        Uri uri = code == Activity.RESULT_OK && data != null ? data.getData() : null;
        if (uri == null) {
            finish(req, STATUS_CANCELLED, null);
            return true;
        }
        byte[] toWrite;
        synchronized (this) { toWrite = pendingData; }
        new Thread(() -> {
            ContentResolver cr = activity.getContentResolver();
            String name = displayName(cr, uri);
            byte[] nb = name.getBytes(StandardCharsets.UTF_8);
            try {
                if (req == REQ_OPEN) {
                    byte[] bytes = read(cr, uri);
                    if (bytes == null || nb.length > 0xFFFF) {
                        finish(req, STATUS_ERROR, null);
                        return;
                    }
                    byte[] out = new byte[2 + nb.length + bytes.length];
                    out[0] = (byte) (nb.length & 255);
                    out[1] = (byte) (nb.length >> 8);
                    System.arraycopy(nb, 0, out, 2, nb.length);
                    System.arraycopy(bytes, 0, out, 2 + nb.length, bytes.length);
                    finish(req, 0, out);
                } else {
                    try (OutputStream os = cr.openOutputStream(uri, "wt")) {
                        if (os == null) throw new java.io.IOException("no output stream");
                        os.write(toWrite != null ? toWrite : new byte[0]);
                    }
                    finish(req, 0, nb);
                }
            } catch (Exception e) {
                Log.w("ludens", "file picker i/o failed", e);
                finish(req, STATUS_ERROR, null);
            }
        }, "ludens-picker").start();
        return true;
    }

    private static String displayName(ContentResolver cr, Uri uri) {
        try (Cursor c = cr.query(uri, new String[] {OpenableColumns.DISPLAY_NAME}, null, null, null)) {
            if (c != null && c.moveToFirst() && !c.isNull(0)) return c.getString(0);
        } catch (RuntimeException e) {
            Log.w("ludens", "no display name", e);
        }
        String last = uri.getLastPathSegment();
        return last != null ? last : "";
    }

    /** The whole file, or null when it is larger than MAX_FILE_BYTES. */
    private static byte[] read(ContentResolver cr, Uri uri) throws java.io.IOException {
        try (InputStream in = cr.openInputStream(uri)) {
            if (in == null) throw new java.io.IOException("no input stream");
            ByteArrayOutputStream out = new ByteArrayOutputStream();
            byte[] buf = new byte[1 << 16];
            int n;
            long total = 0;
            while ((n = in.read(buf)) > 0) {
                total += n;
                if (total > MAX_FILE_BYTES) return null;
                out.write(buf, 0, n);
            }
            return out.toByteArray();
        }
    }
}
