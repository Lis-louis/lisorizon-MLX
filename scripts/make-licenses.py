#!/usr/bin/env python3
"""使っている部品のライセンス文を THIRD_PARTY_LICENSES.txt にまとめる。"""
import pathlib
root = pathlib.Path(__file__).resolve().parent.parent
src = root / "build/derived/SourcePackages/checkouts"
skip = {"tests", "test", "docs", "documentation", "examples", ".git"}
out, seen, missing = [], set(), []
for pkg in sorted(p for p in src.iterdir() if p.is_dir()):
    found = False
    for f in sorted(pkg.rglob("*")):
        rel = f.relative_to(pkg)
        if any(x.lower() in skip for x in rel.parts[:-1]) or not f.is_file():
            continue
        if f.name.upper().split(".")[0] not in {"LICENSE", "LICENCE", "COPYING", "NOTICE", "ACKNOWLEDGMENTS"} or f.suffix.lower() not in {"", ".md", ".txt"}:
            continue
        text = f.read_text(errors="replace").strip()
        found = found or len(rel.parts) == 1
        if (pkg.name, text) in seen:
            continue
        seen.add((pkg.name, text))
        out.append(f"{'=' * 72}\n{pkg.name}/{rel}\n{'=' * 72}\n{text}\n")
    if not found:
        missing.append(pkg.name)
if missing:
    raise SystemExit("license not found: " + ", ".join(missing))
(root / "THIRD_PARTY_LICENSES.txt").write_text("\n".join(out))
print(len(out), "files")
