/* Device imports of the Android shell, after haptics (included by w2c_android.c, which has the JNI handles, the packet
 * queue and the app): motion, screen, pointer lock, camera, microphone and permissions, with the behaviour of
 * shell/web/device_host.mjs (same return codes, packets and limits; platform/device.mojo has the numbers).
 *
 *   motion        NDK sensors on the game thread's looper: accelerometer (m/s^2, the W3C device axes are Android's),
 *                 gyroscope (rad/s -> deg/s) and the game rotation vector, turned into the W3C alpha / beta / gamma
 *   screen        MainActivity / Device.java on the UI thread: system bars (fullscreen), FLAG_KEEP_SCREEN_ON (wake),
 *                 setRequestedOrientation (orientation lock)
 *   pointer lock  View.requestPointerCapture: relative mouse moves while captured
 *   camera        NDK Camera2 into an AImageReader (YUV_420_888), turned upright and converted to RGBA on the
 *                 reader's thread; the front camera when there is one (what getUserMedia gives a phone by default)
 *   microphone    an AAudio input stream, mono f32, into a ring of one second that drops the oldest and counts them
 *   permissions   CAMERA and RECORD_AUDIO are asked for at run time (Device.java); the rest need no prompt
 *
 * The device probe (launch extra ludens_device_probe, scripts/android_apk.py --run) runs app/device_probe.mojo,
 * compiled by wasm2c as the second module "probe", against these imports on the device and logs one line
 * `LUDENS_DEVICE {...}`. */
#include <camera/NdkCameraCaptureSession.h>
#include <camera/NdkCameraDevice.h>
#include <camera/NdkCameraManager.h>
#include <android/sensor.h>
#include <media/NdkImageReader.h>

enum { DEV_HAPTICS = 1, DEV_MOTION = 2, DEV_SCREEN = 3, DEV_POINTER = 4, DEV_CAMERA = 5, DEV_MIC = 6 };
enum { AVAIL_UNSUPPORTED = 0, AVAIL_PROMPT = 1, AVAIL_GRANTED = 2, AVAIL_DENIED = 3 };
enum { KIND_PERMISSION = 32, KIND_SCREEN = 33, KIND_POINTER = 34, KIND_CAMERA = 35, KIND_MIC = 36 };
enum { ST_OK = 0, ST_ERROR = 2, DEV_NOT_GRANTED = -6, DEV_BUSY = -7 };

static jmethodID m_perm_state, m_perm_request, m_has_mic, m_rotation, m_screen, m_screen_state, m_pointer;

static void dev_jni_init(jclass c) {
  m_perm_state = (*jenv)->GetMethodID(jenv, c, "devPermState", "(I)I");
  m_perm_request = (*jenv)->GetMethodID(jenv, c, "devRequestPermission", "(I)V");
  m_has_mic = (*jenv)->GetMethodID(jenv, c, "devHasMic", "()I");
  m_rotation = (*jenv)->GetMethodID(jenv, c, "devDisplayRotation", "()I");
  m_screen = (*jenv)->GetMethodID(jenv, c, "devScreen", "(III)V");
  m_screen_state = (*jenv)->GetMethodID(jenv, c, "devScreenState", "()I");
  m_pointer = (*jenv)->GetMethodID(jenv, c, "devPointer", "(II)V");
}

static void jcall_void(jmethodID m, ...) {
  if (!jenv || !m) return;
  va_list ap;
  va_start(ap, m);
  (*jenv)->CallVoidMethodV(jenv, jactivity, m, ap);
  va_end(ap);
  if ((*jenv)->ExceptionCheck(jenv)) (*jenv)->ExceptionDescribe(jenv), (*jenv)->ExceptionClear(jenv);
}

static void put_u32(u8* p, u32 v) { p[0] = (u8)v, p[1] = (u8)(v >> 8), p[2] = (u8)(v >> 16), p[3] = (u8)(v >> 24); }

/* ---- events from the Java side (UI thread), drained on the game thread ------------------------------------------ */

enum { DE_PERMISSION = 1, DE_SCREEN = 2, DE_POINTER = 3, DE_POINTER_DELTA = 4 };
typedef struct {
  int kind, id, a, b;
  float x, y;
} DevEv;
static DevEv dq[256];
static int dqn;
static pthread_mutex_t dq_lock = PTHREAD_MUTEX_INITIALIZER;

JNIEXPORT void JNICALL Java_dev_ludens_shell_MainActivity_nativeDevice(JNIEnv* env, jclass c, jint kind, jint id,
                                                                       jint a, jint b, jfloat x, jfloat y) {
  (void)env, (void)c;
  pthread_mutex_lock(&dq_lock);
  if (dqn < 256) dq[dqn++] = (DevEv){kind, id, a, b, x, y};
  pthread_mutex_unlock(&dq_lock);
}

/* ---- permissions ------------------------------------------------------------------------------------------------ */

static int cam_count(void);
static void cam_open_now(u32 id, u32 w, u32 h);

static int perm_state(int dev) {
  if (dev == DEV_CAMERA && cam_count() == 0) return AVAIL_UNSUPPORTED;
  if (dev == DEV_MIC && jcall_int(m_has_mic) != 1) return AVAIL_UNSUPPORTED;
  return jcall_int(m_perm_state, (jint)dev);
}

static int sensors_present(void);

static u32 dev_caps(u32 dev);

