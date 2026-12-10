#!/usr/bin/env python3
"""
ls_remote.py - the workspace on another machine (Linux over SSH) for the AX
ST language server: no apax, no registry, no licence there; only Python 3
and a .NET runtime (8 or newer: Ubuntu's dotnet-runtime-10.0 will do).

    python tools/ls_remote.py push w1                    # to ~/dev/ax_dev on host w1
    python tools/ls_remote.py push w1 --dest ~/ax        # elsewhere
    python tools/ls_remote.py push w1 --no-packages      # sources only (packages already there)
    python tools/ls_remote.py push w1 --git              # once: the repository too (.git), so a
                                                         # Claude Code session on the host can commit

What it copies:
  - the workspace's files (git: tracked and untracked, not ignored), not .apax;
  - from ~/.apax/packages, every package a project links to: in full the
    libraries (type lib), the catalogs, the language server (st-ls,
    st-ls-win-x64) and the AxUnit plugin; of the rest (compilers, targets,
    hardware, monitor tools: Windows binaries the language server never
    reads) only apax.yml / package.json, so every link still resolves;
  - a manifest of each project's .apax: its package and catalog links and
    dependencies.json.
Then, on the host, `ls_remote.py apply` (from the copied workspace) rebuilds
each project's .apax: the links as symlinks into ~/.apax/packages there,
dependencies.json with its paths moved to the new root.

st_lsp.py then starts the Windows build there with `dotnet --roll-forward
Major st-ls.dll` (server_launch), so tools/st_lsp.py, st_ls_router.py,
st_mcp.py and st_audit.py run unchanged:

    ssh w1 'cd ~/dev/ax_dev && python3 tools/st_lsp.py check --workspace'

Push again after changing files here. Once the host's copy is a git
repository (--git), push refuses to overwrite it (--force does): work there
is synced with git instead (docs/st-language-server-linux.md). A real
`apax install` on the host replaces all of this (it needs the registry).
"""
from __future__ import annotations

import argparse
import io
import json
import os
import posixpath
import shlex
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path, PurePosixPath

ROOT = Path(__file__).resolve().parent.parent
CACHE = Path.home() / ".apax" / "packages"
MANIFEST = ".ls_remote_manifest.json"
FULL = {"@ax/st-ls", "@ax/st-ls-win-x64", "@ax/st-ls-linux-x64", "@ax/axunitst-ls-contrib"}
STUB_FILES = ("apax.yml", "package.json")


def projects() -> list:
    return sorted({p.parent.parent for p in ROOT.glob("*/*/.apax/dependencies.json")} |
                  {p.parent.parent for p in ROOT.glob("*/.apax/dependencies.json")})


def links(apax: Path):
    """(path in .apax, real target) of every package and catalog link of one project's .apax."""
    for top in ("packages", "catalogs"):
        base = apax / top
        if not base.is_dir():
            continue
        for entry in sorted(base.iterdir()):
            scoped = entry.name.startswith("@") and not (entry / "apax.yml").exists()
            for item in (sorted(entry.iterdir()) if scoped else [entry]):
                if top == "catalogs" and scoped:            # catalogs/@ax/<name>/<version>
                    for ver in sorted(item.iterdir()):
                        yield ver.relative_to(apax), Path(os.path.realpath(ver))
                else:
                    yield item.relative_to(apax), Path(os.path.realpath(item))


def under(path: Path, root: Path) -> PurePosixPath | None:
    try:
        return PurePosixPath(path.relative_to(root.resolve()).as_posix())
    except ValueError:
        try:
            return PurePosixPath(path.relative_to(root).as_posix())
        except ValueError:
            return None


def package_name(rel: PurePosixPath) -> str:
    """@ax/st-ls/11.4.57/<hash> -> @ax/st-ls"""
    parts = rel.parts
    return "/".join(parts[:2]) if parts[0].startswith("@") else parts[0]


