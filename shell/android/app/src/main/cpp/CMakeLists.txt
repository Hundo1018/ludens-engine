# libludens.so: the wasm2c output of app.wasm, of the device probe and of the os probe, wasm2c's runtime, and the host
# (shell/native/w2c_android.c, which includes w2c_host.c, w2c_android_dev.c, w2c_android_os.c and w2c_os_probe.c; w2c_wgpu.c and the generated wgpu_imports.c). Paths come from scripts/android_apk.py through Gradle.
cmake_minimum_required(VERSION 3.22)
project(ludens C CXX)

find_package(game-activity REQUIRED CONFIG)

add_library(ludens SHARED
    ${LUDENS_W2C}/app.c
    ${LUDENS_W2C}/wgpu_imports.c
    ${LUDENS_W2C}/stubs_android.c
    ${LUDENS_W2C}/probe/probe.c
    ${LUDENS_W2C}/osp/osp.c
    ${LUDENS_WABT}/share/wabt/wasm2c/wasm-rt-impl.c
    ${LUDENS_WABT}/share/wabt/wasm2c/wasm-rt-mem-impl.c
    ${LUDENS_NATIVE}/w2c_android.c
    ${LUDENS_NATIVE}/w2c_wgpu.c)
target_include_directories(ludens PRIVATE ${LUDENS_W2C} ${LUDENS_W2C}/probe ${LUDENS_W2C}/osp ${LUDENS_WABT}/include ${LUDENS_WABT}/share/wabt/wasm2c ${LUDENS_NATIVE} ${LUDENS_WGPU_INCLUDE})
# The reference float policy (docs/native-shell.md): no contraction into FMA, so the same bits as node and x86-64.
target_compile_options(ludens PRIVATE -O3 -ffp-contract=off -w)
# APIs newer than minSdk 26 are weak symbols, called only under __builtin_available (AAudio usage, API 28).
# LUDENS_PROBE: app/device_probe.mojo is linked in as the module "probe" (w2c_android_dev.c, launch extra ludens_device_probe).
# WASM_RT_TRAP_HANDLER: wasm2c's runtime calls ludens_trap_handler on a trap, which takes the native stack for the crash
# report before jumping back (#147, w2c_host.c). LUDENS_BUILD_ID: the build id in telemetry and crash reports (the first 16
# hex digits of app.wasm's SHA-256, from scripts/android_apk.py; the web shell computes the same).
target_compile_definitions(ludens PRIVATE W2C_GPU LUDENS_PROBE __ANDROID_UNAVAILABLE_SYMBOLS_ARE_WEAK__
    WASM_RT_TRAP_HANDLER=ludens_trap_handler LUDENS_BUILD_ID="${LUDENS_BUILD_ID}")

add_library(wgpu_native SHARED IMPORTED)
# The release's libwgpu_native.so has no SONAME: without IMPORTED_NO_SONAME the linker records the build machine's
# absolute path as DT_NEEDED and the device's loader cannot find it.
set_target_properties(wgpu_native PROPERTIES IMPORTED_LOCATION ${LUDENS_WGPU_LIBS}/${ANDROID_ABI}/libwgpu_native.so
    IMPORTED_NO_SONAME TRUE)

# GameActivity.java calls this JNI function of the static glue; nothing in C references it, so keep it (as in the
# GameActivity samples).
set(CMAKE_SHARED_LINKER_FLAGS "${CMAKE_SHARED_LINKER_FLAGS} -u Java_com_google_androidgamesdk_GameActivity_initializeNativeCode")
# GameActivity's glue is C++: link with the C++ driver and the static libc++ (ANDROID_STL=c++_static from Gradle).
set_target_properties(ludens PROPERTIES LINKER_LANGUAGE CXX)
target_link_libraries(ludens game-activity::game-activity_static wgpu_native aaudio camera2ndk mediandk android log dl m)