u32 w2c_env_os_dev_state(struct w2c_env* env, u32 dev) {
  (void)env;
  if (dev_caps(dev) == 0) return AVAIL_UNSUPPORTED;
  if (dev == DEV_CAMERA || dev == DEV_MIC) return (u32)perm_state((int)dev);
  return AVAIL_GRANTED; /* haptics, motion, screen, pointer lock: no prompt on Android */
}

/* Waiting for the user: permission requests (ids) and opens that asked first, per device. */
typedef struct {
  u32 ids[16];
  int n;
  int open_pending;
  u32 open_id, open_a, open_b;
} PermWait;
static PermWait waits[7];

static void perm_answer(int dev, u32 id) {
  u8 payload[2] = {(u8)dev, (u8)w2c_env_os_dev_state(NULL, (u32)dev)};
  queue(KIND_PERMISSION, id, payload[1] == AVAIL_GRANTED ? ST_OK : ST_ERROR, payload, 2);
}

static void mic_open_now(u32 id, u32 rate);

static void perm_result(int dev) {
  PermWait* w = &waits[dev];
  for (int i = 0; i < w->n; i++) perm_answer(dev, w->ids[i]);
  w->n = 0;
  if (w->open_pending) {
    w->open_pending = 0;
    u8 st = (u8)w2c_env_os_dev_state(NULL, (u32)dev);
    if (st != AVAIL_GRANTED)
      queue(dev == DEV_CAMERA ? KIND_CAMERA : KIND_MIC, w->open_id, ST_ERROR, &st, 1);
    else if (dev == DEV_CAMERA)
      cam_open_now(w->open_id, w->open_a, w->open_b);
    else
      mic_open_now(w->open_id, w->open_a);
  }
}

static void ask(int dev) {
  PermWait* w = &waits[dev];
  if (w->n == 0 && !w->open_pending) jcall_void(m_perm_request, (jint)dev);
}

u32 w2c_env_os_dev_permission_request(struct w2c_env* env, u32 dev, u32 id) {
  (void)env;
  if (dev < 1 || dev > 6) return (u32)HAP_INVALID;
  u32 st = w2c_env_os_dev_state(NULL, dev);
  if (st == AVAIL_UNSUPPORTED) return (u32)HAP_UNSUPPORTED;
  if ((dev == DEV_CAMERA || dev == DEV_MIC) && st == AVAIL_PROMPT) {
    PermWait* w = &waits[dev];
    if (w->n == 16) return (u32)DEV_BUSY;
    ask((int)dev);
    w->ids[w->n++] = id;
    return HAP_OK;
  }
  perm_answer((int)dev, id);
  return HAP_OK;
}

/* ---- motion ----------------------------------------------------------------------------------------------------- */

static ASensorManager* sm;
static const ASensor *s_accel, *s_gyro, *s_rot;
static ASensorEventQueue* sq;
static int motion_running;
static u32 motion_seq, motion_read_seq;
static float motion_s[9];
static u64 motion_events;

static void sensors_init(void) {
  if (sm) return;
  sm = ASensorManager_getInstanceForPackage("dev.ludens.shell");
  if (!sm) return;
  s_accel = ASensorManager_getDefaultSensor(sm, ASENSOR_TYPE_ACCELEROMETER);
  s_gyro = ASensorManager_getDefaultSensor(sm, ASENSOR_TYPE_GYROSCOPE);
  s_rot = ASensorManager_getDefaultSensor(sm, ASENSOR_TYPE_GAME_ROTATION_VECTOR);
}

static int sensors_present(void) {
  sensors_init();
  return (s_accel ? 1 : 0) | (s_gyro ? 2 : 0) | (s_rot ? 4 : 0);
}

/* A rotation vector (unit quaternion x, y, z, w: device to world) as W3C deviceorientation angles: R = Rz(alpha)
 * Rx(beta) Ry(gamma), beta in [-180, 180), gamma in [-90, 90), alpha in [0, 360). */
static void orientation(const float* q, float* out) {
  float x = q[0], y = q[1], z = q[2], w = q[3];
  float r01 = 2 * (x * y - z * w), r11 = 1 - 2 * (x * x + z * z);
  float r20 = 2 * (x * z - y * w), r21 = 2 * (y * z + x * w), r22 = 1 - 2 * (x * x + y * y);
  const float deg = 57.29577951308232f;
  float b = asinf(fmaxf(-1, fminf(1, r21))) * deg, g = atan2f(-r20, r22) * deg, a = atan2f(-r01, r11) * deg;
  if (g < -90 || g >= 90) { /* the other solution keeps gamma in [-90, 90) */
    g += g < 0 ? 180 : -180;
    b = (b >= 0 ? 180 : -180) - b;
    a += 180;
  }
  if (b >= 180) b -= 360;
  a = fmodf(a, 360);
  if (a < 0) a += 360;
  out[0] = a, out[1] = b, out[2] = g;
}

static void motion_drain(void) {
  if (!sq) return;
  ASensorEvent ev[16];
  ssize_t n;
  while ((n = ASensorEventQueue_getEvents(sq, ev, 16)) > 0) {
    for (ssize_t i = 0; i < n; i++) {
      const ASensorEvent* e = &ev[i];
      motion_events++;
      if (e->type == ASENSOR_TYPE_ACCELEROMETER) {
        motion_s[0] = e->acceleration.x, motion_s[1] = e->acceleration.y, motion_s[2] = e->acceleration.z;
        motion_seq++; /* a new sample, as each devicemotion event on the web */
      } else if (e->type == ASENSOR_TYPE_GYROSCOPE) {
        const float deg = 57.29577951308232f;
        motion_s[3] = e->vector.x * deg, motion_s[4] = e->vector.y * deg, motion_s[5] = e->vector.z * deg;
        if (!s_accel) motion_seq++;
      } else if (e->type == ASENSOR_TYPE_GAME_ROTATION_VECTOR) {
        float q[4] = {e->data[0], e->data[1], e->data[2], e->data[3]};
        if (q[3] == 0) { /* older devices leave w out: it is the rest of a unit quaternion */
          float s = 1 - q[0] * q[0] - q[1] * q[1] - q[2] * q[2];
          q[3] = s > 0 ? sqrtf(s) : 0;
        }
        orientation(q, motion_s + 6);
      }
    }
  }
}

