#!/usr/bin/env python3
"""Third-party notices for what a build ships: the web site and the Android APK / AAB (docs/third-party.md).

Every build that leaves this repository carries THIRD_PARTY_NOTICES.txt beside the game: the license and copyright
notice of each component compiled or copied into it. The web site gets the components of the wasm module and its
JavaScript; the APK adds what the Android shell links: the wasm2c runtime, simde, wgpu-native and its Rust crates, and
the Maven libraries Gradle resolves (AndroidX, Google Play), including the open-source notices Google ships inside
its AARs (`third_party_licenses.txt`).

    python3 scripts/third_party.py web OUT_DIR                  write OUT_DIR/THIRD_PARTY_NOTICES.txt (build_web.py)
    python3 scripts/third_party.py android OUT_DIR --maven DEPS  the same for the APK (android_apk.py); DEPS is the
                                                                 output of `gradle :app:ludensDeps` (DEP g:a:v lines)
    python3 scripts/third_party.py crates WGPU_NATIVE_CHECKOUT   regenerate shell/android/licenses/wgpu-native.txt from
                                                                 `cargo metadata` of a wgpu-native checkout at the pin
    python3 scripts/third_party.py web OUT_DIR --deps DIR       the same from a game's repository: DIR holds the
                                                                 exported ludens-core, wgpu-mojo and miniaudio-mojo
                                                                 (ludens-playground: build/deps)
    python3 scripts/third_party.py --built DIR [--android]       problems with the notices in a built directory
    python3 scripts/third_party.py --assets FILE ...             with web / android / --built: the asset list to use
                                                                 (default assets/shipped.toml; a game passes its own)
    python3 scripts/third_party.py --check                       the committed crate notices match the wgpu-native pin
    python3 scripts/third_party.py --selftest                    no network: the text assembly on small inputs

Game assets (#219): every asset file in the build (an extension in ASSET_EXT: fonts, sounds, pictures, meshes) must
match an entry of assets/shipped.toml (`built` glob, `what`, `source`, `license`, `copyright`, `license_file`); the
notices list each file with its license and attribution and carry each license text once. A file with no entry, or an
entry with an empty or missing field, fails the build (`check_assets`, called by build_web.py and android_apk.py).

Standard library only. Maven files are read from Gradle's cache when present, otherwise downloaded once into
build/notices/ (Google's Maven, then Maven Central)."""
import argparse
import hashlib
import io
import json
import re
import subprocess
import sys
import tomllib
import urllib.request
import zipfile
from pathlib import Path
from xml.etree import ElementTree

ROOT = Path(__file__).resolve().parent.parent
DEPS = ROOT / "build/deps"
CACHE = ROOT / "build/notices"
APACHE = ROOT / "assets/licenses/Apache-2.0.txt"
CRATES = ROOT / "shell/android/licenses/wgpu-native.txt"
NAME = "THIRD_PARTY_NOTICES.txt"
GOOGLE = "https://dl.google.com/dl/android/maven2/"
CENTRAL = "https://repo.maven.apache.org/maven2/"
GRADLE_CACHE = Path.home() / ".gradle/caches/modules-2/files-2.1"
ANDROID_TARGETS = ("aarch64-linux-android", "x86_64-linux-android")  # the APK's two ABIs (android_apk.WGPU_ANDROID)
RULE = "=" * 100
ASSETS = ROOT / "assets/shipped.toml"
ASSET_FIELDS = ("built", "what", "source", "license", "copyright", "license_file")
ASSET_EXT = {".lfont", ".lsound", ".music", ".ltexture", ".lcharacter", ".lsprite", ".lmesh", ".png", ".jpg", ".jpeg",
             ".webp", ".ico", ".gif", ".wav", ".ogg", ".mp3", ".flac", ".ttf", ".otf", ".woff", ".woff2", ".glb", ".gltf"}