def full_copy(target: Path, name: str, catalog: bool) -> bool:
    if catalog or name in FULL:
        return True
    yml = target / "apax.yml"
    if not yml.is_file():
        return True
    for line in yml.read_text(encoding="utf-8", errors="replace").splitlines():
        if line.startswith("type:"):
            return line.split(":", 1)[1].strip().strip("'\"") == "lib"
    return False


def build_manifest():
    entries, packages = {}, {}
    for proj in projects():
        apax = proj / ".apax"
        rows = []
        for rel, target in links(apax):
            catalog = rel.parts[0] == "catalogs"
            in_cache, in_root = under(target, CACHE), under(target, ROOT)
            if in_cache is not None:
                rows.append({"link": rel.as_posix(), "cache": str(in_cache)})
                packages[str(in_cache)] = full_copy(target, package_name(in_cache), catalog)
            elif in_root is not None:
                rows.append({"link": rel.as_posix(), "root": str(in_root)})
            else:
                print(f"  skipped {proj.relative_to(ROOT).as_posix()}/.apax/{rel.as_posix()} -> {target}")
        deps = json.loads((apax / "dependencies.json").read_text(encoding="utf-8"))
        for d in deps.values():
            p = under(Path(d.get("path", "")), ROOT) if d.get("path") else None
            d["path"] = None if p is None else str(p)            # relative to the root; apply makes it absolute
        entries[proj.relative_to(ROOT).as_posix()] = {"links": rows, "dependencies": deps}
    return {"projects": entries}, packages


def workspace_files() -> list:
    out = subprocess.run(["git", "ls-files", "-co", "--exclude-standard", "-z"], cwd=ROOT, capture_output=True,
                         check=True).stdout.decode("utf-8").split("\0")
    files = {f for f in out if f and "/.apax/" not in f and not f.startswith(".apax/") and (ROOT / f).is_file()}
    # A library's lock is git-ignored; the host gets every project's lock all the same, so its
    # copy is what apax installed here.
    files |= {(p / "apax-lock.json").relative_to(ROOT).as_posix() for p in projects() if (p / "apax-lock.json").is_file()}
    return sorted(files)


def remote_path(path: str) -> str:
    """A path as one safe word of the remote shell: quoted, a leading ~ or ~/ kept as the home folder."""
    if path == "~":
        return '"$HOME"'
    if path.startswith("~/"):
        return '"$HOME"/' + shlex.quote(path[2:])
    return shlex.quote(path)


def ssh(host: str, command: str, data: bytes | None = None) -> None:
    r = subprocess.run(["ssh", "-o", "BatchMode=yes", host, command], input=data)
    if r.returncode:
        raise SystemExit(f"ssh {host}: '{command[:80]}' failed ({r.returncode})")


def host_has_git(host: str, dest: str) -> bool:
    r = subprocess.run(["ssh", "-o", "BatchMode=yes", host, f"test -d {remote_path(dest)}/.git"])
    return r.returncode == 0


