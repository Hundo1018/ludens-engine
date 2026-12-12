#!/usr/bin/env python3
"""Release a game: semantic versions tied to build and format versions, a player-facing changelog, checks before
upload, and one command per store with a dry run (docs/release.md, ludens-engine #160).

    python3 scripts/release.py [--project DIR] status
    python3 scripts/release.py [--project DIR] note TYPE "text" [--internal]     add a changelog entry
    python3 scripts/release.py [--project DIR] cut major|minor|patch|X.Y.Z --build-id ID [--manifest FILE]
    python3 scripts/release.py [--project DIR] check [--manifest A --manifest B] [--no-strict]
    python3 scripts/release.py [--project DIR] submit steam|itch|play [--dry-run]
    python3 scripts/release.py --selftest

The project directory holds `release.toml`:

    [game]
    name = "My Game"
    version_file = "game/version.txt"             # the current version, one line, X.Y.Z
    save_version = "game/my_mode.mojo:SAVE_VERSION"   # file:comptime name, read at `cut`
    scene_version = "build/deps/ludens-core/embed/scene_io.mojo:SCENE_VERSION"   # optional
    assets = "assets/shipped.toml"                 # optional: its `generated` fields answer Steam's AI question (#310)
    compliance = ["web", "android-play"]          # targets checked by `check` (scripts/compliance.py)
    [size]
    web = 33554432                                # bytes, the sum in build/web/MANIFEST.sha256
    [steam]   app_id, depot_id, content = "build/steam", branch = "beta"
    [itch]    target = "user/game", channel = "html5", content = "build/web"
    [play]    package = "dev.example.game", track = "internal", bundle = "build/android/ludens-release.aab"

Changelog entries are files in `changes/unreleased/` (`note` writes them): `type` (added, changed, fixed, removed),
`player` (false for internal entries) and the text. `cut` moves them under `changes/<version>/`, prepends the player
entries to `CHANGELOG.player.md` and appends the release to `releases.json` with the build id, the manifest's hash, the
save and scene versions. A save version lower than the previous release's is refused; a higher one must name the
versions it migrates from in `save_migrates` (default: every earlier one), so a release says which old saves load.
Standard library only."""
import argparse
import hashlib
import io
import json
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import tomllib
from datetime import date
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SEMVER = re.compile(r"^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(?:-([0-9A-Za-z.-]+))?$")
TYPES = ("added", "changed", "fixed", "removed")


def parse_version(v: str) -> tuple:
    m = SEMVER.match(v.strip())
    if not m:
        raise SystemExit(f"release: `{v}` is not a semantic version X.Y.Z[-pre]")
    return int(m.group(1)), int(m.group(2)), int(m.group(3)), m.group(4) or ""


def version_key(v: str) -> tuple:
    a, b, c, pre = parse_version(v)
    return (a, b, c, pre == "", pre)  # a pre-release sorts before its release


def bump(cur: str, how: str) -> str:
    if SEMVER.match(how):
        if version_key(how) <= version_key(cur):
            raise SystemExit(f"release: {how} is not after {cur}")
        return how
    a, b, c, _ = parse_version(cur)
    if how == "major":
        return f"{a + 1}.0.0"
    if how == "minor":
        return f"{a}.{b + 1}.0"
    if how == "patch":
        return f"{a}.{b}.{c + 1}"
    raise SystemExit(f"release: cut needs major, minor, patch or X.Y.Z, got {how}")


class Project:
    def __init__(self, d: Path):
        self.d = d
        f = d / "release.toml"
        if not f.exists():
            raise SystemExit(f"release: no release.toml in {d}")
        self.cfg = tomllib.loads(f.read_text())
        self.game = self.cfg.get("game", {})

    def path(self, rel: str) -> Path:
        return self.d / rel

    def version(self) -> str:
        v = self.path(self.game.get("version_file", "version.txt")).read_text().strip()
        parse_version(v)
        return v

    def releases(self) -> list:
        f = self.path("releases.json")
        return json.loads(f.read_text()) if f.exists() else []

    def comptime(self, key: str) -> int | None:
        spec = self.game.get(key)
        if not spec:
            return None
        file, name = spec.rsplit(":", 1)
        m = re.search(rf"^comptime {re.escape(name)}(?:: Int)? = (\d+)", self.path(file).read_text(), re.M)
        if not m:
            raise SystemExit(f"release: no `comptime {name} = N` in {file}")
        return int(m.group(1))

    def unreleased(self) -> list:
        d = self.path("changes/unreleased")
        out = []
        for f in sorted(d.glob("*.toml")) if d.exists() else []:
            e = tomllib.loads(f.read_text())
            e["file"] = f
            out.append(e)
        return out