# Components of every build, in the order they are listed. `files` are read relative to ROOT; the first that exists is
# used. A component whose license is Apache-2.0 gets the license text once, at the end of the notices.
WEB = [
    {"name": "ludens-engine", "license": "MIT", "url": "https://github.com/Hundo1018/ludens-engine",
     "files": ["LICENSE"], "what": "the game shell, renderer, UI and game systems (compiled into the wasm module)"},
    {"name": "ludens-core", "license": "MIT OR Apache-2.0 (used under MIT)", "url": "https://github.com/Hundo1018/ludens-core",
     "files": ["build/deps/ludens-core/LICENSE-MIT"], "notice": "build/deps/ludens-core/NOTICE",
     "what": "simulation: ECS, collision, physics, navigation, AI (compiled into the wasm module)"},
    {"name": "ludens-wasm-rt", "license": "Apache-2.0", "url": "https://github.com/Hundo1018/ludens-wasm-rt",
     "what": "runtime.c (compiled into the wasm module) and host.mjs"},
    {"name": "musl libc (math and string functions)", "license": "MIT", "url": "https://musl.libc.org/",
     "files": ["@wasm_rt/libc/musl/COPYRIGHT"], "what": "the libc subset ludens-wasm-rt compiles into every module"},
    {"name": "wgpu-mojo", "license": "Apache-2.0", "url": "https://github.com/Hundo1018/wgpu-mojo",
     "notice": "build/deps/wgpu-mojo/NOTICE", "what": "WebGPU bindings and their JavaScript host"},
    {"name": "miniaudio-mojo", "license": "Apache-2.0", "url": "https://github.com/Hundo1018/miniaudio-mojo",
     "notice": "build/deps/miniaudio-mojo/NOTICE", "what": "audio bindings and miniaudio_host.mjs"},
    {"name": "miniaudio", "license": "Public domain (Unlicense) or MIT No Attribution", "url": "https://miniaud.io/",
     "files": ["@miniaudio"], "what": "the audio library under miniaudio-mojo (miniaudio.c compiled into the module)"},
    {"name": "Noto Sans TC (HUD font, font.lfont)", "license": "SIL Open Font License 1.1",
     "url": "https://github.com/notofonts/noto-cjk",
     "text": "The copyright notice and the license text are in font-LICENSE.txt beside this file.",
     "what": "the HUD's SDF font"},
]
ANDROID = [
    {"name": "WABT wasm2c runtime (wasm-rt-impl.c, wasm-rt-mem-impl.c, wasm-rt.h)", "license": "Apache-2.0",
     "url": "https://github.com/WebAssembly/wabt", "text": "Copyright 2018 WebAssembly Community Group participants",
     "what": "the runtime of the C that wasm2c writes from the game's wasm module"},
    {"name": "SIMDe (SIMD Everywhere)", "license": "MIT", "url": "https://github.com/simd-everywhere/simde",
     "files": ["@simde"], "what": "headers wasm2c's C lowers simd128 through"},
    {"name": "Android NDK libc++ (c++_static) and compiler-rt", "license": "Apache-2.0 WITH LLVM-exception",
     "url": "https://github.com/llvm/llvm-project",
     "text": "The LLVM exception waives the notice requirement for code compiled into a program. Listed for credit.",
     "what": "C++ runtime linked statically into libludens.so"},
    {"name": "webgpu.h (WebGPU native headers)", "license": "BSD-3-Clause",
     "url": "https://github.com/webgpu-native/webgpu-headers", "files": ["assets/licenses/webgpu-headers-BSD-3-Clause.txt"],
     "what": "the C declarations the shell's WebGPU calls are compiled against"},
    {"name": "wgpu-native and its Rust crates", "license": "MIT OR Apache-2.0 (crates: see below)",
     "url": "https://github.com/gfx-rs/wgpu-native", "files": ["shell/android/licenses/wgpu-native.txt"],
     "what": "libwgpu_native.so: WebGPU on Vulkan"},
]


def rel(f: str) -> Path:
    """A path of the tables above: `build/deps/...` under DEPS (which --deps moves), anything else under ROOT."""
    return DEPS / f[len("build/deps/"):] if f.startswith("build/deps/") else ROOT / f


