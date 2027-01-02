#!/usr/bin/env python3
"""Android APK of the wasm2c host (shell/android/, docs/native-shell.md): the same build/app.wasm, GameActivity, and
wgpu-native drawing to the activity's window through Vulkan.

    pixi run -e wasm android-apk                 # build/android/ludens-debug.apk (arm64-v8a, x86_64)
    pixi run -e wasm android-apk -- --run --expect build/w2c/report.json
                                                 # install on the device adb sees, wait for the scripted 300 frames,
                                                 # compare meshHash and game hash with node, then screenshot the HUD
                                                 # and pad, send touches and keys, go to the background and back,
                                                 # and read the input and sound counts from logcat
    pixi run -e wasm android-apk -- --aab        # also build/android/ludens-release.aab: R8, signed with the upload key
                                                 # (LUDENS_UPLOAD_KEYSTORE, or a throwaway test key), bundletool
                                                 # validate, download size per ABI, target SDK, 16 KB alignment;
                                                 # with --run its APKs are installed and run through the script too
    ... --pack DIR                               # a game's packed assets (`ludens pack`: <hash>.<kind> + index.txt) into
                                                 # the APK and the bundle as assets/pack/ (`ludens build --target android`)
    ... --run --expect-300 FILE                  # also compare the game hash after 300 scripted frames with FILE's
                                                 # hashAfterStats (`target_parity.py node`: node with 60 frames after the 240)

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
import check_audio_asset  # noqa: E402
import check_font_asset  # noqa: E402
import third_party  # noqa: E402
import w2c_host  # noqa: E402

ROOT = w2c_host.ROOT
BUILD = ROOT / "build" / "android"
MAVEN_DEPS = BUILD / "maven-deps.txt"  # gradle :app:ludensDeps, for THIRD_PARTY_NOTICES.txt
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
ANDROID_C = [ROOT / "shell/native/w2c_android.c", ROOT / "shell/native/w2c_android_dev.c",
             ROOT / "shell/native/w2c_android_os.c"]
NET_PORT = 8765  # scripts/echo_server.py on the machine running adb, reached from the device through `adb reverse`


def build_probe(out: Path) -> None:
    """app/device_probe.mojo (scripts/test_device.py builds it) through wasm2c as the module "probe": the APK runs it
    against the Android device imports when launched with the extra ludens_device_probe."""
    import test_device
    test_device.build()
    out.mkdir(parents=True, exist_ok=True)
    sh([str(w2c_host.wabt_prefix() / "bin/wasm2c"), "--enable-memory64", "--enable-tail-call", "-n", "probe",
        str(ROOT / "build/device_probe.wasm"), "-o", str(out / "probe.c")])
    w2c_host.fix_w2c_decls(out / "probe.c")
ACTIVITY = f"{APP_ID}/.MainActivity"
CRASH_WASM = w2c_host.CRASH_WASM
PACK: list[Path | None] = [None]  # --pack: the game's packed assets, copied to the APK's assets/pack/
PACK_NOTICES: list[Path | None] = [None]  # --pack-notices: their part of THIRD_PARTY_NOTICES.txt
EXPECT_300: list[Path | None] = [None]  # --expect-300: node's hash after 300 scripted frames (scripts/target_parity.py node)


def check_300(r: dict) -> bool:
    """The game hash after 300 scripted frames (LUDENS_RESULT hash300) against node's, when --expect-300 names it. The
    script runs before the assets load (w2c_android.c), so node's number is its run without the pack."""
    if EXPECT_300[0] is None:
        return True
    want = json.loads(EXPECT_300[0].read_text())["hashAfterStats"]
    same = str(r.get("hash300")) == str(want)
    print(f"| hash300 | {want} | {r.get('hash300')} | {'yes' if same else 'NO'} |")
    return same


PACK_LINE = r"pack: (\d+) meshes, (\d+) sounds, (\d+) assets, (\d+) skipped, (\d+) failed; mesh scene hash (\d+)"


def check_pack(find) -> bool:
    """#12: once the script is done the APK loads its assets/pack/ and logs the counts and `app_mesh_scene_hash`; they
    must equal node's run with the same pack (--expect-300's `packed` and `meshSceneHash`, scripts/target_parity.py).
    `find(pattern, secs)` returns the logcat match. No check when the expectation names no pack."""
    if EXPECT_300[0] is None:
        return True
    want = json.loads(EXPECT_300[0].read_text())
    if not want.get("meshSceneHash"):
        return True
    m = find(PACK_LINE, 30)
    got = None if m is None else {"meshes": int(m.group(1)), "sounds": int(m.group(2)), "assets": int(m.group(3)),
                                  "skipped": int(m.group(4)), "failed": int(m.group(5)), "meshSceneHash": m.group(6)}
    exp = {**{k: int(v) for k, v in want["packed"].items()}, "meshSceneHash": str(want["meshSceneHash"])}
    same = got == exp
    print(f"| pack | {exp} | {got} | {'yes' if same else 'NO'} |")
    return same


def stage_assets() -> Path:
    """The APK's assets/: the HUD font and the sounds as build_web.py puts them in the site, with their licences, and
    THIRD_PARTY_NOTICES.txt once build_apk has listed the Maven dependencies (scripts/third_party.py)."""
    out = BUILD / "assets"
    if out.exists():
        shutil.rmtree(out)
    out.mkdir(parents=True)
    shutil.copy(ROOT / "assets/fonts/NotoSansTC-Regular-24.lfont", out / "font.lfont")
    check_font_asset.write_built_license(out)
    check_audio_asset.copy_to_build(out)
    problems = check_font_asset.check_built(out) + check_audio_asset.check_built(out)
    if MAVEN_DEPS.is_file():
        third_party.write("android", out, MAVEN_DEPS)
        problems += third_party.check_built(out, android=True) + third_party.check_assets(out)
    if PACK[0] is not None:  # the game's own assets, byte for byte as `ludens pack` named them (content hash), with
        shutil.copytree(PACK[0], out / "pack")  # their licenses from the project's list (asset_pack.pack_licenses)
        if PACK_NOTICES[0] is not None and (out / third_party.NAME).is_file():
            with (out / third_party.NAME).open("a", encoding="utf-8") as f:
                f.write("\n" + PACK_NOTICES[0].read_text(encoding="utf-8"))
    if problems:
        sys.exit("; ".join(problems))
    return out


# Failures that are the network's or the emulator's, not the build's: retried with a wait instead of failing the run.
# CI, 2026-12-09 / 10: Maven Central answered 429 Too Many Requests to Gradle (run 48455695743), and the emulator's
# adb connection went `device offline` for a moment after the device probe (runs 48279998597, 48444293368).
ADB_TRANSIENT = ("device offline", "no devices/emulators found", "device still connecting", "error: closed",
                 "adb: device '", "protocol fault")
GRADLE_TRANSIENT = ("Received status code 429", "Too Many Requests", "Received status code 50", "Connection reset",
                    "Read timed out", "connect timed out", "Could not GET", "Could not HEAD", "Remote host terminated")
RETRY_WAITS = {"adb": (5, 15, 30), "gradle": (60, 180, 300)}
RETRIES: list[str] = []  # one line per retry, printed and written into report.json


def transient(out: str, markers: tuple[str, ...]) -> bool:
    return any(m in out for m in markers)


def sh(cmd: list[str], **kw) -> str:
    """w2c_host.sh, except that an adb call that failed because the device was offline, and a Gradle run that failed on
    a download, are retried (RETRY_WAITS). Before an adb retry: `adb reconnect offline`, then `adb wait-for-device`."""
    exe = Path(str(cmd[0])).name
    kind = "adb" if exe == "adb" else "gradle" if exe == "gradle" else None
    if kind is None:
        return w2c_host.sh(cmd, **kw)
    markers = ADB_TRANSIENT if kind == "adb" else GRADLE_TRANSIENT
    for wait in (*RETRY_WAITS[kind], None):
        p = subprocess.run(cmd, capture_output=True, text=True, errors="replace", check=False, **kw)
        out = p.stdout + p.stderr
        if p.returncode == 0:
            return p.stdout
        if wait is None or not transient(out, markers):
            sys.exit(f"{' '.join(map(str, cmd[:6]))} ... failed ({p.returncode}):\n{out[-3000:]}")
        line = next((ln.strip() for ln in out.splitlines() if transient(ln + "\n", markers)), out.strip()[-200:])
        RETRIES.append(f"{kind} {' '.join(map(str, cmd[1:4]))}: {line[:160]}; retry in {wait} s")
        print("retry:", RETRIES[-1], flush=True)
        time.sleep(wait)
        if kind == "adb":
            subprocess.run([cmd[0], "reconnect", "offline"], capture_output=True, check=False)
            subprocess.run([cmd[0], "wait-for-device"], capture_output=True, check=False, timeout=180)
    raise AssertionError("unreachable")


def dump_logcat(adb: str, *filters: str) -> str:
    """The whole log for the artifacts. `adb logcat -d` can exit 255 with most of the log printed when the buffer
    rotates under it (CI, os probe phase 2, with the ads SDK's services logging): keep what it printed."""
    r = subprocess.run([adb, "logcat", "-d", *filters], capture_output=True, text=True, errors="replace", check=False)
    if r.returncode:
        print(f"adb logcat -d {' '.join(filters)} exited {r.returncode} after {len(r.stdout):,} chars: {r.stderr.strip()[-200:]}", file=sys.stderr)
    return r.stdout


# An "isn't responding" or "has stopped" dialog of another app covers the game and takes its taps and keys (#425:
# PR #422's run 50565928612, "Pixel Launcher isn't responding" already up when the app started, 0 inputs reached it).
# hide_error_dialogs=1 only keeps new dialogs from opening (ActivityTaskManagerService.updateShouldShowDialogsLocked);
# one that a fresh emulator opened while booting stays. own_focus closes it by stopping the app it names, and waits
# until the game's window has the focus. FOCUS_FIX False (--no-focus-fix) leaves this out, for the --anr-probe count.
FOCUS_FIX = True
ERROR_DIALOG = re.compile(r"Window\{\w+ u\d+ (Application Not Responding|Application Error): ([\w.]+)\}")
FOCUS = re.compile(r"mCurrentFocus=(?:Window\{\w+ u\d+ ([^}]*)\}|null)")


def error_dialogs(adb: str) -> list[tuple[str, str]]:
    """The error dialogs on screen now: (kind, package) from the window list."""
    out = subprocess.run([adb, "shell", "dumpsys", "window", "windows"], capture_output=True, text=True,
                         errors="replace", check=False).stdout
    return sorted(set(ERROR_DIALOG.findall(out)))


def current_focus(adb: str) -> str:
    out = subprocess.run([adb, "shell", "dumpsys", "window"], capture_output=True, text=True, errors="replace",
                         check=False).stdout
    m = FOCUS.search(out)
    return (m.group(1) or "null") if m else "?"