u32 w2c_env_os_dev_motion_start(struct w2c_env* env) {
  (void)env;
  if (!sensors_present()) return (u32)HAP_UNSUPPORTED;
  if (!motion_running) {
    if (!sq) sq = ASensorManager_createEventQueue(sm, ALooper_forThread(), 3 /* LOOPER_ID_USER */, NULL, NULL);
    const ASensor* list[3] = {s_accel, s_gyro, s_rot};
    for (int i = 0; i < 3; i++)
      if (list[i]) ASensorEventQueue_registerSensor(sq, list[i], 16667, 0); /* 60 Hz, as the game reads per tick */
  }
  motion_running = 1, motion_read_seq = motion_seq;
  return HAP_OK;
}

u32 w2c_env_os_dev_motion_stop(struct w2c_env* env) {
  (void)env;
  if (motion_running && sq) {
    const ASensor* list[3] = {s_accel, s_gyro, s_rot};
    for (int i = 0; i < 3; i++)
      if (list[i]) ASensorEventQueue_disableSensor(sq, list[i]);
  }
  motion_running = 0;
  return 0;
}

u32 w2c_env_os_dev_motion_read(struct w2c_env* env, u64 p) {
  (void)env;
  motion_drain();
  if (!motion_running || motion_seq == motion_read_seq || !in_bounds(p, 36)) return 0;
  memcpy(at(p), motion_s, 36);
  motion_read_seq = motion_seq;
  return motion_seq;
}

/* ---- screen ----------------------------------------------------------------------------------------------------- */

enum { SCREEN_CAPS = 7 }; /* fullscreen, wake, orientation: all three on Android */

u32 w2c_env_os_dev_screen_request(struct w2c_env* env, u32 id, u32 op, u32 arg) {
  (void)env;
  static const int need[7] = {0, 1, 1, 4, 4, 2, 2};
  if (op < 1 || op > 6 || (op == 3 && (arg < 1 || arg > 3))) return (u32)HAP_INVALID;
  if (!(SCREEN_CAPS & need[op])) return (u32)HAP_UNSUPPORTED;
  jcall_void(m_screen, (jint)id, (jint)op, (jint)arg); /* answered with a DE_SCREEN event */
  return HAP_OK;
}

u32 w2c_env_os_dev_screen_state(struct w2c_env* env) {
  (void)env;
  return (u32)jcall_int(m_screen_state);
}

/* ---- pointer lock ----------------------------------------------------------------------------------------------- */

static int ptr_locked;
static float ptr_dx, ptr_dy;

u32 w2c_env_os_dev_pointer_request(struct w2c_env* env, u32 id, u32 on) {
  (void)env;
  jcall_void(m_pointer, (jint)id, (jint)(on ? 1 : 0)); /* answered with a DE_POINTER event */
  return HAP_OK;
}

u32 w2c_env_os_dev_pointer_locked(struct w2c_env* env) {
  (void)env;
  return (u32)ptr_locked;
}

u32 w2c_env_os_dev_pointer_delta(struct w2c_env* env, u64 p) {
  (void)env;
  if (!ptr_locked || !in_bounds(p, 8)) return 0;
  memcpy(at(p), &ptr_dx, 4), memcpy(at(p) + 4, &ptr_dy, 4);
  ptr_dx = ptr_dy = 0;
  return 1;
}

/* ---- camera ----------------------------------------------------------------------------------------------------- */

static ACameraManager* cm;
static char cam_id[64];
static int cam_sensor_deg, cam_front;
static ACameraDevice* cam_dev;
static ACameraCaptureSession* cam_session;
static ACaptureSessionOutputContainer* cam_outs;
static ACaptureSessionOutput* cam_out;
static ACameraOutputTarget* cam_target;
static ACaptureRequest* cam_req;
static AImageReader* cam_reader;
static int cam_open_flag, cam_w, cam_h, cam_rot; /* upright size and the rotation that makes it */
static u8* cam_rgba;                             /* the newest frame, upright RGBA */
static u32 cam_seq_made, cam_seq_read, cam_skipped;
static pthread_mutex_t cam_lock = PTHREAD_MUTEX_INITIALIZER;
static u64 cam_frames_made;

static int cam_count(void) {
  if (!cm) cm = ACameraManager_create();
  ACameraIdList* ids = NULL;
  if (!cm || ACameraManager_getCameraIdList(cm, &ids) != ACAMERA_OK || !ids) return 0;
  int n = ids->numCameras, front = -1;
  for (int i = 0; i < n && !cam_id[0]; i++) {
    ACameraMetadata* m = NULL;
    if (ACameraManager_getCameraCharacteristics(cm, ids->cameraIds[i], &m) != ACAMERA_OK) continue;
    ACameraMetadata_const_entry e;
    if (ACameraMetadata_getConstEntry(m, ACAMERA_LENS_FACING, &e) == ACAMERA_OK && e.data.u8[0] == ACAMERA_LENS_FACING_FRONT)
      front = i;
    ACameraMetadata_free(m);
  }
  if (!cam_id[0] && n > 0) {
    int pick = front >= 0 ? front : 0;
    snprintf(cam_id, sizeof cam_id, "%s", ids->cameraIds[pick]);
    cam_front = front >= 0;
  }
  ACameraManager_deleteCameraIdList(ids);
  return n;
}