def wasm_rt_dir() -> Path | None:
    try:
        import ludens_wasm_rt
    except ImportError:
        return None
    return Path(ludens_wasm_rt.__file__).resolve().parent


def simde_notice() -> str:
    """Every distinct copyright line of the SIMDe headers wasm2c builds with, then the MIT text they all carry."""
    sys.path.insert(0, str(ROOT / "scripts"))
    import w2c_host
    inc = w2c_host.wabt_prefix() / "include/simde"
    lines = set()
    for h in inc.rglob("*.h"):
        block = re.search(r"Copyright:\s*\n((?:\s*\*\s+\S.*\n)+)", h.read_text(encoding="utf-8", errors="replace"))
        if block:
            lines.update(re.sub(r"^\s*\*\s+", "", ln).strip() for ln in block.group(1).splitlines())
    mit = re.search(r"Permission is hereby granted.*?SOFTWARE\.", (inc / "simde-common.h").read_text(encoding="utf-8"), re.S)
    body = re.sub(r"^\s*\* ?", "", mit.group(0), flags=re.M) if mit else ""
    return "Copyright:\n" + "\n".join(f"  {ln}" for ln in sorted(lines)) + "\n\n" + body


def miniaudio_notice() -> str:
    """The version line and the MIT No Attribution statement at the end of the vendored miniaudio.h."""
    h = (DEPS / "miniaudio-mojo/vendor/miniaudio/miniaudio.h").read_text(encoding="utf-8", errors="replace")
    version = re.search(r"miniaudio - v\S+ - \S+", h)
    mit0 = re.search(r"ALTERNATIVE 2 - MIT No Attribution\n=+\n(.*?SOFTWARE\.)", h, re.S)
    if not (version and mit0):
        raise SystemExit("third_party: miniaudio.h has no version line or MIT-0 statement")
    return (f"{version.group(0)}. Choice of public domain (Unlicense) or MIT No Attribution; neither requires this "
            f"notice. Listed for credit.\n\n{mit0.group(1).strip()}")


def read_component(c: dict) -> str:
    if "text" in c:
        return c["text"]
    for f in c.get("files", []):
        if f == "@simde":
            return simde_notice()
        if f == "@miniaudio" and (DEPS / "miniaudio-mojo").is_dir():
            return miniaudio_notice()
        if f.startswith("@wasm_rt/"):
            d = wasm_rt_dir()
            p = d / f[len("@wasm_rt/"):] if d else None
        else:
            p = rel(f)
        if p and p.is_file():
            return p.read_text(encoding="utf-8", errors="replace").rstrip()
    if c["license"] == "Apache-2.0":
        return ""  # the text is at the end
    raise SystemExit(f"third_party: no license file for {c['name']} (tried {c.get('files')}); run bash scripts/deps.sh")


def section(title: str, body: str) -> str:
    return f"{RULE}\n{title}\n{RULE}\n{body.rstrip()}\n"


def components_text(comps: list[dict]) -> str:
    out = []
    for c in comps:
        head = f"{c['name']}\nLicense: {c['license']}\nSource: {c['url']}\nUsed for: {c['what']}"
        body = read_component(c)
        notice = rel(c["notice"]) if c.get("notice") else None
        if notice and notice.is_file():
            body += "\n\nNOTICE file:\n" + notice.read_text(encoding="utf-8").rstrip()
        out.append(section(head, body or "(license text: Apache License 2.0, at the end of this file)"))
    return "\n".join(out)


# ---- Maven (Android) ------------------------------------------------------------------------------------------------

def _local(g: str, a: str, v: str, ext: str) -> Path | None:
    d = GRADLE_CACHE / g / a / v
    hits = sorted(d.glob(f"*/{a}-{v}.{ext}")) if d.is_dir() else []
    return hits[0] if hits else None


