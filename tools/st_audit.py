#!/usr/bin/env python3
"""
st_audit.py - audit the workspace's ST code with the AX ST language server
(the one AX Code runs, through tools/st_ls_router.py: one warm server per
project). Two passes, no build:

  diagnostics  everything the servers report on their first analysis of each
               project: errors, warnings (the stricter ones of `apax verify`
               as errors), infos, hints - a library's file seen through an
               app's .apax/packages counted once, as its libs/ source
  unused code  every type, class, interface, function, program and method
               asked for its references; one nothing refers to is sorted:
                 unreferenced       nothing uses it: dead, or API nobody uses
                 used only by tests library API exercised by its tests only
                 by another project a library's server cannot see its users
                                    in the apps: found there by name (text)
                 test code          AxUnit calls it
                 interface / override  called through an interface or a base
                                    class (matched by name)
                 configuration      a CONFIGURATION: the root of a PLC

    python tools/st_audit.py                          # the workspace, a text report
    python tools/st_audit.py --project libs/axdev-math --project apps/warehouse-line
    python tools/st_audit.py --no-references          # diagnostics only (about 25 s)
    python tools/st_audit.py --markdown audit.md --json audit.json
    python tools/st_audit.py --strict                 # exit 1 on warnings or unreferenced code too

Exit code 1 on an error (with --strict also on a warning or an unreferenced
declaration). Declarations kept on purpose go in tools/st_audit.ignore, one
pattern per line, matched (fnmatch, case-insensitive) against
"FILE::CONTAINER.NAME" (e.g. "libs/axdev-types/src/types.st::*Pose2D",
"*::RunningStats.StdDev"); # starts a comment. The whole workspace takes
about 1.5 minutes (about 1000 reference questions). tools/test_st_audit.py.
"""
from __future__ import annotations

import argparse
import collections
import fnmatch
import json
import re
import sys
import time
from pathlib import Path
from typing import Dict, List, Optional

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import st_lsp  # noqa: E402
import st_ls_router  # noqa: E402

ROOT = st_lsp.ROOT
IGNORE_FILE = HERE / "st_audit.ignore"
SEVERITY = {1: "error", 2: "warning", 3: "info", 4: "hint"}
KINDS = {2: "module", 5: "class", 6: "method", 10: "enum", 11: "interface", 12: "function", 23: "struct",
         26: "type"}
ASKED = {2, 5, 10, 11, 12, 23, 26}             # declarations asked about (and methods, but not an interface's)
CATEGORIES = ("unreferenced", "used only by tests", "by another project", "interface / override",
              "test code", "configuration")
MODIFIERS = r"(?:(?:PUBLIC|PROTECTED|PRIVATE|INTERNAL|ABSTRACT|OVERRIDE|FINAL)\s+)*"


def source_of(uri_or_path) -> str:
    """A file as its source in the workspace: a library seen through .apax/packages/<name> as libs/<name>."""
    p = st_lsp.path_of(uri_or_path) if isinstance(uri_or_path, str) else Path(uri_or_path)
    s = str(p).replace("\\", "/")
    m = re.search(r"/\.apax/packages/([^/]+)/(.*)$", s)
    if m and (ROOT / "libs" / m.group(1)).is_dir():
        return f"libs/{m.group(1)}/{m.group(2)}"
    try:
        return p.resolve().relative_to(ROOT.resolve()).as_posix()
    except ValueError:
        return s


def is_test(source: str) -> bool:
    return "/test/" in source or source.startswith("test/")


# -- the passes ----------------------------------------------------------------------------------

