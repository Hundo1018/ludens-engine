package dev.ludens.shell;

import android.util.Base64;
import java.io.BufferedInputStream;
import java.io.ByteArrayOutputStream;
import java.io.EOFException;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.util.ArrayDeque;
import java.util.concurrent.LinkedBlockingQueue;
import javax.net.ssl.HttpsURLConnection;
import javax.net.ssl.SSLSocket;
import javax.net.ssl.SSLSocketFactory;

/**
 * A WebSocket client (RFC 6455) for the game's net_send / net_poll: binary messages, one packet each, as
 * shell/web/net_host.mjs. ws:// and wss:// (the platform's TLS, host name checked). One thread connects and reads,
 * one writes, so the game thread never waits on the network. Packets sent before the socket opens are queued and go
 * out when it opens, as in the browser. Ping is answered with pong; text messages are delivered as their UTF-8 bytes.
 */
final class WebSocket {
    interface Listener {
        void open();
        void message(byte[] data);
        void closed(String why);
    }

    static final int MAX_MESSAGE = 16 << 20;
    private static final String GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
    private static final byte[] CLOSE = new byte[0];

    private final URI uri;
    private final Listener listener;
    private final LinkedBlockingQueue<byte[][]> out = new LinkedBlockingQueue<>(); // {opcode}, payload
    private final ArrayDeque<byte[]> early = new ArrayDeque<>();
    private final SecureRandom random = new SecureRandom();
    private final Object lock = new Object();
    private int state; // 0 connecting, 1 open, 2 closed
    private Socket socket;

    WebSocket(String url, Listener listener) {
        this.uri = URI.create(url);
        this.listener = listener;
        Thread t = new Thread(this::run, "ludens-ws-read");
        t.setDaemon(true);
        t.start();
    }

    /** 0 sent or queued; -1 once closed. */
    int send(byte[] data) {
        synchronized (lock) {
            if (state == 2) return -1;
            if (state == 0) {
                early.add(data);
                return 0;
            }
        }
        out.add(new byte[][] {{2}, data});
        return 0;
    }

    void close() {
        out.add(new byte[][] {{8}, CLOSE});
        finish("closed by the app");
    }

    private void finish(String why) {
        synchronized (lock) {
            if (state == 2) return;
            state = 2;
        }
        try {
            if (socket != null) socket.close();
        } catch (IOException | RuntimeException ignored) { // a TLS close on the UI thread: StrictMode may refuse it
        }
        out.add(new byte[][] {{-1}, CLOSE}); // wakes the writer so it ends
        listener.closed(why);
    }

    private void run() {
        try {
            boolean tls = "wss".equals(uri.getScheme());
            if (!tls && !"ws".equals(uri.getScheme())) throw new IOException("not a ws:// or wss:// URL: " + uri);
            String host = uri.getHost();
            int port = uri.getPort() > 0 ? uri.getPort() : tls ? 443 : 80;
            Socket s;
            if (tls) {
                SSLSocket ssl = (SSLSocket) SSLSocketFactory.getDefault().createSocket(host, port);
                ssl.startHandshake();
                if (!HttpsURLConnection.getDefaultHostnameVerifier().verify(host, ssl.getSession())) {
                    ssl.close();
                    throw new IOException("TLS certificate does not match " + host);
                }
                s = ssl;
            } else {
                s = new Socket();
                s.connect(new InetSocketAddress(host, port), 10000);
            }
            s.setTcpNoDelay(true);
            socket = s;
            InputStream in = new BufferedInputStream(s.getInputStream());
            OutputStream os = s.getOutputStream();
            handshake(in, os, host, port, tls);
            Thread w = new Thread(() -> write(os), "ludens-ws-write");
            w.setDaemon(true);
            synchronized (lock) {
                if (state == 2) return;
                state = 1;
                for (byte[] p : early) out.add(new byte[][] {{2}, p});
                early.clear();
            }
            w.start();
            listener.open();
            read(in);
        } catch (IOException | RuntimeException e) {
            finish(e.getClass().getSimpleName() + ": " + e.getMessage());
        }
    }

