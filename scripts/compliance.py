#!/usr/bin/env python3
"""Compliance checklists per release target (docs/compliance.md, ludens-engine #159).

    python3 scripts/compliance.py check TARGET [--signoff FILE] [--root DIR]   run the automatic items, list the manual ones
    python3 scripts/compliance.py privacy [--json]                            the privacy inventory, for store forms
    python3 scripts/compliance.py list                                        targets and item counts
    python3 scripts/compliance.py --selftest

Checklists are data: compliance/<target>.toml, plus the files they `include`. An item is `auto` (a function below,
named by `check`, decides) or `manual` (a person signs it off in the signoff file: `[signoff."<item id>"]` with `by`,
`date` and `version`). `check` exits 1 if an automatic item fails; with `--strict` also if a manual item is not signed
off. The automatic checks read this repository's sources: they confirm a property is in place (the code path and the
test that exercises it), they do not run the game; the tests themselves run in their own CI steps.
Standard library only (tomllib)."""
import argparse
import json
import re
import sys
import tempfile
import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def load_target(root: Path, name: str) -> dict:
    path = root / "compliance" / f"{name}.toml"
    if not path.exists():
        raise SystemExit(f"compliance: no target {name} ({path})")
    t = tomllib.loads(path.read_text())
    items = []
    for inc in t.get("include", []):
        items += tomllib.loads((root / "compliance" / f"{inc}.toml").read_text()).get("item", [])
    items += t.get("item", [])
    ids = [i["id"] for i in items]
    dup = {i for i in ids if ids.count(i) > 1}
    if dup:
        raise SystemExit(f"compliance: {name}: item ids twice: {sorted(dup)}")
    for i in items:
        if i.get("kind") not in ("auto", "manual"):
            raise SystemExit(f"compliance: {name}: item {i['id']}: kind must be auto or manual")
        if i["kind"] == "auto" and i.get("check") not in CHECKS:
            raise SystemExit(f"compliance: {name}: item {i['id']}: no check named {i.get('check')!r}")
    t["items"] = items
    return t


def _read(root: Path, rel: str) -> str:
    p = root / rel
    return p.read_text() if p.exists() else ""


# --- automatic checks: (root, target) -> (ok, detail)

def telemetry_opt_in(root: Path, t: dict) -> tuple[bool, str]:
    src = _read(root, "platform/telemetry.mojo")
    m = re.search(r"def record\(.*?\n(.*?)\n    def ", src, re.S)
    gate = bool(m) and "if self._state != Consent.granted:" in m.group(1).split("\n")[1]
    test = _read(root, "tests/platform_telemetry.mojo")
    tested = "tel.withdraw()" in test and "Recorded.no_consent" in test
    if not gate:
        return False, "Telemetry.record does not refuse events before consent as its first statement"
    if not tested:
        return False, "tests/platform_telemetry.mojo does not test withdrawal and refusal"
    return True, "record() refuses without consent first; tests/platform_telemetry.mojo covers withdraw and refusal"


def telemetry_numbers_only(root: Path, t: dict) -> tuple[bool, str]:
    src = _read(root, "platform/telemetry.mojo")
    m = re.search(r"struct TelEvent\(.*?\):\n((?:    var .*\n)+)", src)
    if not m:
        return False, "struct TelEvent not found"
    fields = re.findall(r"var (\w+): (.+)", m.group(1))
    bad = [f"{n}: {ty}" for n, ty in fields if ty.strip() not in ("Int", "List[Int]")]
    return (not bad, f"TelEvent fields {[n for n, _ in fields]}" + (f"; not numbers: {bad}" if bad else ", all integers"))