def diagnostics(lsp, projects: List[Path], quiet: float = 4.0, timeout: float = 300.0) -> List[dict]:
    """Every project's server started; once all have been quiet for `quiet` s, what they reported."""
    t0 = time.time()
    for p in projects:
        files = sorted(st_ls_router.project_files(p))
        if files:
            lsp.request("textDocument/documentSymbol", {"textDocument": {"uri": files[0]}}, timeout=180)
    while time.time() - t0 < timeout:
        with lsp.lock:
            last = max(lsp.published.values(), default=t0)
        if time.time() - last > quiet and time.time() - t0 > 2 * quiet:
            break
        time.sleep(0.3)
    wanted = {p.resolve() for p in projects}
    out: Dict[tuple, dict] = {}
    for uri, items in list(lsp.diagnostics.items()):
        src = source_of(uri)
        owner = st_lsp.project_of(ROOT / src)
        if owner.resolve() not in wanted:
            continue
        for d in items:
            code = d.get("code")
            code = code.get("value") if isinstance(code, dict) else code
            key = (src, d["range"]["start"]["line"] + 1, d["range"]["start"]["character"] + 1, d.get("message", ""))
            out[key] = {"file": src, "line": key[1], "column": key[2],
                        "severity": SEVERITY.get(d.get("severity"), "error"), "code": code,
                        "message": d.get("message", "")}
    order = {s: i for i, s in enumerate(SEVERITY.values())}
    return sorted(out.values(), key=lambda d: (order.get(d["severity"], 9), d["file"], d["line"], d["column"]))


def _walk(symbols, parent=None):
    for s in symbols or []:
        yield s, parent
        yield from _walk(s.get("children"), s)


def references(lsp, projects: List[Path], progress=None) -> List[dict]:
    """Every declaration asked about, with where its references are (its own server's view)."""
    rows = []
    for p in projects:
        for uri in sorted(st_ls_router.project_files(p)):
            src = source_of(uri)
            syms = lsp.request("textDocument/documentSymbol", {"textDocument": {"uri": uri}}) or []
            for s, parent in _walk(syms):
                kind = s.get("kind")
                if kind not in ASKED and kind != 6:
                    continue
                if kind == 6 and parent is not None and parent.get("kind") == 11:
                    continue                        # an interface's method: used through the implementations
                start = (s.get("selectionRange") or s.get("range"))["start"]
                refs = lsp.request("textDocument/references", {
                    "textDocument": {"uri": uri}, "position": start,
                    "context": {"includeDeclaration": False}}) or []
                where = collections.Counter("test" if is_test(source_of(r["uri"])) else "src" for r in refs)
                rows.append({"file": src, "line": start["line"] + 1, "kind": KINDS.get(kind, str(kind)),
                             "name": s.get("name", ""), "container": (parent or {}).get("name", ""),
                             "refs_src": where.get("src", 0), "refs_test": where.get("test", 0)})
                if progress:
                    progress(len(rows))
    return rows


# -- sorting what nothing refers to --------------------------------------------------------------------

def sources(projects: List[Path]) -> Dict[str, str]:
    """The ST sources of every project (the workspace's, for the name search), by source path."""
    out = {}
    for p in projects:
        for uri in st_ls_router.project_files(p):
            src = source_of(uri)
            if "/.apax/" not in src:
                out[src] = st_lsp.path_of(uri).read_text(encoding="utf-8-sig", errors="replace")
    return out


def short_name(name: str) -> str:
    return name.split("(")[0].split(":")[0].strip().split(".")[-1].strip()


