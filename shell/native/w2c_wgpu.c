/* Hand-written wgpu* imports of the wasm2c host, over wgpu-native (the rest are generated: scripts/w2c_wgpu_gen.py).
 *
 * - Callbacks (adapter, device, buffer map) are queued and delivered inside wgpuInstanceProcessEvents, the point where
 *   the web host drains its deferred work (wgpu-mojo web/webgpu_impl.mjs). Messages are copied into linear memory for
 *   the duration of the call. Uncaptured errors and device loss are printed, not forwarded, as on the web.
 * - Mapped ranges are shadow copies in linear memory (mw_alloc), written back to the native mapping at unmap.
 * - The surface is headless: the app renders into an offscreen texture of the configured size, which the host reads
 *   back through the app's own capture path. A windowed host replaces these five functions with a real surface.
 */
#include <stdlib.h>

#include "w2c_wgpu.h"

/* ---- linear memory and the per-call arena ------------------------------------------------------------------ */

u8* wasm_at(u64 off) { return w2c_app_memory(host_app())->data + off; }
void* rebase(u64 off) { return off ? (void*)wasm_at(off) : NULL; }

#define FAKE_SURFACE 0x5u /* the headless surface's handle (no window: w2c_native_window is NULL) */

static u8* arena;
static size_t arena_used, arena_cap;

void arena_reset(void) { arena_used = 0; }

static void* arena_alloc(size_t n) {
  n = (n + 15) & ~(size_t)15;
  if (arena_used + n > arena_cap) {
    /* Copies made earlier in this call point into the old block, so a block is never moved: start a larger one and
     * keep the old one alive until the process ends (this happens a handful of times at most). */
    size_t cap = arena_cap ? arena_cap * 2 : (1 << 20);
    while (cap < n) cap *= 2;
    arena = malloc(cap);
    arena_cap = cap;
    arena_used = 0;
  }
  void* p = arena + arena_used;
  arena_used += n;
  return p;
}

void* conv_array(u64 off, u64 n, u64 size, void (*fix)(u8*)) {
  if (!off) return NULL;
  u8* d = arena_alloc(n * size ? n * size : 1);
  memcpy(d, wasm_at(off), n * size);
  if (fix)
    for (u64 i = 0; i < n; i++) fix(d + i * size);
  return d;
}

void fix_sv(u8* sv) {
  u64 data;
  memcpy(&data, sv, 8);
  void* p = rebase(data);
  memcpy(sv, &p, 8);
}

void fix_WGPUDeviceDescriptor(u8* d);
void fix_WGPURequestAdapterOptions(u8* d);

static u64 wasm_alloc(u64 n) { return w2c_app_mw_alloc(host_app(), n ? n : 1, 16); }
static void wasm_free(u64 p) { w2c_app_mw_free(host_app(), p); }

static u64 wasm_str(WGPUStringView sv, u64* len) {
  size_t n = sv.data ? (sv.length == WGPU_STRLEN ? strlen(sv.data) : sv.length) : 0;
  u64 p = wasm_alloc(n + 1);
  if (n) memcpy(wasm_at(p), sv.data, n);
  wasm_at(p)[n] = 0;
  *len = n;
  return p;
}

/* ---- callbacks ------------------------------------------------------------------------------------------------ */

enum { CB_ADAPTER, CB_DEVICE, CB_MAP };

typedef struct {
  int kind;
  u64 fn, ud1, ud2; /* the wasm callback (table index) and its userdata */
} Target;

typedef struct {
  Target t;
  u32 status;
  u64 handle; /* adapter or device */
  char* msg;
  size_t len;
} Event;

static Event events[256];
static int nevents;
static WGPUDevice g_device; /* the device the app asked for: polled in ProcessEvents for buffer maps */

static void push(Target* t, u32 status, u64 handle, WGPUStringView m) {
  if (nevents == 256) {
    fprintf(stderr, "w2c wgpu: callback queue full, dropped\n");
    return;
  }
  size_t n = m.data ? (m.length == WGPU_STRLEN ? strlen(m.data) : m.length) : 0;
  char* s = malloc(n + 1);
  if (n) memcpy(s, m.data, n);
  s[n] = 0;
  events[nevents++] = (Event){*t, status, handle, s, n};
  free(t);
}

static void on_adapter(WGPURequestAdapterStatus st, WGPUAdapter a, WGPUStringView m, void* u1, void* u2) {
  (void)u2;
  push(u1, (u32)st, (u64)(uintptr_t)a, m);
}