static void on_image(void* ctx, AImageReader* r) {
  (void)ctx;
  AImage* img = NULL;
  if (AImageReader_acquireLatestImage(r, &img) != AMEDIA_OK || !img) return;
  int32_t w, h, ys, us, ups;
  AImage_getWidth(img, &w), AImage_getHeight(img, &h);
  uint8_t *Y, *U, *V;
  int yl, ul, vl;
  AImage_getPlaneData(img, 0, &Y, &yl), AImage_getPlaneData(img, 1, &U, &ul), AImage_getPlaneData(img, 2, &V, &vl);
  AImage_getPlaneRowStride(img, 0, &ys), AImage_getPlaneRowStride(img, 1, &us), AImage_getPlanePixelStride(img, 1, &ups);
  pthread_mutex_lock(&cam_lock);
  if (cam_rgba) {
    for (int sy = 0; sy < h; sy++)
      for (int sx = 0; sx < w; sx++) {
        float yy = Y[sy * ys + sx], u = (float)U[(sy / 2) * us + (sx / 2) * ups] - 128, v = (float)V[(sy / 2) * us + (sx / 2) * ups] - 128;
        float R = yy + 1.402f * v, G = yy - 0.344136f * u - 0.714136f * v, B = yy + 1.772f * u; /* BT.601 full range */
        int dx, dy; /* the sensor pixel's place in the upright picture */
        switch (cam_rot) {
          case 90: dx = h - 1 - sy, dy = sx; break;
          case 180: dx = w - 1 - sx, dy = h - 1 - sy; break;
          case 270: dx = sy, dy = w - 1 - sx; break;
          default: dx = sx, dy = sy; break;
        }
        u8* o = cam_rgba + 4 * ((size_t)dy * (size_t)cam_w + (size_t)dx);
        o[0] = (u8)fminf(255, fmaxf(0, R)), o[1] = (u8)fminf(255, fmaxf(0, G)), o[2] = (u8)fminf(255, fmaxf(0, B)), o[3] = 255;
      }
    cam_seq_made++, cam_frames_made++;
  }
  pthread_mutex_unlock(&cam_lock);
  AImage_delete(img);
}

static void cam_dev_gone(void* ctx, ACameraDevice* d) { (void)ctx, (void)d; LOG("camera disconnected"); }
static void cam_dev_error(void* ctx, ACameraDevice* d, int err) { (void)ctx, (void)d; LOG("camera error %d", err); }
static void sess_nop(void* ctx, ACameraCaptureSession* s) { (void)ctx, (void)s; }

static void cam_release(void) {
  if (cam_session) ACameraCaptureSession_stopRepeating(cam_session), ACameraCaptureSession_close(cam_session);
  if (cam_req) ACaptureRequest_free(cam_req);
  if (cam_target) ACameraOutputTarget_free(cam_target);
  if (cam_outs) ACaptureSessionOutputContainer_free(cam_outs);
  if (cam_out) ACaptureSessionOutput_free(cam_out);
  if (cam_dev) ACameraDevice_close(cam_dev);
  if (cam_reader) AImageReader_delete(cam_reader);
  cam_session = NULL, cam_req = NULL, cam_target = NULL, cam_outs = NULL, cam_out = NULL, cam_dev = NULL, cam_reader = NULL;
  pthread_mutex_lock(&cam_lock);
  free(cam_rgba), cam_rgba = NULL;
  pthread_mutex_unlock(&cam_lock);
  cam_open_flag = 0;
}

/* The largest YUV output not over w x h (in the upright picture), else the smallest there is. */
static void cam_pick_size(ACameraMetadata* m, int want_w, int want_h, int swap, int* ow, int* oh) {
  ACameraMetadata_const_entry e;
  *ow = 0, *oh = 0;
  int best = -1, small_w = 0, small_h = 0;
  if (ACameraMetadata_getConstEntry(m, ACAMERA_SCALER_AVAILABLE_STREAM_CONFIGURATIONS, &e) != ACAMERA_OK) return;
  for (uint32_t i = 0; i + 3 < e.count; i += 4) {
    if (e.data.i32[i] != AIMAGE_FORMAT_YUV_420_888 || e.data.i32[i + 3]) continue; /* outputs only */
    int w = e.data.i32[i + 1], h = e.data.i32[i + 2], uw = swap ? h : w, uh = swap ? w : h;
    if (!small_w || w * h < small_w * small_h) small_w = w, small_h = h;
    if (uw <= want_w && uh <= want_h && w * h > best) best = w * h, *ow = w, *oh = h;
  }
  if (best < 0) *ow = small_w, *oh = small_h;
}

