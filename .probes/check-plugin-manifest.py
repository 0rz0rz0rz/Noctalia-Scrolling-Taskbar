#!/usr/bin/env python3
"""Step 1 check: plugin.toml structure vs docs/user/plugins/development/manifest.mdx rules."""
import re, sys, tomllib, pathlib

proj = pathlib.Path(__file__).resolve().parent.parent
plugin_dir = proj / "scrolling-taskbar"
with open(plugin_dir / "plugin.toml", "rb") as f:
    m = tomllib.load(f)

errs = []

# manifest.mdx:15-28 - required keys
for k in ("id", "name", "version", "plugin_api"):
    if k not in m:
        errs.append(f"missing required key: {k}")

# id = "<author>/<plugin>"
if not re.fullmatch(r"[^/\s]+/[^/\s]+", str(m.get("id", ""))):
    errs.append("id must be '<author>/<plugin>'")

# version = exactly MAJOR.MINOR.PATCH, no leading zeros (except 0 itself)
v = str(m.get("version", ""))
if not re.fullmatch(r"(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)", v):
    errs.append(f"bad version format: {v!r}")

# plugin_api = positive integer (shell supports 3-63)
pa = m.get("plugin_api")
if not (isinstance(pa, int) and not isinstance(pa, bool) and pa > 0):
    errs.append("plugin_api must be a positive integer")
elif not (3 <= pa <= 63):
    errs.append(f"plugin_api {pa} outside supported range 3-63")

# entries: manifest.mdx:40-68 - one or more entries, each with id + entry file
kinds = ("widget", "shortcut", "launcher_provider", "desktop_widget", "panel", "layer", "service")
entries = [(kind, e) for kind in kinds for e in m.get(kind, [])]
if not entries:
    errs.append("no entries declared")
ids = []
for kind, e in entries:
    if "id" not in e or "entry" not in e:
        errs.append(f"[[{kind}]] entry missing id or entry")
        continue
    ids.append(e["id"])
    if not (plugin_dir / e["entry"]).is_file():
        errs.append(f"entry file missing on disk: {e['entry']}")
if len(ids) != len(set(ids)):
    errs.append("duplicate entry ids")

print("PASS" if not errs else "FAIL")
for e in errs:
    print(" -", e)
sys.exit(1 if errs else 0)