def cmd_note(p: Project, a) -> int:
    if a.type not in TYPES:
        raise SystemExit(f"release: type must be one of {TYPES}")
    d = p.path("changes/unreleased")
    d.mkdir(parents=True, exist_ok=True)
    n = len(list(d.glob("*.toml"))) + 1
    slug = re.sub(r"[^a-z0-9]+", "-", a.text.lower()).strip("-")[:40] or "entry"
    f = d / f"{n:03d}-{slug}.toml"
    f.write_text(f'type = "{a.type}"\nplayer = {"false" if a.internal else "true"}\ntext = {json.dumps(a.text)}\n')
    print(f"release: {f.relative_to(p.d)}")
    return 0


def manifest_hash(f: Path) -> tuple[str, int]:
    data = f.read_bytes()
    total = sum(int(line.split("  ")[1]) for line in data.decode().splitlines() if line.strip())
    return hashlib.sha256(data).hexdigest(), total


def cmd_cut(p: Project, a) -> int:
    cur = p.version()
    rel = p.releases()
    new = bump(cur, a.how) if rel else (cur if a.how == cur else bump(cur, a.how))
    entries = p.unreleased()
    if not entries:
        raise SystemExit("release: no changelog entries in changes/unreleased/ (release.py note ...)")
    save = p.comptime("save_version")
    scene = p.comptime("scene_version")
    prev_saves = sorted({r["save_version"] for r in rel if r.get("save_version") is not None})
    if save is not None and prev_saves and save < prev_saves[-1]:
        raise SystemExit(f"release: save version {save} is lower than the last release's {prev_saves[-1]}")
    migrates = p.game.get("save_migrates", prev_saves)
    missing = [v for v in prev_saves if v != save and v not in migrates]
    if missing:
        raise SystemExit(f"release: save versions {missing} of earlier releases are not in save_migrates: old saves would not load")
    mh, size = manifest_hash(Path(a.manifest)) if a.manifest else ("", 0)
    record = {"version": new, "date": a.date or date.today().isoformat(), "build_id": a.build_id, "manifest_sha256": mh,
              "size": size, "save_version": save, "scene_version": scene,
              "loads_saves": sorted(set(migrates) | ({save} if save is not None else set())),
              "entries": len(entries)}
    # changelog: player entries, grouped by type
    lines = [f"## {new} ({record['date']})", ""]
    for t in TYPES:
        items = [e["text"] for e in entries if e.get("type") == t and e.get("player", True)]
        if items:
            lines += [f"### {t.capitalize()}", ""] + [f"- {x}" for x in items] + [""]
    log = p.path("CHANGELOG.player.md")
    old = log.read_text() if log.exists() else "# Changes\n\n"
    head, _, rest = old.partition("\n\n")
    log.write_text(head + "\n\n" + "\n".join(lines) + "\n" + rest)
    dest = p.path(f"changes/{new}")
    dest.mkdir(parents=True, exist_ok=True)
    for e in entries:
        shutil.move(str(e["file"]), dest / e["file"].name)
    p.path("releases.json").write_text(json.dumps(rel + [record], indent=1) + "\n")
    p.path(p.game.get("version_file", "version.txt")).write_text(new + "\n")
    print(f"release: {new}: {len(entries)} entries, save version {save}, loads saves {record['loads_saves']}, build {a.build_id}")
    return 0