static void cam_open_now(u32 id, u32 w, u32 h) {
  u8 fail = AVAIL_UNSUPPORTED;
  ACameraMetadata* m = NULL;
  if (!cam_count() || ACameraManager_getCameraCharacteristics(cm, cam_id, &m) != ACAMERA_OK) goto failed;
  ACameraMetadata_const_entry e;
  cam_sensor_deg = ACameraMetadata_getConstEntry(m, ACAMERA_SENSOR_ORIENTATION, &e) == ACAMERA_OK ? e.data.i32[0] : 0;
  int disp = jcall_int(m_rotation);
  cam_rot = cam_front ? (cam_sensor_deg + disp) % 360 : (cam_sensor_deg - disp + 360) % 360;
  int sw, sh, swap = cam_rot == 90 || cam_rot == 270;
  cam_pick_size(m, (int)w, (int)h, swap, &sw, &sh);
  ACameraMetadata_free(m);
  if (!sw) goto failed;
  cam_w = swap ? sh : sw, cam_h = swap ? sw : sh;
  cam_rgba = calloc((size_t)cam_w * (size_t)cam_h, 4);
  cam_seq_made = cam_seq_read = cam_skipped = 0;
  if (AImageReader_new(sw, sh, AIMAGE_FORMAT_YUV_420_888, 3, &cam_reader) != AMEDIA_OK) goto failed;
  AImageReader_ImageListener l = {NULL, on_image};
  AImageReader_setImageListener(cam_reader, &l);
  ANativeWindow* win;
  AImageReader_getWindow(cam_reader, &win);
  ACameraDevice_StateCallbacks cbs = {NULL, cam_dev_gone, cam_dev_error};
  camera_status_t cs = ACameraManager_openCamera(cm, cam_id, &cbs, &cam_dev);
  if (cs != ACAMERA_OK) {
    fail = cs == ACAMERA_ERROR_PERMISSION_DENIED ? AVAIL_DENIED : AVAIL_UNSUPPORTED;
    goto failed;
  }
  ACaptureSessionOutputContainer_create(&cam_outs);
  ACaptureSessionOutput_create(win, &cam_out);
  ACaptureSessionOutputContainer_add(cam_outs, cam_out);
  ACameraOutputTarget_create(win, &cam_target);
  ACameraDevice_createCaptureRequest(cam_dev, TEMPLATE_PREVIEW, &cam_req);
  ACaptureRequest_addTarget(cam_req, cam_target);
  ACameraCaptureSession_stateCallbacks scb = {NULL, sess_nop, sess_nop, sess_nop};
  if (ACameraDevice_createCaptureSession(cam_dev, cam_outs, &scb, &cam_session) != ACAMERA_OK ||
      ACameraCaptureSession_setRepeatingRequest(cam_session, NULL, 1, &cam_req, NULL) != ACAMERA_OK)
    goto failed;
  cam_open_flag = 1;
  LOG("camera %s (%s, sensor %d deg, display %d deg): %dx%d sensor, %dx%d upright", cam_id, cam_front ? "front" : "back",
      cam_sensor_deg, disp, sw, sh, cam_w, cam_h);
  u8 ok[8];
  put_u32(ok, (u32)cam_w), put_u32(ok + 4, (u32)cam_h);
  queue(KIND_CAMERA, id, ST_OK, ok, 8);
  return;
failed:
  if (m) ACameraMetadata_free(m);
  cam_release();
  queue(KIND_CAMERA, id, ST_ERROR, &fail, 1);
}

u32 w2c_env_os_dev_camera_open(struct w2c_env* env, u32 id, u32 w, u32 h) {
  (void)env;
  int st = perm_state(DEV_CAMERA);
  if (st == AVAIL_UNSUPPORTED) return (u32)HAP_UNSUPPORTED;
  if (st == AVAIL_DENIED) return (u32)DEV_NOT_GRANTED;
  if (w < 1 || w > 4096 || h < 1 || h > 4096) return (u32)HAP_INVALID;
  if (cam_open_flag || waits[DEV_CAMERA].open_pending) return (u32)DEV_BUSY;
  if (st == AVAIL_PROMPT) { /* as getUserMedia: the open asks */
    ask(DEV_CAMERA);
    PermWait* pw = &waits[DEV_CAMERA];
    pw->open_pending = 1, pw->open_id = id, pw->open_a = w, pw->open_b = h;
    return HAP_OK;
  }
  cam_open_now(id, w, h);
  return HAP_OK;
}

u32 w2c_env_os_dev_camera_close(struct w2c_env* env) {
  (void)env;
  cam_release();
  return 0;
}

u32 w2c_env_os_dev_camera_size(struct w2c_env* env) {
  (void)env;
  return cam_open_flag ? (u32)(cam_w * 65536 + cam_h) : 0;
}

u32 w2c_env_os_dev_camera_skipped(struct w2c_env* env) {
  (void)env;
  return cam_skipped;
}

u64 w2c_env_os_dev_camera_frame(struct w2c_env* env, u64 p, u64 cap) {
  (void)env;
  if (!cam_open_flag) return 0;
  pthread_mutex_lock(&cam_lock);
  u32 seq = cam_seq_made;
  u64 need = (u64)cam_w * (u64)cam_h * 4, r = 0;
  if (seq == cam_seq_read) {
    r = 0;
  } else if (need > cap || !in_bounds(p, need)) {
    r = (u64)-1; /* the frame stays; nothing is counted until it is taken */
  } else {
    if (cam_seq_read != 0) cam_skipped += seq - cam_seq_read - 1;
    memcpy(at(p), cam_rgba, need);
    cam_seq_read = seq;
    r = need;
  }
  pthread_mutex_unlock(&cam_lock);
  return r;
}

/* ---- microphone ------------------------------------------------------------------------------------------------- */

static AAudioStream* mic;
static float* mic_ring;
static u32 mic_cap, mic_start, mic_len, mic_rate_now;
static u64 mic_over, mic_total;
static pthread_mutex_t mic_lock = PTHREAD_MUTEX_INITIALIZER;