static void on_device(WGPURequestDeviceStatus st, WGPUDevice d, WGPUStringView m, void* u1, void* u2) {
  (void)u2;
  if (st == WGPURequestDeviceStatus_Success) g_device = d;
  push(u1, (u32)st, (u64)(uintptr_t)d, m);
}

static void on_map(WGPUMapAsyncStatus st, WGPUStringView m, void* u1, void* u2) {
  (void)u2;
  push(u1, (u32)st, 0, m);
}

static void on_error(WGPUDevice const* d, WGPUErrorType type, WGPUStringView m, void* u1, void* u2) {
  (void)d, (void)u1, (void)u2;
  fprintf(stderr, "wgpu uncaptured error (%d): %.*s\n", (int)type, (int)(m.length == WGPU_STRLEN ? strlen(m.data) : m.length),
          m.data ? m.data : "");
}

static void on_lost(WGPUDevice const* d, WGPUDeviceLostReason r, WGPUStringView m, void* u1, void* u2) {
  (void)d, (void)u1, (void)u2;
  if (r != WGPUDeviceLostReason_Destroyed && r != WGPUDeviceLostReason_CallbackCancelled)
    fprintf(stderr, "wgpu device lost (%d): %.*s\n", (int)r, (int)(m.length == WGPU_STRLEN ? strlen(m.data) : m.length),
            m.data ? m.data : "");
}

static Target* target(int kind, u64 info_off) {
  /* WGPU*CallbackInfo: nextInChain 0, mode 8, callback 16, userdata1 24, userdata2 32 (webgpu_layout.json) */
  Target* t = malloc(sizeof *t);
  t->kind = kind;
  memcpy(&t->fn, wasm_at(info_off + 16), 8);
  memcpy(&t->ud1, wasm_at(info_off + 24), 8);
  memcpy(&t->ud2, wasm_at(info_off + 32), 8);
  return t;
}

static void deliver(Event* e) {
  wasm_rt_funcref_table_t* tab = w2c_app_0x5F_indirect_function_table(host_app());
  if (e->t.fn >= tab->size) {
    fprintf(stderr, "w2c wgpu: callback index %llu out of the table\n", (unsigned long long)e->t.fn);
    return;
  }
  wasm_rt_funcref_t f = tab->data[e->t.fn];
  u64 mp = wasm_alloc(e->len + 1);
  memcpy(wasm_at(mp), e->msg, e->len + 1);
  if (e->t.kind == CB_MAP)
    ((void (*)(void*, u32, u64, u64, u64, u64))f.func)(f.module_instance, e->status, mp, e->len, e->t.ud1, e->t.ud2);
  else
    ((void (*)(void*, u32, u64, u64, u64, u64, u64))f.func)(f.module_instance, e->status, e->handle, mp, e->len,
                                                             e->t.ud1, e->t.ud2);
  wasm_free(mp);
}

void w2c_env_wgpuInstanceProcessEvents(struct w2c_env* env, u64 inst) {
  (void)env;
  wgpuInstanceProcessEvents((WGPUInstance)(uintptr_t)inst);
  if (g_device) wgpuDevicePoll(g_device, 0, NULL);
  /* Events delivered now may queue more (a map requested from a callback): those wait for the next call. */
  int n = nevents;
  Event batch[256];
  memcpy(batch, events, sizeof(Event) * (size_t)n);
  nevents = 0;
  for (int i = 0; i < n; i++) {
    deliver(&batch[i]);
    free(batch[i].msg);
  }
}

u64 w2c_env_wgpuInstanceRequestAdapter(struct w2c_env* env, u64 inst, u64 opts, u64 info) {
  (void)env;
  arena_reset();
  WGPURequestAdapterOptions* o = conv_array(opts, 1, sizeof(WGPURequestAdapterOptions), fix_WGPURequestAdapterOptions);
  if (o && (uintptr_t)o->compatibleSurface == FAKE_SURFACE) o->compatibleSurface = NULL; /* not a native surface */
  WGPURequestAdapterCallbackInfo ci = {.mode = WGPUCallbackMode_AllowProcessEvents, .callback = on_adapter,
                                       .userdata1 = target(CB_ADAPTER, info)};
  return wgpuInstanceRequestAdapter((WGPUInstance)(uintptr_t)inst, o, ci).id;
}

