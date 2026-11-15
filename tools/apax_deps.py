#!/usr/bin/env python3
"""
apax_deps.py - the Apax install records of the axdev workspace: check them,
and set them up without the registry.

    python tools/apax_deps.py status [project ...]    # every project: consistent? (changes nothing)
    python tools/apax_deps.py offline [project ...]   # set up .apax + apax-lock.json from the package cache
    python tools/apax_deps.py records <project>       # rebuild .apax records from the project's own lock

A project is a folder with an apax.yml of type app or lib (libs/*, apps/*,
tests/*); without arguments, every project of the workspace.

`apax install` (in the project folder) is the normal way. `offline` is for
when it cannot run - no registry access (an expired token), no licence:
it installs a project from what is already on this machine. The Siemens
packages come from a reference project that was installed with
`apax install` (apps/warehouse-line), the same versions it locked; the
workspace's own libraries are linked from libs/. Run `apax install` in each
project once the registry is reachable again; it replaces all of this.

What apax would write, as read from apax 4.3's cli.js:
  .apax/packages/<name>       a junction: into ~/.apax/packages/<name>/<version>/<hash>
                              for a registry package, to the library's folder for a
                              workspace one
  .apax/dependencies.json     every installed package: its apax.yml and files - for a
                              workspace library only what its `files:` lists (src, ...),
                              so its test/ is never compiled into the projects using it
  .apax/bin, .apax/catalogs   command launchers; the locked catalog version
  apax-lock.json              root (the apax.yml's dependencies), packages (registry,
                              with integrity), catalogs, workspaces: {name: {name,
                              version, dir: path from the project, dependencies}}

Before writing, `offline` and `records` copy what they replace to
<project>/.apax/.tmp/backup-<time>/.
"""
from __future__ import annotations

import argparse
import fnmatch
import json
import os
import posixpath
import shutil
import subprocess
import sys
import time
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
REFERENCE = ROOT / "apps" / "warehouse-line"          # installed with apax install: the versions to use
CACHE = Path.home() / ".apax" / "packages"
SKIP_DIRS = {".apax", ".git", "node_modules", "bin", "obj", "__pycache__"}


# -- the workspace -----------------------------------------------------------------------

def load_yaml(path: Path) -> dict:
    with open(path, encoding="utf-8") as f:
        return yaml.safe_load(f) or {}


