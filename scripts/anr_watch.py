#!/usr/bin/env python3
"""TEMPORARY (#439): what takes a touch at the Send button, sampled after the frozen home app is stopped."""
import json
import re
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import android_apk as A  # noqa: E402

ADB = str(A.SDK / "platform-tools/adb") if (A.SDK / "platform-tools/adb").is_file() else "adb"
OUT = A.BUILD / "anr_watch"
WIN = re.compile(r"^\s*\d+: name='?(.*?)'?, id=.*?inputConfig=([^,]*),.*?touchableRegion=(\S.*?), (?:ownerPid|dispatching)", re.M)
RECT = re.compile(r"\[(-?\d+), ?(-?\d+)\]\[(-?\d+), ?(-?\d+)\]")


def run(*c: str) -> str:
    return subprocess.run([ADB, *c], capture_output=True, text=True, errors="replace", check=False).stdout


def target(dump: str, x: int, y: int) -> str:
    for name, cfg, region in WIN.findall(dump):
        if re.search(r"NOT_VISIBLE|NOT_TOUCHABLE|SPY", cfg):
            continue
        if any(int(a) <= x < int(c) and int(b) <= y < int(d) for a, b, c, d in RECT.findall(region)):
            return f"{name} [{cfg}]"
    return "none"


def main() -> int:
    rounds, mode = int(sys.argv[1]), sys.argv[2]  # end: tap 15 s after the stop; home: tap when HOME starts
    OUT.mkdir(parents=True, exist_ok=True)
    A.sh([ADB, "install", "-r", str(A.BUILD / "ludens-debug.apk")])
    A.sh([ADB, "shell", "settings", "put", "secure", "immersive_mode_confirmations", "confirmed"])
    srv = A.collector_server(A.BUILD / "telemetry_probe")
    A.sh([ADB, "reverse", f"tcp:{A.TEL_PORT}", f"tcp:{A.TEL_PORT}"])

    def tel(pred, secs):
        t0 = time.time()
        while time.time() - t0 < secs:
            for m in re.finditer(r"LUDENS_TEL (\{.*\})", A.dump_logcat(ADB, "-s", "ludens:*")):
                d = json.loads(m.group(1))
                if pred(d):
                    return d
            time.sleep(0.5)
        return None

    fails = 0
    for i in range(rounds):
        A.sh([ADB, "shell", "am", "force-stop", A.APP_ID])
        A.sh([ADB, "shell", "run-as", A.APP_ID, "rm", "-rf", "files/ludens/saves/telemetry"])
        frozen = A.make_anr(ADB)
        A.sh([ADB, "shell", "settings", "put", "global", "hide_error_dialogs", "1"])
        A.sh([ADB, "logcat", "-c"])
        A.sh([ADB, "shell", "am", "start", "-W", "-n", A.ACTIVITY, "--es", "ludens_collector", f"http://127.0.0.1:{A.TEL_PORT}/collect"])
        asked = tel(lambda d: d["consentOpen"] and d["consentSend"][2] > 0, 90)
        if not asked or not frozen:
            print(f"round {i}: skipped asked={bool(asked)} frozen={frozen}", flush=True)
            continue
        x, y, w, h = asked["consentSend"]
        x, y = x + w // 2, y + h // 2
        tag = f"{mode}_{i}"

        def shot(name, tag=tag):
            p = subprocess.run([ADB, "exec-out", "screencap", "-p"], capture_output=True, check=False).stdout
            (OUT / f"{tag}_{name}.png").write_bytes(p)
            return len(p)

        sizes = {"before": shot("before")}
        t0 = time.time()
        A.sh([ADB, "shell", "am", "force-stop", frozen])
        line, last, home, tapped = [], None, None, None
        shots = [3, 8, 14]
        while time.time() - t0 < 15:
            t = time.time() - t0
            d = run("shell", "dumpsys", "input")
            if i == 0 and last is None:
                (OUT / f"{tag}_input.txt").write_text(d)
            now = target(d, x, y)
            if now != last:
                line.append((round(t, 2), now))
                last = now
            if home is None and re.search(r"START u0 .*category.HOME", run("logcat", "-d", "-s", "ActivityTaskManager:I")):
                home = round(time.time() - t0, 2)
                if mode == "home":
                    A.sh([ADB, "shell", "input", "tap", str(x), str(y)])
                    tapped = round(time.time() - t0, 2)
            if shots and t > shots[0] and mode == "end":
                sizes[str(shots.pop(0))] = shot(f"t{int(t)}")
        if mode == "end" or tapped is None:
            A.sh([ADB, "shell", "input", "tap", str(x), str(y)])
            tapped = round(time.time() - t0, 2)
        on = tel(lambda d: d["state"] == 1, 20)
        if not on:
            fails += 1
            sizes["fail"] = shot("fail")
            (OUT / f"{tag}_fail_input.txt").write_text(run("shell", "dumpsys", "input"))
            (OUT / f"{tag}_fail_window.txt").write_text(run("shell", "dumpsys", "window"))
            (OUT / f"{tag}_fail_sf.txt").write_text(run("shell", "dumpsys", "SurfaceFlinger"))
            (OUT / f"{tag}_fail_logcat.txt").write_text(A.dump_logcat(ADB))
            # does a second tap work: is the state temporary?
            A.sh([ADB, "shell", "input", "tap", str(x), str(y)])
            sizes["second_tap"] = bool(tel(lambda d: d["state"] == 1, 20))
        drops = re.findall(r"Not sending touch.*", run("logcat", "-d", "-s", "InputDispatcher:W"))
        print("WATCH " + json.dumps({"round": i, "mode": mode, "home": home, "tap": tapped, "ok": bool(on), "drops": drops,
                                     "targets": line, "png": sizes}), flush=True)
    srv.shutdown()
    print(f"watch {mode}: {fails} failed of {rounds}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