static aaudio_data_callback_result_t on_mic(AAudioStream* s, void* user, void* data, int32_t frames) {
  (void)s, (void)user;
  const float* in = data;
  pthread_mutex_lock(&mic_lock);
  for (int32_t i = 0; i < frames; i++) {
    if (mic_len == mic_cap) mic_start = (mic_start + 1) % mic_cap, mic_len--, mic_over++;
    mic_ring[(mic_start + mic_len) % mic_cap] = in[i];
    mic_len++;
  }
  mic_total += (u64)frames;
  pthread_mutex_unlock(&mic_lock);
  return AAUDIO_CALLBACK_RESULT_CONTINUE;
}

static void mic_release(void) {
  if (mic) AAudioStream_requestStop(mic), AAudioStream_close(mic);
  mic = NULL;
  pthread_mutex_lock(&mic_lock);
  free(mic_ring), mic_ring = NULL, mic_cap = mic_len = mic_start = 0, mic_rate_now = 0;
  pthread_mutex_unlock(&mic_lock);
}

static void mic_open_now(u32 id, u32 rate) {
  u8 fail = AVAIL_UNSUPPORTED;
  AAudioStreamBuilder* b;
  if (AAudio_createStreamBuilder(&b) != AAUDIO_OK) goto failed;
  AAudioStreamBuilder_setDirection(b, AAUDIO_DIRECTION_INPUT);
  AAudioStreamBuilder_setFormat(b, AAUDIO_FORMAT_PCM_FLOAT);
  AAudioStreamBuilder_setChannelCount(b, 1);
  AAudioStreamBuilder_setSampleRate(b, (int32_t)rate);
  AAudioStreamBuilder_setPerformanceMode(b, AAUDIO_PERFORMANCE_MODE_LOW_LATENCY);
  AAudioStreamBuilder_setDataCallback(b, on_mic, NULL);
  aaudio_result_t r = AAudioStreamBuilder_openStream(b, &mic);
  AAudioStreamBuilder_delete(b);
  if (r != AAUDIO_OK) {
    LOG("microphone open failed: %s", AAudio_convertResultToText(r));
    mic = NULL;
    goto failed;
  }
  mic_rate_now = (u32)AAudioStream_getSampleRate(mic); /* the device may run at another rate: the packet says so */
  pthread_mutex_lock(&mic_lock);
  mic_cap = mic_rate_now, mic_ring = calloc(mic_cap, sizeof *mic_ring), mic_start = mic_len = 0, mic_over = 0;
  pthread_mutex_unlock(&mic_lock);
  if (AAudioStream_requestStart(mic) != AAUDIO_OK) goto failed;
  u8 ok[4];
  put_u32(ok, mic_rate_now);
  queue(KIND_MIC, id, ST_OK, ok, 4);
  return;
failed:
  mic_release();
  queue(KIND_MIC, id, ST_ERROR, &fail, 1);
}

u32 w2c_env_os_dev_mic_open(struct w2c_env* env, u32 id, u32 rate) {
  (void)env;
  int st = perm_state(DEV_MIC);
  if (st == AVAIL_UNSUPPORTED) return (u32)HAP_UNSUPPORTED;
  if (st == AVAIL_DENIED) return (u32)DEV_NOT_GRANTED;
  if (rate < 8000 || rate > 192000) return (u32)HAP_INVALID;
  if (mic || waits[DEV_MIC].open_pending) return (u32)DEV_BUSY;
  if (st == AVAIL_PROMPT) {
    ask(DEV_MIC);
    PermWait* pw = &waits[DEV_MIC];
    pw->open_pending = 1, pw->open_id = id, pw->open_a = rate;
    return HAP_OK;
  }
  mic_open_now(id, rate);
  return HAP_OK;
}

u32 w2c_env_os_dev_mic_close(struct w2c_env* env) {
  (void)env;
  mic_release();
  return 0;
}

u32 w2c_env_os_dev_mic_rate(struct w2c_env* env) {
  (void)env;
  return mic ? mic_rate_now : 0;
}

u64 w2c_env_os_dev_mic_overruns(struct w2c_env* env) {
  (void)env;
  return mic ? mic_over : 0;
}

u32 w2c_env_os_dev_mic_read(struct w2c_env* env, u64 p, u32 max) {
  (void)env;
  if (!mic || (int32_t)max <= 0 || !in_bounds(p, 4 * (u64)max)) return 0;
  pthread_mutex_lock(&mic_lock);
  u32 n = max < mic_len ? max : mic_len;
  float* dst = (float*)(void*)at(p);
  for (u32 i = 0; i < n; i++) memcpy(dst + i, &mic_ring[(mic_start + i) % mic_cap], 4);
  mic_start = (mic_start + n) % (mic_cap ? mic_cap : 1), mic_len -= n;
  pthread_mutex_unlock(&mic_lock);
  return n;
}

/* ---- capabilities ----------------------------------------------------------------------------------------------- */

static u32 dev_caps(u32 dev) {
  switch (dev) {
    case DEV_HAPTICS: return (u32)haptic_caps();
    case DEV_MOTION: return sensors_present() ? (u32)sensors_present() : 0;
    case DEV_SCREEN: return SCREEN_CAPS;
    case DEV_POINTER: return 1;
    case DEV_CAMERA: return cam_count() > 0;
    case DEV_MIC: return jcall_int(m_has_mic) == 1;
    default: return 0;
  }
}

u32 w2c_env_os_dev_caps(struct w2c_env* env, u32 dev) {
  (void)env;
  return dev_caps(dev);
}

