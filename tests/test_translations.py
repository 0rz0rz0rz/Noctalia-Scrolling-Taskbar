#!/usr/bin/env python3
"""Checks key sync between the plugin sources and
translations/en.json.

Extracts every tr("key") / trp("key") string literal from menu.luau +
taskbar.luau and asserts each key exists in scrolling-taskbar/translations/
en.json (a trp key counts when bare, .one or .other exists - luau_trp falls
back to the bare key). The host
logs a warning and returns the key itself on a miss (plugin_i18n.cpp), so
drift here would silently ship a raw key as a label. The gen-replica-menu and
gen-replica-states scripts call this and fail on drift.

Run with:  python3 tests/test_translations.py
"""
import pathlib
import re
import sys

from harness import load_texts

HERE = pathlib.Path(__file__).resolve().parent  # tests/
SRC_FILES = [
    HERE.parent / "scrolling-taskbar" / "menu.luau",
    HERE.parent / "scrolling-taskbar" / "taskbar.luau",
    HERE.parent / "scrolling-taskbar" / "positions.luau",
]

# tr("key") / tr("key", ...) with a double-quoted literal key only; a
# computed key (tr(var)) would not be caught - the sources use literals only.
TR_RE = re.compile(r'\btr\(\s*"((?:[^"\\]|\\.)*)"\s*[,)]')
# trp("key", count, ...): the host resolves <key>.one/.other and falls back
# to the bare key (luau_host.cpp luau_trp), so any of the three counts.
TRP_RE = re.compile(r'\btrp\(\s*"((?:[^"\\]|\\.)*)"\s*[,)]')


def main() -> int:
    catalog = load_texts()
    missing = []
    seen = set()
    for path in SRC_FILES:
        text = path.read_text(encoding="utf-8")
        for m in TR_RE.finditer(text):
            key = m.group(1)
            seen.add(key)
            if key not in catalog:
                missing.append(f"{path.name}: {key}")
        for m in TRP_RE.finditer(text):
            key = m.group(1)
            seen.add(key)
            if not any(v in catalog for v in (key, key + ".one", key + ".other")):
                missing.append(f"{path.name}: {key} (no bare/.one/.other)")
    if missing:
        print("tr key drift (missing from en.json):")
        for line in missing:
            print("  " + line)
        return 1
    print(f"test_translations: {len(seen)} distinct tr/trp keys, all present in en.json")
    return 0


if __name__ == "__main__":
    sys.exit(main())
