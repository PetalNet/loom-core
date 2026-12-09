#!/usr/bin/env python3
"""Writes the Rust crates Loom ships, with their licences, for the app's
licences screen (#113): ui/assets/licenses/rust.json.

The list comes from app/rust's lockfile through `cargo metadata`, which also
fetches each crate's sources, so the licence texts are the ones the crates
publish (LICENSE*, LICENCE*, COPYING*, NOTICE*). Identical texts are stored
once. A crate that ships no licence file gets the standard text of each
licence it declares, where one is known (Apache-2.0, and MIT without anyone's
copyright line). Path crates are left out, except the third-party ones Loom
patches under core/vendor.

    python3 tool/rust_licenses.py          # rewrite the file
    python3 tool/rust_licenses.py --check  # fail when it is out of date
"""

import collections
import json
import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
VENDOR = ROOT / "core" / "vendor"
MANIFEST = ROOT / "app" / "rust" / "Cargo.toml"
OUT = ROOT / "ui" / "assets" / "licenses" / "rust.json"
PREFIXES = ("license", "licence", "copying", "notice")


def build() -> str:
    meta = json.loads(
        subprocess.run(
            ["cargo", "metadata", "--format-version", "1", "--locked",
             "--manifest-path", str(MANIFEST)],
            check=True, capture_output=True, text=True,
        ).stdout
    )
    packages = {p["id"]: p for p in meta["packages"]}
    texts: list[str] = []
    index: dict[str, int] = {}
    crates = []
    # Standard texts, from the crates that ship them as LICENSE-APACHE or
    # LICENSE-MIT: the most common wording wins.
    standard: dict[str, collections.Counter] = {
        "Apache-2.0": collections.Counter(), "MIT": collections.Counter()}
    def add(text: str) -> int:
        if text not in index:
            index[text] = len(texts)
            texts.append(text)
        return index[text]
    for node in meta["resolve"]["nodes"]:
        p = packages[node["id"]]
        folder = pathlib.Path(p["manifest_path"]).parent
        if p["source"] is None and VENDOR not in folder.parents:
            continue
        found = []
        for f in sorted(folder.iterdir(), key=lambda f: f.name.lower()):
            if f.is_file() and f.name.lower().startswith(PREFIXES):
                text = f.read_text(errors="replace").strip()
                if not text:
                    continue
                found.append(add(text))
                name = f.name.upper()
                if name.startswith(("LICENSE-APACHE", "LICENCE-APACHE")):
                    standard["Apache-2.0"][text] += 1
                elif name.startswith(("LICENSE-MIT", "LICENCE-MIT")):
                    body = "\n".join(l for l in text.splitlines()
                                     if not l.strip().lower().startswith("copyright"))
                    standard["MIT"][body.strip()] += 1
        crates.append([p["name"], p["version"], p.get("license") or "", found])
    for c in crates:
        if not c[3]:
            for spdx in re.findall(r"[A-Za-z0-9.+-]+", c[2]):
                if standard.get(spdx):
                    c[3].append(add(standard[spdx].most_common(1)[0][0]))
    crates.sort(key=lambda c: (c[0], c[1]))
    lines = ['{"crates": [']
    lines += [json.dumps(c) + ("," if i < len(crates) - 1 else "")
              for i, c in enumerate(crates)]
    lines += ['], "texts": ' + json.dumps(texts) + "}"]
    return "\n".join(lines) + "\n"


def main() -> int:
    fresh = build()
    if "--check" in sys.argv:
        if not OUT.exists() or OUT.read_text() != fresh:
            print(f"{OUT.relative_to(ROOT)} is out of date; run python3 tool/rust_licenses.py")
            return 1
        return 0
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(fresh)
    return 0


if __name__ == "__main__":
    sys.exit(main())
