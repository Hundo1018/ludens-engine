#!/usr/bin/env python3
"""TEMPORARY (#439): the 3-round ANR probe on a freshly wiped emulator, over and over (both failures were in round 1)."""
import json
import os
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import android_apk as A  # noqa: E402

SDK = os.environ["ANDROID_HOME"]
ADB = f"{SDK}/platform-tools/adb"


def run(*c: str) -> str:
    return subprocess.run([ADB, *c], capture_output=True, text=True, errors="replace", check=False).stdout


t0, boots, rounds, bad, leashed = time.time(), 0, 0, 0, 0
A.BUILT_WASM[0] = A.ROOT / "build/app.wasm"
while time.time() - t0 < float(sys.argv[1]) * 60 :
    if boots:
        run("emu", "kill")
        time.sleep(8)
        subprocess.Popen([f"{SDK}/emulator/emulator", "-port", "5554", "-avd", "test", "-no-window", "-gpu", "swiftshader_indirect",
                          "-no-snapshot", "-no-boot-anim", "-camera-back", "emulated", "-camera-front", "emulated", "-wipe-data"],
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
        t = time.time()
        while run("shell", "getprop", "sys.boot_completed").strip() != "1":
            time.sleep(1)
            if time.time() - t > 300:
                sys.exit("no boot")
        run("shell", "input", "keyevent", "82")
        for s in ("window_animation_scale", "transition_animation_scale", "animator_duration_scale"):
            run("shell", "settings", "put", "global", s, "0.0")
    boots += 1
    try:
        r = A.anr_probe(3)
    except (subprocess.CalledProcessError, OSError, RuntimeError, SystemExit, ValueError) as e:
        print(f"BOOT {boots}: probe error {str(e)[-300:]}", flush=True)
        continue
    rounds += r["dialogMade"]
    bad += r["failed"]
    leashed += sum(any("MainActivity" in n for n in x["revealLeashes"]) for x in r["rows"])
    for p in A.BUILD.glob("anr_fail_*"):
        if not p.name.startswith("anr_fail_boot"):
            p.rename(p.with_name(p.name.replace("anr_fail_", f"anr_fail_boot{boots}_")))
    print("BOOT " + json.dumps({"boot": boots, "failed": r["failed"], "made": r["dialogMade"]}), flush=True)
print(f"BOOTS {boots} boots, {rounds} rounds, {bad} failed, game window leashed in {leashed}")