def load_json(path: Path, default=None):
    if not path.exists():
        return default
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def write_json(path: Path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write(json.dumps(data, indent=2, ensure_ascii=False) + "\n")


def projects() -> dict:
    """{name: folder} of the workspace's app and lib projects (apax.yml up
    to four levels below the root, as apax looks for them)."""
    out = {}
    for dirpath, dirs, files in os.walk(ROOT):
        rel = Path(dirpath).relative_to(ROOT)
        dirs[:] = [d for d in dirs if d not in SKIP_DIRS and not d.startswith(".")]
        if len(rel.parts) > 4:
            dirs[:] = []
            continue
        if "apax.yml" in files and rel.parts:
            yml = load_yaml(Path(dirpath) / "apax.yml")
            if yml.get("type") in ("app", "lib"):
                name = yml.get("name")
                if name in out:
                    raise SystemExit(f"two projects are named {name}: {out[name]} and {dirpath}")
                out[name] = Path(dirpath)
    return out


def member_files(folder: Path) -> list:
    """A workspace library's files as a consumer sees them: apax.yml and
    what `files:` lists (folders recursively)."""
    yml = load_yaml(folder / "apax.yml")
    out = ["apax.yml"]
    for pattern in yml.get("files") or ["src"]:
        target = folder / pattern
        if target.is_dir():
            for dirpath, dirs, files in os.walk(target):
                dirs[:] = sorted((d for d in dirs if d not in SKIP_DIRS), key=str.lower)
                for f in sorted(files, key=str.lower):
                    out.append(Path(dirpath, f).relative_to(folder).as_posix())
        elif target.is_file():
            out.append(Path(pattern).as_posix())
        else:
            out += [p.relative_to(folder).as_posix() for p in sorted(folder.glob(pattern)) if p.is_file()]
    return list(dict.fromkeys(out))


def file_list(root: Path) -> list:
    """Every file of an installed package (registry): root files first."""
    top, deeper = [], []
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames.sort(key=str.lower)
        rel = os.path.relpath(dirpath, root).replace("\\", "/")
        for f in sorted(filenames, key=str.lower):
            (top if rel == "." else deeper).append(f if rel == "." else f"{rel}/{f}")
    return top + deeper


def junction(link: Path, target: Path):
    link.parent.mkdir(parents=True, exist_ok=True)
    if os.path.lexists(link):
        try:
            if Path(os.path.realpath(link)) == target.resolve():
                return
        except OSError:
            pass
        try:
            os.rmdir(link)                      # a junction (or empty folder): removes the link only
        except OSError:
            raise SystemExit(f"{link} exists and is not a link: remove it by hand")
    if os.name == "nt":
        subprocess.run(["cmd", "/c", "mklink", "/J", str(link), str(target)], check=True, capture_output=True)
    else:
        os.symlink(target, link, target_is_directory=True)


def backup(project: Path, paths):
    dest = project / ".apax" / ".tmp" / time.strftime("backup-%Y%m%d-%H%M%S")
    for p in paths:
        if p.is_file():
            dest.mkdir(parents=True, exist_ok=True)
            shutil.copy2(p, dest / p.name)
    return dest


# -- command launchers (as apax writes them) ---------------------------------------------

def _short(name):
    return name.split("/", 1)[1] if "/" in name else name


def _scope(name):
    return name.split("/", 1)[0].lstrip("@") if "/" in name else ""


def _commands(apax_yml: dict, name: str) -> dict:
    out = {}
    for cmd, spec in (apax_yml.get("contributedCommands") or {}).items():
        if isinstance(spec, dict) and spec.get("bin"):
            out[cmd] = spec["bin"]
    bin_ = (apax_yml.get("_internalPackageJsonPassthrough") or {}).get("bin")
    if isinstance(bin_, str):
        out.setdefault(_short(name), bin_)
    elif isinstance(bin_, dict):
        for cmd, path in bin_.items():
            out.setdefault(cmd, path)
    return out


def _shims(name: str, bin_path: str):
    bin_path = posixpath.normpath(bin_path)
    win = "\\".join(["..", "packages", *name.split("/"), *bin_path.split("/")])
    posix = "/".join(["..", "packages", name, bin_path])
    head = "#!/bin/sh\nbasedir=$(dirname \"$(echo \"$0\" | sed -e 's,\\\\,/,g')\")\n\n" \
           "case `uname` in\n    *CYGWIN*) basedir=`cygpath -w \"$basedir\"`;;\nesac\n\n"
    if bin_path.endswith(".js"):
        cmd = ("@SETLOCAL\r\n@IF EXIST \"%~dp0\\node.exe\" (\r\n"
               f"  \"%~dp0\\node.exe\"  \"%~dp0\\{win}\" %*\r\n) ELSE (\r\n"
               "  @SET PATHEXT=%PATHEXT:;.JS;=;%\r\n"
               f"  node  \"%~dp0\\{win}\" %*\r\n)\r\n")
        sh = head + ("if [ -x \"$basedir/node\" ]; then\n"
                     f"  exec \"$basedir/node\"  \"$basedir/{posix}\" \"$@\"\nelse\n"
                     f"  exec node  \"$basedir/{posix}\" \"$@\"\nfi\n")
    else:
        cmd = f"@SETLOCAL\r\n@\"%~dp0\\{win}\"   %*\r\n"
        sh = head + f"\"$basedir/{posix}\"   \"$@\"\nexit $?\n"
    return cmd, sh


def write_bins(project: Path, entries: dict):
    bin_dir = project / ".apax" / "bin"
    bin_dir.mkdir(parents=True, exist_ok=True)
    count = 0
    for name, entry in entries.items():
        if entry.get("workspace"):
            continue
        for cmd, bin_path in _commands(entry.get("apaxYml") or {}, name).items():
            text = _shims(name, bin_path)
            for base in (cmd, f"{_scope(name)}#{_short(name)}#{cmd}"):
                with open(bin_dir / (base + ".CMD"), "w", encoding="utf-8", newline="") as f:
                    f.write(text[0])
                with open(bin_dir / base, "w", encoding="utf-8", newline="") as f:
                    f.write(text[1])
            count += 1
    return count


# -- offline install ---------------------------------------------------------------------

def offline(project: Path, members: dict) -> int:
    ref_deps = load_json(REFERENCE / ".apax" / "dependencies.json", {})
    ref_lock = load_json(REFERENCE / "apax-lock.json", {})
    if not ref_deps or not ref_lock:
        raise SystemExit(f"{REFERENCE}: not installed (no .apax/dependencies.json or apax-lock.json)")
    yml = load_yaml(project / "apax.yml")
    entries, todo = {}, []
    for section, dev in (("dependencies", False), ("devDependencies", True)):
        todo += [(n, dev) for n in (yml.get(section) or {})]
    while todo:
        name, dev = todo.pop(0)
        if name in entries:
            entries[name]["dev"] = entries[name]["dev"] and dev
            continue
        link = project / ".apax" / "packages" / Path(*name.split("/"))
        if name in members:
            folder = members[name]
            m_yml = load_yaml(folder / "apax.yml")
            entries[name] = {"name": name, "version": str(m_yml.get("version")), "path": str(link),
                             "workspace": True, "dev": dev, "apaxYml": m_yml, "files": member_files(folder),
                             "_target": folder}
            todo += [(n, dev) for n in (m_yml.get("dependencies") or {})]
        elif name in ref_deps and not ref_deps[name].get("workspace"):
            ref = ref_deps[name]
            # the reference's own link (its recorded path may predate a move of the project)
            target = Path(os.path.realpath(REFERENCE / ".apax" / "packages" / Path(*name.split("/"))))
            if not target.is_dir():
                raise SystemExit(f"{name}: the reference's {ref['path']} is broken")
            entries[name] = {**{k: v for k, v in ref.items() if k != "path"}, "path": str(link), "dev": dev,
                             "_target": target}
            # its dependencies: as its apax.yml and the lock list them, and the platform
            # builds it declares optional (st-ls -> st-ls-win-x64): those installed here
            ref_yml = ref.get("apaxYml") or {}
            wanted = set(ref_yml.get("dependencies") or {})
            wanted |= set(((ref_lock.get("packages") or {}).get(name) or {}).get("dependencies") or {})
            wanted |= set((ref_yml.get("_internalPackageJsonPassthrough") or {}).get("optionalDependencies") or {})
            todo += [(n, dev) for n in sorted(wanted) if n in ref_deps or n in members]
        else:
            raise SystemExit(f"{project.relative_to(ROOT)}: {name} is neither a workspace library nor in the "
                             f"reference install ({REFERENCE.relative_to(ROOT)}); it needs apax install")
    saved = backup(project, [project / ".apax" / "dependencies.json", project / "apax-lock.json"])
    for name, e in entries.items():
        junction(project / ".apax" / "packages" / Path(*name.split("/")), e.pop("_target"))
    deps_json = dict(entries)
    catalogs = {}
    for cat_name in (yml.get("catalogs") or {}):
        ref = ref_deps.get(cat_name)
        if ref is None:
            continue
        version = ref["version"]
        link = project / ".apax" / "catalogs" / Path(*cat_name.split("/")) / version
        junction(link, Path(os.path.realpath(REFERENCE / ".apax" / "catalogs" / Path(*cat_name.split("/")) / version)))
        deps_json[cat_name] = {**ref, "path": str(link)}
        catalogs[cat_name] = (ref_lock.get("catalogs") or {}).get(cat_name)
    write_json(project / ".apax" / "dependencies.json", deps_json)
    launchers = write_bins(project, entries)
    (project / ".apax" / ".tmp").mkdir(parents=True, exist_ok=True)
    root = {"name": yml.get("name"), "version": str(yml.get("version"))}
    for section in ("dependencies", "devDependencies", "catalogs"):
        if yml.get(section):
            root[section] = {k: str(v) for k, v in yml[section].items()}
    lock = {"name": yml.get("name"), "version": str(yml.get("version")), "lockFileVersion": "2",
            "installStrategy": ref_lock.get("installStrategy", "strict"), "root": root,
            "packages": {n: ref_lock["packages"][n] for n, e in sorted(entries.items())
                         if not e["workspace"] and n in ref_lock.get("packages", {})},
            "workspaces": {n: {"name": n, "version": e["version"],
                               "dir": os.path.relpath(members[n], project),
                               "dependencies": {k: str(v) for k, v in
                                                (e["apaxYml"].get("dependencies") or {}).items()}}
                           for n, e in sorted(entries.items()) if e["workspace"]},
            "catalogs": {k: v for k, v in catalogs.items() if v}}
    write_json(project / "apax-lock.json", lock)
    ws = sum(1 for e in entries.values() if e["workspace"])
    print(f"{project.relative_to(ROOT).as_posix()}: {len(entries) - ws} packages, {ws} workspace libraries, "
          f"{launchers} commands, {len(catalogs)} catalog(s) (before: {saved.relative_to(ROOT).as_posix()})")
    return 0


def workspace_lock(members: dict):
    """apax-lock.json at the workspace root: every project's locked packages.
    apax run from the root (`apax verify`) checks the signatures of all the
    projects' packages against the lock in the current folder - without one
    it refuses ("No apax-lock.json found")."""
    root_yml = load_yaml(ROOT / "apax.yml")
    packages, catalogs, workspaces = {}, {}, {}
    for folder in members.values():
        lock = load_json(folder / "apax-lock.json", None)
        if not lock:
            continue
        for name, entry in (lock.get("packages") or {}).items():
            if name in packages and packages[name].get("version") != entry.get("version"):
                raise SystemExit(f"{name}: two versions in the workspace ({packages[name].get('version')}, "
                                 f"{entry.get('version')}) - apax install")
            packages[name] = entry
        catalogs.update(lock.get("catalogs") or {})
    for name, folder in members.items():
        yml = load_yaml(folder / "apax.yml")
        workspaces[name] = {"name": name, "version": str(yml.get("version")), "dir": os.path.relpath(folder, ROOT),
                            "dependencies": {k: str(v) for k, v in (yml.get("dependencies") or {}).items()}}
    lock = {"name": root_yml.get("name"), "version": str(root_yml.get("version")), "lockFileVersion": "2",
            "installStrategy": "strict", "root": {"name": root_yml.get("name"), "version": str(root_yml.get("version"))},
            "packages": dict(sorted(packages.items())), "workspaces": dict(sorted(workspaces.items())),
            "catalogs": catalogs}
    write_json(ROOT / "apax-lock.json", lock)
    print(f"workspace: apax-lock.json with {len(packages)} packages of {len(workspaces)} projects")


# -- status ------------------------------------------------------------------------------

def status_of(project: Path, members: dict) -> list:
    problems = []
    rel = project.relative_to(ROOT).as_posix()
    yml = load_yaml(project / "apax.yml")
    deps_json = load_json(project / ".apax" / "dependencies.json", None)
    lock = load_json(project / "apax-lock.json", None)
    fix = f"apax install in {rel} (or: apax deps_offline)"
    if deps_json is None:
        return [f"{rel}: not installed (no .apax/dependencies.json) - {fix}"]
    if lock is None:
        problems.append(f"{rel}: no apax-lock.json - {fix}")
    else:
        for section in ("dependencies", "devDependencies"):
            want = {k: str(v) for k, v in (yml.get(section) or {}).items()}
            have = {k: str(v) for k, v in ((lock.get("root") or {}).get(section) or {}).items()}
            if want != have:
                problems.append(f"{rel}: apax.yml {section} differ from apax-lock.json - {fix}")
        for name, entry in (lock.get("packages") or {}).items():
            if str(entry.get("resolved", "")).startswith("file:"):
                problems.append(f"{rel}: {name} is a file: dependency; use the workspace library by version")
    for section in ("dependencies", "devDependencies"):
        for name in (yml.get(section) or {}):
            if name not in deps_json:
                problems.append(f"{rel}: {name} is not installed - {fix}")
    for name, entry in deps_json.items():
        if name in members and entry.get("workspace"):
            want = member_files(members[name])
            if sorted(entry.get("files", [])) != sorted(want):
                problems.append(f"{rel}: the file list of {name} is out of date (a .st file added or removed, "
                                f"or its files: changed) - apax deps_offline, then restart the language server")
        link = project / ".apax" / "packages" / Path(*name.split("/"))
        if entry.get("path") and "catalogs" not in entry["path"] and not link.exists():
            problems.append(f"{rel}: {name} is recorded but .apax/packages/{name} is missing - {fix}")
    if not (project / ".apax" / "bin" / "build.CMD").exists():
        problems.append(f"{rel}: .apax/bin has no 'build' launcher - {fix}")
    return problems


def status(selected) -> int:
    members = projects()
    all_problems = []
    for project in selected:
        problems = status_of(project, members)
        print(f"{'ok      ' if not problems else 'PROBLEM '} {project.relative_to(ROOT).as_posix()}")
        for p in problems:
            print(f"           {p}")
        all_problems += problems
    print(f"{len(selected)} project(s): " + ("consistent" if not all_problems else f"{len(all_problems)} problem(s)"))
    return 1 if all_problems else 0


# -- records from a project's own lock (lost .apax) --------------------------------------

def records(project: Path) -> int:
    lock = load_json(project / "apax-lock.json", None)
    if lock is None:
        raise SystemExit(f"{project}: no apax-lock.json")
    members = projects()
    entries = {}
    yml = load_yaml(project / "apax.yml")
    prod = set()
    todo = list(yml.get("dependencies") or {})
    while todo:
        n = todo.pop()
        if n in prod:
            continue
        prod.add(n)
        todo += list(((lock.get("packages") or {}).get(n) or {}).get("dependencies") or {})
        todo += list(((lock.get("workspaces") or {}).get(n) or {}).get("dependencies") or {})
    for name, p in sorted((lock.get("packages") or {}).items()):
        link = project / ".apax" / "packages" / Path(*name.split("/"))
        if not link.is_dir():
            continue
        apax_yml = load_yaml(link / "apax.yml")
        entries[name] = {"name": name, "version": p["version"], "path": str(link), "workspace": False,
                         "dev": name not in prod, "apaxYml": apax_yml, "files": file_list(link)}
    for name in (lock.get("workspaces") or {}):
        if name in members:
            link = project / ".apax" / "packages" / Path(*name.split("/"))
            junction(link, members[name])
            entries[name] = {"name": name, "version": str(load_yaml(members[name] / "apax.yml").get("version")),
                             "path": str(link), "workspace": True, "dev": name not in prod,
                             "apaxYml": load_yaml(members[name] / "apax.yml"), "files": member_files(members[name])}
    saved = backup(project, [project / ".apax" / "dependencies.json"])
    write_json(project / ".apax" / "dependencies.json", entries)
    n = write_bins(project, entries)
    print(f"{project.relative_to(ROOT).as_posix()}: {len(entries)} records, {n} commands "
          f"(before: {saved.relative_to(ROOT).as_posix()})")
    return 0


def resolve(names) -> list:
    members = projects()
    if not names:
        return sorted(members.values(), key=lambda p: p.relative_to(ROOT).as_posix())
    out = []
    for n in names:
        p = (ROOT / n).resolve() if not Path(n).is_absolute() else Path(n)
        if not (p / "apax.yml").exists():
            raise SystemExit(f"{n}: not a project folder")
        out.append(p)
    return out


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("command", choices=("status", "offline", "records"))
    ap.add_argument("projects", nargs="*", help="project folders (default: every project)")
    args = ap.parse_args(argv)
    if args.command == "status":
        return status(resolve(args.projects))
    if args.command == "offline":
        members = projects()
        selected = resolve(args.projects)
        # the reference first: the others copy its versions
        selected.sort(key=lambda p: p != REFERENCE.resolve())
        for p in selected:
            offline(p, members)
        workspace_lock(members)
        return 0
    if len(args.projects) != 1:
        raise SystemExit("records: one project folder")
    return records(resolve(args.projects)[0])


if __name__ == "__main__":
    raise SystemExit(main())
