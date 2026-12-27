#!/usr/bin/env python3
"""Checks plugin.toml: the required keys, the community repository's rules, and that
entries, texts and commands match the source."""
import re
import sys
import tomllib
from pathlib import Path

from harness import load_texts

PLUGIN = Path(__file__).resolve().parents[1] / "scrolling-taskbar"
KINDS = ("widget", "shortcut", "launcher_provider", "desktop_widget", "panel", "layer", "service")
manifest = tomllib.loads((PLUGIN / "plugin.toml").read_text(encoding="utf-8"))
texts = load_texts()
source = "".join(path.read_text(encoding="utf-8") for path in sorted(PLUGIN.glob("*.luau")))
errors = []


def check(ok, message):
    if not ok:
        errors.append(message)


for name in ("id", "name", "version", "plugin_api", "author", "license", "icon", "description", "dependencies", "tags"):
    check(name in manifest, f"missing key: {name}")
plugin_id = str(manifest.get("id"))
author, _, name = plugin_id.partition("/")
check(re.fullmatch(r"[a-z0-9][a-z0-9._-]*/[a-z0-9][a-z0-9._-]*", plugin_id), f"bad id: {plugin_id}")
check(name == PLUGIN.name, "the folder is not named like the id")
check(author == manifest.get("author"), "the author is not the id's first part")
check(re.fullmatch(r"(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)", str(manifest.get("version"))), "bad version")
check(type(manifest.get("plugin_api")) is int, "plugin_api is not a number")
check(0 < len(manifest.get("description", "")) <= 120, "the description is not 1 to 120 characters long")
check(all(tag == tag.lower() for tag in manifest.get("tags", [])), "tags are not lowercase")
check(f'PLUGIN_ID = "{plugin_id}"' in source, "taskbar.luau uses another plugin id")

entries = [entry for kind in KINDS for entry in manifest.get(kind, [])]
check(entries, "no entries")
check(len({entry["id"] for entry in entries}) == len(entries), "two entries share an id")
for entry in entries:
    check((PLUGIN / entry["entry"]).is_file(), f"missing file: {entry['entry']}")

for setting in manifest.get("setting", []):
    for text in ("label_key", "description_key"):
        check(setting[text] in texts, f"{setting['key']}: {text} is not in en.json")
    check(f'getConfig("{setting["key"]}")' in source, f"{setting['key']} is never read")

# Commands run as { "command", ... } or inside the launch script.
commands = set(re.findall(r'runAsync\(\{ "([^"]+)"', source)) | {"setsid", "gtk-launch"}
check(commands <= set(manifest.get("dependencies", [])),
      f"not in dependencies: {commands - set(manifest.get('dependencies', []))}")

print("\n".join(errors) or "plugin.toml is fine")
sys.exit(1 if errors else 0)