def maven_file(g: str, a: str, v: str, ext: str) -> bytes | None:
    """The artifact's .pom / .aar / .jar bytes: Gradle's cache, else build/notices/, else Google's Maven or Central."""
    p = _local(g, a, v, ext)
    if p:
        return p.read_bytes()
    dest = CACHE / "maven" / f"{g}_{a}_{v}.{ext}"
    if dest.is_file():
        return dest.read_bytes()
    rel = f"{g.replace('.', '/')}/{a}/{v}/{a}-{v}.{ext}"
    for base in (GOOGLE, CENTRAL):
        try:
            with urllib.request.urlopen(base + rel, timeout=60) as r:
                data = r.read()
        except Exception:  # noqa: BLE001  (404 on one repository: try the next)
            continue
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_bytes(data)
        return data
    return None


def _xml(data: bytes) -> ElementTree.Element:
    root = ElementTree.fromstring(data)
    for el in root.iter():  # drop the Maven namespace
        el.tag = el.tag.split("}", 1)[-1]
    return root


def pom_info(g: str, a: str, v: str, depth: int = 0) -> tuple[list[tuple[str, str]], str]:
    """(licenses as (name, url), packaging) of an artifact, following parent POMs for the licenses."""
    data = maven_file(g, a, v, "pom")
    if data is None:
        return [], "jar"
    root = _xml(data)
    lic = [((x.findtext("name") or "").strip(), (x.findtext("url") or "").strip()) for x in root.findall("licenses/license")]
    packaging = (root.findtext("packaging") or "jar").strip()
    parent = root.find("parent")
    if not lic and parent is not None and depth < 5:
        lic, _ = pom_info(parent.findtext("groupId"), parent.findtext("artifactId"), parent.findtext("version"), depth + 1)
    return lic, packaging


def embedded_notices(data: bytes) -> dict[str, str]:
    """Google's AARs carry third_party_licenses.json (name -> start, length) into third_party_licenses.txt; other
    archives may carry META-INF/LICENSE* or META-INF/NOTICE*."""
    out = {}
    try:
        z = zipfile.ZipFile(io.BytesIO(data))
    except zipfile.BadZipFile:
        return out
    names = set(z.namelist())
    if "third_party_licenses.json" in names and "third_party_licenses.txt" in names:
        idx = json.loads(z.read("third_party_licenses.json"))
        txt = z.read("third_party_licenses.txt")
        for name, span in idx.items():
            out[name] = txt[span["start"]:span["start"] + span["length"]].decode("utf-8", "replace").strip()
    for n in sorted(names):
        if re.fullmatch(r"META-INF/(LICENSE|NOTICE|COPYING)[^/]*", n, re.I):
            out[f"{n}"] = z.read(n).decode("utf-8", "replace").strip()
    return out


def parse_deps(text: str) -> list[tuple[str, str, str]]:
    deps = []
    for line in text.splitlines():
        m = re.fullmatch(r"DEP ([^:\s]+):([^:\s]+):(\S+)", line.strip())
        if m and m.group(1) != "ludens":  # the root project
            deps.append(m.groups())
    return sorted(set(deps))


def maven_text(deps: list[tuple[str, str, str]]) -> tuple[str, bool]:
    """The Maven section: one line per artifact with its licenses, then the notices embedded in the artifacts,
    each distinct text once with the artifacts that carry it. Returns (text, any Apache-2.0 artifact)."""
    rows, embedded, apache = [], {}, False
    for g, a, v in deps:
        lic, packaging = pom_info(g, a, v)
        names = ", ".join(f"{n} <{u}>" if u else n for n, u in lic) or "(no license in the POM)"
        apache |= any("apache" in n.lower() for n, _ in lic)
        rows.append(f"  {g}:{a}:{v}  {names}")
        data = maven_file(g, a, v, "aar") if packaging == "aar" else maven_file(g, a, v, "jar")
        for name, text in embedded_notices(data or b"").items():
            key = hashlib.sha256(re.sub(r"\s+", " ", text).encode()).hexdigest()
            embedded.setdefault(key, [name, text, set()])[2].add(f"{g}:{a}")
    body = ["Artifacts in the APK (Gradle's release runtime classpath; R8 removes unused code from them):", *rows]
    if embedded:
        body += ["", "Open-source notices shipped inside those artifacts (each distinct text once):"]
        for name, text, users in sorted(embedded.values(), key=lambda e: e[0].lower()):
            body += ["", "-" * 100, f"{name}  (in {', '.join(sorted(users))})", "-" * 100, text]
    return section("Java / Android libraries (Maven)", "\n".join(body)), apache


