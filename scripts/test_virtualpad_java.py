#!/usr/bin/env python3
"""shell/android's VirtualPad.java under the JDK (no Android SDK): compiles it with tests/java/VirtualPadTest.java into
build/java-vpad/ and runs the checks (the tap rules shared with shell/web/vpad.ts, scripts/test_vpad.mjs).

    pixi run -e wasm test-vpad-java
"""
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SRC = ROOT / "shell/android/app/src/main/java/dev/ludens/shell/VirtualPad.java"
TEST = ROOT / "tests/java/VirtualPadTest.java"
OUT = ROOT / "build/java-vpad"


def main() -> int:
    javac, java = shutil.which("javac"), shutil.which("java")
    if not javac or not java:
        print("test_virtualpad_java: no JDK (javac and java) on PATH", file=sys.stderr)
        return 2
    OUT.mkdir(parents=True, exist_ok=True)
    subprocess.run([javac, "-d", str(OUT), str(SRC), str(TEST)], check=True)
    return subprocess.run([java, "-cp", str(OUT), "dev.ludens.shell.VirtualPadTest"], check=False).returncode


if __name__ == "__main__":
    sys.exit(main())