    private void handshake(InputStream in, OutputStream os, String host, int port, boolean tls) throws IOException {
        byte[] nonce = new byte[16];
        random.nextBytes(nonce);
        String key = Base64.encodeToString(nonce, Base64.NO_WRAP);
        String path = uri.getRawPath() == null || uri.getRawPath().isEmpty() ? "/" : uri.getRawPath();
        if (uri.getRawQuery() != null) path += "?" + uri.getRawQuery();
        boolean defaultPort = port == (tls ? 443 : 80);
        String req = "GET " + path + " HTTP/1.1\r\nHost: " + host + (defaultPort ? "" : ":" + port)
            + "\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: " + key
            + "\r\nSec-WebSocket-Version: 13\r\n\r\n";
        os.write(req.getBytes(StandardCharsets.US_ASCII));
        os.flush();
        String status = line(in);
        if (!status.startsWith("HTTP/1.1 101")) throw new IOException("handshake answered: " + status);
        String accept = null;
        for (String h = line(in); !h.isEmpty(); h = line(in)) {
            int c = h.indexOf(':');
            if (c > 0 && h.substring(0, c).trim().equalsIgnoreCase("Sec-WebSocket-Accept")) accept = h.substring(c + 1).trim();
        }
        String want;
        try {
            MessageDigest sha1 = MessageDigest.getInstance("SHA-1");
            want = Base64.encodeToString(sha1.digest((key + GUID).getBytes(StandardCharsets.US_ASCII)), Base64.NO_WRAP);
        } catch (java.security.NoSuchAlgorithmException e) {
            throw new IOException(e);
        }
        if (!want.equals(accept)) throw new IOException("handshake: wrong Sec-WebSocket-Accept");
    }

    private static String line(InputStream in) throws IOException {
        StringBuilder b = new StringBuilder();
        for (int c; (c = in.read()) != '\n';) {
            if (c < 0) throw new EOFException("connection closed during the handshake");
            if (c != '\r') b.append((char) c);
            if (b.length() > 8192) throw new IOException("handshake line too long");
        }
        return b.toString();
    }

    private void read(InputStream in) throws IOException {
        ByteArrayOutputStream message = new ByteArrayOutputStream();
        int messageOp = 0;
        for (;;) {
            int b0 = in.read(), b1 = in.read();
            if (b0 < 0 || b1 < 0) throw new EOFException("connection closed");
            boolean fin = (b0 & 0x80) != 0;
            int op = b0 & 0x0f;
            long len = b1 & 0x7f;
            if (len == 126) {
                byte[] l = readFully(in, 2);
                len = (l[0] & 0xffL) << 8 | (l[1] & 0xffL);
            } else if (len == 127) {
                byte[] l = readFully(in, 8);
                len = 0;
                for (byte x : l) len = len << 8 | (x & 0xff);
            }
            if (len < 0 || len > MAX_MESSAGE) throw new IOException("message of " + len + " bytes");
            byte[] mask = (b1 & 0x80) != 0 ? readFully(in, 4) : null;
            byte[] payload = readFully(in, (int) len);
            if (mask != null) for (int i = 0; i < payload.length; i++) payload[i] ^= mask[i & 3];
            if (op == 8) {
                out.add(new byte[][] {{8}, CLOSE});
                finish("closed by the server");
                return;
            } else if (op == 9) {
                out.add(new byte[][] {{10}, payload});
            } else if (op == 10) {
                // pong: nothing to do
            } else if (op == 0 || op == 1 || op == 2) {
                if (op != 0) {
                    messageOp = op;
                    message.reset();
                }
                if (messageOp == 0) throw new IOException("continuation without a message");
                if (message.size() + payload.length > MAX_MESSAGE) throw new IOException("message over " + MAX_MESSAGE + " bytes");
                message.write(payload, 0, payload.length);
                if (fin) {
                    listener.message(message.toByteArray());
                    message.reset();
                    messageOp = 0;
                }
            } else {
                throw new IOException("unknown opcode " + op);
            }
        }
    }

    private static byte[] readFully(InputStream in, int n) throws IOException {
        byte[] b = new byte[n];
        for (int got = 0; got < n;) {
            int r = in.read(b, got, n - got);
            if (r < 0) throw new EOFException("connection closed");
            got += r;
        }
        return b;
    }

    /** Client frames are masked (RFC 6455 5.3). */
    private void write(OutputStream os) {
        try {
            for (;;) {
                byte[][] f = out.take();
                int op = f[0][0];
                if (op < 0) return;
                byte[] p = f[1];
                ByteArrayOutputStream b = new ByteArrayOutputStream(p.length + 14);
                b.write(0x80 | op);
                if (p.length < 126) {
                    b.write(0x80 | p.length);
                } else if (p.length < 65536) {
                    b.write(0x80 | 126);
                    b.write(p.length >> 8);
                    b.write(p.length);
                } else {
                    b.write(0x80 | 127);
                    for (int i = 7; i >= 0; i--) b.write((int) ((long) p.length >> (8 * i)));
                }
                byte[] mask = new byte[4];
                random.nextBytes(mask);
                b.write(mask, 0, 4);
                for (int i = 0; i < p.length; i++) b.write(p[i] ^ mask[i & 3]);
                os.write(b.toByteArray());
                os.flush();
                if (op == 8) return;
            }
        } catch (IOException | InterruptedException e) {
            finish("write failed: " + e.getMessage());
        }
    }
}
