#!/usr/bin/env python3
"""TEMPORARY (#439): starts the app over and over; is its window drawn and does it take touches?"""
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


def run(*c: str) -> str:
    return subprocess.run([ADB, *c], capture_output=True, text=True, errors="replace", check=False).stdout


def drawn() -> bool:
    return bool(re.search(r"Output Layer 0x\w+\(.*dev\.ludens\.shell", run("shell", "dumpsys", "SurfaceFlinger")))


def main() -> int:
    shard, minutes = int(sys.argv[1]), float(sys.argv[2])
    frozen = shard <= 5
    OUT.mkdir(parents=True, exist_ok=True)
    A.sh([ADB, "install", "-r", str(A.BUILD / "ludens-debug.apk")])
    A.sh([ADB, "shell", "settings", "put", "secure", "immersive_mode_confirmations", "confirmed"])
    A.sh([ADB, "shell", "settings", "put", "global", "hide_error_dialogs", "1"])
    home = A.home_package(ADB)
    t0, n, bad = time.time(), 0, 0
    while time.time() - t0 < minutes * 60 and bad < 6:
        A.sh([ADB, "shell", "am", "force-stop", A.APP_ID])
        pid = run("shell", "pidof", home).split()
        if frozen and pid:
            run("shell", "input", "keyevent", "KEYCODE_HOME")
            time.sleep(1)
            run("shell", "su", "0", "kill", "-STOP", pid[0])
        run("logcat", "-c")
        run("shell", "am", "start", "-W", "-n", A.ACTIVITY)
        end, ok = time.time() + (14 if frozen else 8), False
        while time.time() < end and not ok:
            time.sleep(0.5)
            focus = A.APP_ID in A.current_focus(ADB)
            # the display turned to landscape: the start animation and the rotation are over
            turned = "Finish Transition" in run("logcat", "-d", "-s", "WindowManager:V")
            ok = focus and turned and drawn()
        time.sleep(1.0)
        still = drawn()
        n += 1
        if not ok or not still:
            tag = f"s{shard}_{n}"
            size = []
            for k in range(3):
                p = subprocess.run([ADB, "exec-out", "screencap", "-p"], capture_output=True, check=False).stdout
                size.append(len(p))
                (OUT / f"{tag}_{k}.png").write_bytes(p)
                time.sleep(2)
            if max(size) < 5000:
                bad += 1
            for name, cmd in (("input", ["input"]), ("window", ["window"]), ("sf", ["SurfaceFlinger"]), ("front", ["SurfaceFlinger", "--frontend"])):
                (OUT / f"{tag}_{name}.txt").write_text(run("shell", "dumpsys", *cmd))
            (OUT / f"{tag}_logcat.txt").write_text(A.dump_logcat(ADB))
            print("START " + json.dumps({"shard": shard, "round": n, "drawn": ok, "still": still, "png": size, "focus": A.current_focus(ADB)}), flush=True)
        elif n == 1:
            (OUT / f"good_s{shard}_front.txt").write_text(run("shell", "dumpsys", "SurfaceFlinger", "--frontend"))
            (OUT / f"good_s{shard}_logcat.txt").write_text(A.dump_logcat(ADB))
        if frozen and pid:
            run("shell", "su", "0", "kill", "-CONT", pid[0])
    print(f"STARTS shard {shard} frozen {frozen}: {n} starts, {bad} black", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
