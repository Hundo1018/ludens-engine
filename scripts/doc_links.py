#!/usr/bin/env python3
"""Every doc must be reachable from an entry file, so an agent that reads README.md or AGENTS.md finds it.

    python3 scripts/doc_links.py              # exit 1 if a docs/*.md is named in neither README.md nor AGENTS.md
    python3 scripts/doc_links.py --selftest

A doc counts as linked when its path (`docs/<name>.md`) appears anywhere in one of ENTRIES. Run by `pixi run -e wasm
lint` (check `doc-links`). The generated docs/FEATURES.md is linked from AGENTS.md like any other.
"""
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ENTRIES = ["README.md", "AGENTS.md"]


def unlinked(root: Path) -> list[str]:
    text = "\n".join((root / e).read_text(encoding="utf-8") for e in ENTRIES if (root / e).exists())
    return [f"docs/{p.name}" for p in sorted((root / "docs").glob("*.md")) if f"docs/{p.name}" not in text]


def selftest() -> int:
    with tempfile.TemporaryDirectory() as d:
        r = Path(d)
        (r / "docs").mkdir()
        (r / "docs/a.md").write_text("# a\n")
        (r / "docs/b.md").write_text("# b\n")
        (r / "README.md").write_text("see docs/a.md\n")
        ok = unlinked(r) == ["docs/b.md"]
        (r / "AGENTS.md").write_text("and docs/b.md\n")
        ok = ok and unlinked(r) == []
    print("doc_links selftest:", "ok" if ok else "FAILED")
    return 0 if ok else 1


def main() -> int:
    if "--selftest" in sys.argv:
        return selftest()
    miss = unlinked(ROOT)
    for m in miss:
        print(f"doc_links: {m} is named in neither README.md nor AGENTS.md; link it where a reader would look for it")
    return 1 if miss else 0


if __name__ == "__main__":
    sys.exit(main())