u64 w2c_env_wgpuAdapterRequestDevice(struct w2c_env* env, u64 adapter, u64 desc, u64 info) {
  (void)env;
  arena_reset();
  WGPUDeviceDescriptor* d = conv_array(desc, 1, sizeof(WGPUDeviceDescriptor), fix_WGPUDeviceDescriptor);
  WGPUDeviceDescriptor empty = WGPU_DEVICE_DESCRIPTOR_INIT;
  if (!d) d = &empty;
  d->deviceLostCallbackInfo = (WGPUDeviceLostCallbackInfo){.mode = WGPUCallbackMode_AllowProcessEvents, .callback = on_lost};
  d->uncapturedErrorCallbackInfo = (WGPUUncapturedErrorCallbackInfo){.callback = on_error};
  WGPURequestDeviceCallbackInfo ci = {.mode = WGPUCallbackMode_AllowProcessEvents, .callback = on_device,
                                      .userdata1 = target(CB_DEVICE, info)};
  return wgpuAdapterRequestDevice((WGPUAdapter)(uintptr_t)adapter, d, ci).id;
}

u64 w2c_env_wgpuBufferMapAsync(struct w2c_env* env, u64 buf, u64 mode, u64 off, u64 size, u64 info) {
  (void)env;
  WGPUBufferMapCallbackInfo ci = {.mode = WGPUCallbackMode_AllowProcessEvents, .callback = on_map,
                                  .userdata1 = target(CB_MAP, info)};
  return wgpuBufferMapAsync((WGPUBuffer)(uintptr_t)buf, (WGPUMapMode)mode, (size_t)off, (size_t)size, ci).id;
}

/* ---- mapped ranges: shadow copies in linear memory ---------------------------------------------------------------- */

typedef struct {
  WGPUBuffer buf;
  void* native;
  u64 wasm, size;
} Range;

static Range ranges[64];
static int nranges;

static u64 mapped(u64 buf, u64 off, u64 size, int writable) {
  WGPUBuffer b = (WGPUBuffer)(uintptr_t)buf;
  void* p = writable ? wgpuBufferGetMappedRange(b, (size_t)off, (size_t)size)
                     : (void*)wgpuBufferGetConstMappedRange(b, (size_t)off, (size_t)size);
  if (!p || nranges == 64) return 0;
  if (size == WGPU_WHOLE_MAP_SIZE) size = wgpuBufferGetSize(b) - off;
  u64 w = wasm_alloc(size);
  memcpy(wasm_at(w), p, size);
  ranges[nranges++] = (Range){b, p, w, size};
  return w;
}

u64 w2c_env_wgpuBufferGetMappedRange(struct w2c_env* env, u64 buf, u64 off, u64 size) {
  (void)env;
  return mapped(buf, off, size, 1);
}

u64 w2c_env_wgpuBufferGetConstMappedRange(struct w2c_env* env, u64 buf, u64 off, u64 size) {
  (void)env;
  return mapped(buf, off, size, 0);
}

static void drop_ranges(WGPUBuffer b, int commit) {
  for (int i = 0; i < nranges;) {
    if (ranges[i].buf == b) {
      if (commit) memcpy(ranges[i].native, wasm_at(ranges[i].wasm), ranges[i].size);
      wasm_free(ranges[i].wasm);
      ranges[i] = ranges[--nranges];
    } else {
      i++;
    }
  }
}

void w2c_env_wgpuBufferUnmap(struct w2c_env* env, u64 buf) {
  (void)env;
  WGPUBuffer b = (WGPUBuffer)(uintptr_t)buf;
  drop_ranges(b, 1);
  wgpuBufferUnmap(b);
}

void w2c_env_wgpuBufferRelease(struct w2c_env* env, u64 buf) {
  (void)env;
  WGPUBuffer b = (WGPUBuffer)(uintptr_t)buf;
  drop_ranges(b, 0);
  wgpuBufferRelease(b);
}

/* ---- adapter info -------------------------------------------------------------------------------------------------- */

u32 w2c_env_wgpuAdapterGetInfo(struct w2c_env* env, u64 adapter, u64 out) {
  (void)env;
  WGPUAdapterInfo info = WGPU_ADAPTER_INFO_INIT;
  WGPUStatus st = wgpuAdapterGetInfo((WGPUAdapter)(uintptr_t)adapter, &info);
  if (st == WGPUStatus_Success) {
    fprintf(stderr, "w2c wgpu: adapter %.*s (%.*s), backend %d\n", (int)info.device.length, info.device.data,
            (int)info.description.length, info.description.data, (int)info.backendType);
    WGPUAdapterInfo w = info;
    WGPUStringView* sv[4] = {&w.vendor, &w.architecture, &w.device, &w.description};
    WGPUStringView* src[4] = {&info.vendor, &info.architecture, &info.device, &info.description};
    for (int i = 0; i < 4; i++) {
      u64 len;
      u64 p = wasm_str(*src[i], &len); /* kept: the module owns adapter info strings until it frees the adapter */
      sv[i]->data = (const char*)(uintptr_t)p;
      sv[i]->length = len;
    }
    w.nextInChain = NULL;
    memcpy(wasm_at(out), &w, sizeof w);
    wgpuAdapterInfoFreeMembers(info);
  }
  return (u32)st;
}

