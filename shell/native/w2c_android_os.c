/* The Android clipboard, network and telemetry imports, included by w2c_android.c (which defines W2C_HOST_CLIPBOARD,
 * W2C_HOST_NET and W2C_HOST_TELEMETRY before w2c_host.c, so these replace its no-clipboard, no-socket and
 * collector-directory versions).
 *
 *   os_clipboard_write(ptr, len)   -> 0, the text goes to the system clipboard on the UI thread; -1 over 1 MiB
 *   os_clipboard_read_request()    -> 0; the text arrives as a KIND_CLIPBOARD packet (id 0) at a later os_poll:
 *                                     status 0 with the UTF-8 text, 2 when the clipboard is empty or not readable
 *   net_send(ptr, len)             -> 0 queued or sent; -1 with no socket or a closed one (net_host.mjs)
 *   net_poll(buf, cap)             -> bytes of the next received packet, 0 when none, -1 when it does not fit (dropped)
 *   os_tel_collector(buf, cap)     -> bytes of the collector URL, 0 with none (#147)
 *   os_tel_send(ptr, len)          -> 0 posted; -4 with 16 posts in flight; -3 empty or over 8 MiB; -1 no collector
 *   os_svc_available(svc)          -> AVAIL_* of the store (1, Play Billing), ads (2, AdMob), Play Games (3) or review (4)
 *                                     service (Services.java)
 *   os_svc_request(svc, op, id, ptr, len) -> 0; the result comes back as a packet of the service's kinds
 *   os_file_open_dialog / os_file_save_dialog -> 0, or -1 while another picker is open: the Storage Access
 *                                     Framework's pickers (Pickers.java); KIND_OPEN / KIND_SAVE_AS packets
 *   os_text_input_start / _rect / _end -> 0: the soft keyboard and the IME (TextInputView.java); KIND_TEXT packets
 *
 * The socket is WebSocket.java, opened by MainActivity when launched with the string extra ludens_ws (the web shell's
 * ?ws=). Java calls nativeClip and nativeNet from its own threads; they only queue, and the game thread takes the
 * queue at the start of each frame (os_android_poll). */

enum { MAX_CLIPBOARD_BYTES = 1 << 20, NET_INBOX = 1024 };

static jmethodID m_clip_write, m_clip_read, m_net_send, m_svc_avail, m_svc_request;
static jmethodID m_open_doc, m_create_doc, m_ti_start, m_ti_rect, m_ti_end;
static jmethodID m_tel_collector, m_tel_send;
static const OsDialogs ANDROID_DIALOGS;
static const OsTextInput ANDROID_TEXT_INPUT;
enum { SVC_QUEUE = 256 };
static Packet svc_q[SVC_QUEUE];
static int svc_n;
static u64 svc_dropped;
static pthread_mutex_t os_lock = PTHREAD_MUTEX_INITIALIZER;
static u8* clip_text; /* a clipboard result waiting for the game thread */
static int clip_len = -1, clip_status;
static Packet net_in[NET_INBOX];
static int net_in_n, net_in_head;
static int net_state; /* 0 no socket, 1 connecting, 2 open, 3 closed */
static u64 net_sent, net_received, net_dropped;
static char net_error[128];

static void os_jni_init(jclass c) {
  m_clip_write = (*jenv)->GetMethodID(jenv, c, "clipWrite", "([B)V");
  m_clip_read = (*jenv)->GetMethodID(jenv, c, "clipRead", "()V");
  m_net_send = (*jenv)->GetMethodID(jenv, c, "netSend", "([B)I");
  m_svc_avail = (*jenv)->GetMethodID(jenv, c, "svcAvailable", "(I)I");
  m_svc_request = (*jenv)->GetMethodID(jenv, c, "svcRequest", "(III[B)I");
  m_open_doc = (*jenv)->GetMethodID(jenv, c, "openDocument", "(ILjava/lang/String;)I");
  m_create_doc = (*jenv)->GetMethodID(jenv, c, "createDocument", "(ILjava/lang/String;[B)I");
  m_ti_start = (*jenv)->GetMethodID(jenv, c, "textInputStart", "(FFFF)V");
  m_ti_rect = (*jenv)->GetMethodID(jenv, c, "textInputRect", "(FFFF)V");
  m_ti_end = (*jenv)->GetMethodID(jenv, c, "textInputEnd", "()V");
  m_tel_collector = (*jenv)->GetMethodID(jenv, c, "telCollector", "()[B");
  m_tel_send = (*jenv)->GetMethodID(jenv, c, "telSend", "([B)I");
  if (m_open_doc && m_create_doc) g_dialogs = &ANDROID_DIALOGS;
  if (m_ti_start && m_ti_rect && m_ti_end) g_text_input = &ANDROID_TEXT_INPUT;
}