def cmd_check(p: Project, a) -> int:
    probs, notes = [], []
    v = p.version()
    rel = p.releases()
    if not rel or rel[-1]["version"] != v:
        probs.append(f"version {v} has no release record: run `cut` first")
    if len(a.manifest or []) == 2:
        h1, h2 = (manifest_hash(Path(m))[0] for m in a.manifest)
        if h1 != h2:
            a_lines = set(Path(a.manifest[0]).read_text().splitlines())
            diff = [ln.split("  ")[-1] for ln in Path(a.manifest[1]).read_text().splitlines() if ln not in a_lines]
            probs.append(f"two builds differ (not reproducible): {diff[:5]}")
        else:
            notes.append("two builds have the same manifest")
    elif a.manifest:
        probs.append("--manifest needs two files: the two builds to compare")
    for name, limit in p.cfg.get("size", {}).items():
        m = p.path(f"build/{name}/MANIFEST.sha256")
        if m.exists():
            _, size = manifest_hash(m)
            (probs if size > limit else notes).append(f"{name} build {size} bytes, budget {limit}")
        else:
            probs.append(f"no build/{name}/MANIFEST.sha256 to check the size budget against")
    for target in p.game.get("compliance", []):
        cmd = [sys.executable, str(ROOT / "scripts/compliance.py"), "--root", str(p.d if (p.d / "compliance").exists() else ROOT),
               "check", target] + ([] if a.no_strict else ["--strict", "--signoff", str(p.path("compliance/signoff.toml"))])
        r = subprocess.run(cmd, capture_output=True, text=True, check=False)
        last = (r.stdout.strip().splitlines() or ["?"])[-1]
        (probs if r.returncode else notes).append(f"compliance: {last}")
    shipped = p.path(p.game.get("assets", "assets/shipped.toml"))
    if shipped.exists():
        sys.path.insert(0, str(ROOT / "scripts"))
        import third_party
        lines, unknown = third_party.ai_disclosure(shipped)
        notes += [f"AI content (Steam's disclosure): {ln}" for ln in lines if not ln.startswith("not recorded")]
        if unknown:
            (probs if "steam" in p.cfg else notes).append(f"AI content not recorded for: {', '.join(unknown)} "
                                                          "(`generated` in the asset list; Steam asks)")
    else:
        notes.append(f"no asset list at {shipped.name}: the AI content question is not answered")
    for n in notes:
        print(f"  [ok]   {n}")
    for q in probs:
        print(f"  [FAIL] {q}")
    print(f"release check {v}: {'ready' if not probs else str(len(probs)) + ' problem(s)'}")
    return 1 if probs else 0


def steam_vdf(p: Project, version: str) -> dict[str, str]:
    s = p.cfg["steam"]
    content = str(p.path(s.get("content", "build/steam")))
    app = (f'"AppBuild"\n{{\n\t"AppID" "{s["app_id"]}"\n\t"Desc" "{p.game.get("name", "")} {version}"\n'
           f'\t"ContentRoot" "{content}"\n\t"BuildOutput" "{p.path("build/steam-output")}"\n'
           f'\t"SetLive" "{s.get("branch", "")}"\n\t"Depots"\n\t{{\n\t\t"{s["depot_id"]}" "depot_{s["depot_id"]}.vdf"\n\t}}\n}}\n')
    depot = (f'"DepotBuild"\n{{\n\t"DepotID" "{s["depot_id"]}"\n\t"FileMapping"\n\t{{\n\t\t"LocalPath" "*"\n'
             f'\t\t"DepotPath" "."\n\t\t"Recursive" "1"\n\t}}\n}}\n')
    return {"app_build.vdf": app, f"depot_{s['depot_id']}.vdf": depot}


def submit_plan(p: Project, store: str, version: str) -> tuple[list[list[str]], dict[str, str]]:
    """The commands to run and the files to write, for `store`."""
    if store not in p.cfg:
        raise SystemExit(f"release: release.toml has no [{store}]")
    if store == "steam":
        files = steam_vdf(p, version)
        out = p.path("build/steam-scripts")
        return [["steamcmd", "+login", "$STEAM_USER", "+run_app_build", str(out / "app_build.vdf"), "+quit"]], \
            {str(out / k): v for k, v in files.items()}
    if store == "itch":
        s = p.cfg["itch"]
        return [["butler", "push", str(p.path(s.get("content", "build/web"))), f"{s['target']}:{s.get('channel', 'html5')}",
                 "--userversion", version]], {}
    s = p.cfg["play"]
    base = f"https://androidpublisher.googleapis.com/androidpublisher/v3/applications/{s['package']}"
    up = f"https://androidpublisher.googleapis.com/upload/androidpublisher/v3/applications/{s['package']}"
    return [["POST", f"{base}/edits"],
            ["POST", f"{up}/edits/$EDIT/bundles?uploadType=media", str(p.path(s.get("bundle", "build/android/ludens-release.aab")))],
            ["PUT", f"{base}/edits/$EDIT/tracks/{s.get('track', 'internal')}",
             json.dumps({"releases": [{"name": version, "versionCodes": ["$VERSION_CODE"], "status": "completed"}]})],
            ["POST", f"{base}/edits/$EDIT:commit"]], {}


def play_upload(plan: list[list[str]], token: str) -> int:
    import urllib.request

    def call(method: str, url: str, body: bytes | None, ctype: str) -> dict:
        req = urllib.request.Request(url, data=body, method=method,
                                     headers={"Authorization": f"Bearer {token}", "Content-Type": ctype})
        with urllib.request.urlopen(req) as r:
            return json.loads(r.read() or b"{}")

    edit = call("POST", plan[0][1], b"{}", "application/json")["id"]
    bundle = call("POST", plan[1][1].replace("$EDIT", edit), Path(plan[1][2]).read_bytes(), "application/octet-stream")
    track = plan[2][2].replace("$VERSION_CODE", str(bundle["versionCode"]))
    call("PUT", plan[2][1].replace("$EDIT", edit), track.encode(), "application/json")
    call("POST", plan[3][1].replace("$EDIT", edit), b"", "application/json")
    print(f"release: play: version code {bundle['versionCode']} on the {json.loads(track)['releases'][0]['name']} track")
    return 0