# One window of `dumpsys input`, top first, with the affine map (display's natural orientation to window) under it.
INPUT_WINDOW = re.compile(r"^ +\d+: name=(.*?), id=\d+, displayId=0, inputConfig=([^,]*), alpha=([\d.]+), .*?touchableRegion=(.*?), ownerPid"
                          r".*\n +transform .*\n +(\S+) +(\S+) +(\S+)\n +(\S+) +(\S+) +(\S+)", re.M)
INPUT_VIEWPORT = re.compile(r"Viewport INTERNAL: displayId=0, .*?logicalFrame=\[0, 0, (\d+), (\d+)\]")
REGION_RECT = re.compile(r"\[(-?\d+),(-?\d+)\]\[(-?\d+),(-?\d+)\]")


def touch_target(dump: str, at: tuple[int, int] | None = None) -> str:
    """The window a tap at (x, y) of the fullscreen game reaches (None: the game's centre), from a `dumpsys input`: the
    topmost window that is visible, touchable, not a spy, and has the point in its touchable region (InputDispatcher's
    rule). "" where the dump has no window of the game: its transform is what maps the point to the dump's coordinates.
    "a turning display" until the display is landscape for the input side and the game's window fills it: a frozen home
    app holds the turn back, stopping it lets it through, and a tap in that moment is lost (15 of 673 rounds, #439).
    "the splash screen" while Android has its window: the app shows it as a view over the game for its last moments."""
    dump = dump.split("Input Dispatcher State at time of last ANR")[0]  # an old copy of the same lists follows
    if f"Splash Screen {APP_ID}" in dump:
        return "the splash screen"
    windows = INPUT_WINDOW.findall(dump)
    game = next((w for w in windows if w[0].endswith(f"{APP_ID}.MainActivity") and "Sink" not in w[0]), None)
    if not game:
        return ""
    a, b, tx, c, d, ty = map(float, game[4:])
    rects, view = REGION_RECT.findall(game[3]), INPUT_VIEWPORT.search(dump)
    if not rects or not view:
        return ""
    l, t, r, b_ = map(int, rects[0])
    size = (abs(a * (r - l) + b * (b_ - t)), abs(c * (r - l) + d * (b_ - t)))
    vw, vh = int(view[1]), int(view[2])
    if vw < vh or size != (vw, vh):
        return "a turning display"
    if at:
        det, x, y = a * d - b * c, at[0] - tx, at[1] - ty
        px, py = (d * x - b * y) / det, (a * y - c * x) / det
    else:
        px, py = (l + r) / 2, (t + b_) / 2
    for name, config, _alpha, region, *_ in windows:
        if re.search(r"NOT_VISIBLE|NOT_TOUCHABLE|SPY", config):
            continue
        if any(int(l) <= px < int(r) and int(t) <= py < int(b_) for l, t, r, b_ in REGION_RECT.findall(region)):
            return name
    return "nothing"


def input_target(adb: str, at: tuple[int, int] | None = None) -> str:
    return touch_target(subprocess.run([adb, "shell", "dumpsys", "input"], capture_output=True, text=True, errors="replace",
                                       check=False).stdout, at)


def reveal_leashes(adb: str) -> set[str]:
    """The windows SurfaceFlinger holds under a splash-exit animation layer. Android moves the game's own window there
    unless the app handles the splash exit (MainActivity); with that layer lost the game is black and untouchable (#439)."""
    dump = subprocess.run([adb, "shell", "dumpsys", "SurfaceFlinger", "--frontend"], capture_output=True, text=True,
                          errors="replace", check=False).stdout
    return set(re.findall(r"Surface\(name=([^()]*)\)/@\w+ - animation-leash of starting_reveal", dump))


def keep_dumps(adb: str, stem: str) -> None:
    """The screen and what Android's input, window and drawing services hold now, as build/android/<stem>_*: what a
    touch that did not reach the game is looked into with (#439)."""
    png = subprocess.run([adb, "exec-out", "screencap", "-p"], capture_output=True, check=False).stdout
    (BUILD / f"{stem}.png").write_bytes(png)
    for name, args in (("input", ["input"]), ("window", ["window"]), ("sf", ["SurfaceFlinger"]),
                       ("front", ["SurfaceFlinger", "--frontend"])):
        dump = subprocess.run([adb, "shell", "dumpsys", *args], capture_output=True, text=True, errors="replace",
                              check=False).stdout
        (BUILD / f"{stem}_{name}.txt").write_text(dump)


def own_focus(adb: str, why: str, notes: list[str], secs: int = 20, at: tuple[int, int] | None = None) -> bool:
    """Before a tap or key: no other app's error dialog on screen, the game's window focused, and a touch at `at` (None:
    the game's centre) reaching the game by the input dispatcher's own window list, which can lag or differ from the
    window manager's focus (#439). An error dialog of this app is the app's own failure: noted, left on screen. Each
    dialog closed and each wait that ran out is a line in notes; the second also leaves build/android/no_focus_<why>_*."""
    if not FOCUS_FIX:
        return True
    t0, waits = time.time(), []
    while True:
        dialogs = error_dialogs(adb)
        for kind, pkg in dialogs:
            if pkg == APP_ID:
                notes.append(f"{why}: this app's own '{kind}' dialog")
                return False
            # stopping the process closes its dialogs (AppErrors); the home app restarts by itself when needed
            subprocess.run([adb, "shell", "am", "force-stop", pkg], capture_output=True, check=False)
            notes.append(f"{why}: '{kind}: {pkg}' covered the app; stopped {pkg}")
            print(f"  focus: {notes[-1]}", flush=True)
        focus, target = current_focus(adb), input_target(adb, at)
        if not dialogs and APP_ID in focus and target.endswith(f"{APP_ID}.MainActivity"):
            if waits:
                notes.append(f"{why}: waited for {', '.join(waits)}")
            return True
        cause = "a dialog" if dialogs else target or "no game window" if APP_ID in focus else f"focus on {focus}"
        if cause not in waits:
            waits.append(cause)
        if time.time() - t0 > secs:
            notes.append(f"{why}: after {secs} s the focus is {focus!r} and a touch reaches {target or 'no game window'!r}")
            print(f"  focus: {notes[-1]}", flush=True)
            keep_dumps(adb, f"no_focus_{re.sub(r'[^A-Za-z0-9]+', '_', why).strip('_')}")
            return False
        time.sleep(0 if dialogs else 1)


def home_package(adb: str) -> str:
    out = sh([adb, "shell", "cmd", "package", "resolve-activity", "--brief", "-a", "android.intent.action.MAIN",
              "-c", "android.intent.category.HOME"])
    return out.strip().splitlines()[-1].split("/")[0]


def make_anr(adb: str, secs: int = 40) -> str | None:
    """The #425 failure on demand: the home app frozen (SIGSTOP), focused, given a key: after the 5 s input timeout
    Android opens "<home> isn't responding" over the screen, as a booting emulator's load did on its own. Dialogs are
    allowed while it opens; the caller sets hide_error_dialogs=1 after, as the checks do, which leaves it up.
    Returns the frozen package (the caller resumes or stops it), None when no dialog opened within secs."""
    sh([adb, "shell", "settings", "put", "global", "hide_error_dialogs", "0"])
    pkg = home_package(adb)
    sh([adb, "shell", "input", "keyevent", "KEYCODE_HOME"])
    time.sleep(2)
    pid = sh([adb, "shell", "pidof", pkg]).split()
    if not pid:
        return None
    sh([adb, "shell", "su", "0", "kill", "-STOP", pid[0]])
    # `input keyevent` waits until the frozen window takes the key, which it never does: not waited for here
    key = subprocess.Popen([adb, "shell", "input", "keyevent", "KEYCODE_A"], stdout=subprocess.DEVNULL,
                           stderr=subprocess.DEVNULL)
    t0, made = time.time(), None
    while time.time() - t0 < secs and not made:
        time.sleep(2)
        made = pkg if any(p == pkg for _, p in error_dialogs(adb)) else None
    key.kill()
    if not made:
        subprocess.run([adb, "shell", "su", "0", "kill", "-CONT", pid[0]], capture_output=True, check=False)
    return made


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


GAMES_APP_ID = [""]  # --games-app-id, for every Gradle run of this process
PERMISSIONS = [""]  # --permissions, likewise
SKIP_TELEMETRY = [False]  # --skip-telemetry: run_on_device leaves check_telemetry out


def gradle(tasks: list[str], props: dict | None = None, env: dict | None = None) -> str:
    """Gradle on shell/android with the paths CMake and the build script need (the C that build_apk wrote)."""
    sdk, exe, libs = fetch_sdk(), fetch_gradle(), fetch_wgpu()
    base = {"ludens.ndkVersion": ndk_version(), "ludens.w2c": w2c_host.OUT / "gpu", "ludens.wabt": w2c_host.wabt_prefix(),
            "ludens.native": ROOT / "shell/native", "ludens.wgpuInclude": w2c_host.DEPS / "wgpu-mojo/ffi/include",
            "ludens.wgpuLibs": libs, "ludens.assets": stage_assets(), "ludens.buildId": build_id(), "ludens.gamesAppId": GAMES_APP_ID[0], "ludens.permissions": PERMISSIONS[0],
            **(props or {})}
    return sh([str(exe), "-p", str(PROJECT), "--no-daemon", "--console=plain", *(f"-P{k}={v}" for k, v in base.items()),
               *tasks], env={**os.environ, "ANDROID_HOME": str(sdk), "ANDROID_SDK_ROOT": str(sdk), **(env or {})})


BUILT_WASM = [ROOT / "build/app.wasm"]  # the module build_apk compiled in (build_id reads it)


def build_id() -> str:
    """The build id telemetry and crash reports carry (#147): the first 16 hex digits of the module's SHA-256, as
    shell/web/app.ts computes it from the module it loads, so a report from either shell names the same build."""
    wasm = BUILT_WASM[0]
    return hashlib.sha256(wasm.read_bytes()).hexdigest()[:16] if wasm.is_file() else "unknown"


def bundletool(*args: str) -> str:
    """bundletool (Google's Maven, resolved by Gradle: the `bundletool` task of app/build.gradle.kts)."""
    out = gradle(["-q", ":app:bundletool"], {"ludens.bundletoolArgs": " ".join(args)})
    return out


