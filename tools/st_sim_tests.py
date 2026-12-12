#!/usr/bin/env python3
"""
st_sim_tests.py - every workspace project's AxUnit tests, run in Python by
tools/st_sim.py (no licence, no PLC).

    python tools/st_sim_tests.py                    # every project with a test/ folder
    python tools/st_sim_tests.py libs/axdev-math    # these projects

A project's tests run with its own src/ and test/ and the src/ of the
workspace libraries it depends on (its apax.yml, transitively) - what
`apax test` compiles, minus the Siemens packages st_sim models in Python.
`apax test` on the real compiler stays the final word.
"""
import os
import sys
from pathlib import Path

import yaml

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
sys.path.insert(0, str(HERE))
import st_sim  # noqa: E402


def members() -> dict:
    out = {}
    for group in ("libs", "apps", "tests"):
        for folder in sorted((ROOT / group).glob("*")):
            yml = folder / "apax.yml"
            if yml.is_file():
                data = yaml.safe_load(yml.read_text(encoding="utf-8")) or {}
                if data.get("type") in ("app", "lib"):
                    out[data["name"]] = (folder, data)
    return out


def sources(folder: Path, all_members: dict) -> list:
    """The project's src and test, and its workspace dependencies' src."""
    paths, seen = [], set()

    def visit(f: Path, data: dict, own: bool):
        if f in seen:
            return
        seen.add(f)
        for sub in (("src", "test") if own else ("src",)):
            if (f / sub).is_dir():
                paths.append(str(f / sub))
        for name in (data.get("dependencies") or {}):
            if name in all_members:
                visit(*all_members[name], own=False)

    data = yaml.safe_load((folder / "apax.yml").read_text(encoding="utf-8")) or {}
    visit(folder, data, own=True)
    return paths


def main(argv=None) -> int:
    argv = sys.argv[1:] if argv is None else argv
    all_members = members()
    if argv:
        folders = [(ROOT / a).resolve() for a in argv]
    else:
        folders = [f for f, _ in all_members.values() if (f / "test").is_dir()]
    total = failed = 0
    for folder in folders:
        rel = folder.relative_to(ROOT).as_posix()
        try:
            program = st_sim.load(sources(folder, all_members))
            results = st_sim.run_tests(program)
        except st_sim.StError as exc:
            print(f"[FAIL] {rel}: cannot load: {exc}")
            failed += 1
            total += 1
            continue
        bad = [(label, f) for label, f in results if f]
        print(f"[{'ok' if not bad else 'FAIL'}] {rel}: {len(results) - len(bad)} of {len(results)} tests passed")
        for label, f in bad:
            print(f"         {label} - {f}")
        total += len(results)
        failed += len(bad)
    print(f"{total - failed} of {total} tests passed")
    return 1 if failed or not total else 0


if __name__ == "__main__":
    raise SystemExit(main())