def privacy_inventory(root: Path, t: dict) -> tuple[bool, str]:
    inv = tomllib.loads(_read(root, "compliance/privacy.toml"))
    kinds = re.findall(r"^comptime (EV_\w+): Int = (\d+)", _read(root, "platform/telemetry.mojo"), re.M)
    kinds = [k for k, v in kinds if k != "EV_GAME_FIRST"]
    missing = [k for k in kinds if k not in inv.get("telemetry", {})]
    listed = {s["file"] for s in inv.get("service", [])} | set(inv.get("local", {}))
    files = sorted(str(p.relative_to(root)) for p in (root / "platform").glob("*.mojo"))
    unlisted = [f for f in files if f not in listed]
    gone = sorted(f for f in listed if not (root / f).exists())
    problems = []
    if missing:
        problems.append(f"telemetry kinds not described: {missing}")
    if unlisted:
        problems.append(f"platform files not in [[service]] or [local]: {unlisted}")
    if gone:
        problems.append(f"listed files that do not exist: {gone}")
    return (not problems, "; ".join(problems) or f"{len(kinds)} event kinds, {len(files)} platform files, all described")


URL = re.compile(r"\b(?:https?|wss?)://([A-Za-z0-9.\-]+)")


def network_hosts(root: Path, t: dict) -> tuple[bool, str]:
    allowed = set(t.get("hosts", []))
    seen: dict[str, list[str]] = {}
    # A target scans the shells it ships (`shells` in its file); by default both.
    for base in t.get("shells", ["shell/web", "shell/android/app/src/main"]):
        for p in sorted((root / base).rglob("*")):
            if p.suffix not in (".ts", ".mjs", ".js", ".html", ".java", ".kt", ".xml", ".c"):
                continue
            for n, line in enumerate(p.read_text(errors="replace").splitlines(), 1):
                for host in URL.findall(line):
                    host = host.rstrip(".")  # the full stop of a sentence that ends with a URL
                    if host in ("schemas.android.com", "www.w3.org"):  # XML namespaces, not requests
                        continue
                    seen.setdefault(host, []).append(f"{p.relative_to(root)}:{n}")
    bad = {h: w[:3] for h, w in seen.items() if h not in allowed}
    if bad:
        return False, "hosts not listed in the target: " + json.dumps(bad)
    return True, f"hosts in the shells: {sorted(seen) or 'none'}"


def web_same_origin(root: Path, t: dict) -> tuple[bool, str]:
    bad = []
    for p in sorted((root / "shell/web").glob("*")):
        if p.suffix not in (".html", ".ts", ".mjs", ".js"):
            continue
        for n, line in enumerate(p.read_text(errors="replace").splitlines(), 1):
            if re.search(r"""(src|href)\s*=\s*["']https?://|import\s.*from\s+["']https?://|fetch\(\s*["']https?://""", line):
                bad.append(f"{p.relative_to(root)}:{n}")
    return (not bad, f"cross-origin loads: {bad}" if bad else "no script, style, import or fetch from another origin")


def text_scale(root: Path, t: dict) -> tuple[bool, str]:
    m = re.search(r"comptime TEXT_SCALE_MAX = (\d+)", _read(root, "game/access.mojo"))
    top = int(m.group(1)) if m else 0
    test = _read(root, "tests/access_app.mojo")
    tested = re.search(r"for pct in \[[^\]]*\b" + str(top) + r"\]", test) is not None
    if top < 200:
        return False, f"TEXT_SCALE_MAX is {top} %, below 200 %"
    return (tested, f"TEXT_SCALE_MAX {top} %; tests/access_app.mojo draws the HUD at it" if tested
            else f"TEXT_SCALE_MAX {top} % but tests/access_app.mojo does not draw at it")


def rebinding(root: Path, t: dict) -> tuple[bool, str]:
    test = _read(root, "tests/action_map.mojo")
    ok = ".rebind(" in test and "profile" in test
    return ok, "tests/action_map.mojo rebinds and saves the profile" if ok else "no rebinding test found"


def _manifest(root: Path) -> str:
    return _read(root, "shell/android/app/src/main/AndroidManifest.xml")


def android_target_sdk(root: Path, t: dict) -> tuple[bool, str]:
    m = re.search(r"targetSdk\s*=\s*(\d+)", _read(root, "shell/android/app/build.gradle.kts"))
    have, need = (int(m.group(1)) if m else 0), int(t.get("min_target_sdk", 0))
    return have >= need, f"targetSdk {have}, Play needs {need}"