def build_apk(wasm: Path, reuse: bool) -> dict:
    BUILT_WASM[0] = wasm
    w2c = w2c_host.OUT / "gpu"
    if not (reuse and (w2c / "app.c").is_file() and (w2c / "wgpu_imports.c").is_file()):
        w2c_host.build(wasm, False, w2c_host.HOST_C, w2c, gpu=True)
    # The Android entry point defines the os_dev_* imports itself: stubs only for what none of the sources has.
    w2c_host.write_stubs(w2c / "app.h", [w2c_host.HOST_C, w2c_host.WGPU_C, w2c / "wgpu_imports.c", *ANDROID_C],
                         w2c / "stubs_android.c")
    build_probe(w2c / "probe")
    w2c_host.os_probe_c(w2c / "osp")
    # The Maven libraries the APK ships, for THIRD_PARTY_NOTICES.txt (stage_assets writes it once this file exists).
    MAVEN_DEPS.unlink(missing_ok=True)
    gradle(["-q", ":app:ludensDeps", f"-Pludens.depsOut={BUILD / 'maven-deps.tmp'}"])
    (BUILD / "maven-deps.tmp").rename(MAVEN_DEPS)
    t0 = time.perf_counter()
    gradle(["assembleDebug"])
    secs = time.perf_counter() - t0
    apk = next((PROJECT / "app/build/outputs/apk/debug").glob("*.apk"))
    out = BUILD / "ludens-debug.apk"
    shutil.copy(apk, out)
    listing = sh(["unzip", "-l", str(out)])
    if "assets/" + third_party.NAME not in listing:
        sys.exit(f"{out.name} has no assets/{third_party.NAME}")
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


def stats_lines(log: str) -> list[dict]:
    return [json.loads(m) for m in re.findall(r"LUDENS_STATS (\{.*\})", log)]


