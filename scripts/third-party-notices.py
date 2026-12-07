#!/usr/bin/env python3
"""Print notices for the locked dependencies in the macOS app and CLI."""

import json
import re
import subprocess
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
metadata = json.loads(subprocess.check_output([
    "cargo", "metadata", "--format-version=1", "--locked", "--offline",
    "--filter-platform", "aarch64-apple-darwin",
], cwd=ROOT))
packages = {p["id"]: p for p in metadata["packages"]}
nodes = {n["id"]: n for n in metadata["resolve"]["nodes"]}
pending = list(metadata["workspace_members"])
runtime = set()
while pending:
    key = pending.pop()
    if key in runtime or any("proc-macro" in t["kind"] for t in packages[key]["targets"]):
        continue
    runtime.add(key)
    pending.extend(d["pkg"] for d in nodes[key]["deps"]
                   if any(k["kind"] is None for k in d["dep_kinds"]))


def package(name):
    match, = [p for p in packages.values() if p["name"] == name]
    return match


def source_dir(p):
    return Path(p["manifest_path"]).parent


def archive(p):
    return f'https://static.crates.io/crates/{p["name"]}/{p["name"]}-{p["version"]}.crate'


def vcs(p):
    return json.loads((source_dir(p) / ".cargo_vcs_info.json").read_text())["git"]["sha1"]


def license_file(p):
    directory = source_dir(p)
    if p["name"] == "mlua-sys":
        mlua = package("mlua")
        if vcs(mlua) != vcs(p) or mlua["repository"] != p["repository"]:
            raise ValueError("Review the license from the new mlua-sys revision")
        return source_dir(mlua) / "LICENSE"
    for name in ("LICENSE-MIT", "LICENSE", "COPYING"):
        if (directory / name).is_file():
            return directory / name
    raise FileNotFoundError(f'No reviewed license for {p["id"]}')


print("""Third-party notices for Zwei
===========================

The following software is distributed in the macOS app and its CLI.
Each Rust package below links to its exact source archive. Where MIT is offered
alongside another license, this distribution uses the MIT option. The Rust
standard library's own notices accompany this file in RustStandardLibraryNotices.html.
""")
texts = defaultdict(list)
for p in sorted((packages[key] for key in runtime if packages[key]["source"]),
                key=lambda p: (p["name"], p["version"])):
    label = f'{p["name"]} {p["version"]}'
    licenses = p["license"].split(" OR ")
    selected = "MIT" if "MIT" in licenses else p["license"]
    if selected not in {"MIT", "Zlib", "MPL-2.0"}:
        raise ValueError(f"Review the license for {label}")
    print(f'{label} ({selected})\n  {archive(p)}')
    texts[license_file(p).read_text().strip()].append(label)

matcher = package("nucleo-matcher")
print(f"""
The complete corresponding source for the bundled, unmodified MPL-2.0 package
nucleo-matcher {matcher["version"]} is available at no charge:
  {archive(matcher)}
  {matcher["repository"]}/tree/{vcs(matcher)}/matcher
The Mozilla Public License 2.0 is reproduced below.
""")
lua = package("lua-src")
mlua_sys = package("mlua-sys")
if "lua54" not in nodes[mlua_sys["id"]]["features"]:
    raise ValueError("Review the selected Lua version")
source = source_dir(lua)
lua_dir = re.search(r'Lua54\s*=>\s*"(lua-[\d.]+)"', (source / "src/lib.rs").read_text())[1]
label = f'Lua {lua_dir.removeprefix("lua-")} (via lua-src {lua["version"]})'
print(f"{label} (MIT)\n  {archive(lua)}")
header = (source / lua_dir / "lua.h").read_text()
block = header[header.index("* Copyright (C)"):].split("****", 1)[0]
texts["\n".join(line.removeprefix("*").lstrip() for line in block.splitlines()).strip()].append(label)

print("""
Unicode Character Database
  https://www.unicode.org/Public/15.0.0/ucd/ReadMe.txt
  https://www.unicode.org/Public/17.0.0/ucd/ReadMe.txt
  https://www.unicode.org/license.txt

Unicode case-folding and segmentation tables include data from Unicode 15.0
(© 2022 Unicode®, Inc.) and Unicode 17.0 (© 2025 Unicode®, Inc.).
""")
texts[(source_dir(package("unicode-ident")) / "LICENSE-UNICODE").read_text().strip()].append(
    "Unicode data tables")
for body, labels in texts.items():
    print("\n" + " / ".join(labels))
    print("-" * 72)
    print(body)