def android_permissions(root: Path, t: dict) -> tuple[bool, str]:
    perms = re.findall(r'uses-permission android:name="([^"]+)"', _manifest(root))
    reasons = t.get("permissions", {})
    bad = [p for p in perms if not reasons.get(p)]
    extra = [p for p in reasons if p not in perms]
    detail = f"{len(perms)} permissions"
    if bad:
        detail += f"; no reason given: {bad}"
    if extra:
        detail += f"; listed but not in the manifest: {extra}"
    return not bad and not extra, detail


def android_app_storage(root: Path, t: dict) -> tuple[bool, str]:
    bad = []
    for p in sorted((root / "shell/android").rglob("*")):
        if p.suffix not in (".java", ".kt", ".c", ".xml"):
            continue
        for n, line in enumerate(p.read_text(errors="replace").splitlines(), 1):
            if re.search(r"getExternalStorage|getExternalFilesDir|Environment\.DIRECTORY|/sdcard|WRITE_EXTERNAL_STORAGE|"
                         r"READ_EXTERNAL_STORAGE|MANAGE_EXTERNAL_STORAGE", line):
                bad.append(f"{p.relative_to(root)}:{n}")
    return (not bad, f"external storage used at {bad}" if bad else "no external-storage API or permission")


def licenses_screen(root: Path, t: dict) -> tuple[bool, str]:
    """Google asks an app that uses Play services to show the open-source notices inside the app (#370): the screen
    exists (ui/licenses.mojo), the module exports the calls that feed and open it, and both shells load the notices."""
    need = [
        ("ui/licenses.mojo", "struct LicensesView"),
        ("app/main.mojo", "def app_load_notices("),
        ("app/main.mojo", "def app_licenses("),
        ("shell/native/w2c_android.c", "app_load_notices"),
        ("shell/native/w2c_android.c", "THIRD_PARTY_NOTICES.txt"),
        ("shell/web/app.ts", "app_load_notices"),
        ("scripts/android_apk.py", "def check_licenses("),
    ]
    missing = [f"{f}: `{w}`" for f, w in need if w not in _read(root, f)]
    return not missing, f"missing {missing}" if missing else "the licenses screen, its exports, both shells load the notices, the emulator check"


CHECKS = {f.__name__: f for f in (telemetry_opt_in, telemetry_numbers_only, privacy_inventory, network_hosts,
                                   web_same_origin, text_scale, rebinding, android_target_sdk, android_permissions,
                                   android_app_storage, licenses_screen)}


def run_check(root: Path, name: str, signoff: Path, strict: bool) -> int:
    t = load_target(root, name)
    signed = tomllib.loads(signoff.read_text()).get("signoff", {}) if signoff.exists() else {}
    failed = unsigned = 0
    for it in t["items"]:
        if it["kind"] == "auto":
            ok, detail = CHECKS[it["check"]](root, t)
            failed += not ok
            print(f"  [{'PASS' if ok else 'FAIL'}] {it['id']}: {detail}")
        else:
            s = signed.get(it["id"])
            if s and all(s.get(k) for k in ("by", "date", "version")):
                print(f"  [SIGNED] {it['id']}: {s['by']}, {s['date']}, version {s['version']}")
            else:
                unsigned += 1
                print(f"  [TODO] {it['id']}: {it['title']}")
    auto = sum(1 for i in t["items"] if i["kind"] == "auto")
    print(f"compliance {name}: {auto - failed}/{auto} automatic items pass, "
          f"{len(t['items']) - auto - unsigned}/{len(t['items']) - auto} manual items signed off")
    return 1 if failed or (strict and unsigned) else 0


def privacy(root: Path) -> dict:
    inv = tomllib.loads(_read(root, "compliance/privacy.toml"))
    tel = inv["telemetry"]
    kinds = {k: v for k, v in tel.items() if k.startswith("EV_")}
    rows = [{"data": f"telemetry {k}: {v}", "destination": tel["destination"], "basis": tel["basis"],
             "identifier": tel["identifier"], "third_party": ""} for k, v in kinds.items()]
    rows += [{"data": s["data"], "destination": s["destination"], "basis": s["basis"], "identifier": "",
              "third_party": s.get("third_party", ""), "source": s["file"]} for s in inv.get("service", [])]
    return {"rows": rows, "local": inv.get("local", {})}