# ---- Rust crates (wgpu-native) --------------------------------------------------------------------------------------

LICENSE_FILE = re.compile(r"(LICEN[CS]E|COPYING|COPYRIGHT|NOTICE|UNLICENSE)([-._].*)?$", re.I)


def crate_graph(metas: list[dict]) -> dict[str, dict]:
    """Packages reachable from the root through normal (not build or dev) dependencies, without proc-macro crates
    (they run in the compiler and are not in the library), over every target's metadata."""
    keep = {}
    for meta in metas:
        pkgs = {p["id"]: p for p in meta["packages"]}
        nodes = {n["id"]: n for n in meta["resolve"]["nodes"]}
        todo, seen = [meta["resolve"]["root"]], set()
        while todo:
            pid = todo.pop()
            if pid in seen:
                continue
            seen.add(pid)
            p = pkgs[pid]
            if any("proc-macro" in t["kind"] for t in p["targets"]):
                continue
            keep[pid] = p
            for d in nodes[pid]["deps"]:
                if any(k["kind"] is None for k in d["dep_kinds"]):
                    todo.append(d["pkg"])
    return keep


APACHE_REF = "Apache License 2.0: the full text is at the end of THIRD_PARTY_NOTICES.txt."


def is_apache_text(t: str) -> bool:
    """The whole Apache 2.0 license with nothing of the crate's own before it (an appendix template is not a notice)."""
    head = t.lstrip()[:200]
    return "Apache License" in head and "Version 2.0, January 2004" in head and "TERMS AND CONDITIONS" in t


def crates_text(pkgs: dict[str, dict], version: str) -> str:
    texts, rows, first = {}, [], {}
    for p in sorted(pkgs.values(), key=lambda p: (p["name"], p["version"])):
        rows.append(f"  {p['name']} {p['version']}  {p.get('license') or p.get('license_file') or '(none declared)'}")
        d = Path(p["manifest_path"]).parent
        files = sorted(f for f in d.iterdir() if f.is_file() and LICENSE_FILE.match(f.name))
        if p.get("license_file"):
            files.append(d / p["license_file"])
        if not files:
            note = f"(no license file in the crate; license {p.get('license')}; authors: {', '.join(p.get('authors') or []) or 'not listed'})"
            texts.setdefault(note, set()).add(f"{p['name']} {p['version']}")
        for f in files:
            t = f.read_text(encoding="utf-8", errors="replace").strip()
            if is_apache_text(t):
                t = APACHE_REF
            key = re.sub(r"\s+", " ", t)
            first.setdefault(key, t)
            texts.setdefault(first[key], set()).add(f"{p['name']} {p['version']}")
    out = [f"wgpu-native {version}: {len(pkgs)} packages in libwgpu_native.so for {', '.join(ANDROID_TARGETS)}",
           "(normal dependencies with default features; build scripts and proc-macro crates do not ship).",
           "Generated by scripts/third_party.py crates; do not edit by hand.", "", *rows, "",
           "License texts, each distinct text once with the crates that carry it:"]
    for t, users in sorted(texts.items(), key=lambda kv: sorted(kv[1])[0]):
        out += ["", "-" * 100, ", ".join(sorted(users)), "-" * 100, t]
    return "\n".join(out) + "\n"


def write_crates(checkout: Path) -> None:
    sys.path.insert(0, str(ROOT / "scripts"))
    import w2c_host
    metas = []
    for t in ANDROID_TARGETS:
        subprocess.run(["cargo", "fetch", "--target", t], cwd=checkout, check=True)
        r = subprocess.run(["cargo", "metadata", "--format-version", "1", "--filter-platform", t], cwd=checkout,
                           check=True, capture_output=True, text=True)
        metas.append(json.loads(r.stdout))
    pkgs = crate_graph(metas)
    pkgs = {k: v for k, v in pkgs.items() if not k.startswith("path+")}  # wgpu-native itself is the component above
    CRATES.parent.mkdir(parents=True, exist_ok=True)
    CRATES.write_text(crates_text(pkgs, w2c_host.WGPU_NATIVE_VERSION), encoding="utf-8")
    print(f"third_party: {CRATES.relative_to(ROOT)} ({len(pkgs)} crates, {CRATES.stat().st_size:,} bytes)")