static jbyteArray jbytes(const u8* p, u64 n) {
  jbyteArray a = (*jenv)->NewByteArray(jenv, (jsize)n);
  (*jenv)->SetByteArrayRegion(jenv, a, 0, (jsize)n, (const jbyte*)p);
  return a;
}

static int jexception(void) {
  if (!(*jenv)->ExceptionCheck(jenv)) return 0;
  (*jenv)->ExceptionDescribe(jenv);
  (*jenv)->ExceptionClear(jenv);
  return 1;
}

JNIEXPORT void JNICALL Java_dev_ludens_shell_MainActivity_nativeClip(JNIEnv* env, jclass c, jbyteArray text) {
  (void)c;
  pthread_mutex_lock(&os_lock);
  free(clip_text);
  clip_text = NULL, clip_len = 0, clip_status = 2;
  if (text) {
    clip_len = (*env)->GetArrayLength(env, text);
    clip_text = malloc((size_t)clip_len + 1);
    (*env)->GetByteArrayRegion(env, text, 0, clip_len, (jbyte*)clip_text);
    clip_status = 0;
  }
  pthread_mutex_unlock(&os_lock);
}

/* kind 0: the socket opened; 1: a message (data); 2: closed or failed (data: the reason, UTF-8). */
JNIEXPORT void JNICALL Java_dev_ludens_shell_MainActivity_nativeNet(JNIEnv* env, jclass c, jint kind, jbyteArray data) {
  (void)c;
  jsize n = data ? (*env)->GetArrayLength(env, data) : 0;
  pthread_mutex_lock(&os_lock);
  if (kind == 0) {
    net_state = 2;
  } else if (kind == 1) {
    if (net_in_head == net_in_n) net_in_head = net_in_n = 0;
    if (net_in_n == NET_INBOX) {
      net_dropped++;
    } else {
      u8* b = malloc((size_t)n + 1);
      (*env)->GetByteArrayRegion(env, data, 0, n, (jbyte*)b);
      net_in[net_in_n++] = (Packet){b, (u64)n};
      net_received++;
    }
  } else {
    net_state = 3;
    int k = n < (jsize)sizeof net_error - 1 ? n : (jsize)sizeof net_error - 1;
    if (data) (*env)->GetByteArrayRegion(env, data, 0, k, (jbyte*)net_error);
    net_error[k] = 0;
    for (int i = 0; i < k; i++)
      if (net_error[i] == '"' || net_error[i] == '\\' || (u8)net_error[i] < 32) net_error[i] = ' '; /* for the JSON */
  }
  pthread_mutex_unlock(&os_lock);
}

JNIEXPORT void JNICALL Java_dev_ludens_shell_MainActivity_nativeNetConnecting(JNIEnv* env, jclass c) {
  (void)env, (void)c;
  pthread_mutex_lock(&os_lock);
  net_state = 1;
  pthread_mutex_unlock(&os_lock);
}

/* A store or ads result from Billing.java / AdsHost.java (any thread): kept until the game thread's next poll. */
JNIEXPORT void JNICALL Java_dev_ludens_shell_MainActivity_nativeSvc(JNIEnv* env, jclass c, jint kind, jint id,
                                                                    jint status, jbyteArray text) {
  (void)c;
  jsize n = text ? (*env)->GetArrayLength(env, text) : 0;
  u8* b = malloc(6 + (size_t)n);
  b[0] = (u8)kind;
  u32 uid = (u32)id;
  memcpy(b + 1, &uid, 4);
  b[5] = (u8)status;
  if (n) (*env)->GetByteArrayRegion(env, text, 0, n, (jbyte*)(b + 6));
  pthread_mutex_lock(&os_lock);
  if (svc_n == SVC_QUEUE) {
    free(b);
    svc_dropped++;
  } else {
    svc_q[svc_n++] = (Packet){b, 6 + (u64)n};
  }
  pthread_mutex_unlock(&os_lock);
}

/* On the game thread, before each frame: a clipboard result and store / ads results become os_poll packets. */
static void os_android_poll(void) {
  pthread_mutex_lock(&os_lock);
  for (int i = 0; i < svc_n; i++) queue_packet(svc_q[i]);
  svc_n = 0;
  if (clip_len >= 0) {
    queue(KIND_CLIPBOARD, 0, (u8)clip_status, clip_text, (u64)clip_len);
    free(clip_text);
    clip_text = NULL, clip_len = -1;
  }
  pthread_mutex_unlock(&os_lock);
}