def classify(rows: List[dict], texts: Dict[str, str], project_of=None) -> List[dict]:
    """Each row a declaration nothing in its own project's source (outside tests) refers to,
    with its category; the rows something refers to are left out."""
    project_of = project_of or (lambda src: st_lsp.project_of(ROOT / src))
    alltext = "\n".join(texts.values())
    iface = set()
    for m in re.finditer(r"\bINTERFACE\b(.*?)\bEND_INTERFACE\b", alltext, re.S | re.I):
        iface |= {x.lower() for x in re.findall(r"\bMETHOD\s+" + MODIFIERS + r"([A-Za-z_]\w*)", m.group(1), re.I)}
    declared = collections.Counter(x.lower() for x in re.findall(r"\bMETHOD\s+" + MODIFIERS + r"([A-Za-z_]\w*)",
                                                                  alltext, re.I))
    configurations = {x.lower() for x in re.findall(r"\bCONFIGURATION\s+([A-Za-z_]\w*)", alltext, re.I)}
    owners = {src: project_of(src) for src in texts}
    out = []
    for r in rows:
        if r["refs_src"] > 0:
            continue
        name = short_name(r["name"])
        low = name.lower()
        row = dict(r, elsewhere=[])
        if is_test(r["file"]):
            row["category"] = "test code"
        elif low in configurations:
            row["category"] = "configuration"
        else:
            own = project_of(r["file"])
            pat = re.compile(r"(?<![A-Za-z0-9_])" + re.escape(name) + r"(?![A-Za-z0-9_])", re.I)
            row["elsewhere"] = sorted(src for src, text in texts.items() if owners[src] != own and pat.search(text))
            if row["elsewhere"]:
                row["category"] = "by another project"
            elif r["kind"] == "method" and (low in iface or declared[low] > 1):
                row["category"] = "interface / override"
            elif r["refs_test"] > 0:
                row["category"] = "used only by tests"
            else:
                row["category"] = "unreferenced"
        out.append(row)
    return out


def load_ignore(path: Path) -> List[str]:
    if not path.is_file():
        return []
    out = []
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.split("#", 1)[0].strip()
        if line:
            out.append(line.lower())
    return out


def ignored(row: dict, patterns: List[str]) -> bool:
    key = f"{row['file']}::{(row['container'] + '.') if row['container'] else ''}{short_name(row['name'])}".lower()
    return any(fnmatch.fnmatchcase(key, p) for p in patterns)


# -- reports ------------------------------------------------------------------------------------

def where(row: dict) -> str:
    owner = f"{short_name(row['container'])}." if row.get("container") else ""
    return f"{row['file']}:{row['line']}  {row['kind']} {owner}{short_name(row['name'])}"


def text_report(result: dict) -> str:
    lines = []
    d = result["diagnostics"]
    counts = collections.Counter(x["severity"] for x in d)
    lines.append(f"ST audit: {len(result['projects'])} project(s), {result['files']} file(s) - "
                 f"{counts.get('error', 0)} error(s), {counts.get('warning', 0)} warning(s), "
                 f"{counts.get('info', 0) + counts.get('hint', 0)} info/hint(s)")
    for x in d:
        lines.append(f"  {x['severity']:7} {x['file']}:{x['line']}:{x['column']}: {x['message']}"
                     + (f" [{x['code']}]" if x["code"] else ""))
    if result.get("unused") is not None:
        by = collections.defaultdict(list)
        for r in result["unused"]:
            by[r["category"]].append(r)
        lines.append("")
        lines.append(f"Declarations nothing refers to ({result['asked']} asked; {result['ignored']} ignored by "
                     f"{IGNORE_FILE.name}): " + ", ".join(f"{len(by[c])} {c}" for c in CATEGORIES if by[c]))
        for cat in ("unreferenced", "used only by tests"):
            if by[cat]:
                lines.append(f"  {cat}:")
                lines += [f"    {where(r)}" for r in sorted(by[cat], key=lambda r: (r["file"], r["line"]))]
    lines.append(f"({result['seconds']:.0f} s)")
    return "\n".join(lines)