/* Once a frame on the game thread: sensor samples, and the answers the UI thread has. */
static void dev_poll(void) {
  motion_drain();
  pthread_mutex_lock(&dq_lock);
  DevEv local[256];
  int n = dqn;
  memcpy(local, dq, (size_t)n * sizeof *dq);
  dqn = 0;
  pthread_mutex_unlock(&dq_lock);
  for (int i = 0; i < n; i++) {
    DevEv e = local[i];
    if (e.kind == DE_PERMISSION) {
      perm_result(e.a);
    } else if (e.kind == DE_SCREEN) {
      u8 payload[2] = {(u8)e.a, (u8)jcall_int(m_screen_state)};
      queue(KIND_SCREEN, (u32)e.id, e.b ? ST_OK : ST_ERROR, payload, 2);
    } else if (e.kind == DE_POINTER) {
      int was = ptr_locked;
      ptr_locked = e.a;
      if (!ptr_locked) ptr_dx = ptr_dy = 0;
      u8 locked = (u8)e.a;
      /* an answer to a request (id), or the capture ending on its own (id 0), as pointerlockchange */
      if (e.id || was != ptr_locked) queue(KIND_POINTER, (u32)e.id, (e.b && !e.a) ? ST_ERROR : ST_OK, &locked, 1);
    } else if (e.kind == DE_POINTER_DELTA) {
      if (ptr_locked) ptr_dx += e.x, ptr_dy += e.y;
    }
  }
}

/* ---- the device probe: app/device_probe.mojo on this device ------------------------------------------------------ */

#ifdef LUDENS_PROBE
#include "probe.h"

static w2c_probe g_probe_mod;
static struct w2c_env g_probe_env;
static u64 ph, pbuf, ppk; /* the seams, a 4 MiB buffer, a packet buffer */
static int pstage, pwait;
static char pjson[4096];
static size_t pjl;

#define PJ(...) (pjl += (size_t)snprintf(pjson + pjl, sizeof pjson - pjl, __VA_ARGS__))
#define P(fn, ...) (g_mem = w2c_probe_memory(&g_probe_mod), w2c_probe_p_##fn(&g_probe_mod, ph, ##__VA_ARGS__))

static u8* pat(u64 off) { return w2c_probe_memory(&g_probe_mod)->data + off; }

/* The next packet for a seam (its p_*_poll), as [kind][id u32][status][payload]; -1 for none yet. */
static int probe_take(u32 (*poll)(w2c_probe*, u64, u64, u32), int* status, u8* payload) {
  g_mem = w2c_probe_memory(&g_probe_mod);
  int n = (int)poll(&g_probe_mod, ph, ppk, 64);
  if (n <= 0) return -1;
  u8* b = pat(ppk);
  *status = b[5];
  memcpy(payload, b + 6, (size_t)(n - 6));
  return n - 6;
}

static int probe_start(void) {
  wasm2c_probe_instantiate(&g_probe_mod, &g_probe_env);
  g_mem = w2c_probe_memory(&g_probe_mod);
  ph = w2c_probe_p_new(&g_probe_mod);
  pbuf = w2c_probe_mw_alloc(&g_probe_mod, 4 << 20, 16);
  ppk = w2c_probe_mw_alloc(&g_probe_mod, 64, 16);
  PJ("{");
  return ph != 0;
}

static void probe_save_frame(void) {
  char path[512];
  snprintf(path, sizeof path, "%s/camera.ppm", g_files_dir);
  FILE* f = fopen(path, "wb");
  if (!f) return;
  fprintf(f, "P6\n%d %d\n255\n", cam_w, cam_h);
  const u8* px = pat(pbuf);
  for (int i = 0; i < cam_w * cam_h; i++) fwrite(px + 4 * i, 1, 3, f);
  fclose(f);
}