u32 w2c_env_os_clipboard_write(struct w2c_env* env, u64 ptr, u64 len) {
  (void)env;
  if (!m_clip_write || len > MAX_CLIPBOARD_BYTES || !in_bounds(ptr, len)) {
    refused++;
    return (u32)-1;
  }
  jbyteArray a = jbytes(at(ptr), len);
  (*jenv)->CallVoidMethod(jenv, jactivity, m_clip_write, a);
  (*jenv)->DeleteLocalRef(jenv, a);
  return jexception() ? (u32)-1 : 0;
}

u32 w2c_env_os_clipboard_read_request(struct w2c_env* env) {
  (void)env;
  if (!m_clip_read) {
    refused++;
    return (u32)-1;
  }
  (*jenv)->CallVoidMethod(jenv, jactivity, m_clip_read);
  return jexception() ? (u32)-1 : 0;
}

u32 w2c_env_os_svc_available(struct w2c_env* env, u32 svc) {
  (void)env;
  return m_svc_avail ? (u32)jcall_int(m_svc_avail, (jint)svc) : 0;
}

u32 w2c_env_os_svc_request(struct w2c_env* env, u32 svc, u32 op, u32 id, u64 ptr, u64 len) {
  (void)env;
  if (!m_svc_request) return (u32)-5;
  if (len > (4u << 20) || !in_bounds(ptr, len)) return (u32)-3; /* MAX_SVC_REQUEST: a saved game and its slot */
  jbyteArray a = jbytes(at(ptr), len);
  jint r = (*jenv)->CallIntMethod(jenv, jactivity, m_svc_request, (jint)svc, (jint)op, (jint)id, a);
  (*jenv)->DeleteLocalRef(jenv, a);
  return jexception() ? (u32)-5 : (u32)r;
}

u32 w2c_env_net_send(struct w2c_env* env, u64 ptr, u64 len) {
  (void)env;
  pthread_mutex_lock(&os_lock);
  int state = net_state;
  pthread_mutex_unlock(&os_lock);
  if (state == 0 || state == 3 || !in_bounds(ptr, len)) return (u32)-1;
  jbyteArray a = jbytes(at(ptr), len);
  jint r = (*jenv)->CallIntMethod(jenv, jactivity, m_net_send, a);
  (*jenv)->DeleteLocalRef(jenv, a);
  if (jexception()) return (u32)-1;
  if (r == 0) net_sent++;
  return (u32)r;
}

u64 w2c_env_net_poll(struct w2c_env* env, u64 buf, u64 cap) {
  (void)env;
  pthread_mutex_lock(&os_lock);
  if (net_in_head == net_in_n) {
    pthread_mutex_unlock(&os_lock);
    return 0;
  }
  Packet p = net_in[net_in_head++];
  pthread_mutex_unlock(&os_lock);
  if (p.len > cap || !in_bounds(buf, p.len)) { /* it can never fit: drop it, as net_host.mjs does */
    free(p.bytes);
    net_dropped++;
    return (u64)-1;
  }
  memcpy(at(buf), p.bytes, p.len);
  free(p.bytes);
  return p.len;
}

/* ---- the network check of a CI launch (scripts/android_apk.py --run): after the script, one packet through the
 * game's Transport (app_net_send) to the echo server and back through net_poll, compared byte for byte, as the web
 * shell's ?selftest=net does. ------------------------------------------------------------------------------------- */

static const char NET_PAYLOAD[] = "ludens-android echo \xc3\xa9\x00\xff 0123456789";
static int net_test_sent, net_test_done, net_test_frames;
static u64 net_test_ns;

static void net_test_step(void) {
  if (net_test_done || !net_state) return;
  net_test_frames++;
  int n = (int)sizeof NET_PAYLOAD - 1;
  if (!net_test_sent && net_state == 2) {
    u64 p = w2c_app_mw_alloc(&g_app, (u64)n, 16);
    memcpy(at(p), NET_PAYLOAD, (size_t)n);
    int r = (int)w2c_app_app_net_send(&g_app, g_id, p, (u64)n);
    w2c_app_mw_free(&g_app, p);
    net_test_sent = r == 0 ? 1 : -1;
    net_test_ns = mono_ns();
  }
  int got = (int)w2c_app_app_net_packets(&g_app, g_id);
  if (got > 0 || net_test_sent < 0 || net_state == 3 || net_test_frames > 1800) {
    int len = (int)w2c_app_app_net_last_len(&g_app, g_id);
    int same = got > 0 && len == n && memcmp(at(w2c_app_app_net_last_ptr(&g_app, g_id)), NET_PAYLOAD, (size_t)n) == 0;
    LOG("LUDENS_NET {\"state\":%d,\"sent\":%llu,\"received\":%llu,\"dropped\":%llu,\"bytes\":%d,\"packets\":%d,\"equal\":%s,"
        "\"rttMs\":%.1f,\"frames\":%d,\"error\":\"%s\"}",
        net_state, (unsigned long long)net_sent, (unsigned long long)net_received, (unsigned long long)net_dropped, len,
        got, same ? "true" : "false", net_test_sent > 0 ? (double)(mono_ns() - net_test_ns) / 1e6 : -1.0,
        net_test_frames, net_error);
    net_test_done = 1;
  }
}