def check_crates() -> list[str]:
    sys.path.insert(0, str(ROOT / "scripts"))
    import w2c_host
    if not CRATES.is_file():
        return [f"{CRATES.relative_to(ROOT)} is missing (python3 scripts/third_party.py crates <wgpu-native checkout>)"]
    first = CRATES.read_text(encoding="utf-8").split(":", 1)[0]
    want = f"wgpu-native {w2c_host.WGPU_NATIVE_VERSION}"
    return [] if first == want else [f"{CRATES.relative_to(ROOT)} is for {first}, the pin is {want}: regenerate it"]


# ---- game assets (#219) ---------------------------------------------------------------------------------------------

def load_assets(manifest: Path) -> tuple[list[dict], list[str]]:
    """The entries of an asset list and the problems with them (a missing or empty field, a license file that is not there)."""
    if not manifest.is_file():
        return [], [f"no asset list {manifest}"]
    try:
        data = tomllib.loads(manifest.read_text(encoding="utf-8"))
    except tomllib.TOMLDecodeError as e:
        return [], [f"{manifest.name}: {e}"]
    entries, problems = [], []
    for i, e in enumerate(data.get("asset", [])):
        name = e.get("built") or f"entry {i + 1}"
        missing = [f for f in ASSET_FIELDS if not str(e.get(f, "")).strip()]
        if missing:
            problems.append(f"{manifest.name}: {name} lacks {', '.join(missing)}")
            continue
        if not (manifest.parent.parent / e["license_file"]).is_file() and not (ROOT / e["license_file"]).is_file():
            problems.append(f"{manifest.name}: {name}: license_file {e['license_file']} does not exist")
            continue
        entries.append(e)
    return entries, problems


def _asset_files(out: Path) -> list[str]:
    return sorted(f.relative_to(out).as_posix() for f in out.rglob("*") if f.is_file() and f.suffix.lower() in ASSET_EXT)


def _match(entries: list[dict], rel_path: str) -> dict | None:
    for e in entries:
        pat = e["built"]
        if "/" not in pat and "/" in rel_path:
            continue
        if Path(rel_path).match(pat) and rel_path.count("/") == pat.count("/"):
            return e
    return None


def check_assets(out: Path, manifest: Path = ASSETS) -> list[str]:
    """Problems with the assets of a built directory: an asset file no entry of `manifest` matches, or a bad entry."""
    entries, problems = load_assets(manifest)
    for f in _asset_files(out):
        if _match(entries, f) is None:
            problems.append(f"{f} has no license entry in {manifest.name}")
    return problems


def _license_text(manifest: Path, rel: str) -> str:
    for base in (manifest.parent.parent, ROOT):
        if (base / rel).is_file():
            return (base / rel).read_text(encoding="utf-8")
    return ""


def assets_text(out: Path, manifest: Path = ASSETS) -> str:
    """The "Game assets" part of the notices: each asset file of `out` with its entry, then each license text once."""
    entries, _ = load_assets(manifest)
    rows, used = [], []
    for f in _asset_files(out):
        e = _match(entries, f)
        if e is None:
            continue
        rows.append(f"{f}\n  {e['what']}\n  License: {e['license']}\n  {e['copyright']}\n  Source: {e['source']}")
        if e["license_file"] not in used:
            used.append(e["license_file"])
    if not rows:
        return ""
    parts = [section("Game assets", "\n\n".join(rows))]
    for rel in used:
        parts.append(section(f"License text: {rel}", _license_text(manifest, rel)))
    return "\n".join(parts)


# ---- assembly -------------------------------------------------------------------------------------------------------