def push(host: str, dest: str, with_packages: bool, with_git: bool = False, force: bool = False) -> int:
    if not force and host_has_git(host, dest):
        raise SystemExit(f"{host}:{dest} is a git repository (work there would be overwritten): sync it with "
                         f"git (docs/st-language-server-linux.md), or push --force")
    manifest, packages = build_manifest()
    print(f"{len(manifest['projects'])} projects, {len(packages)} packages "
          f"({sum(packages.values())} in full, the rest as stubs)")

    if with_packages:
        buf = tempfile.TemporaryFile()
        with tarfile.open(fileobj=buf, mode="w") as tar:
            for rel, full in sorted(packages.items()):
                src = CACHE / Path(*PurePosixPath(rel).parts)
                if full:
                    tar.add(src, arcname=rel)
                else:
                    for f in STUB_FILES:
                        if (src / f).is_file():
                            tar.add(src / f, arcname=f"{rel}/{f}")
        print(f"packages: {buf.tell() / 1e6:.0f} MB -> {host}:~/.apax/packages")
        buf.seek(0)
        ssh(host, "mkdir -p ~/.apax/packages && tar xf - -C ~/.apax/packages", buf.read())

    files = workspace_files()
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w:gz") as tar:
        for f in files:
            tar.add(ROOT / f, arcname=f)
        data = json.dumps(manifest).encode()
        info = tarfile.TarInfo(MANIFEST)
        info.size = len(data)
        tar.addfile(info, io.BytesIO(data))
        if with_git:
            tar.add(ROOT / ".git", arcname=".git")
    print(f"workspace: {len(files)} files{' and .git' if with_git else ''}, {len(buf.getvalue()) / 1e6:.1f} MB "
          f"-> {host}:{dest}")
    # A Windows checkout may hold CRLF files (core.autocrlf true): `input` compares them as LF there.
    git = (" && git config core.autocrlf input && (grep -qx '/.ls_remote_manifest.json' .git/info/exclude"
           " || echo '/.ls_remote_manifest.json' >> .git/info/exclude) && git update-index -q --refresh; true"
           if with_git else "")
    where = remote_path(dest)
    ssh(host, f"mkdir -p {where} && tar xzf - -C {where} && cd {where} && python3 tools/ls_remote.py apply{git}",
        buf.getvalue())
    check_host(host)
    return 0


def check_host(host: str) -> None:
    """What the language server and the Claude Code plugin need on the host: `dotnet` (a .NET runtime
    >= 8) and `python` (the plugin's .lsp.json command; Ubuntu: python-is-python3)."""
    out = subprocess.run(["ssh", "-o", "BatchMode=yes", host,
                          "for c in dotnet python; do command -v $c >/dev/null && echo $c; done"],
                         capture_output=True, text=True).stdout.split()
    if "dotnet" not in out:
        print(f"warning: no `dotnet` on {host}: install a .NET runtime >= 8 (sudo apt install dotnet-runtime-10.0)")
    if "python" not in out:
        print(f"warning: no `python` on {host}: the Claude Code plugin needs it (sudo apt install python-is-python3)")
    if "dotnet" in out and "python" in out:
        print(f"{host}: dotnet and python found")


def apply() -> int:
    manifest = json.loads((ROOT / MANIFEST).read_text(encoding="utf-8"))
    for proj, spec in manifest["projects"].items():
        apax = ROOT / proj / ".apax"
        for top in ("packages", "catalogs"):
            (apax / top).mkdir(parents=True, exist_ok=True)
        for row in spec["links"]:
            link = apax / row["link"]
            target = CACHE / row["cache"] if "cache" in row else ROOT / row["root"]
            link.parent.mkdir(parents=True, exist_ok=True)
            if link.is_symlink() or link.is_file():
                link.unlink()
            elif link.is_dir():
                raise SystemExit(f"{link} is a folder, not a link: remove it first")
            os.symlink(target, link, target_is_directory=True)
        deps = spec["dependencies"]
        for d in deps.values():
            if d.get("path"):
                d["path"] = str(ROOT / d["path"])
        (apax / "dependencies.json").write_text(json.dumps(deps, indent=2), encoding="utf-8")
    print(f"{len(manifest['projects'])} projects' .apax set up in {ROOT}")
    return 0


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="command", required=True)
    p = sub.add_parser("push", help="copy the workspace and its packages to an SSH host")
    p.add_argument("host")
    p.add_argument("--dest", default="~/dev/ax_dev")
    p.add_argument("--no-packages", action="store_true", help="the packages are already there")
    p.add_argument("--git", action="store_true", help="the repository (.git) too: the host can commit")
    p.add_argument("--force", action="store_true", help="overwrite a host copy that is a git repository")
    sub.add_parser("apply", help="(on the host) rebuild every project's .apax from the manifest")
    a = ap.parse_args(argv)
    if a.command == "push":
        return push(a.host, a.dest, not a.no_packages, a.git, a.force)
    return apply()


if __name__ == "__main__":
    sys.exit(main())
