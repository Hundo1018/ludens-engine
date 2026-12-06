#!/usr/bin/env python3
"""Android APK of the wasm2c host (shell/android/, docs/native-shell.md): the same build/app.wasm, GameActivity, and
wgpu-native drawing to the activity's window through Vulkan.

    pixi run -e wasm android-apk                 # build/android/ludens-debug.apk (arm64-v8a, x86_64)
    pixi run -e wasm android-apk -- --run --expect build/w2c/report.json
                                                 # install on the device adb sees, wait for the scripted 240 frames,
                                                 # compare meshHash and game hash with node, save a screenshot

Everything it needs is fetched into build/ and checked against a pinned hash: the Android SDK command-line tools
(then platform 36, build-tools 36.0.0, platform-tools, NDK r30 through sdkmanager), Gradle, and wgpu-native's Android
libraries (same release as the desktop pin; their SHA-256 was taken from the first download, 2026-12-06, as the
release publishes none). Accepting the SDK licences is part of running it. Needs `pixi run -e wasm build-wasm` first.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import w2c_host  # noqa: E402

ROOT = w2c_host.ROOT
BUILD = ROOT / "build" / "android"
SDK = ROOT / "build" / "android-sdk"
PROJECT = ROOT / "shell" / "android"
CMDLINE_TOOLS = ("commandlinetools-linux-17093898_latest.zip", "sha1", "004febf4fc1c08a429c3a8bb9811ce5b48c69652")
GRADLE = ("gradle-9.9.3-bin.zip", "sha256", "4f2135b741f272acc88c168a52202a0a63fceee0cd61ee753da79694cd2b1e4b")
WGPU_ANDROID = {  # ABI -> (release asset, sha256)
    "arm64-v8a": ("wgpu-android-aarch64-release.zip", "721741f1b05a20c1738166bedf7a5efb2ba4b382da689526d3fc33de22bdd573"),
    "x86_64": ("wgpu-android-x86_64-release.zip", "ef16fc0644bf0e308a39ac4516742da8e22d8c201d3a542cc5baf533d272c491"),
}
SDK_PACKAGES = ["platforms;android-36", "build-tools;36.0.0", "platform-tools", "ndk;30.0.16248370"]
APP_ID = "dev.ludens.shell"


def sh(cmd: list[str], **kw) -> str:
    return w2c_host.sh(cmd, **kw)


def fetch(url: str, dest: Path, algo: str, digest: str) -> Path:
    if not dest.is_file():
        dest.parent.mkdir(parents=True, exist_ok=True)
        sh(["curl", "-sSfL", "-o", str(dest), url])
    h = hashlib.new(algo, dest.read_bytes()).hexdigest()
    if h != digest:
        dest.unlink()
        sys.exit(f"{dest.name}: {algo} {h}, expected {digest}")
    return dest


def ndk_version() -> str:
    return SDK_PACKAGES[-1].split(";")[1]


def fetch_sdk() -> Path:
    sdkmanager = SDK / "cmdline-tools/latest/bin/sdkmanager"
    if not sdkmanager.is_file():
        z = fetch(f"https://dl.google.com/android/repository/{CMDLINE_TOOLS[0]}", BUILD / "dl" / CMDLINE_TOOLS[0],
                  CMDLINE_TOOLS[1], CMDLINE_TOOLS[2])
        tmp = SDK / "cmdline-tools/tmp"
        shutil.rmtree(tmp, ignore_errors=True)
        tmp.mkdir(parents=True)
        sh(["unzip", "-q", str(z), "-d", str(tmp)])
        (tmp / "cmdline-tools").rename(SDK / "cmdline-tools/latest")
        tmp.rmdir()
    missing = [p for p in SDK_PACKAGES if not (SDK / p.replace(";", "/")).is_dir()]
    if missing:
        subprocess.run([str(sdkmanager), f"--sdk_root={SDK}", "--licenses"], input="y\n" * 20, text=True,
                       capture_output=True, check=False)
        sh([str(sdkmanager), f"--sdk_root={SDK}", "--install", *missing])
    return SDK


def fetch_gradle() -> Path:
    d = BUILD / "gradle"
    exe = next(d.glob("gradle-*/bin/gradle"), None)
    if exe:
        return exe
    z = fetch(f"https://services.gradle.org/distributions/{GRADLE[0]}", BUILD / "dl" / GRADLE[0], GRADLE[1], GRADLE[2])
    sh(["unzip", "-q", str(z), "-d", str(d)])
    return next(d.glob("gradle-*/bin/gradle"))


def fetch_wgpu() -> Path:
    libs = BUILD / "wgpu-libs"
    for abi, (asset, digest) in WGPU_ANDROID.items():
        so = libs / abi / "libwgpu_native.so"
        if so.is_file():
            continue
        z = fetch(f"https://github.com/gfx-rs/wgpu-native/releases/download/v{w2c_host.WGPU_NATIVE_VERSION}/{asset}",
                  BUILD / "dl" / asset, "sha256", digest)
        so.parent.mkdir(parents=True, exist_ok=True)
        sh(["unzip", "-q", "-o", "-j", str(z), "lib/libwgpu_native.so", "-d", str(so.parent)])
    return libs


def build_apk(wasm: Path, reuse: bool) -> dict:
    w2c = w2c_host.OUT / "gpu"
    if not (reuse and (w2c / "app.c").is_file() and (w2c / "wgpu_imports.c").is_file()):
        w2c_host.build(wasm, False, w2c_host.HOST_C, w2c, gpu=True)
    sdk, gradle, libs = fetch_sdk(), fetch_gradle(), fetch_wgpu()
    wabt = w2c_host.wabt_prefix()
    env = {**os.environ, "ANDROID_HOME": str(sdk), "ANDROID_SDK_ROOT": str(sdk)}
    props = {"ludens.ndkVersion": ndk_version(), "ludens.w2c": w2c, "ludens.wabt": wabt,
             "ludens.native": ROOT / "shell/native", "ludens.wgpuInclude": w2c_host.DEPS / "wgpu-mojo/ffi/include",
             "ludens.wgpuLibs": libs}
    t0 = time.perf_counter()
    sh([str(gradle), "-p", str(PROJECT), "--no-daemon", "--console=plain",
        *(f"-P{k}={v}" for k, v in props.items()), "assembleDebug"], env=env)
    secs = time.perf_counter() - t0
    apk = next((PROJECT / "app/build/outputs/apk/debug").glob("*.apk"))
    out = BUILD / "ludens-debug.apk"
    shutil.copy(apk, out)
    listing = sh(["unzip", "-l", str(out)])
    libs_in = {m[1]: int(m[0]) for m in re.findall(r"^\s*(\d+)\s+\S+\s+\S+\s+(lib/\S+\.so)$", listing, re.M)}
    # Every DT_NEEDED of libludens.so must be a bare name the device's loader can find (no build-machine path).
    readelf = SDK / f"ndk/{ndk_version()}/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-readelf"
    needed = {}
    for abi in WGPU_ANDROID:
        so = BUILD / "check" / abi / "libludens.so"
        so.parent.mkdir(parents=True, exist_ok=True)
        so.write_bytes(subprocess.run(["unzip", "-p", str(out), f"lib/{abi}/libludens.so"], capture_output=True,
                                      check=True).stdout)
        needed[abi] = re.findall(r"\(NEEDED\)\s+Shared library: \[([^\]]+)\]", sh([str(readelf), "-d", str(so)]))
        if any("/" in n for n in needed[abi]):
            sys.exit(f"lib/{abi}/libludens.so needs {needed[abi]}: a path the device cannot load")
        # GameActivity.onCreate calls this JNI entry; the linker drops it from the static glue unless kept (CMakeLists).
        if "Java_com_google_androidgamesdk_GameActivity_initializeNativeCode" not in sh([str(readelf), "--dyn-syms", str(so)]):
            sys.exit(f"lib/{abi}/libludens.so does not export GameActivity's initializeNativeCode")
    info = {"apk": str(out.relative_to(ROOT)), "apk_bytes": out.stat().st_size, "gradle_s": secs, "libs": libs_in,
            "needed": needed}
    print(f"{info['apk']}: {info['apk_bytes']:,} bytes, gradle {secs:.0f} s")
    for k, v in sorted(libs_in.items()):
        print(f"  {k} {v:,} bytes")
    print(f"  libludens.so needs {needed['arm64-v8a']}")
    return info


def run_on_device(expect: Path | None, timeout_s: int) -> dict:
    adb = str(SDK / "platform-tools/adb") if (SDK / "platform-tools/adb").is_file() else "adb"
    sh([adb, "install", "-r", str(BUILD / "ludens-debug.apk")])
    sh([adb, "logcat", "-c"])
    sh([adb, "shell", "am", "start", "-W", "-n", f"{APP_ID}/com.google.androidgamesdk.GameActivity"])
    t0, line = time.time(), ""
    while time.time() - t0 < timeout_s:
        log = sh([adb, "logcat", "-d", "-s", "ludens:*", "wgpu:*"])
        m = re.search(r"LUDENS_RESULT (\{.*\})", log)
        if m:
            line = m.group(1)
            break
        time.sleep(2)
    log = sh([adb, "logcat", "-d"])
    (BUILD / "logcat.txt").write_text(log)
    if not line:
        print("\n".join(ln for ln in log.splitlines() if "ludens" in ln or "wgpu" in ln or "FATAL" in ln or "DEBUG" in ln)[-4000:])
        sys.exit(f"no LUDENS_RESULT in logcat within {timeout_s} s (build/android/logcat.txt)")
    r = json.loads(line)
    r["seconds_to_result"] = time.time() - t0
    time.sleep(3)  # a few more frames on the real clock, then the picture
    png = subprocess.run([adb, "exec-out", "screencap", "-p"], capture_output=True, check=True).stdout
    (BUILD / "screen.png").write_bytes(png)
    r["screenshot_bytes"] = len(png)
    r["device"] = sh([adb, "shell", "getprop ro.product.model; getprop ro.build.version.sdk; getprop ro.product.cpu.abi"]).split()
    print(f"device {' '.join(r['device'])}: result after {r['seconds_to_result']:.0f} s; screenshot build/android/screen.png "
          f"({len(png):,} bytes)")
    r["equal"] = w2c_host.check_expect([r], expect, ("meshHash", "hash")) if expect else True
    return r


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--wasm", type=Path, default=ROOT / "build/app.wasm")
    ap.add_argument("--reuse", action="store_true", help="keep build/w2c/gpu's C if it exists")
    ap.add_argument("--no-build", action="store_true", help="use build/android/ludens-debug.apk as it is")
    ap.add_argument("--run", action="store_true", help="install and run on the adb device")
    ap.add_argument("--expect", type=Path, help="with --run: compare the hashes with this report.json's node run")
    ap.add_argument("--timeout", type=int, default=300)
    a = ap.parse_args()
    BUILD.mkdir(parents=True, exist_ok=True)
    rep = {}
    if not a.no_build:
        if not a.wasm.is_file():
            sys.exit(f"{a.wasm} missing: run `pixi run -e wasm build-wasm` first")
        rep["build"] = build_apk(a.wasm, a.reuse)
    ok = True
    if a.run:
        if a.no_build:
            fetch_sdk()
        rep["run"] = run_on_device(a.expect, a.timeout)
        ok = rep["run"]["equal"]
    (BUILD / "report.json").write_text(json.dumps(rep, indent=1))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