def notices(target: str, maven: str | None = None, out: Path | None = None, manifest: Path | None = None) -> str:
    comps = WEB + (ANDROID if target == "android" else [])
    parts = [f"Third-party notices of this build ({target})",
             "Generated by ludens-engine scripts/third_party.py. Each component keeps its own license; the game "
             "itself is under its own terms.", "", components_text(comps)]
    apache = any("Apache-2.0" in c["license"] and "LLVM" not in c["license"] for c in comps)
    if maven is not None:
        text, mvn_apache = maven_text(parse_deps(maven))
        parts.append(text)
        apache |= mvn_apache
    if out is not None and manifest is not None:
        game = assets_text(out, manifest)
        if game:
            parts.append(game)
    if apache:
        parts.append(section("Apache License 2.0 (the text for every component above licensed under it)",
                             APACHE.read_text(encoding="utf-8")))
    return "\n".join(parts)


REQUIRED = {"web": ("ludens-engine", "musl libc", "Apache License", "font-LICENSE.txt"),
            "android": ("WABT wasm2c runtime", "SIMDe", "wgpu-native", "BSD 3-Clause", "Java / Android libraries (Maven)",
                        "Android Software Development Kit License")}


def check_built(out: Path, android: bool = False) -> list[str]:
    f = out / NAME
    if not f.is_file():
        return [f"{out} has no {NAME}"]
    text = f.read_text(encoding="utf-8")
    want = REQUIRED["web"] + (REQUIRED["android"] if android else ())
    return [f"{NAME} lacks {w!r}" for w in want if w not in text]


def write(target: str, out: Path, maven_deps: Path | None = None, deps: Path | None = None,
          assets: Path | None = ASSETS) -> Path:
    """Write the notices into `out`; with `assets` (an asset list), after the build's files are in `out`, also the
    "Game assets" part for the asset files there."""
    global DEPS
    if deps is not None:
        DEPS = deps.resolve()
    maven = maven_deps.read_text(encoding="utf-8") if maven_deps else None
    if target == "android" and maven is None:
        raise SystemExit("third_party: android needs --maven (gradle :app:ludensDeps output)")
    out.mkdir(parents=True, exist_ok=True)
    (out / NAME).write_text(notices(target, maven, out, assets), encoding="utf-8")
    return out / NAME


def selftest() -> int:
    fails = []
    deps = parse_deps("DEP ludens:app:unspecified\nDEP androidx.core:core:1.15.0\nnoise\nDEP a.b:c:1.0\nDEP a.b:c:1.0\n")
    if deps != [("a.b", "c", "1.0"), ("androidx.core", "core", "1.15.0")]:
        fails.append(f"parse_deps {deps}")
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as z:
        txt = "Foo License\nBar text\n"
        z.writestr("third_party_licenses.txt", txt)
        z.writestr("third_party_licenses.json", json.dumps({"foo": {"start": 0, "length": 11}, "bar": {"start": 12, "length": 8}}))
        z.writestr("META-INF/LICENSE.txt", "MIT stuff")
    got = embedded_notices(buf.getvalue())
    if got != {"foo": "Foo License", "bar": "Bar text", "META-INF/LICENSE.txt": "MIT stuff"}:
        fails.append(f"embedded_notices {got}")
    root = "path+file:///x#0.0.0"
    meta = {"packages": [
        {"id": root, "name": "root", "version": "0.0.0", "targets": [{"kind": ["cdylib"]}]},
        {"id": "a", "name": "a", "version": "1", "targets": [{"kind": ["lib"]}]},
        {"id": "m", "name": "m", "version": "1", "targets": [{"kind": ["proc-macro"]}]},
        {"id": "b", "name": "b", "version": "1", "targets": [{"kind": ["lib"]}]},
        {"id": "c", "name": "c", "version": "1", "targets": [{"kind": ["lib"]}]}],
        "resolve": {"root": root, "nodes": [
            {"id": root, "deps": [{"pkg": "a", "dep_kinds": [{"kind": None}]}, {"pkg": "b", "dep_kinds": [{"kind": "build"}]},
                                  {"pkg": "m", "dep_kinds": [{"kind": None}]}]},
            {"id": "a", "deps": [{"pkg": "c", "dep_kinds": [{"kind": None}]}]},
            {"id": "m", "deps": []}, {"id": "b", "deps": []}, {"id": "c", "deps": []}]}}
    if sorted(crate_graph([meta])) != sorted([root, "a", "c"]):
        fails.append(f"crate_graph {sorted(crate_graph([meta]))}")
    fails += _selftest_assets()
    print("third_party selftest:", "; ".join(fails) if fails else "ok (deps, embedded notices, crate graph, asset list)")
    return 1 if fails else 0


