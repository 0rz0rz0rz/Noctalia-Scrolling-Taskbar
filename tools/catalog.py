#!/usr/bin/env python3
"""Writes catalog.toml, the list Noctalia reads when this repository is added as a Git
source. Without it the plugin does not show up there. Run it after every change to the
top part of plugin.toml, above all to the version:

    python3 tools/catalog.py            # write catalog.toml
    python3 tools/catalog.py --check    # only say whether it is up to date
"""
import json
import sys
import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CATALOG = ROOT / "catalog.toml"
KEYS = ("id", "name", "version", "author", "license", "icon", "description", "plugin_api",
        "dependencies", "tags")
HEADER = """\
# Written by tools/catalog.py from the plugin.toml files - do not edit.
# Noctalia reads this list when the repository is added as a Git source.
"""


def render():
    rows = []
    for path in sorted(ROOT.glob("*/plugin.toml")):
        manifest = tomllib.loads(path.read_text(encoding="utf-8"))
        # Strings, numbers and lists of strings look the same in JSON and TOML.
        lines = [f"{key} = {json.dumps(manifest[key], ensure_ascii=False)}" for key in KEYS]
        rows.append("\n[[plugin]]\n" + "\n".join(lines) + "\n")
    return HEADER + "".join(rows)


if __name__ == "__main__":
    text = render()
    if "--check" in sys.argv[1:]:
        if not CATALOG.exists() or CATALOG.read_text(encoding="utf-8") != text:
            sys.exit("catalog.toml is out of date: run python3 tools/catalog.py")
        print("catalog.toml is up to date")
    else:
        CATALOG.write_text(text, encoding="utf-8")
        print(f"wrote {CATALOG}")