/* One step a frame; each stage waits for its packets by frames, so a slow device only takes longer. */
static void probe_step(void) {
  int st;
  u8 pl[64];
  pwait++;
  dev_poll();
  deliver_pending();
  switch (pstage) {
    case 0: { /* haptics */
      u8* w = pat(pbuf);
      memset(w, 0, 12);
      w[0] = 30, w[2] = 255, w[4] = 40, w[6] = 0, w[8] = 60, w[10] = 90;
      int caps = (int)P(hap_caps);
      PJ("\"haptics\":{\"avail\":%d,\"caps\":%d,\"wave\":%d,\"cancel\":%d},", (int)P(hap_avail), caps,
         (int)(s32)P(hap_wave, pbuf, 3), (int)(s32)P(hap_cancel));
      PJ("\"motion\":{\"avail\":%d,\"caps\":%d,\"start\":%d,", (int)P(mot_avail), (int)P(mot_caps), (int)(s32)P(mot_start));
      pstage = 1, pwait = 0;
      break;
    }
    case 1: /* motion: a second of samples, the last one kept */
      if (pwait < 60) break;
      {
        int seq = (int)P(mot_read, pbuf);
        float s[9];
        memcpy(s, pat(pbuf), 36);
        PJ("\"seq\":%d,\"events\":%llu,\"accel\":[%.3f,%.3f,%.3f],\"gravity\":%.3f,\"rate\":[%.2f,%.2f,%.2f],"
           "\"orient\":[%.2f,%.2f,%.2f]},",
           seq, (unsigned long long)motion_events, s[0], s[1], s[2], sqrtf(s[0] * s[0] + s[1] * s[1] + s[2] * s[2]), s[3],
           s[4], s[5], s[6], s[7], s[8]);
        P(mot_stop);
      }
      /* screen: wake off, on; lock landscape, unlock; leave fullscreen, enter */
      PJ("\"screen\":{\"caps\":%d,\"before\":%d,\"requests\":[", (int)P(scr_caps), (int)P(scr_state));
      for (int op = 1; op <= 6; op++) {
        static const int order[6] = {6, 5, 3, 4, 2, 1};
        P(scr_request, 10 + (u32)op, (u32)order[op - 1], 2);
      }
      pstage = 2, pwait = 0;
      break;
    case 2: {
      static int answers;
      while (probe_take(w2c_probe_p_scr_poll, &st, pl) >= 0) PJ("%s[%d,%d,%d]", answers++ ? "," : "", pl[0], st, pl[1]);
      if (pwait < 90) break;
      PJ("],\"after\":%d},", (int)P(scr_state));
      PJ("\"pointer\":{\"request\":%d,", (int)(s32)P(ptr_request, 21, 1));
      pstage = 3, pwait = 0;
      break;
    }
    case 3:
      if (probe_take(w2c_probe_p_ptr_poll, &st, pl) >= 0) PJ("\"answer\":[%d,%d],", st, pl[0]);
      if (pwait < 60) break;
      PJ("\"locked\":%d,\"release\":%d},", (int)P(ptr_locked), (int)(s32)P(ptr_request, 22, 0));
      PJ("\"camera\":{\"avail\":%d,\"request\":%d,", (int)P(cam_avail), (int)(s32)P(cam_request, 31));
      pstage = 4, pwait = 0;
      break;
    case 4:
      if (probe_take(w2c_probe_p_cam_poll, &st, pl) >= 0) {
        PJ("\"permission\":[%d,%d,%d],", st, pl[0], pl[1]);
        PJ("\"open\":%d,", (int)(s32)P(cam_open, 32, 640, 480));
        pstage = 5, pwait = 0;
      } else if (pwait > 600) {
        PJ("\"permission\":\"no answer in 600 frames\"},");
        pstage = 7, pwait = 0;
      }
      break;
    case 5:
      if (probe_take(w2c_probe_p_cam_poll, &st, pl) >= 0) {
        if (st == ST_OK) {
          u32 w, h;
          memcpy(&w, pl, 4), memcpy(&h, pl + 4, 4);
          PJ("\"opened\":[%u,%u],", w, h);
          pstage = 6, pwait = 0;
        } else {
          PJ("\"opened\":\"error, availability %d\"},", pl[0]);
          pstage = 7, pwait = 0;
        }
      } else if (pwait > 600) {
        PJ("\"opened\":\"no answer in 600 frames\"},");
        pstage = 7, pwait = 0;
      }
      break;
    case 6: { /* camera: frames for 120 frames of ours */
      static int frames, lit;
      static u64 t0;
      if (pwait == 1) t0 = mono_ns(), frames = 0;
      int n = (int)(s32)P(cam_frame, pbuf, 4 << 20);
      if (n > 0) {
        frames++;
        const u8* px = pat(pbuf);
        lit = 0;
        for (int i = 0; i < n / 4; i += 97) lit += px[4 * i] + px[4 * i + 1] + px[4 * i + 2] > 30;
      }
      if (pwait < 120) break;
      double secs = (double)(mono_ns() - t0) / 1e9;
      probe_save_frame();
      PJ("\"framesRead\":%d,\"framesMade\":%llu,\"skipped\":%d,\"seconds\":%.2f,\"size\":%d,\"litSamples\":%d},", frames,
         (unsigned long long)cam_frames_made, (int)P(cam_skipped), secs, (int)P(cam_size), lit);
      P(cam_close);
      pstage = 7, pwait = 0;
      break;
    }
    case 7:
      PJ("\"mic\":{\"avail\":%d,\"open\":%d,", (int)P(mic_avail), (int)(s32)P(mic_open, 41, 48000));
      pstage = 8, pwait = 0;
      break;
    case 8:
      if (probe_take(w2c_probe_p_mic_poll, &st, pl) >= 0) {
        u32 rate = 0;
        memcpy(&rate, pl, 4);
        PJ("\"answer\":[%d,%u],", st, st == ST_OK ? rate : pl[0]);
        pstage = st == ST_OK ? 9 : 10, pwait = 0;
        if (st != ST_OK) PJ("\"samples\":0},");
      } else if (pwait > 600) {
        PJ("\"answer\":\"none in 600 frames\"},");
        pstage = 10, pwait = 0;
      }
      break;
    case 9: { /* a second of reading */
      static long samples;
      static float peak;
      if (pwait == 1) samples = 0, peak = 0;
      int n = (int)P(mic_read, pbuf, 48000);
      samples += n;
      const float* f = (const float*)(void*)pat(pbuf);
      for (int i = 0; i < n; i++) peak = fmaxf(peak, fabsf(f[i]));
      if (pwait < 60) break;
      PJ("\"rate\":%d,\"samples\":%ld,\"total\":%llu,\"overruns\":%d,\"peak\":%.5f},", (int)P(mic_rate), samples,
         (unsigned long long)mic_total, (int)P(mic_overruns), peak);
      P(mic_close);
      pstage = 10, pwait = 0;
      break;
    }
    case 10:
      PJ("\"foreignPackets\":%d}", (int)P(foreign));
      LOG("LUDENS_DEVICE %s", pjson);
      pstage = 11;
      break;
    default:
      break;
  }
  g_mem = NULL;
}
#endif