/* ---- surface: a window's when the host set w2c_native_window, else headless ------------------------------------------ */

void* w2c_native_window; /* ANativeWindow* on Android; set before app_init */
/* The app holds WINDOW_SURFACE, never the native handle: Android destroys the window when the app goes to the
 * background and gives a new one on return, and the app's handle has to stay valid across that. */
#define WINDOW_SURFACE 0x9u
static WGPUSurface n_surface;  /* the native surface of the current window; NULL while there is none */
static WGPUInstance n_instance; /* kept to make the surface of the next window */
static WGPUSurfaceConfiguration n_config; /* the app's last configuration, applied again to a new window */
static WGPUTextureFormat n_view_formats[8];
static int n_configured;
static int n_acquired;          /* a texture was taken this frame: present it in w2c_wgpu_present */

void w2c_wgpu_present(void) {
  if (n_surface && n_acquired) wgpuSurfacePresent(n_surface);
  n_acquired = 0;
}

static WGPUSurface make_window_surface(void) {
#ifdef __ANDROID__
  WGPUSurfaceSourceAndroidNativeWindow src = {.chain = {.sType = WGPUSType_SurfaceSourceAndroidNativeWindow},
                                              .window = w2c_native_window};
  WGPUSurfaceDescriptor d = {.nextInChain = &src.chain};
  return wgpuInstanceCreateSurface(n_instance, &d);
#else
  return NULL;
#endif
}

/* The window went away (Android: APP_CMD_TERM_WINDOW). Do not run frames until w2c_wgpu_window_new. */
void w2c_wgpu_window_lost(void) {
  if (n_surface) {
    if (n_configured) wgpuSurfaceUnconfigure(n_surface);
    wgpuSurfaceRelease(n_surface);
  }
  n_surface = NULL;
  n_acquired = 0;
}

/* A new window (w2c_native_window set to it): a surface for it, configured as the app last asked, at its size. */
void w2c_wgpu_window_new(u32 width, u32 height) {
  if (!n_instance || n_surface) return;
  n_surface = make_window_surface();
  if (n_surface && n_configured) {
    n_config.width = width, n_config.height = height;
    wgpuSurfaceConfigure(n_surface, &n_config);
  }
}

static WGPUDevice s_device;
static WGPUTexture s_texture;
static WGPUTextureFormat s_format = WGPUTextureFormat_BGRA8Unorm;
static u32 s_width, s_height;
static u64 s_formats, s_present, s_alpha; /* arrays in linear memory, made once */

u64 w2c_env_wgpuInstanceCreateSurface(struct w2c_env* env, u64 inst, u64 desc) {
  (void)env, (void)desc; /* desc names a canvas: the window takes its place */
  if (!w2c_native_window) return FAKE_SURFACE;
  n_instance = (WGPUInstance)(uintptr_t)inst;
  n_surface = make_window_surface();
  return n_surface ? WINDOW_SURFACE : 0;
}

static u64 copy_out(const void* p, size_t n) {
  u64 w = wasm_alloc(n);
  memcpy(wasm_at(w), p, n);
  return w;
}

u32 w2c_env_wgpuSurfaceGetCapabilities(struct w2c_env* env, u64 surface, u64 adapter, u64 out) {
  (void)env;
  if (surface != FAKE_SURFACE) {
    WGPUSurfaceCapabilities c = WGPU_SURFACE_CAPABILITIES_INIT;
    if (!n_surface) return WGPUStatus_Error;
    WGPUStatus st = wgpuSurfaceGetCapabilities(n_surface, (WGPUAdapter)(uintptr_t)adapter, &c);
    if (st != WGPUStatus_Success) return (u32)st;
    WGPUSurfaceCapabilities w = c;
    w.nextInChain = NULL; /* arrays copied into linear memory; freed by FreeMembers */
    w.formats = (const WGPUTextureFormat*)(uintptr_t)copy_out(c.formats, c.formatCount * sizeof *c.formats);
    w.presentModes = (const WGPUPresentMode*)(uintptr_t)copy_out(c.presentModes, c.presentModeCount * sizeof *c.presentModes);
    w.alphaModes = (const WGPUCompositeAlphaMode*)(uintptr_t)copy_out(c.alphaModes, c.alphaModeCount * sizeof *c.alphaModes);
    memcpy(wasm_at(out), &w, sizeof w);
    wgpuSurfaceCapabilitiesFreeMembers(c);
    return WGPUStatus_Success;
  }
  if (!s_formats) {
    s_formats = wasm_alloc(4), s_present = wasm_alloc(4), s_alpha = wasm_alloc(4);
    u32 f = s_format, p = WGPUPresentMode_Fifo, a = WGPUCompositeAlphaMode_Opaque;
    memcpy(wasm_at(s_formats), &f, 4), memcpy(wasm_at(s_present), &p, 4), memcpy(wasm_at(s_alpha), &a, 4);
  }
  WGPUSurfaceCapabilities c = {0};
  c.usages = WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_CopySrc;
  c.formatCount = 1, c.formats = (const WGPUTextureFormat*)(uintptr_t)s_formats;
  c.presentModeCount = 1, c.presentModes = (const WGPUPresentMode*)(uintptr_t)s_present;
  c.alphaModeCount = 1, c.alphaModes = (const WGPUCompositeAlphaMode*)(uintptr_t)s_alpha;
  memcpy(wasm_at(out), &c, sizeof c);
  return WGPUStatus_Success;
}