def cmd_submit(p: Project, a) -> int:
    v = p.version()
    rel = p.releases()
    if not rel or rel[-1]["version"] != v:
        raise SystemExit(f"release: {v} is not cut (no record in releases.json)")
    cmds, files = submit_plan(p, a.store, v)
    for f, text in files.items():
        Path(f).parent.mkdir(parents=True, exist_ok=True)
        Path(f).write_text(text)
        print(f"release: wrote {f}")
    for c in cmds:
        print("release: " + ("would run: " if a.dry_run else "run: ") + " ".join(shlex.quote(x) for x in c))
    if a.dry_run:
        return 0
    if a.store == "play":
        import os
        token = os.environ.get("LUDENS_PLAY_ACCESS_TOKEN")
        if not token:
            raise SystemExit("release: play needs LUDENS_PLAY_ACCESS_TOKEN (gcloud auth print-access-token for the publisher account)")
        return play_upload(cmds, token)
    tool = cmds[0][0]
    if not shutil.which(tool):
        raise SystemExit(f"release: {tool} is not on PATH")
    import os
    return subprocess.run([os.path.expandvars(x) for x in cmds[0]], check=False).returncode


def cmd_status(p: Project, a) -> int:
    rel = p.releases()
    print(json.dumps({"version": p.version(), "released": [r["version"] for r in rel],
                      "unreleased_entries": len(p.unreleased()), "save_version": p.comptime("save_version")}))
    return 0