def _selftest_assets() -> list[str]:
    """The committed asset list covers a site with every kind of shipped asset; deleting any one field of any entry, or
    an asset file with no entry, is a problem (the build fails on it)."""
    import tempfile
    fails = []
    with tempfile.TemporaryDirectory() as d:
        out, repo = Path(d) / "site", Path(d) / "repo"
        for f in ("font.lfont", "audio/calm_pad.lsound", "audio/music.music", "icons/icon-16.png", "favicon.ico", "app.js"):
            (out / f).parent.mkdir(parents=True, exist_ok=True)
            (out / f).write_bytes(b"x")
        if check_assets(out, ASSETS):
            fails.append(f"committed asset list: {check_assets(out, ASSETS)}")
        text = assets_text(out, ASSETS)
        for want in ("font.lfont", "SIL Open Font License 1.1", "audio/calm_pad.lsound", "icons/icon-16.png", "Copyright 2014-2021 Adobe"):
            if want not in text:
                fails.append(f"assets_text lacks {want!r}")
        (repo / "assets").mkdir(parents=True)
        src = ASSETS.read_text(encoding="utf-8")
        for field in ASSET_FIELDS:
            lines = src.splitlines()
            i = next(k for k, ln in enumerate(lines) if ln.startswith(field + " = "))
            (repo / "assets/shipped.toml").write_text("\n".join(lines[:i] + lines[i + 1:]) + "\n", encoding="utf-8")
            if not any(field in p for p in check_assets(out, repo / "assets/shipped.toml")):
                fails.append(f"deleting `{field}` of the first entry is not a problem")
        (out / "audio/new.wav").write_bytes(b"x")
        if check_assets(out, ASSETS) != ["audio/new.wav has no license entry in shipped.toml"]:
            fails.append(f"an unlisted file: {check_assets(out, ASSETS)}")
    return fails


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("cmd", nargs="?", choices=["web", "android", "crates"])
    ap.add_argument("path", nargs="?", type=Path)
    ap.add_argument("--maven", type=Path, help="gradle :app:ludensDeps output (android)")
    ap.add_argument("--deps", type=Path, help="where ludens-core, wgpu-mojo and miniaudio-mojo are (default build/deps)")
    ap.add_argument("--built", type=Path, help="check a built directory")
    ap.add_argument("--android", action="store_true", help="with --built: the APK's assets")
    ap.add_argument("--assets", type=Path, default=ASSETS, help="the asset list (default assets/shipped.toml)")
    ap.add_argument("--check", action="store_true", help="the committed crate notices match the wgpu-native pin")
    ap.add_argument("--selftest", action="store_true")
    a = ap.parse_args()
    if a.selftest:
        return selftest()
    if a.check:
        problems = check_crates()
        print("third_party --check:", "; ".join(problems) if problems else "ok")
        return 1 if problems else 0
    if a.built:
        problems = check_built(a.built, a.android) + check_assets(a.built, a.assets)
        print("third_party --built:", "; ".join(problems) if problems else "ok")
        return 1 if problems else 0
    if a.cmd == "crates":
        write_crates(a.path)
        return 0
    if a.cmd in ("web", "android") and a.path:
        f = write(a.cmd, a.path, a.maven, a.deps, a.assets)
        print(f"third_party: {f} ({f.stat().st_size:,} bytes)")
        return 0
    ap.print_help()
    return 2


if __name__ == "__main__":
    sys.exit(main())
