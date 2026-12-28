#!/usr/bin/env python3
"""使っている部品のライセンス文を THIRD_PARTY_LICENSES.txt にまとめる。"""
import pathlib
root = pathlib.Path(__file__).resolve().parent.parent
src = root / "build/derived/SourcePackages/checkouts"
skip = {"tests", "test", "docs", "documentation", "examples", ".git"}
out, seen, missing = [], set(), []
# 画像の補助プログラムの元（scripts/build-media.sh が取る）。組み立てに入れていない部品は除く
media = root / "build/sdcpp"
skip |= {"cutlass", "libwebp", "libwebm", "opus", "frontend", "build"}
if not media.is_dir():
    raise SystemExit("run scripts/build-media.sh first")
for pkg in [*sorted(p for p in src.iterdir() if p.is_dir()), media]:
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
# ライセンスがソースの中に書いてある部品
def inside(name, start, end):
    text = (media / "thirdparty" / name).read_text(errors="replace")
    i = text.rindex(start)
    out.append(f"{'=' * 72}\nsdcpp/thirdparty/{name}\n{'=' * 72}\n{text[i:text.index(end, i) + len(end)].strip()}\n")
inside("miniz.h", "Copyright 2013-2014 RAD", "THE SOFTWARE.")
mit = (media / "LICENSE").read_text()
out.append(f"{'=' * 72}\nsdcpp/thirdparty/json.hpp\n{'=' * 72}\nMIT License\n\nCopyright (c) 2013-2022 Niels Lohmann <https://nlohmann.me>\n\n{mit[mit.index('Permission is hereby'):].strip()}\n")
# 写して使っている部品
out.append(f"{'=' * 72}\nflux-2-swift-mlx/LICENSE (Sources/FluxParts)\n{'=' * 72}\n{(root / 'Sources/FluxParts/LICENSE').read_text().strip()}\n")
if missing:
    raise SystemExit("license not found: " + ", ".join(missing))
(root / "THIRD_PARTY_LICENSES.txt").write_text("\n".join(out))
print(len(out), "files")