def selftest() -> int:
    fails = []
    with tempfile.TemporaryDirectory() as d:
        r = Path(d)
        (r / "compliance").mkdir()
        (r / "platform").mkdir()
        (r / "shell/web").mkdir(parents=True)
        (r / "shell/android/app/src/main").mkdir(parents=True)
        (r / "compliance/common.toml").write_text('[[item]]\nid = "a"\ntitle = "t"\nkind = "auto"\ncheck = "network_hosts"\n'
                                                  '[[item]]\nid = "m"\ntitle = "sign me"\nkind = "manual"\n')
        (r / "compliance/x.toml").write_text('name = "x"\ninclude = ["common"]\nhosts = ["ok.example"]\n')
        (r / "shell/web/a.ts").write_text('const u = "wss://ok.example/x";\nfetch("https://evil.example/t");\n'
                                          '// a sentence that ends at http://ok.example.\n')
        (r / "platform/telemetry.mojo").write_text("comptime EV_A: Int = 1\ncomptime EV_GAME_FIRST: Int = 256\n")
        (r / "platform/new.mojo").write_text("")
        (r / "compliance/privacy.toml").write_text('[telemetry]\nEV_A = "a"\n[local]\n"platform/telemetry.mojo" = "x"\n')
        ok, detail = network_hosts(r, load_target(r, "x"))
        if ok or "evil.example" not in detail or "ok.example" in detail:
            fails.append("network_hosts flags only the unlisted host: " + detail)
        ok, detail = privacy_inventory(r, {})
        if ok or "platform/new.mojo" not in detail:
            fails.append("privacy_inventory flags an unlisted platform file: " + detail)
        signoff = r / "s.toml"
        signoff.write_text('[signoff.m]\nby = "QA"\ndate = "2026-12-08"\nversion = "1.0.0"\n')
        if run_check(r, "x", signoff, strict=True) != 1:
            fails.append("a failing automatic item fails the run")
        (r / "shell/web/a.ts").write_text('const u = "wss://ok.example/x";\n')
        if run_check(r, "x", signoff, strict=True) != 0:
            fails.append("all pass and signed: exit 0")
        signoff.write_text("")
        if run_check(r, "x", signoff, strict=True) != 1 or run_check(r, "x", signoff, strict=False) != 0:
            fails.append("an unsigned manual item fails only with --strict")
    for f in fails:
        print("compliance selftest FAIL:", f)
    print(f"compliance selftest: {5 - len(fails)}/5")
    return 1 if fails else 0


def main(argv: list[str]) -> int:
    if argv == ["--selftest"]:
        return selftest()
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--root", type=Path, default=ROOT)
    sub = ap.add_subparsers(dest="cmd", required=True)
    c = sub.add_parser("check")
    c.add_argument("target")
    c.add_argument("--signoff", type=Path)
    c.add_argument("--strict", action="store_true", help="also fail on manual items not signed off")
    p = sub.add_parser("privacy")
    p.add_argument("--json", action="store_true")
    sub.add_parser("list")
    a = ap.parse_args(argv)
    if a.cmd == "check":
        return run_check(a.root, a.target, a.signoff or a.root / "compliance" / "signoff.toml", a.strict)
    if a.cmd == "privacy":
        inv = privacy(a.root)
        if a.json:
            print(json.dumps(inv, indent=1))
        else:
            print("| data | sent to | basis | third party |\n|---|---|---|---|")
            for r in inv["rows"]:
                print(f"| {r['data']} | {r['destination']} | {r['basis']} | {r['third_party']} |")
        return 0
    for f in sorted((a.root / "compliance").glob("*.toml")):
        if f.stem in ("common", "privacy", "signoff", "rating"):
            continue
        t = load_target(a.root, f.stem)
        auto = sum(1 for i in t["items"] if i["kind"] == "auto")
        print(f"{f.stem}: {len(t['items'])} items, {auto} automatic, {len(t['items']) - auto} manual")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