def markdown_report(result: dict) -> str:
    d = result["diagnostics"]
    counts = collections.Counter(x["severity"] for x in d)
    out = [f"# ST audit", "",
           f"{len(result['projects'])} project(s), {result['files']} file(s), checked by the AX ST language server "
           f"(`tools/st_audit.py`, {time.strftime('%Y-%m-%d')}).", "",
           "| Errors | Warnings | Infos / hints |", "|---|---|---|",
           f"| {counts.get('error', 0)} | {counts.get('warning', 0)} | {counts.get('info', 0) + counts.get('hint', 0)} |",
           ""]
    if d:
        out += ["## Diagnostics", "", "| Severity | Where | Message | Code |", "|---|---|---|---|"]
        out += [f"| {x['severity']} | `{x['file']}:{x['line']}:{x['column']}` | {x['message'].replace('|', '/')} | "
                f"{x['code'] or ''} |" for x in d]
        out.append("")
    if result.get("unused") is not None:
        by = collections.defaultdict(list)
        for r in result["unused"]:
            by[r["category"]].append(r)
        out += ["## Declarations nothing refers to", "",
                f"{result['asked']} declarations asked; {result['ignored']} ignored by `tools/{IGNORE_FILE.name}`.", "",
                "| Category | Count |", "|---|---|"]
        out += [f"| {c} | {len(by[c])} |" for c in CATEGORIES]
        for cat in ("unreferenced", "used only by tests"):
            if by[cat]:
                out += ["", f"### {cat[0].upper() + cat[1:]}", ""]
                out += [f"- `{r['file']}:{r['line']}` {r['kind']} "
                        f"`{(short_name(r['container']) + '.') if r['container'] else ''}{short_name(r['name'])}`"
                        for r in sorted(by[cat], key=lambda r: (r["file"], r["line"]))]
    return "\n".join(out) + "\n"


# -- main ---------------------------------------------------------------------------------------

def audit(projects: List[Path], with_references: bool = True, ignore: Optional[List[str]] = None,
          progress=None) -> dict:
    import st_mcp                                 # its client: the router, kept running for the passes
    t0 = time.time()
    lsp = st_mcp.Lsp()
    lsp.start()
    try:
        files = sum(1 for p in projects for u in st_ls_router.project_files(p) if "/.apax/" not in source_of(u))
        result = {"projects": [source_of(p) for p in projects], "files": files,
                  "diagnostics": diagnostics(lsp, projects), "unused": None, "asked": 0, "ignored": 0}
        if with_references:
            rows = references(lsp, projects, progress)
            texts = sources(st_lsp.projects())
            unused = classify(rows, texts)
            patterns = load_ignore(IGNORE_FILE) if ignore is None else ignore
            kept = [r for r in unused if not ignored(r, patterns)]
            result.update(asked=len(rows), unused=kept, ignored=len(unused) - len(kept))
    finally:
        try:
            lsp.request("shutdown", None, timeout=30)
            lsp.notify("exit", None)
            lsp.proc.wait(10)
        except Exception:  # noqa: BLE001 - the router goes with this process anyway
            pass
        for pipe in (lsp.proc.stdin, lsp.proc.stdout):
            try:
                pipe.close()
            except OSError:
                pass
    result["seconds"] = time.time() - t0
    return result


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--project", action="append", default=[], help="a project folder (default: every project)")
    ap.add_argument("--no-references", action="store_true", help="diagnostics only")
    ap.add_argument("--strict", action="store_true", help="exit 1 on warnings and unreferenced code too")
    ap.add_argument("--json", help="write the whole result here")
    ap.add_argument("--markdown", help="write a Markdown report here")
    args = ap.parse_args(argv)
    projects = [st_lsp.full(p).resolve() for p in args.project] if args.project else st_lsp.projects()
    for p in projects:
        if not (p / ".apax" / "dependencies.json").exists():
            print(f"{p}: not an installed project (apax install)", file=sys.stderr)
            return 2
    result = audit(projects, with_references=not args.no_references)
    print(text_report(result))
    if args.json:
        Path(args.json).write_text(json.dumps(result, indent=1), encoding="utf-8")
    if args.markdown:
        Path(args.markdown).write_text(markdown_report(result), encoding="utf-8")
    errors = sum(1 for d in result["diagnostics"] if d["severity"] == "error")
    warnings = sum(1 for d in result["diagnostics"] if d["severity"] == "warning")
    dead = sum(1 for r in result["unused"] or [] if r["category"] == "unreferenced")
    return 1 if errors or (args.strict and (warnings or dead)) else 0


if __name__ == "__main__":
    sys.exit(main())