void w2c_env_wgpuSurfaceCapabilitiesFreeMembers(struct w2c_env* env, u64 caps) {
  (void)env;
  if (!n_instance) return; /* headless: the arrays are the host's, kept for the next call */
  WGPUSurfaceCapabilities c;
  memcpy(&c, wasm_at(caps), sizeof c);
  wasm_free((u64)(uintptr_t)c.formats), wasm_free((u64)(uintptr_t)c.presentModes), wasm_free((u64)(uintptr_t)c.alphaModes);
}

void w2c_env_wgpuSurfaceConfigure(struct w2c_env* env, u64 surface, u64 cfg_off) {
  (void)env, (void)surface;
  WGPUSurfaceConfiguration c;
  memcpy(&c, wasm_at(cfg_off), sizeof c);
  if (surface != FAKE_SURFACE) {
    c.nextInChain = NULL;
    if (c.viewFormatCount > 8) c.viewFormatCount = 8;
    if (c.viewFormatCount) memcpy(n_view_formats, rebase((u64)(uintptr_t)c.viewFormats), c.viewFormatCount * sizeof *n_view_formats);
    c.viewFormats = n_view_formats;
    n_config = c, n_configured = 1;
    if (n_surface) wgpuSurfaceConfigure(n_surface, &c);
    return;
  }
  if (s_texture) wgpuTextureRelease(s_texture);
  s_device = c.device, s_format = c.format, s_width = c.width, s_height = c.height;
  WGPUTextureDescriptor td = WGPU_TEXTURE_DESCRIPTOR_INIT;
  td.usage = c.usage | WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_CopySrc;
  td.size = (WGPUExtent3D){c.width, c.height, 1};
  td.format = c.format;
  s_texture = wgpuDeviceCreateTexture(c.device, &td);
}

void w2c_env_wgpuSurfaceGetCurrentTexture(struct w2c_env* env, u64 surface, u64 out) {
  (void)env;
  WGPUSurfaceTexture st = {0};
  if (surface != FAKE_SURFACE) {
    if (n_surface) wgpuSurfaceGetCurrentTexture(n_surface, &st);
    else st.status = WGPUSurfaceGetCurrentTextureStatus_Lost;
    st.nextInChain = NULL;
    n_acquired = st.texture != NULL;
    memcpy(wasm_at(out), &st, sizeof st);
    return;
  }
  st.texture = s_texture;
  st.status = s_texture ? WGPUSurfaceGetCurrentTextureStatus_SuccessOptimal : WGPUSurfaceGetCurrentTextureStatus_Error;
  if (s_texture) wgpuTextureAddRef(s_texture); /* the app releases what it gets each frame */
  memcpy(wasm_at(out), &st, sizeof st);
}

void w2c_env_wgpuSurfaceUnconfigure(struct w2c_env* env, u64 surface) {
  (void)env;
  if (surface != FAKE_SURFACE) {
    if (n_surface && n_configured) wgpuSurfaceUnconfigure(n_surface);
    n_configured = 0;
    return;
  }
  if (s_texture) wgpuTextureRelease(s_texture);
  s_texture = NULL;
}

void w2c_env_wgpuSurfaceRelease(struct w2c_env* env, u64 surface) {
  if (surface != FAKE_SURFACE) {
    if (n_surface) wgpuSurfaceRelease(n_surface);
    n_surface = NULL, n_instance = NULL, n_configured = 0;
    return;
  }
  w2c_env_wgpuSurfaceUnconfigure(env, surface);
}