def selftest() -> int:
    fails = []
    count = [0]

    def expect(cond, msg):
        count[0] += 1
        if not cond:
            fails.append(msg)

    with tempfile.TemporaryDirectory() as d:
        r = Path(d)
        (r / "game").mkdir()
        (r / "game/version.txt").write_text("0.9.0\n")
        (r / "game/mode.mojo").write_text("comptime SAVE_VERSION = 2\n")
        (r / "release.toml").write_text(
            '[game]\nname = "Test"\nversion_file = "game/version.txt"\nsave_version = "game/mode.mojo:SAVE_VERSION"\n'
            '[size]\nweb = 1000\n[steam]\napp_id = 480\ndepot_id = 481\nbranch = "beta"\n'
            '[itch]\ntarget = "me/test"\n[play]\npackage = "dev.test.game"\n')
        p = Project(r)
        ns = argparse.Namespace
        cmd_note(p, ns(type="added", text="Double jump", internal=False))
        cmd_note(p, ns(type="fixed", text="Falling through the bridge", internal=False))
        cmd_note(p, ns(type="changed", text="Refactor the save writer", internal=True))
        (r / "build/web").mkdir(parents=True)
        (r / "build/web/MANIFEST.sha256").write_text("aa  600  app.wasm\nbb  300  index.html\n")
        cmd_cut(p, ns(how="minor", build_id="abc123", manifest=str(r / "build/web/MANIFEST.sha256"), date="2026-12-08"))
        expect(p.version() == "0.10.0", f"minor bump 0.9.0 -> 0.10.0, got {p.version()}")
        log = (r / "CHANGELOG.player.md").read_text()
        expect("## 0.10.0 (2026-12-08)" in log and "- Double jump" in log and "- Falling through the bridge" in log, "player entries in the changelog")
        expect("Refactor" not in log, "an internal entry stays out of the player changelog")
        rec = p.releases()[-1]
        expect(rec["save_version"] == 2 and rec["size"] == 900 and rec["build_id"] == "abc123", f"release record {rec}")
        expect(len(list((r / "changes/0.10.0").glob("*.toml"))) == 3, "entries moved under the version")
        expect(cmd_check(p, ns(manifest=None, no_strict=True)) == 0, "check passes: record, size 900 <= 1000")
        # #310: the asset list's `generated` fields answer Steam's AI question; [steam] is set, so a missing one fails
        (r / "assets").mkdir()
        entry = '[[asset]]\nbuilt = "art/*.png"\nwhat = "w"\nsource = "s"\nlicense = "MIT"\ncopyright = "c"\nlicense_file = "LICENSE"\n'
        (r / "assets/shipped.toml").write_text(entry)
        expect(cmd_check(p, ns(manifest=None, no_strict=True)) == 1, "check fails when an asset entry does not say how it was made")
        (r / "assets/shipped.toml").write_text(entry + 'generated = "pre"\n')
        import contextlib
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            rc = cmd_check(p, ns(manifest=None, no_strict=True))
        expect(rc == 0 and "pre-generated AI content: yes: art/*.png" in buf.getvalue(), f"check prints the answer: {buf.getvalue()!r}")
        (r / "build/web/MANIFEST.sha256").write_text("aa  900  app.wasm\nbb  300  index.html\n")
        expect(cmd_check(p, ns(manifest=None, no_strict=True)) == 1, "check fails over the size budget")
        m2 = r / "m2"
        m2.write_text("ac  900  app.wasm\nbb  300  index.html\n")
        expect(cmd_check(p, ns(manifest=[str(r / "build/web/MANIFEST.sha256"), str(m2)], no_strict=True)) == 1,
               "check fails when two builds differ")
        # save version going down, and a save version not migrated
        (r / "game/mode.mojo").write_text("comptime SAVE_VERSION = 1\n")
        cmd_note(p, ns(type="fixed", text="x", internal=False))
        try:
            cmd_cut(p, ns(how="patch", build_id="d", manifest=None, date=None))
            expect(False, "a lower save version is refused")
        except SystemExit as e:
            expect("lower" in str(e), f"lower save version message: {e}")
        (r / "game/mode.mojo").write_text("comptime SAVE_VERSION = 3\n")
        (r / "release.toml").write_text((r / "release.toml").read_text().replace('[size]', 'save_migrates = []\n[size]'))
        try:
            cmd_cut(Project(r), ns(how="patch", build_id="d", manifest=None, date=None))
            expect(False, "an unmigrated save version is refused")
        except SystemExit as e:
            expect("save_migrates" in str(e), f"unmigrated message: {e}")
        expect(bump("1.2.3", "major") == "2.0.0" and bump("1.2.3", "patch") == "1.2.4" and bump("1.2.3", "1.3.0-rc.1") == "1.3.0-rc.1",
               "bumps")
        expect(version_key("1.3.0-rc.1") < version_key("1.3.0"), "a pre-release sorts before its release")
        cmds, files = submit_plan(p, "steam", "0.10.0")
        vdf = next(v for k, v in files.items() if k.endswith("app_build.vdf"))
        expect('"AppID" "480"' in vdf and '"SetLive" "beta"' in vdf and '"481" "depot_481.vdf"' in vdf, "steam app build script")
        expect(cmds[0][:2] == ["steamcmd", "+login"], "steamcmd command")
        cmds, _ = submit_plan(p, "itch", "0.10.0")
        expect(cmds[0][0] == "butler" and "me/test:html5" in cmds[0] and cmds[0][-1] == "0.10.0", f"butler command {cmds}")
        cmds, _ = submit_plan(p, "play", "0.10.0")
        expect(len(cmds) == 4 and cmds[0][1].endswith("/applications/dev.test.game/edits") and cmds[3][1].endswith(":commit"),
               "play: edit, upload, track, commit")
        expect(cmd_submit(p, ns(store="itch", dry_run=True)) == 0, "a dry run runs nothing and exits 0")
    for f in fails:
        print("release selftest FAIL:", f)
    print(f"release selftest: {count[0] - len(fails)}/{count[0]}")
    return 1 if fails else 0


def main(argv: list[str]) -> int:
    if argv == ["--selftest"]:
        return selftest()
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--project", type=Path, default=Path.cwd())
    sp = ap.add_subparsers(dest="cmd", required=True)
    sp.add_parser("status")
    n = sp.add_parser("note")
    n.add_argument("type", choices=TYPES)
    n.add_argument("text")
    n.add_argument("--internal", action="store_true", help="kept out of the player changelog")
    c = sp.add_parser("cut")
    c.add_argument("how")
    c.add_argument("--build-id", required=True)
    c.add_argument("--manifest")
    c.add_argument("--date")
    k = sp.add_parser("check")
    k.add_argument("--manifest", action="append")
    k.add_argument("--no-strict", action="store_true", help="manual compliance items may be unsigned (a rehearsal)")
    s = sp.add_parser("submit")
    s.add_argument("store", choices=("steam", "itch", "play"))
    s.add_argument("--dry-run", action="store_true")
    a = ap.parse_args(argv)
    p = Project(a.project.resolve())
    return {"status": cmd_status, "note": cmd_note, "cut": cmd_cut, "check": cmd_check, "submit": cmd_submit}[a.cmd](p, a)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