def run_on_device(expect: Path | None, timeout_s: int) -> dict:
    adb = str(SDK / "platform-tools/adb") if (SDK / "platform-tools/adb").is_file() else "adb"

    def logcat() -> str:
        return dump_logcat(adb, "-s", "ludens:*", "wgpu:*", "AndroidRuntime:E")

    def wait_for(pattern: str, after: int, secs: int) -> re.Match | None:
        t = time.time()
        while time.time() - t < secs:
            m = re.compile(pattern).search(logcat(), after)
            if m:
                return m
            time.sleep(1)
        return None

    def shot(name: str) -> int:
        png = subprocess.run([adb, "exec-out", "screencap", "-p"], capture_output=True, check=True).stdout
        (BUILD / name).write_bytes(png)
        return len(png)

    sh([adb, "install", "-r", str(BUILD / "ludens-debug.apk")])
    sh([adb, "logcat", "-c"])
    # The network check: an echo server here, the device's localhost port forwarded to it.
    echo = subprocess.Popen([sys.executable, str(ROOT / "scripts/echo_server.py"), str(NET_PORT)])
    sh([adb, "reverse", f"tcp:{NET_PORT}", f"tcp:{NET_PORT}"])
    # Android shows "Viewing full screen" over an immersive app the first time; a player taps it away once. Here it
    # would take the focus (and the touches) from the game, so it is marked as seen.
    sh([adb, "shell", "settings", "put", "secure", "immersive_mode_confirmations", "confirmed"])
    # A system app's "isn't responding" dialog on a loaded emulator covers the game and takes its taps (main c6429f8,
    # 2026-12-15: "Pixel Launcher isn't responding", the jump tap sent no key): no ANR or crash dialogs.
    sh([adb, "shell", "settings", "put", "global", "hide_error_dialogs", "1"])
    sh([adb, "shell", "am", "start", "-W", "-n", ACTIVITY, "--ez", "ludens_script", "true",
        "--es", "ludens_ws", f"ws://127.0.0.1:{NET_PORT}"])
    t0 = time.time()
    m = wait_for(r"LUDENS_RESULT (\{.*\})", 0, timeout_s)
    if not m:
        log = dump_logcat(adb)
        (BUILD / "logcat.txt").write_text(log)
        print("\n".join(ln for ln in log.splitlines() if "ludens" in ln or "wgpu" in ln or "FATAL" in ln or "DEBUG" in ln)[-4000:])
        sys.exit(f"no LUDENS_RESULT in logcat within {timeout_s} s (build/android/logcat.txt)")
    r = json.loads(m.group(1))
    r["seconds_to_result"] = time.time() - t0
    r["equal"] = (w2c_host.check_expect([r], expect, ("meshHash", "hash")) if expect else True) and check_300(r)
    r["equal"] = check_pack(lambda pat, secs: wait_for(pat, 0, secs)) and r["equal"]
    # After the script, one packet through the game's Transport to the echo server and back (w2c_android_os.c).
    m = wait_for(r"LUDENS_NET (\{.*\})", 0, 60)
    r["net"] = json.loads(m.group(1)) if m else None
    echo.terminate()
    print("network:", r["net"])

    # The assets load after the script; a few seconds of play, then the picture: HUD text and the on-screen pad.
    time.sleep(4)
    r["screenshot_bytes"] = shot("screen.png")

    # Input, as a player gives it: the jump button, a drag of the move stick, a drag on the open screen (camera),
    # then a keyboard key. Positions from the window size and density, as PadView places the controls.
    w, h = map(int, re.search(r"(\d+)x(\d+)", sh([adb, "shell", "wm", "size"]).splitlines()[-1]).groups())
    if w < h:
        w, h = h, w  # the activity is landscape
    dp = int(re.findall(r"(\d+)", sh([adb, "shell", "wm", "density"]))[-1]) / 160
    # a system dialog that opened before hide_error_dialogs took effect (the ANR above came 1 s after the app started)
    r["focusNotes"] = []
    own_focus(adb, "pad input", r["focusNotes"])
    mark = len(logcat())
    jump = (w - (32 + 42) * dp, h - (40 + 42) * dp)
    stick = (36 * dp + 56 * dp, h - 36 * dp - 56 * dp)
    sh([adb, "shell", "input", "tap", str(int(jump[0])), str(int(jump[1]))])
    sh([adb, "shell", "input", "swipe", str(int(stick[0])), str(int(stick[1])), str(int(stick[0] + 60 * dp)),
        str(int(stick[1])), "600"])
    sh([adb, "shell", "input", "swipe", str(w // 2), str(h // 3), str(w // 2 + 200), str(h // 3), "400"])
    sh([adb, "shell", "input", "keyevent", "KEYCODE_D"])
    time.sleep(6)  # two LUDENS_STATS at 60 fps; fewer on a slow emulator, so wait for one
    wait_for(r"LUDENS_STATS", mark, 30)
    log = logcat()
    r["padKeys"] = re.findall(r"pad key (\d+ (?:down|up))", log[mark:])
    # The jump raised a vibration (GameMode.haptics): what the system's vibrator service recorded for this app.
    vib = sh([adb, "shell", "dumpsys", "vibrator_manager"])
    (BUILD / "vibrator.txt").write_text(vib)
    r["vibratorRecords"] = sum(1 for ln in vib.splitlines() if APP_ID in ln)
    before = stats_lines(log)

    # Background and back: the window goes away and comes back, the app has to draw again.
    mark = len(log)
    sh([adb, "shell", "input", "keyevent", "KEYCODE_HOME"])
    time.sleep(3)
    sh([adb, "shell", "monkey", "-p", APP_ID, "-c", "android.intent.category.LAUNCHER", "1"])
    after_resume = wait_for(r"LUDENS_STATS", len(logcat()), 60)
    time.sleep(2)
    r["screenshot_resumed_bytes"] = shot("screen_resumed.png")
    log = dump_logcat(adb)
    (BUILD / "logcat.txt").write_text(log)
    tail = logcat()
    r["lifecycle"] = re.findall(r"(paused at frame \d+|resumed|new window \d+x\d+)", tail[mark:])
    r["stats"] = stats_lines(tail)[-1] if stats_lines(tail) else {}
    r["statsBeforeBackground"] = before[-1] if before else {}
    r["crashed"] = "FATAL EXCEPTION" in log or "Fatal signal" in log
    r["suspend"] = check_suspend(adb, tail[mark:], logcat)
    r["device"] = sh([adb, "shell", "getprop ro.product.model; getprop ro.build.version.sdk; getprop ro.product.cpu.abi"]).split()
    print(f"device {' '.join(r['device'])}: result after {r['seconds_to_result']:.0f} s")
    print(f"  pad keys {r['padKeys']}")
    print(f"  lifecycle {r['lifecycle']}")
    print(f"  stats before background {r['statsBeforeBackground']}")
    print(f"  stats after {r['stats']}")
    print(f"  vibrator service lines naming the app: {r['vibratorRecords']} (build/android/vibrator.txt)")
    problems = []
    if r["crashed"]:
        problems.append("the app crashed (build/android/logcat.txt)")
    if not any(k.startswith(str(400 + 20 * 3)) for k in r["padKeys"]):
        problems.append("the jump button's tap sent no key")
    if not after_resume or "resumed" not in r["lifecycle"]:
        problems.append("no frames after coming back from the background")
    if r["stats"].get("inputs", 0) == 0:
        problems.append("no input reached the app")
    if not (r["net"] and r["net"]["equal"]):
        problems.append(f"the WebSocket echo did not come back equal: {r['net']}")
    problems.extend(r["suspend"]["problems"])
    r["licenses"] = check_licenses(adb, logcat, w, h, dp)
    problems.extend(r["licenses"]["problems"])
    if SKIP_TELEMETRY[0]:
        print("telemetry: skipped (--skip-telemetry: its crash needs the in-game console, which a release module leaves out; "
              "run --telemetry-only with a debug module)")
    else:
        r["telemetry"] = check_telemetry(adb, logcat, w, dp)
        problems.extend(r["telemetry"]["problems"])
    r["deviceProbe"] = run_device_probe(adb, problems)
    r["osProbe"] = run_os_probe(adb, problems)
    for p_ in problems:
        print("FAIL:", p_)
    r["equal"] = r["equal"] and not problems
    return r


def run_telemetry_only() -> dict:
    """--telemetry-only: install the APK just built and run check_telemetry alone. Its crash is the console's `crash`
    line, so the APK must carry a debug module (`ludens build --config release`, the default, leaves the console out
    and the line does nothing); CI builds this APK from the w2c job's debug build/app.wasm."""
    adb = str(SDK / "platform-tools/adb") if (SDK / "platform-tools/adb").is_file() else "adb"

    def logcat() -> str:
        return dump_logcat(adb, "-s", "ludens:*", "wgpu:*", "AndroidRuntime:E")

    # a run before this one may have left the release bundle's APK, signed with the upload key: another signature
    subprocess.run([adb, "uninstall", APP_ID], capture_output=True, check=False)
    sh([adb, "install", "-r", str(BUILD / "ludens-debug.apk")])
    sh([adb, "logcat", "-c"])
    sh([adb, "shell", "settings", "put", "secure", "immersive_mode_confirmations", "confirmed"])
    # A system app's "isn't responding" dialog on a loaded emulator covers the game and takes its taps (main c6429f8,
    # 2026-12-15: "Pixel Launcher isn't responding", the jump tap sent no key): no ANR or crash dialogs.
    sh([adb, "shell", "settings", "put", "global", "hide_error_dialogs", "1"])
    w, h = map(int, re.search(r"(\d+)x(\d+)", sh([adb, "shell", "wm", "size"]).splitlines()[-1]).groups())
    w = max(w, h)  # the activity is landscape
    dp = int(re.findall(r"(\d+)", sh([adb, "shell", "wm", "density"]))[-1]) / 160
    r = check_telemetry(adb, logcat, w, dp)
    r["module"] = str(BUILT_WASM[0])
    r["buildId"] = build_id()
    for p_ in r["problems"]:
        print("FAIL:", p_)
    r["equal"] = not r["problems"]
    return r


def check_suspend(adb: str, tail: str, logcat) -> dict:
    """The background step above went through onPause and onResume (#199): app_suspend wrote the autosave
    (`LUDENS_SUSPEND` wrote 1, no file error, the files in the app's private directory), app_resume heard the time away
    (`LUDENS_RESUME`). Then the process is killed, as Android does to an app in the background, and a new launch with
    the extra ludens_restore loads the autosave: its hash has to be the one logged at the suspend."""
    out: dict = {"problems": []}
    bad = out["problems"]
    sus = [json.loads(x) for x in re.findall(r"LUDENS_SUSPEND (\{.*\})", tail)]
    res = [json.loads(x) for x in re.findall(r"LUDENS_RESUME (\{.*\})", tail)]
    out["suspend"], out["resume"] = sus, res
    if len(sus) != 1 or sus[0]["wrote"] != 1 or sus[0]["fileErrors"] != 0:
        bad.append(f"going to the background did not write exactly one autosave: {sus}")
    if len(res) != 1 or res[0]["hiddenMs"] < 2000:
        bad.append(f"coming back did not call app_resume once with the time away (3 s): {res}")
    files = sh([adb, "shell", "run-as", APP_ID, "ls", "-l", "files/ludens/saves/run"])
    out["files"] = [ln for ln in files.splitlines() if "auto" in ln]
    if not any(re.search(r"\sauto\.\d$", ln) for ln in out["files"]) or not any("auto.m" in ln for ln in out["files"]):
        bad.append(f"no autosave and metadata files under files/ludens/saves/run: {files!r}")
    print(f"  suspend {sus}, resume {res}")
    print(f"  autosave files {out['files']}")
    if not sus:
        return out
    sh([adb, "shell", "am", "force-stop", APP_ID])
    mark = len(logcat())
    sh([adb, "shell", "am", "start", "-W", "-n", ACTIVITY, "--ez", "ludens_restore", "true"])
    t0, m = time.time(), None
    while time.time() - t0 < 120 and not m:
        m = re.compile(r"LUDENS_RESTORE (\{.*\})").search(logcat(), mark)
        time.sleep(1)
    out["restore"] = json.loads(m.group(1)) if m else None
    print(f"  restore after a killed process {out['restore']} (hash at the suspend {sus[-1]['hash']})")
    if not m or out["restore"]["state"] != 2 or out["restore"]["hash"] != sus[-1]["hash"]:
        bad.append(f"a new process did not load the autosave to the hash of the suspend: {out['restore']} vs {sus[-1]}")
    return out


def check_licenses(adb: str, logcat, w: int, h: int, dp: float) -> dict:
    """The licenses screen (#370) in the process check_suspend restored: the notices of the APK loaded (`LUDENS_NOTICES`),
    the L key opens the screen, Page Down scrolls it, Back closes it, the pad's (c) button opens it again and a second
    press closes it. Each step waits for the `LUDENS_LICENSES` line the shell logs when the screen opens or closes, and
    every 30 frames while it is open."""
    out: dict = {"problems": []}
    bad = out["problems"]

    def info(after: int, want_open: bool, secs: int = 30) -> dict | None:
        t0 = time.time()
        while time.time() - t0 < secs:
            for m in re.finditer(r"LUDENS_LICENSES (\{.*\})", logcat()[after:]):
                d = json.loads(m.group(1))
                if d["open"] == want_open:
                    return d
            time.sleep(1)
        return None

    m = re.search(r"LUDENS_NOTICES (\{.*\})", logcat())
    out["notices"] = json.loads(m.group(1)) if m else None
    if not out["notices"] or out["notices"]["sections"] < 20 or out["notices"]["bytes"] < 100_000:
        bad.append(f"the APK's notices were not loaded for the licenses screen: {out['notices']}")
    steps = []
    out["focusNotes"] = []
    own_focus(adb, "L", out["focusNotes"])
    mark = len(logcat())
    sh([adb, "shell", "input", "keyevent", "KEYCODE_L"])
    opened = info(mark, True)
    steps.append(("L", opened))
    if opened:
        time.sleep(1)
        png = subprocess.run([adb, "exec-out", "screencap", "-p"], capture_output=True, check=True).stdout
        (BUILD / "licenses.png").write_bytes(png)
        out["screenshot_bytes"] = len(png)
        for _ in range(3):
            sh([adb, "shell", "input", "keyevent", "KEYCODE_PAGE_DOWN"])
        time.sleep(2)
        mark2 = len(logcat())
        scrolled = info(mark2, True)
        steps.append(("Page Down x3", scrolled))
        if not scrolled or scrolled["pos"] <= 0:
            bad.append(f"Page Down did not scroll the licenses: {scrolled}")
        mark3 = len(logcat())
        sh([adb, "shell", "input", "keyevent", "KEYCODE_BACK"])
        closed = info(mark3, False)
        steps.append(("Back", closed))
        if not closed:
            bad.append("Back did not close the licenses screen")
        # the pad's (c) button: 44 dp, 124 dp from the right edge and 12 dp from the top (MainActivity's pad layout)
        bx, by = int(w - (124 + 22) * dp), int((12 + 22) * dp)
        own_focus(adb, "(c)", out["focusNotes"])
        mark4 = len(logcat())
        sh([adb, "shell", "input", "tap", str(bx), str(by)])
        again = info(mark4, True)
        steps.append(("(c) tap", again))
        mark5 = len(logcat())
        sh([adb, "shell", "input", "tap", str(bx), str(by)])
        shut = info(mark5, False)
        steps.append(("(c) tap again", shut))
        if not again or not shut:
            bad.append(f"the pad's (c) button did not open and close the licenses: {again} {shut}")
    else:
        bad.append("the L key did not open the licenses screen")
    out["steps"] = steps
    for name, d in steps:
        print(f"  licenses {name}: {d}")
    if opened and (opened["sections"] < 20 or opened["glyphs"] <= 0 or opened["glyphs"] >= 8192):
        bad.append(f"the licenses screen drew no text or more than the HUD's 8192 glyphs: {opened}")
    return out


TEL_PORT = 8147  # the collector check_telemetry serves here and reaches from the device through `adb reverse`


def collector_server(out: Path):
    """An HTTP collector on 127.0.0.1:TEL_PORT: each POST /collect body kept as out/NNN.bin (scripts/telemetry_web.py
    does the same for the web shell). Returns the server; shutdown() stops it."""
    import threading
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

    shutil.rmtree(out, ignore_errors=True)
    out.mkdir(parents=True)
    lock = threading.Lock()

    class H(BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def do_POST(self):
            if self.path != "/collect":
                return self.send_error(404)
            data = self.rfile.read(int(self.headers["Content-Length"]))
            with lock:
                (out / f"{len(list(out.glob('*.bin'))):03d}.bin").write_bytes(data)
            self.send_response(204)
            self.end_headers()

    srv = ThreadingHTTPServer(("127.0.0.1", TEL_PORT), H)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv


def unstripped_lib(abi: str) -> Path | None:
    """libludens.so for `abi` as CMake linked it, with its symbol table (the APK's copy is stripped): what
    scripts/native_stack.py names the frames of an Android crash report from."""
    libs = sorted((PROJECT / "app/build/intermediates/cxx").glob(f"**/obj/{abi}/libludens.so"), key=lambda q: q.stat().st_mtime)
    return libs[-1] if libs else None


def check_telemetry(adb: str, logcat, w: int, dp: float) -> dict:
    """#147 on the device, three launches against a collector on this machine (collector_server, `adb reverse`):
      1. no consent record: the consent screen opens by itself; a tap on its Send button (the rect the module reports;
         the pad turns a short tap on no control into a click there) opts in; R restarts (a level end and start), and
         300 frames after opting in the console's `crash` loads wasm address 2^64 - 2^36: a SIGSEGV in app_frame, the report
         written with the native stack, the activity closed;
      2. the next launch sends exactly the bytes of the report file and empties it; the batches and the report carry one
         install id and the build id of build/app.wasm; the report's native frames are named from the unstripped
         libludens.so (scripts/native_stack.py) and include the module's own functions;
      3. the pad's (i) button opens the screen on "Don't send", Enter withdraws; nothing more reaches the collector."""
    import native_stack
    import telemetry_read
    out: dict = {"problems": [], "focusNotes": []}
    bad = out["problems"]
    notes = out["focusNotes"]
    coll = BUILD / "telemetry"
    srv = collector_server(coll)
    url = f"http://127.0.0.1:{TEL_PORT}/collect"
    try:
        sh([adb, "reverse", f"tcp:{TEL_PORT}", f"tcp:{TEL_PORT}"])
        sh([adb, "shell", "am", "force-stop", APP_ID])
        sh([adb, "shell", "run-as", APP_ID, "rm", "-rf", "files/ludens/saves/telemetry", "files/ludens/saves/crash"])

        def tel(after: int, pred, secs: int = 90) -> dict | None:
            t0 = time.time()
            while time.time() - t0 < secs:
                for m in re.finditer(r"LUDENS_TEL (\{.*\})", logcat()[after:]):
                    d = json.loads(m.group(1))
                    if pred(d):
                        return d
                time.sleep(1)
            return None

        def received() -> list[dict]:
            return [{"file": f, **telemetry_read.decode(f.read_bytes())} for f in sorted(coll.glob("*.bin"))]

        # 1. first launch: the question, a tap on Send, play, the crash
        mark = len(logcat())
        sh([adb, "shell", "am", "start", "-W", "-n", ACTIVITY, "--es", "ludens_collector", url, "--es", "ludens_console", "crash",
            "--ei", "ludens_console_frame", "-300"])
        asked = tel(mark, lambda d: d["consentOpen"] and d["consentSend"][2] > 0)
        out["asked"] = asked
        if not asked:
            bad.append("the consent screen did not open on the first launch with a collector")
            return out
        x, y, bw, bh = asked["consentSend"]
        time.sleep(1)
        png = subprocess.run([adb, "exec-out", "screencap", "-p"], capture_output=True, check=True).stdout
        (BUILD / "consent.png").write_bytes(png)
        if not own_focus(adb, "Send", notes):
            bad.append(f"the app did not get the focus for the Send tap: {notes}")
        sh([adb, "shell", "input", "tap", str(x + bw // 2), str(y + bh // 2)])
        on = tel(mark, lambda d: d["state"] == 1, 30)
        out["optedIn"] = on
        if not on or on["consentOpen"]:
            bad.append(f"a tap on Send did not opt in and close the screen: {on}")
            return out
        own_focus(adb, "R", notes)
        sh([adb, "shell", "input", "keyevent", "KEYCODE_R"])
        t0, crash = time.time(), None
        while time.time() - t0 < 120 and not crash:
            crash = re.search(r"LUDENS_CRASH (\{.*\})", logcat()[mark:])
            time.sleep(1)
        fault = re.search(r"LUDENS_FAULT (\{.*\})", logcat()[mark:])
        out["crash"] = json.loads(crash.group(1)) if crash else None
        out["fault"] = json.loads(fault.group(1)) if fault else None
        print(f"  telemetry: asked {asked['consentOpened']}x, opted in (install id {on['installId']}), crash {out['crash']}, "
              f"fault {out['fault']}")
        if not crash or out["crash"]["written"] != 1 or not fault or out["fault"]["inFrame"] != 1:
            bad.append(f"the console's crash did not write a report from a fault in app_frame: {out['crash']} {out['fault']}")
            return out
        time.sleep(2)
        on_disk = subprocess.run([adb, "exec-out", "run-as", APP_ID, "cat", "files/ludens/saves/crash/pending"],
                                 capture_output=True, check=False).stdout
        before = received()
        out["batchesBeforeCrash"] = sum(m["type"] == "batch" for m in before)

        # 2. next launch: the report goes out. A new process, as after a real crash (the trapped module is not used again)
        sh([adb, "shell", "am", "force-stop", APP_ID])
        mark = len(logcat())
        sh([adb, "shell", "am", "start", "-W", "-n", ACTIVITY, "--es", "ludens_collector", url])
        sent = tel(mark, lambda d: d["upload"] == 3, 60)
        time.sleep(3)
        after = received()
        reports = [m for m in after if m["type"] == "crash"]
        out["reports"] = len(reports)
        if not sent or len(reports) != 1:
            bad.append(f"the next launch did not send the report once: {sent and sent['upload']}, {len(reports)} received")
            return out
        rep = reports[0]
        if rep["file"].read_bytes() != on_disk:
            bad.append(f"the report received ({rep['file'].stat().st_size} bytes) is not the file on the device ({len(on_disk)} bytes)")
        left = subprocess.run([adb, "exec-out", "run-as", APP_ID, "cat", "files/ludens/saves/crash/pending"], capture_output=True,
                              check=False).stdout
        if left:
            bad.append(f"the report file was not emptied after sending ({len(left)} bytes)")
        ids = {m["install_id"] for m in after}
        builds = {m["build_id"] for m in after}
        if len(ids) != 1 or builds != {build_id()} or out["batchesBeforeCrash"] < 1:
            bad.append(f"install ids {ids}, build ids {builds} (want {build_id()}), {out['batchesBeforeCrash']} batches before the crash")
        abi = sh([adb, "shell", "getprop", "ro.product.cpu.abi"]).strip()
        lib = unstripped_lib(abi)
        named = native_stack.name_frames(rep, lib) if lib else 0
        names = [f"{f['file']}:{(f['name'] or '?')[:60]}" for f in rep["frames"]]
        out.update(reason=rep["reason"], frames=len(rep["frames"]), named=named, names=names[:12], log=rep["log"][-3:],
                   report_bytes=len(on_disk), batches=sum(m["type"] == "batch" for m in after))
        print(f"  telemetry: report {len(on_disk)} bytes, reason {rep['reason']!r}, {len(rep['frames'])} frames, {named} named "
              f"from {lib}")
        for n_ in names[:10]:
            print("   ", n_)
        if not rep["reason"].startswith("signal SIGSEGV at ") or CRASH_WASM not in rep["reason"]:
            bad.append(f"report reason {rep['reason']!r}")
        if named < 3 or not any(":w2c_app_" in n_ for n_ in names):
            bad.append(f"{named} frames named from the unstripped library, none of the module: {names[:6]}")
        if not any("console: crash" in ln for ln in rep["log"]):
            bad.append(f"the report's last log lines lack the console line: {rep['log'][-3:]}")

        # 3. the pad's (i) button and Enter withdraw; nothing more is sent
        mark = len(logcat())
        bx, by = int(w - (180 + 22) * dp), int((12 + 22) * dp)
        own_focus(adb, "(i)", notes)
        sh([adb, "shell", "input", "tap", str(bx), str(by)])
        opened = tel(mark, lambda d: d["consentOpen"], 30)
        own_focus(adb, "Enter", notes)
        sh([adb, "shell", "input", "keyevent", "KEYCODE_ENTER"])
        off = tel(mark, lambda d: d["state"] == 2, 30)
        n_off = len(received())
        sh([adb, "shell", "input", "keyevent", "KEYCODE_R"])
        time.sleep(6)
        n_later = len(received())
        out["withdraw"] = {"opened": bool(opened), "state": off and off["state"], "sentAfter": n_later - n_off}
        print(f"  telemetry: (i) opened {bool(opened)}, Enter -> state {off and off['state']}, {n_later - n_off} sent after")
        if not opened or not off or not re.fullmatch(r"0+", off["installId"]) or n_later != n_off:
            bad.append(f"the (i) button and Enter did not withdraw: {out['withdraw']}")
    finally:
        srv.shutdown()
        # the whole log of the three launches (native crash lines included) for the artifacts
        (BUILD / "logcat_telemetry.txt").write_text(dump_logcat(adb))
    return out


def anr_probe(rounds: int) -> dict:
    """--anr-probe N: N first launches of check_telemetry, each with another app's "isn't responding" dialog opened
    before the app starts (make_anr) and hide_error_dialogs=1 set after it, then the tap on Send. A round passes when
    the tap opts in (LUDENS_TEL state 1 within 20 s). With --no-focus-fix the taps go out as before #425."""
    adb = str(SDK / "platform-tools/adb") if (SDK / "platform-tools/adb").is_file() else "adb"
    subprocess.run([adb, "uninstall", APP_ID], capture_output=True, check=False)
    sh([adb, "install", "-r", str(BUILD / "ludens-debug.apk")])
    sh([adb, "shell", "settings", "put", "secure", "immersive_mode_confirmations", "confirmed"])
    srv = collector_server(BUILD / "telemetry_probe")
    url = f"http://127.0.0.1:{TEL_PORT}/collect"
    sh([adb, "reverse", f"tcp:{TEL_PORT}", f"tcp:{TEL_PORT}"])
    rows = []

    def tel(pred, secs: int) -> dict | None:
        t0 = time.time()
        while time.time() - t0 < secs:
            for m in re.finditer(r"LUDENS_TEL (\{.*\})", dump_logcat(adb, "-s", "ludens:*")):
                d = json.loads(m.group(1))
                if pred(d):
                    return d
            time.sleep(1)
        return None

    try:
        for i in range(rounds):
            sh([adb, "shell", "am", "force-stop", APP_ID])
            sh([adb, "shell", "run-as", APP_ID, "rm", "-rf", "files/ludens/saves/telemetry", "files/ludens/saves/crash"])
            frozen = make_anr(adb)
            sh([adb, "shell", "settings", "put", "global", "hide_error_dialogs", "1"])
            covered = [p for _, p in error_dialogs(adb)]
            sh([adb, "logcat", "-c"])
            old = reveal_leashes(adb)
            sh([adb, "shell", "am", "start", "-W", "-n", ACTIVITY, "--es", "ludens_collector", url])
            leashed = reveal_leashes(adb)
            asked = tel(lambda d: d["consentOpen"] and d["consentSend"][2] > 0, 90)
            leashed = sorted((leashed | reveal_leashes(adb)) - old)
            notes: list[str] = []
            on = None
            if asked:
                x, y, bw, bh = asked["consentSend"]
                own_focus(adb, "Send", notes, at=(x + bw // 2, y + bh // 2))
                target = input_target(adb, (x + bw // 2, y + bh // 2))
                tap_at = time.strftime("%m-%d %H:%M:%S")
                sh([adb, "shell", "input", "tap", str(x + bw // 2), str(y + bh // 2)])
                on = tel(lambda d: d["state"] == 1, 20)
            row = {"round": i, "frozen": frozen, "dialogAtStart": covered, "asked": bool(asked),
                   "optedIn": bool(on), "revealLeashes": leashed, "focusNotes": notes}
            if asked and not on:
                # what the tap met: the screen, the rect the module reports now, the focus, the whole log
                later = tel(lambda d: d["consentOpen"], 40)
                row.update({"target": target, "sendBefore": asked["consentSend"], "sendAfter": later and later["consentSend"],
                            "focusAfter": current_focus(adb), "dialogsAfter": error_dialogs(adb), "tapAt": tap_at})
                stem = f"anr_fail_{'nofix_' if not FOCUS_FIX else ''}{i}"

                keep_dumps(adb, f"{stem}_a")
                sh([adb, "shell", "input", "tap", str(x + bw // 2), str(y + bh // 2)])
                row["secondTap"] = bool(tel(lambda d: d["state"] == 1, 12))
                if not row["secondTap"]:  # home and back: does the window come back?
                    sh([adb, "shell", "input", "keyevent", "KEYCODE_HOME"])
                    time.sleep(2)
                    sh([adb, "shell", "monkey", "-p", APP_ID, "-c", "android.intent.category.LAUNCHER", "1"])
                    time.sleep(4)
                    keep_dumps(adb, f"{stem}_b_home_and_back")
                    sh([adb, "shell", "input", "tap", str(x + bw // 2), str(y + bh // 2)])
                    row["tapAfterHome"] = bool(tel(lambda d: d["state"] == 1, 12))
                (BUILD / f"{stem}.txt").write_text(dump_logcat(adb))
            rows.append(row)
            print(f"  anr probe {i}: {row}", flush=True)
            if frozen:  # the stopped home app: killed (a new one starts) unless own_focus already did
                subprocess.run([adb, "shell", "am", "force-stop", frozen], capture_output=True, check=False)
            time.sleep(2)
    finally:
        srv.shutdown()
    made = [r for r in rows if r["dialogAtStart"]]
    lost = sum(any(n.endswith(f"{APP_ID}.MainActivity") for n in r["revealLeashes"]) for r in rows)
    out = {"focusFix": FOCUS_FIX, "gameUnderSplashExit": lost, "rounds": rounds, "dialogMade": len(made),
           "failed": sum(1 for r in made if not r["optedIn"]), "rows": rows}
    print(f"anr probe: focus fix {FOCUS_FIX}, dialog made in {len(made)}/{rounds} rounds, "
          f"Send failed in {out['failed']}/{len(made)}, the game under the splash exit's layer in {lost}/{rounds}")
    return out


def touch_report(log: str) -> str | None:
    """The shell's touch report from logcat: one Android log entry holds about 1000 bytes, so w2c_android.c writes the
    report as numbered parts (`LUDENS_TOUCH_PART <i> <text>|`) and then `LUDENS_TOUCH_END <count>`. None until the end
    line is there; an error when a part is missing."""
    end = re.search(r"LUDENS_TOUCH_END (\d+)", log)
    if not end:
        return None
    parts = {int(i): s for i, s in re.findall(r"LUDENS_TOUCH_PART (\d+) (.*)\|\s*$", log, re.M)}
    missing = [i for i in range(int(end.group(1))) if i not in parts]
    if missing:
        sys.exit(f"touch report parts {missing} missing from logcat")
    return "".join(parts[i] for i in range(int(end.group(1))))


def run_touch(script: Path, wasm: Path, timeout_s: int) -> dict:
    """Step 2 of the A2 editor plan: the touch script as MotionEvents into the shell's view (MainActivity.touchFrame,
    TouchScript.java), one script frame per module frame; PadView sends each finger to app_touch. The module's state
    (LUDENS_TOUCH_PART lines) must have the gestures, camera, refusals, selection, controls and journal that `wasm` gives
    under node (scripts/touch_node.mjs) in the emulator's window: its size, density and safe area, which the state
    names, because the editor lays out its controls for them (step 3). The lines marked raw are left out on both sides:
    the platform's touch events cannot carry them."""
    import base64
    adb = str(SDK / "platform-tools/adb") if (SDK / "platform-tools/adb").is_file() else "adb"
    # A run before this one may have left the release build (run_aab), signed with another key: the debug APK would
    # not install over it (INSTALL_FAILED_UPDATE_INCOMPATIBLE). Not installed is fine.
    subprocess.run([adb, "uninstall", APP_ID], capture_output=True, check=False)
    sh([adb, "install", str(BUILD / "ludens-debug.apk")])
    sh([adb, "logcat", "-c"])
    sh([adb, "shell", "settings", "put", "secure", "immersive_mode_confirmations", "confirmed"])
    # A system app's "isn't responding" dialog on a loaded emulator covers the game and takes its taps (main c6429f8,
    # 2026-12-15: "Pixel Launcher isn't responding", the jump tap sent no key): no ANR or crash dialogs.
    sh([adb, "shell", "settings", "put", "global", "hide_error_dialogs", "1"])
    b64 = base64.b64encode(script.read_bytes()).decode()
    sh([adb, "shell", "am", "start", "-W", "-n", ACTIVITY, "--es", "ludens_touch", b64])
    t0, text = time.time(), None
    while time.time() - t0 < timeout_s and text is None:
        text = touch_report(dump_logcat(adb, "-s", "ludens:*"))
        if text is None:
            time.sleep(1)
    log = dump_logcat(adb)
    (BUILD / "logcat_touch.txt").write_text(log)
    if text is None:
        sys.exit(f"no LUDENS_TOUCH_END in logcat within {timeout_s} s (build/android/logcat_touch.txt)")
    r = json.loads(text)
    png = subprocess.run([adb, "exec-out", "screencap", "-p"], capture_output=True, check=True).stdout
    (BUILD / "touch.png").write_bytes(png)
    st = r["state"]
    t = st["touch"]
    problems = []
    if "raw touches" not in log:
        problems.append("the shell did not switch PadView to raw touches")
    ui = st["ui"]
    window = ",".join(str(v) for v in [ui["w"], ui["h"], ui["k"], *ui["insets"]])
    screen = BUILD / "touch_screen.txt"  # what a touch screen can send: the script without its raw lines
    screen.write_text("".join(ln for ln in script.read_text().splitlines(keepends=True) if not ln.rstrip().endswith(" raw")))
    import ludens_wasm_rt
    node = json.loads(sh(["node", str(ROOT / "scripts/touch_node.mjs"), str(wasm), str(ludens_wasm_rt.HOST_MJS),
                          str(w2c_host.DEPS / "wgpu-mojo"), str(w2c_host.DEPS / "miniaudio-mojo"), str(screen), window],
                         cwd=ROOT).strip().splitlines()[-1])
    for k in ("touch", "ui", "selection", "journal"):
        if st[k] != node[k]:
            problems.append(f"{k}: Android {json.dumps(st[k])[:300]}, node {json.dumps(node[k])[:300]}")
    expect = f"node in the same window ({window})"
    print(f"touch on Android: {r['frames']} frames, {t['total']} gestures, camera {t['cam']}, selection {st['selection']}, "
          f"controls {ui['clicks']}" + (f"; problems: {problems}" if problems else f"; the same as {expect}"))
    (BUILD / "touch.json").write_text(json.dumps(r, indent=1))
    return {**r, "problems": problems, "equal": not problems, "screenshot_bytes": len(png)}


def png(width: int, height: int, rgb: bytes) -> bytes:
    """A PNG of 8-bit RGB rows, standard library only."""
    import struct
    import zlib

    def chunk(kind: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
    raw = b"".join(b"\0" + rgb[y * width * 3:(y + 1) * width * 3] for y in range(height))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))


def run_device_probe(adb: str, problems: list[str]) -> dict | None:
    """app/device_probe.mojo on the device (launch extra ludens_device_probe): every os_dev_* import against the real
    sensors, camera, microphone, screen and pointer capture. The camera and microphone are granted first, as a player
    who said yes; the rest need no permission."""
    sh([adb, "shell", "am", "force-stop", APP_ID])
    for perm in ("android.permission.CAMERA", "android.permission.RECORD_AUDIO"):
        sh([adb, "shell", "pm", "grant", APP_ID, perm])
    sh([adb, "logcat", "-c"])
    sh([adb, "shell", "am", "start", "-W", "-n", ACTIVITY, "--ez", "ludens_device_probe", "true"])
    t0, line = time.time(), ""
    while time.time() - t0 < 300 and not line:
        m = re.search(r"LUDENS_DEVICE (\{.*\})", dump_logcat(adb, "-s", "ludens:*"))
        line = m.group(1) if m else ""
        time.sleep(2)
    log = dump_logcat(adb)
    (BUILD / "logcat_device.txt").write_text(log)
    if not line:
        problems.append("the device probe wrote no LUDENS_DEVICE line in 300 s (build/android/logcat_device.txt)")
        return None
    d = json.loads(line)
    d["seconds"] = time.time() - t0
    print("device probe:", json.dumps(d))
    ppm = subprocess.run([adb, "exec-out", "run-as", APP_ID, "cat", "files/camera.ppm"], capture_output=True, check=False).stdout
    m = re.match(rb"P6\n(\d+) (\d+)\n255\n", ppm)
    if m:
        w, h = int(m.group(1)), int(m.group(2))
        (BUILD / "camera.png").write_bytes(png(w, h, ppm[m.end():m.end() + w * h * 3]))
        print(f"  camera frame {w}x{h}: build/android/camera.png")
    if "FATAL EXCEPTION" in log or "Fatal signal" in log:
        problems.append("the app crashed in the device probe (build/android/logcat_device.txt)")
    scr = d.get("screen", {})
    if len(scr.get("requests", [])) != 6 or any(st != 0 for _, st, _ in scr.get("requests", [])):
        problems.append(f"screen requests did not all succeed: {scr.get('requests')}")
    mot = d.get("motion", {})
    if mot.get("caps", 0) & 1 and not (mot.get("seq", 0) > 0 and 8.0 < mot.get("gravity", 0) < 11.5):
        problems.append(f"the accelerometer gave no gravity reading: {mot}")
    return d


def run_os_probe(adb: str, problems: list[str]) -> dict:
    """app/os_probe.mojo on the device (launch extra ludens_os_probe, w2c_os_probe.c), twice in two processes: files
    written to the app's storage and read back, the clipboard, then a trap with the crash context armed; the second
    launch reads the file and the crash report again. The report file is also pulled and checked byte by byte."""
    res = {}
    for phase in (1, 2):
        sh([adb, "shell", "am", "force-stop", APP_ID])
        sh([adb, "logcat", "-c"])
        sh([adb, "shell", "am", "start", "-W", "-n", ACTIVITY, "--ei", "ludens_os_probe", str(phase)])
        t0, line = time.time(), ""
        while time.time() - t0 < 120 and not line:
            m = re.search(r"LUDENS_OS (\{.*\})", dump_logcat(adb, "-s", "ludens:*"))
            line = m.group(1) if m else ""
            time.sleep(1)
        log = dump_logcat(adb)
        (BUILD / f"logcat_os{phase}.txt").write_text(log)
        if not line:
            problems.append(f"os probe phase {phase} wrote no LUDENS_OS line (build/android/logcat_os{phase}.txt)")
            return res
        res[f"phase{phase}"] = d = json.loads(line)
        print(f"os probe phase {phase}:", line)
        if not d.get("ok"):
            problems.append(f"os probe phase {phase} failed: {line}")
        if "FATAL EXCEPTION" in log or "Fatal signal" in log:
            problems.append(f"the app crashed in os probe phase {phase} (build/android/logcat_os{phase}.txt)")
        if phase == 1:
            clip = d.get("clipboard", {})
            if not clip.get("equal"):
                problems.append(f"the clipboard text did not come back: {clip}")
            report = subprocess.run([adb, "exec-out", "run-as", APP_ID, "cat", "files/ludens/saves/crash/pending"],
                                    capture_output=True, check=False).stdout
            (BUILD / "crash_report.bin").write_bytes(report)
            res["crashReportBytes"] = len(report)
            bad = w2c_host.check_crash_report(report, w2c_host.CRASH_CONTEXT)
            print(f"  crash report pulled: {len(report)} bytes, {'ok' if not bad else bad}")
            problems += bad
    res["services"] = run_services_probe(adb, problems)
    res["games"] = run_games_probe(adb, problems)
    res["devices"] = run_devices_probe(adb, problems)
    files = sh([adb, "shell", "run-as", APP_ID, "find", "files/ludens", "-type", "f"]).split()
    res["files"] = files
    print("  files:", files)
    if any(f.endswith(".tmp") for f in files):
        problems.append(f"temporary files left: {files}")
    return res


def upload_key() -> tuple[Path, dict]:
    """The upload key: LUDENS_UPLOAD_KEYSTORE (with LUDENS_UPLOAD_STORE_PASSWORD, optional LUDENS_UPLOAD_KEY_PASSWORD
    and LUDENS_UPLOAD_ALIAS) when set, the real one kept outside the repository. Otherwise a throwaway key made here
    (build/android/upload-test.jks), good for checking the bundle and installing it on a test device, never for Play."""
    if os.environ.get("LUDENS_UPLOAD_KEYSTORE"):
        if not os.environ.get("LUDENS_UPLOAD_STORE_PASSWORD"):
            sys.exit("LUDENS_UPLOAD_KEYSTORE is set but LUDENS_UPLOAD_STORE_PASSWORD is not")
        return Path(os.environ["LUDENS_UPLOAD_KEYSTORE"]), {"alias": os.environ.get("LUDENS_UPLOAD_ALIAS", "upload")}
    ks = BUILD / "upload-test.jks"
    pw = "ludens-test-only"
    if not ks.is_file():
        sh(["keytool", "-genkeypair", "-keystore", str(ks), "-storepass", pw, "-keypass", pw, "-alias", "upload",
            "-keyalg", "RSA", "-keysize", "4096", "-validity", "10000", "-dname", "CN=Ludens test upload key"])
    os.environ["LUDENS_UPLOAD_STORE_PASSWORD"] = pw
    os.environ.pop("LUDENS_UPLOAD_KEY_PASSWORD", None)
    return ks, {"alias": "upload", "test_key": True}


def password_file() -> Path:
    """The upload key's password in a file only this user can read (bundletool takes pass: or file:, and pass: would
    put it on a command line); removed by the caller's next run."""
    f = BUILD / "upload.pass"
    f.touch(mode=0o600)
    f.chmod(0o600)
    f.write_text(os.environ["LUDENS_UPLOAD_STORE_PASSWORD"])
    return f


def build_aab(version_code: int, version_name: str) -> dict:
    """The release bundle Play takes: R8-shrunk Java, the native code of both ABIs, signed with the upload key; then
    bundletool's validation, the download size per device from its APK set, and checks Play makes at upload: target
    SDK, 16 KB-aligned native libraries, a version code."""
    ks, key = upload_key()
    t0 = time.perf_counter()
    gradle(["bundleRelease"], {"ludens.uploadStore": ks, "ludens.uploadAlias": key["alias"],
                               "ludens.versionCode": version_code, "ludens.versionName": version_name})
    secs = time.perf_counter() - t0
    aab = BUILD / "ludens-release.aab"
    shutil.copy(next((PROJECT / "app/build/outputs/bundle/release").glob("*.aab")), aab)
    bundletool("validate", f"--bundle={aab}")
    apks = BUILD / "ludens-release.apks"
    apks.unlink(missing_ok=True)
    aapt2 = SDK / f"build-tools/{SDK_PACKAGES[1].split(';')[1]}/aapt2"
    bundletool("build-apks", f"--bundle={aab}", f"--output={apks}", f"--aapt2={aapt2}", f"--ks={ks}", f"--ks-key-alias={key['alias']}",
               f"--ks-pass=file:{password_file()}")
    sizes = bundletool("get-size", "total", f"--apks={apks}", "--dimensions=ABI")
    manifest = bundletool("dump", "manifest", f"--bundle={aab}")
    target = re.search(r'targetSdkVersion="(\d+)"', manifest)
    listing = sh(["unzip", "-l", str(aab)])
    libs = {m[1]: int(m[0]) for m in re.findall(r"^\s*(\d+)\s+\S+\s+\S+\s+(base/lib/\S+\.so)$", listing, re.M)}
    readelf = SDK / f"ndk/{ndk_version()}/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-readelf"
    align = {}
    for lib in libs:
        so = BUILD / "check" / "aab" / lib
        so.parent.mkdir(parents=True, exist_ok=True)
        so.write_bytes(subprocess.run(["unzip", "-p", str(aab), lib], capture_output=True, check=True).stdout)
        a = re.findall(r"^\s*LOAD\s.*\s(0x[0-9a-f]+)$", sh([str(readelf), "-lW", str(so)]), re.M)
        align[lib] = min(int(x, 16) for x in a) if a else 0
    info = {"aab": str(aab.relative_to(ROOT)), "aab_bytes": aab.stat().st_size, "gradle_s": secs,
            "version_code": version_code, "version_name": version_name, "target_sdk": int(target.group(1)) if target else 0,
            "download_bytes_by_abi": sizes.strip(), "libs": libs, "lib_load_align": align,
            "test_key": key.get("test_key", False)}
    print(f"{info['aab']}: {info['aab_bytes']:,} bytes, gradle {secs:.0f} s, targetSdk {info['target_sdk']}, "
          f"versionCode {version_code}{', throwaway test key' if info['test_key'] else ''}")
    print("  download size by ABI (bundletool get-size total):\n    " + sizes.strip().replace("\n", "\n    "))
    problems = [f"{k} LOAD segments aligned to {v} bytes, Play needs 16 KB" for k, v in align.items() if v < 16384]
    # #23: the native libraries are the expected ones, no dex code calls a code loader outside the list, 16 KB again
    # from the ELF headers (scripts/play_policy.py; its report next to the bundle).
    sys.path.insert(0, str(ROOT / "scripts"))
    import play_policy
    policy = play_policy.check_aab(aab, play_policy.read_allow(play_policy.LIBS_ALLOW), play_policy.read_allow(play_policy.LOADING_ALLOW))
    (BUILD / "play_policy.json").write_text(json.dumps(policy, indent=1))
    info["play_policy"] = {"native_libs": len(policy["native_libs"]), "code_loader_calls": len(policy["code_loader_calls"]),
                           "allowed": sum(c["allowed"] for c in policy["code_loader_calls"]), "problems": len(policy["problems"])}
    print(f"  play policy: {info['play_policy']['native_libs']} native libraries as listed, {info['play_policy']['code_loader_calls']} "
          f"code loader calls ({info['play_policy']['allowed']} allowed)")
    problems += policy["problems"]
    if info["target_sdk"] < 35:
        problems.append(f"targetSdkVersion {info['target_sdk']}: Play needs 35 or later")
    for prob in problems:
        print("FAIL:", prob)
    info["problems"] = problems
    return info


def run_aab(timeout_s: int, expect: Path | None) -> dict:
    """The APKs Play would serve to the connected device, from the bundle (bundletool install-apks), run through the
    script: the release build (R8, no debugger) must give the same hashes."""
    adb = str(SDK / "platform-tools/adb") if (SDK / "platform-tools/adb").is_file() else "adb"
    if APP_ID in sh([adb, "shell", "pm", "list", "packages"]):
        sh([adb, "uninstall", APP_ID])  # the debug build is signed with another key
    bundletool("install-apks", f"--apks={BUILD / 'ludens-release.apks'}", f"--adb={adb}")
    sh([adb, "logcat", "-c"])
    sh([adb, "shell", "am", "start", "-W", "-n", ACTIVITY, "--ez", "ludens_script", "true"])
    t0, m = time.time(), None
    while time.time() - t0 < timeout_s and not m:
        m = re.search(r"LUDENS_RESULT (\{.*\})", dump_logcat(adb, "-s", "ludens:*"))
        time.sleep(2)
    log = dump_logcat(adb)
    (BUILD / "logcat_release.txt").write_text(log)
    if not m:
        crashed = "FATAL EXCEPTION" in log or "Fatal signal" in log
        err = f"no LUDENS_RESULT from the release build{' (it crashed)' if crashed else ''} (build/android/logcat_release.txt)"
        print("FAIL:", err)
        return {"equal": False, "crashed": crashed, "error": err}
    r = json.loads(m.group(1))
    r["equal"] = (w2c_host.check_expect([r], expect, ("meshHash", "hash")) if expect else True) and check_300(r)

    def find(pat: str, secs: int) -> re.Match | None:
        t = time.time()
        while True:
            hit = re.search(pat, dump_logcat(adb, "-s", "ludens:*"))
            if hit or time.time() - t > secs:
                return hit
            time.sleep(1)

    r["equal"] = check_pack(find) and r["equal"]
    log = dump_logcat(adb)
    (BUILD / "logcat_release.txt").write_text(log)
    r["crashed"] = "FATAL EXCEPTION" in log or "Fatal signal" in log
    r["equal"] = r["equal"] and not r["crashed"]
    print("release build from the bundle:", r)
    return r


def run_services_probe(adb: str, problems: list[str]) -> dict | None:
    """Os probe phase 3 (w2c_os_probe.c): Play Billing answers a consent, a product query and a purchase (on an emulator
    without the Play Store or an account, with an error naming the reason), and Google's test interstitial is loaded and
    shown. While it is on screen: a screenshot (build/android/ad.png), then back and taps on the corners until the
    probe sees it closed."""
    sh([adb, "shell", "am", "force-stop", APP_ID])
    sh([adb, "logcat", "-c"])
    sh([adb, "shell", "am", "start", "-W", "-n", ACTIVITY, "--ei", "ludens_os_probe", "3"])

    def log() -> str:
        return dump_logcat(adb, "-s", "ludens:*")
    t0 = time.time()
    while time.time() - t0 < 120 and "LUDENS_AD_SHOWN" not in log() and "LUDENS_OS" not in log():
        time.sleep(1)
    shown = "LUDENS_AD_SHOWN" in log()
    if shown:
        time.sleep(3)
        png_ = subprocess.run([adb, "exec-out", "screencap", "-p"], capture_output=True, check=True).stdout
        (BUILD / "ad.png").write_bytes(png_)
        w, h = map(int, re.search(r"(\d+)x(\d+)", sh([adb, "shell", "wm", "size"]).splitlines()[-1]).groups())
        if w < h:
            w, h = h, w
        dp = int(re.findall(r"(\d+)", sh([adb, "shell", "wm", "density"]))[-1]) / 160
        corners = [(w - 24 * dp, 24 * dp), (24 * dp, 24 * dp), (w - 40 * dp, 40 * dp), (40 * dp, 40 * dp)]
        for i in range(24):
            if "LUDENS_OS" in log():
                break
            if i % 2 == 0:
                sh([adb, "shell", "input", "keyevent", "KEYCODE_BACK"])
            else:
                x, y = corners[(i // 2) % len(corners)]
                sh([adb, "shell", "input", "tap", str(int(x)), str(int(y))])
            time.sleep(2.5)
    while time.time() - t0 < 240 and "LUDENS_OS" not in log():
        time.sleep(1)
    full = dump_logcat(adb)
    (BUILD / "logcat_os3.txt").write_text(full)
    m = re.search(r"LUDENS_OS (\{.*\})", log())
    if not m:
        problems.append("os probe phase 3 wrote no LUDENS_OS line (build/android/logcat_os3.txt)")
        return None
    d = json.loads(m.group(1))
    print("store and ads:", m.group(1))
    if not d.get("ok"):
        problems.append(f"store / ads probe failed: {m.group(1)}")
    if "FATAL EXCEPTION" in full or "Fatal signal" in full:
        problems.append("the app crashed in os probe phase 3 (build/android/logcat_os3.txt)")
    return d


def run_games_probe(adb: str, problems: list[str]) -> dict | None:
    """Os probe phase 4 (w2c_os_probe.c): Play Games (sign in, an achievement, a leaderboard score, a saved game written
    and read back) and in-app review (Play's test flow and the real one). The answers depend on the device: without a
    Play Games project id the requests are refused at once; an emulator without the Play Store answers the review with
    an error. A screenshot is taken at the end (build/android/games.png) in case Play showed a screen of its own."""
    sh([adb, "shell", "am", "force-stop", APP_ID])
    sh([adb, "logcat", "-c"])
    sh([adb, "shell", "am", "start", "-W", "-n", ACTIVITY, "--ei", "ludens_os_probe", "4"])
    t0, m = time.time(), None
    while time.time() - t0 < 300 and not m:
        m = re.search(r"LUDENS_OS (\{.*\})", dump_logcat(adb, "-s", "ludens:*"))
        time.sleep(1)
    png_ = subprocess.run([adb, "exec-out", "screencap", "-p"], capture_output=True, check=False).stdout
    (BUILD / "games.png").write_bytes(png_)
    full = dump_logcat(adb)
    (BUILD / "logcat_os4.txt").write_text(full)
    if not m:
        problems.append("os probe phase 4 wrote no LUDENS_OS line (build/android/logcat_os4.txt)")
        return None
    d = json.loads(m.group(1))
    print("play games and review:", m.group(1))
    if not d.get("ok"):
        problems.append(f"play games / review probe failed: {m.group(1)}")
    if "FATAL EXCEPTION" in full or "Fatal signal" in full:
        problems.append("the app crashed in os probe phase 4 (build/android/logcat_os4.txt)")
    return d


def run_devices_probe(adb: str, problems: list[str]) -> dict | None:
    """Os probe phase 5 (w2c_os_probe.c): local notifications, location and the share sheet. Needs a bundle built with
    `--permissions location_precise,notifications` (skipped otherwise); the permissions are granted with `pm grant` so
    no prompt is in the way, and the fixes come from `adb emu geo fix` (an emulator) every 2 s until the probe ends.
    Then `dumpsys notification` must hold the notification scheduled for 5 s and not the cancelled one. A screenshot of
    the share sheet: build/android/share.png."""
    wanted = {p.strip() for p in PERMISSIONS[0].split(",")}
    if not {"location_precise", "notifications"} <= wanted:
        print("os probe phase 5 skipped: build with --permissions location_precise,notifications")
        return None
    sh([adb, "shell", "am", "force-stop", APP_ID])
    for perm in ("ACCESS_FINE_LOCATION", "ACCESS_COARSE_LOCATION", "POST_NOTIFICATIONS"):
        sh([adb, "shell", "pm", "grant", APP_ID, f"android.permission.{perm}"])
    sh([adb, "logcat", "-c"])
    # Fixes from two sources, so one that does not reach the app does not fail the run: the emulator console's GPS
    # (`adb emu geo fix`) and test providers in place of fused and gps (`cmd location providers`, Android 12 and later;
    # the shell needs the mock-location app op). The first run (2026-12-08, API 35 google_apis) got no fix from the
    # console alone. Every answer is kept in build/android/location.txt.
    trace = []

    def run(*cmd: str, keep: int = 300) -> None:
        r = subprocess.run([adb, *cmd], capture_output=True, text=True, errors="replace", check=False)
        trace.append(f"$ adb {' '.join(cmd)}\n  exit {r.returncode} {(r.stdout + r.stderr).strip()[:keep]}")
    run("shell", "cmd", "location", "set-location-enabled", "true")
    run("shell", "appops", "set", "com.android.shell", "android:mock_location", "allow")
    for prov in ("fused", "gps"):
        run("shell", "cmd", "location", "providers", "add-test-provider", prov)
        run("shell", "cmd", "location", "providers", "set-test-provider-enabled", prov, "true")
    sh([adb, "shell", "am", "start", "-W", "-n", ACTIVITY, "--ei", "ludens_os_probe", "5"])
    t0, m, k = time.time(), None, 0
    while time.time() - t0 < 180 and not m:
        # Taipei 101, moving 1e-4 degrees a fix so every fix is a new one
        lon, lat = f"{121.5645 + k * 1e-4:.6f}", "25.0340"
        run("emu", "geo", "fix", lon, lat)
        for prov in ("fused", "gps"):
            run("shell", "cmd", "location", "providers", "set-test-provider-location", prov, "--location", f"{lat},{lon}",
                "--accuracy", "5")
        k += 1
        time.sleep(2)
        m = re.search(r"LUDENS_OS (\{.*\})", dump_logcat(adb, "-s", "ludens:*"))
    for prov in ("fused", "gps"):
        run("shell", "cmd", "location", "providers", "remove-test-provider", prov)
    run("shell", "dumpsys", "location", keep=200_000)
    (BUILD / "location.txt").write_text("\n".join(trace) + "\n")
    time.sleep(3)
    png_ = subprocess.run([adb, "exec-out", "screencap", "-p"], capture_output=True, check=False).stdout
    (BUILD / "share.png").write_bytes(png_)
    t1 = time.time()
    posted = ""
    while time.time() - t1 < 30:
        # dumpsys can exit 255 with the whole dump printed (run 49481312509, 2026-12-15): what it printed decides
        p = subprocess.run([adb, "shell", "dumpsys", "notification", "--noredact"], capture_output=True, text=True,
                           errors="replace", check=False)
        posted = p.stdout
        if p.returncode and "NotificationRecord" not in posted:
            posted = sh([adb, "shell", "dumpsys", "notification", "--noredact"])
        if re.search(r"tag=ludens-probe(?![-\w])", posted):
            break
        time.sleep(1)
    sh([adb, "shell", "input", "keyevent", "KEYCODE_BACK"])
    full = dump_logcat(adb)
    (BUILD / "logcat_os5.txt").write_text(full)
    (BUILD / "notifications.txt").write_text(posted)
    if not m:
        problems.append("os probe phase 5 wrote no LUDENS_OS line (build/android/logcat_os5.txt)")
        return None
    d = json.loads(m.group(1))
    mine = [ln for ln in posted.splitlines() if APP_ID in ln and "NotificationRecord" in ln]
    d["notificationPosted"] = any(re.search(r"tag=ludens-probe(?![-\w])", ln) for ln in mine)
    d["cancelledPosted"] = any("tag=ludens-probe-later" in ln for ln in mine)
    d["geoFixesSent"] = k
    print("share, notifications and location:", json.dumps(d))
    if not d.get("ok"):
        problems.append(f"share / notification / location probe failed: {m.group(1)}")
    if not d["notificationPosted"]:
        problems.append("the notification scheduled for 5 s was not posted (build/android/notifications.txt)")
    if d["cancelledPosted"]:
        problems.append("the cancelled notification was posted (build/android/notifications.txt)")
    if "FATAL EXCEPTION" in full or "Fatal signal" in full:
        problems.append("the app crashed in os probe phase 5 (build/android/logcat_os5.txt)")
    return d


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--wasm", type=Path, default=ROOT / "build/app.wasm")
    ap.add_argument("--reuse", action="store_true", help="keep build/w2c/gpu's C if it exists")
    ap.add_argument("--no-build", action="store_true", help="use build/android/ludens-debug.apk as it is")
    ap.add_argument("--run", action="store_true", help="install and run on the adb device")
    ap.add_argument("--expect", type=Path, help="with --run: compare the hashes with this report.json's node run")
    ap.add_argument("--timeout", type=int, default=300)
    ap.add_argument("--aab", action="store_true", help="also the signed release bundle (build/android/ludens-release.aab), "
                    "checked with bundletool; with --run, its APKs installed and run")
    ap.add_argument("--games-app-id", default="", help="Play Games Services project id (Play Console); empty: Play Games off")
    ap.add_argument("--permissions", default="", help="run-time permissions to declare, comma-separated: location, "
                    "location_precise, notifications (share needs none)")
    ap.add_argument("--skip-telemetry", action="store_true", help="with --run: leave the telemetry check out (a release "
                    "module has no console, so its crash line does nothing; run --telemetry-only with a debug module)")
    ap.add_argument("--telemetry-only", action="store_true", help="with --run: only the telemetry and crash report check "
                    "(#147) on the APK built from --wasm, which must be a debug module")
    ap.add_argument("--anr-probe", type=int, default=0, metavar="N", help="with --run: only N rounds of another app's "
                    "'isn't responding' dialog over the consent screen and a tap on Send (#425); build/android/report_anr.json")
    ap.add_argument("--no-focus-fix", action="store_true", help="tap without closing other apps' error dialogs first "
                    "(the behaviour before #425), for --anr-probe")
    ap.add_argument("--version-code", type=int, default=1)
    ap.add_argument("--version-name", default="0.1")
    ap.add_argument("--pack", type=Path, help="a game's packed assets (`ludens pack`), shipped as assets/pack/")
    ap.add_argument("--pack-notices", type=Path, help="with --pack: the licenses of those assets, appended to the notices")
    ap.add_argument("--touch", type=Path, help="with --run: only the touch script (tests/data/touch/*.txt) played as MotionEvents "
                    "into the shell's view of an APK built from a module that wants raw touches (--wasm build/editor.wasm)")
    ap.add_argument("--expect-300", type=Path, help="with --run: node's hash after 300 scripted frames (target_parity.py node)")
    a = ap.parse_args()
    PACK[0] = a.pack
    PACK_NOTICES[0] = a.pack_notices
    EXPECT_300[0] = a.expect_300
    GAMES_APP_ID[0] = a.games_app_id
    PERMISSIONS[0] = a.permissions
    SKIP_TELEMETRY[0] = a.skip_telemetry
    BUILD.mkdir(parents=True, exist_ok=True)
    rep = {}
    if not a.no_build:
        if not a.wasm.is_file():
            sys.exit(f"{a.wasm} missing: run `pixi run -e wasm build-wasm` first")
        rep["build"] = build_apk(a.wasm, a.reuse)
    ok = True
    if a.aab and not a.no_build:
        rep["aab"] = build_aab(a.version_code, a.version_name)
        ok = not rep["aab"]["problems"]
    if a.run and a.touch:
        if a.no_build:
            fetch_sdk()
        rep["touch"] = run_touch(a.touch, a.wasm, a.timeout)
        (BUILD / "report.json").write_text(json.dumps(rep, indent=1))
        return 0 if rep["touch"]["equal"] else 1
    global FOCUS_FIX
    if a.no_focus_fix:
        FOCUS_FIX = False
    if a.run and a.anr_probe:
        if a.no_build:
            fetch_sdk()
        rep["anr"] = anr_probe(a.anr_probe)
        tag = "_nofix" if a.no_focus_fix else ""
        (BUILD / f"report_anr{tag}.json").write_text(json.dumps(rep, indent=1, default=str))
        if a.no_focus_fix:
            return 0  # the count before the fix: failures expected
        return 1 if rep["anr"]["failed"] or rep["anr"]["gameUnderSplashExit"] or not rep["anr"]["dialogMade"] else 0
    if a.run and a.telemetry_only:
        if a.no_build:
            fetch_sdk()
        rep["telemetry"] = run_telemetry_only()
        rep["retries"] = RETRIES
        (BUILD / "report_telemetry.json").write_text(json.dumps(rep, indent=1, default=str))
        return 0 if rep["telemetry"]["equal"] else 1
    if a.run:
        if a.no_build:
            fetch_sdk()
        rep["run"] = run_on_device(a.expect, a.timeout)
        ok = ok and rep["run"]["equal"]
        if a.aab:
            upload_key()  # the password bundletool's APK set was signed with
            rep["release"] = run_aab(a.timeout, a.expect)
            ok = ok and rep["release"]["equal"]
    rep["retries"] = RETRIES
    (BUILD / "report.json").write_text(json.dumps(rep, indent=1))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