/* ---- the pickers and text input (#8): the game thread calls MainActivity, which answers through nativeSvc ---- */

static int android_open(u32 id, const char* accept) {
  jstring a = (*jenv)->NewStringUTF(jenv, accept);
  jint r = (*jenv)->CallIntMethod(jenv, jactivity, m_open_doc, (jint)id, a);
  (*jenv)->DeleteLocalRef(jenv, a);
  return jexception() ? -1 : (int)r;
}

static int android_save(u32 id, const char* name, const u8* data, u64 n) {
  jstring s = (*jenv)->NewStringUTF(jenv, name);
  jbyteArray b = jbytes(data, n);
  jint r = (*jenv)->CallIntMethod(jenv, jactivity, m_create_doc, (jint)id, s, b);
  (*jenv)->DeleteLocalRef(jenv, s);
  (*jenv)->DeleteLocalRef(jenv, b);
  return jexception() ? -1 : (int)r;
}

static void android_ti_start(float x, float y, float w, float h) {
  (*jenv)->CallVoidMethod(jenv, jactivity, m_ti_start, x, y, w, h);
  jexception();
}

static void android_ti_rect(float x, float y, float w, float h) {
  (*jenv)->CallVoidMethod(jenv, jactivity, m_ti_rect, x, y, w, h);
  jexception();
}

static void android_ti_end(void) {
  (*jenv)->CallVoidMethod(jenv, jactivity, m_ti_end);
  jexception();
}

/* ---- os_tel_* (#147, app/os_telemetry.mojo): the collector is a URL MainActivity holds (launch extra ludens_collector,
 * or the manifest's meta-data dev.ludens.collector); each message is POSTed by MainActivity.telSend on its own thread.
 * No URL: os_tel_collector 0, so the module never asks for consent. */
static int tel_collector_set(void) {
  static int known = -1;
  if (known < 0) {
    known = 0;
    if (m_tel_collector) {
      jbyteArray a = (jbyteArray)(*jenv)->CallObjectMethod(jenv, jactivity, m_tel_collector);
      if (!jexception() && a) {
        known = (*jenv)->GetArrayLength(jenv, a) > 0;
        (*jenv)->DeleteLocalRef(jenv, a);
      }
    }
  }
  return known;
}

u32 w2c_env_os_tel_collector(struct w2c_env* env, u64 buf, u64 cap) {
  (void)env;
  if (!m_tel_collector) return 0;
  jbyteArray a = (jbyteArray)(*jenv)->CallObjectMethod(jenv, jactivity, m_tel_collector);
  if (jexception() || !a) return 0;
  jsize n = (*jenv)->GetArrayLength(jenv, a);
  u32 r = (u32)n;
  if ((u64)n > cap || !in_bounds(buf, (u64)n)) r = (u32)-1;
  else (*jenv)->GetByteArrayRegion(jenv, a, 0, n, (jbyte*)at(buf));
  (*jenv)->DeleteLocalRef(jenv, a);
  return r;
}

u32 w2c_env_os_tel_send(struct w2c_env* env, u64 ptr, u64 len) {
  (void)env;
  if (!m_tel_send || !tel_collector_set()) return (u32)-1;
  if (len == 0 || len > TEL_MAX_MESSAGE || !in_bounds(ptr, len)) return (u32)-3;
  jbyteArray a = jbytes(at(ptr), len);
  int r = (int)(*jenv)->CallIntMethod(jenv, jactivity, m_tel_send, a);
  (*jenv)->DeleteLocalRef(jenv, a);
  return jexception() ? (u32)-1 : (u32)r;
}

static const OsDialogs ANDROID_DIALOGS = {android_open, android_save};
static const OsTextInput ANDROID_TEXT_INPUT = {android_ti_start, android_ti_rect, android_ti_end};
