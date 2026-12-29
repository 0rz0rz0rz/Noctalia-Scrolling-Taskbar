#!/usr/bin/env python3
"""Run the plugin's checks and print one line per check.

  python tools/check.py                # everything
  python tools/check.py drag menu      # only tests/test_drag.py and tests/test_menu.py
  python tools/check.py -v ...         # also print the output of passing checks

Needs Python 3.11+ and `luau`. ruff, `noctalia` and the community-plugins validator
(NOCTALIA_VALIDATOR=<path to validate-plugins.py>) are used when present, and reported
as skipped when not.

Most tests are Python scripts that write one Luau file each to tests/build/: a mock of
the Noctalia host, the plugin's source, and the checks. `luau` then runs those files.
"""
import argparse
import os
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
TESTS = ROOT / "tests"
BUILD = TESTS / "build"
PLUGIN = ROOT / "scrolling-taskbar"
TIMEOUT = 120  # seconds per command


def run(argv, cwd=ROOT):
    try:
        done = subprocess.run([str(a) for a in argv], cwd=cwd, capture_output=True, text=True, timeout=TIMEOUT)
    except subprocess.TimeoutExpired:
        return 1, f"no result after {TIMEOUT} seconds"
    return done.returncode, done.stdout + done.stderr


def run_test(path):
    """One test script, then the Luau files it wrote."""
    code, output = run([sys.executable, path])
    if code != 0:
        return code, output
    topic = path.stem.removeprefix("test_")
    names = ["main", "unsupported"] if topic == "basics" else [topic]
    for built in [BUILD / f"replica-{name}.luau" for name in names]:
        if built.exists():
            code, text = run(["luau", built])
            output += text
            if code != 0:
                break
    return code, output


def validate(script):
    """The community-plugins validator, on a repository that holds only this plugin."""
    with tempfile.TemporaryDirectory() as folder:
        shutil.copytree(PLUGIN, Path(folder) / PLUGIN.name)
        return run([sys.executable, script, "--profile", "community", "--root", folder])


def checks(topics):
    tests = sorted(TESTS.glob("test_*.py"))
    if topics:
        known = {t.stem.removeprefix("test_"): t for t in tests}
        unknown = [t for t in topics if t.removeprefix("test_") not in known]
        if unknown:
            sys.exit(f"no such test: {', '.join(unknown)} (known: {', '.join(known)})")
        tests = [known[t.removeprefix("test_")] for t in topics]
    for test in tests:
        yield test.stem, lambda test=test: run_test(test)
    if topics:
        return
    for name in ("taskbar", "menu", "positions"):
        yield f"load {name}.luau", lambda name=name: run(["luau", PLUGIN / f"{name}.luau"])
    yield "catalog.toml", lambda: run([sys.executable, ROOT / "tools" / "catalog.py", "--check"])
    yield "ruff", (lambda: run(["ruff", "check", "."])) if shutil.which("ruff") else None
    yield "noctalia lint", (lambda: run(["noctalia", "plugins", "lint", PLUGIN])) if shutil.which("noctalia") else None
    script = os.environ.get("NOCTALIA_VALIDATOR")
    yield "community validator", (lambda: validate(script)) if script else None


def main():
    parser = argparse.ArgumentParser(description="Run the plugin's checks.")
    parser.add_argument("topics", nargs="*", help="test names; none = all checks")
    parser.add_argument("-v", "--verbose", action="store_true", help="print the output of passing checks too")
    args = parser.parse_args()
    if shutil.which("luau") is None:
        sys.exit("luau is missing: https://github.com/luau-lang/luau/releases")
    shutil.rmtree(BUILD, ignore_errors=True)

    failed = 0
    with ThreadPoolExecutor(max_workers=min(8, os.cpu_count() or 1)) as pool:
        jobs = [(name, pool.submit(job) if job else None) for name, job in checks(args.topics)]
        for name, job in jobs:
            if job is None:
                print(f"skip  {name} (not installed)")
                continue
            code, output = job.result()
            print(f"{'ok  ' if code == 0 else 'FAIL'}  {name}")
            if code != 0:
                failed += 1
                shown = [line for line in output.splitlines() if not line.startswith("ok - ")]
                print("\n".join("      " + line for line in shown[-40:]))
            elif args.verbose:
                print("\n".join("      " + line for line in output.splitlines()))
    if failed:
        sys.exit(f"{failed} checks failed")
    print("all checks passed")


if __name__ == "__main__":
    main()
