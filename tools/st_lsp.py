#!/usr/bin/env python3
"""
st_lsp.py - the Siemens AX ST language server (the one behind AX Code's
Problems view, hovers and completions) from the command line: the
compiler front end's own diagnostics for the project - or for a draft of a
file before it is saved - and its answers about names, types and APIs.
No AX Code, no licence, no PLC: it runs .apax/packages/@ax/st-ls-<os>-x64/bin/st-ls(.exe)
(on Linux without a Linux build: dotnet --roll-forward Major .../st-ls-win-x64/bin/st-ls.dll)
directly (not through `apax st-ls`, whose signature notices on stdout break
the protocol - see apax.cmd).

    python tools/st_lsp.py check --workspace           # every project of the workspace
    python tools/st_lsp.py --project libs/axdev-math check   # one project
    python tools/st_lsp.py check libs/axdev-logistics/src/laser_banner_scanner.st --errors
    python tools/st_lsp.py check --draft libs/axdev-math/src/x.st=C:/tmp/x_draft.st
                                                       # the draft as if it were that file
    python tools/st_lsp.py hover tests/sim-exchange/src/sim_exchange_demo.st 198 29
    python tools/st_lsp.py complete tests/sim-exchange/src/sim_exchange_demo.st 152 15
    python tools/st_lsp.py complete src/x.st 40 18 --draft C:/tmp/x_draft.st   # after "tcpClient." in a draft
    python tools/st_lsp.py definition tests/sim-exchange/src/sim_exchange_demo.st 198 29
    python tools/st_lsp.py symbols TcpClient
    python tools/st_lsp.py tests                       # the AxUnit tests it found

LINE and COL are 1-based, as the editor shows them. `check` exits 1 when
there are errors. This is the analysis `apax build` starts with, not the
code generation: `apax build` / `apax test` remain the final word; and
tools/st_sim.py --check / --test run the logic in Python.
"""
from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path
from typing import Dict, List, Optional
from urllib.parse import unquote, urlparse

ROOT = Path(__file__).resolve().parent.parent                 # the workspace
DEFAULT_PROJECT = ROOT / "apps" / "warehouse-line"


def is_project(folder: Path) -> bool:
    """An Apax app / lib project: an apax.yml that is not the workspace's."""
    yml = folder / "apax.yml"
    if not yml.is_file():
        return False
    for line in yml.read_text(encoding="utf-8", errors="replace").splitlines():
        if line.replace('"', "").replace("'", "").replace(" ", "") == "type:workspace":
            return False
    return True


def project_of(path: Path) -> Path:
    """The project a file belongs to: the nearest folder above it with a
    project apax.yml (apps/warehouse-line when there is none)."""
    root = ROOT.resolve()
    for folder in [path.resolve()] + list(path.resolve().parents):
        if folder == root or root not in folder.parents:
            break
        if is_project(folder):
            return folder
    return DEFAULT_PROJECT.resolve()


def projects() -> list:
    """Every installed project of the workspace (libs/*, apps/*, tests/*)."""
    out = []
    for group in ("libs", "apps", "tests"):
        for folder in sorted((ROOT / group).glob("*")):
            if is_project(folder) and (folder / ".apax" / "dependencies.json").exists():
                out.append(folder.resolve())
    return out
SEVERITY = {1: "error", 2: "warning", 3: "info", 4: "hint"}


def uri_of(path: Path) -> str:
    """A file URI as the server writes them (file:///c:/..., drive letter in
    lower case): another spelling is another document to it."""
    uri = path.resolve().as_uri()
    if os.name == "nt" and len(uri) > 9 and uri.startswith("file:///") and uri[9] == ":":
        uri = uri[:8] + uri[8].lower() + uri[9:]
    return uri


def path_of(uri: str) -> Path:
    p = unquote(urlparse(uri).path)
    if os.name == "nt" and p.startswith("/") and len(p) > 2 and p[2] == ":":
        p = p[1:]
    return Path(p)


def shown(path: Path) -> str:
    """A path as it is printed: relative to the project, where it can be;
    a library under .apax/packages/<name> as its libs/<name> source."""
    try:
        rel = path.resolve().relative_to(ROOT.resolve())
    except ValueError:
        try:
            rel = path.relative_to(ROOT)
        except ValueError:
            return str(path)
    return rel.as_posix()


def server_command(root: Path, plugins: bool = True, tag: str = "") -> tuple:
    """(the command line, its plugin config file) that starts the project's ST language server:
    st-ls.exe itself, as AX Code's ST extension starts it (`apax st-ls` prints signature notices
    on stdout, which break the protocol), with the AxUnit plugin (its tests) when `plugins`."""
    packages = root / ".apax" / "packages" / "@ax"
    command = server_launch(root)
    if command is None:
        raise SystemExit(f"no language server in {packages}: install the project (apax install, "
                         f"or python tools/apax_deps.py offline)")
    assemblies = [Path(command[-1]).parent / "AX.ST.LanguageServer.Handlers.dll"]
    if plugins:
        assemblies.insert(0, packages / "axunitst-ls-contrib" / "bin" / "AxUnitST.LanguageServer.Contrib.dll")
    config = Path(tempfile.gettempdir()) / f"st_lsp_plugin-config_{os.getpid()}{tag}.json"
    config.write_text(json.dumps({"Plugins": {"ExtensionAssemblies": [str(a) for a in assemblies if a.exists()]}}))
    return command + [f"--plugin-config={config}", f"--clientProcessId={os.getpid()}"], config


def server_launch(root: Path) -> Optional[list]:
    """How to start the project's language server on this machine, or None when it is not installed:
    the build for this OS (st-ls-win-x64/bin/st-ls.exe, st-ls-linux-x64/bin/st-ls), else another
    OS's build through `dotnet` (it is .NET 8 IL; --roll-forward Major runs it on a newer runtime,
    e.g. Ubuntu's dotnet-runtime-10.0). The last element is always the server's own file."""
    packages = root / ".apax" / "packages" / "@ax"
    native = packages / "st-ls-win-x64" / "bin" / "st-ls.exe" if os.name == "nt" \
        else packages / "st-ls-linux-x64" / "bin" / "st-ls"
    if native.is_file():
        return [str(native)]
    for build in ("st-ls-linux-x64", "st-ls-win-x64"):
        dll = packages / build / "bin" / "st-ls.dll"
        if dll.is_file():
            return ["dotnet", "--roll-forward", "Major", str(dll)]
    return None


class StLanguageServer:
    """The ST language server on this project, over stdio."""

    def __init__(self, root: Path = DEFAULT_PROJECT, plugins=True):
        command, config = server_command(root, plugins)
        self.config_path = config
        self.root = root
        self.proc = subprocess.Popen(command, cwd=root, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                     stderr=subprocess.DEVNULL)
        self.lock = threading.Condition()
        self.next_id = 0
        self.responses: Dict[int, dict] = {}
        self.diagnostics: Dict[str, list] = {}
        self.tests: list = []
        self.last_event = time.time()
        self.semantics_changed = 0
        threading.Thread(target=self._read, daemon=True).start()
        uri = uri_of(root)
        self.request("initialize", {
            "processId": os.getpid(), "rootUri": uri,
            "workspaceFolders": [{"uri": uri, "name": root.name}],
            "capabilities": {
                "textDocument": {
                    "synchronization": {"dynamicRegistration": True, "didSave": True},
                    "publishDiagnostics": {"relatedInformation": True},
                    "hover": {"dynamicRegistration": True, "contentFormat": ["markdown", "plaintext"]},
                    "completion": {"dynamicRegistration": True,
                                   "completionItem": {"documentationFormat": ["markdown", "plaintext"]}},
                    "definition": {"dynamicRegistration": True},
                    "signatureHelp": {"dynamicRegistration": True},
                    "documentSymbol": {"dynamicRegistration": True}},
                "workspace": {"configuration": True, "workspaceFolders": True,
                              "symbol": {"dynamicRegistration": True},
                              "didChangeWatchedFiles": {"dynamicRegistration": True}}}}, timeout=60)
        self.notify("initialized", {})

    # -- protocol ---------------------------------------------------------------------
    def _read(self):
        f = self.proc.stdout
        while True:
            line = f.readline()
            if not line:
                return
            if not line.lower().startswith(b"content-length"):
                continue
            n = int(line.split(b":")[1])
            while f.readline() not in (b"\r\n", b"\n", b""):
                pass
            msg = json.loads(f.read(n))
            method = msg.get("method")
            if "id" in msg and method:                      # a request to us: we have nothing to add
                self._send({"jsonrpc": "2.0", "id": msg["id"],
                            "result": [None] * len(msg.get("params", {}).get("items", []))
                            if method == "workspace/configuration" else None})
                continue
            with self.lock:
                self.last_event = time.time()
                if method == "textDocument/publishDiagnostics":
                    self.diagnostics[msg["params"]["uri"]] = msg["params"]["diagnostics"]
                elif method == "siemens.st-lang/workspace/onSemanticsChanged":
                    self.semantics_changed += 1
                elif method == "siemens.extension-messaging":
                    message = msg.get("params", {}).get("message", {})
                    if isinstance(message, dict) and "testCases" in message:
                        self.tests = message["testCases"]
                elif "id" in msg:
                    self.responses[msg["id"]] = msg
                self.lock.notify_all()

    def _send(self, msg):
        body = json.dumps(msg).encode("utf-8")
        self.proc.stdin.write(b"Content-Length: %d\r\n\r\n" % len(body) + body)
        self.proc.stdin.flush()

    def notify(self, method, params):
        self._send({"jsonrpc": "2.0", "method": method, "params": params})

    def request(self, method, params, timeout=30.0):
        with self.lock:
            self.next_id += 1
            rid = self.next_id
        self._send({"jsonrpc": "2.0", "id": rid, "method": method, "params": params})
        end = time.time() + timeout
        with self.lock:
            while rid not in self.responses:
                left = end - time.time()
                if left <= 0:
                    raise TimeoutError(f"{method}: no answer in {timeout} s")
                self.lock.wait(left)
            msg = self.responses.pop(rid)
        if "error" in msg:
            raise RuntimeError(f"{method}: {msg['error'].get('message')}")
        return msg.get("result")

    def settle(self, quiet=1.5, timeout=90.0, since=0):
        """Wait until the analysis is done: a semantics-changed event after
        `since`, then `quiet` seconds without news."""
        end = time.time() + timeout
        with self.lock:
            while time.time() < end:
                if self.semantics_changed > since and time.time() - self.last_event >= quiet:
                    return True
                self.lock.wait(0.2)
        return False

    # -- documents --------------------------------------------------------------------
    def open(self, path: Path, text: Optional[str] = None):
        """Open a file as the editor does; with `text`, then change it to that
        text (unsaved): the server analyses a document again on a change,
        not on an open."""
        uri = uri_of(path)
        disk = path.read_text(encoding="utf-8-sig") if path.exists() else ""
        self.notify("textDocument/didOpen", {"textDocument": {
            "uri": uri, "languageId": "st", "version": 1, "text": disk}})
        if text is not None:
            self.notify("textDocument/didChange", {"textDocument": {"uri": uri, "version": 2},
                                                   "contentChanges": [{"text": text}]})

    def close(self):
        try:
            self.request("shutdown", None, timeout=5)
            self.notify("exit", None)
        except Exception:
            pass
        try:
            self.proc.wait(3)
        except subprocess.TimeoutExpired:
            self.proc.kill()
        try:
            self.config_path.unlink()
        except OSError:
            pass


# -- output ------------------------------------------------------------------------------

def plain(content) -> str:
    """Hover / documentation content as text."""
    if content is None:
        return ""
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return "\n".join(plain(c) for c in content)
    return content.get("value", "")


def position(args) -> dict:
    return {"line": args.line - 1, "character": args.col - 1}


def location_text(loc) -> str:
    uri = loc.get("uri") or loc.get("targetUri")
    rng = loc.get("range") or loc.get("targetSelectionRange") or loc.get("targetRange")
    return f"{shown(path_of(uri))}:{rng['start']['line'] + 1}:{rng['start']['character'] + 1}"


# -- commands ----------------------------------------------------------------------------

def full(p: str) -> Path:
    return Path(p).resolve() if Path(p).is_absolute() else (Path.cwd() / p).resolve()


def drafts_of(args) -> dict:
    out = {}
    for item in args.draft or []:
        target, _, draft = item.partition("=")
        out[full(target)] = Path(draft).read_text(encoding="utf-8-sig")
    return out


# Warnings of the AX language server that are bugs in this code base, so they fail `check`
# (and `apax verify`): a class instance copied where a reference was meant (an IN_OUT carrier
# stored in an interface: the network would hold a copy), a parameter or local hiding a field
# ('Speed_mps := speed_mps' assigns the field to itself; names are case-insensitive).
STRICT = {"Core.PartialAssignmentBetweenClasses", "Core.DuplicateName"}


def check_project(project: Path, args, files, drafts) -> list:
    """Diagnostics of the files in `project` (its own sources and tests: a
    library's files are reported by its own project, not by every user)."""
    ls = StLanguageServer(project)
    try:
        return _check(ls, args, files, drafts, project)
    finally:
        ls.close()


def cmd_check(args) -> int:
    drafts = drafts_of(args)
    files = [full(f) for f in args.files] + list(drafts)
    if args.project:
        selected = [full(args.project)]
    elif args.workspace:
        selected = projects()
    elif files:
        selected = sorted({project_of(f) for f in files})
    elif Path.cwd().resolve() == ROOT.resolve():
        selected = projects()
    else:
        selected = [project_of(Path.cwd())]
    rows = []
    for project in selected:
        mine = [f for f in files if project == f or project in f.parents]
        if files and not mine and not args.project:
            continue
        rows += check_project(project, args, mine, {k: v for k, v in drafts.items() if project in k.parents})
    rows = sorted({(f, line, col, "error" if code in STRICT else sev, message, code)
                   for f, line, col, sev, message, code in rows})
    for f, line, col, sev, message, code in rows:
        print(f"{f}:{line}:{col}: {sev}: {message}" + (f" [{code}]" if code else ""))
    errors = sum(1 for r in rows if r[3] == "error")
    print(f"{errors} error(s), {len(rows) - errors} other(s) in {len(selected)} project(s)")
    return 1 if errors else 0


def _check(ls: StLanguageServer, args, files, drafts, project) -> list:
    ls.settle(timeout=args.timeout)
    if drafts:
        before = ls.semantics_changed
        for target_path, text in drafts.items():
            ls.open(target_path, text)
        ls.settle(timeout=args.timeout, since=before)
    wanted = set(files) | set(drafts)
    rows = []
    for uri, diags in ls.diagnostics.items():
        path = path_of(uri).resolve()
        if project not in path.parents:                  # a library seen through .apax: its own project reports it
            continue
        if wanted and not any(path == w or w in path.parents for w in wanted):
            continue
        for d in diags:
            sev = SEVERITY.get(d.get("severity", 1), "error")
            if args.errors and sev != "error":
                continue
            start = d["range"]["start"]
            rows.append((shown(path), start["line"] + 1, start["character"] + 1, sev,
                         d["message"], d.get("code") or ""))
    return rows


def _doc(ls: StLanguageServer, args) -> dict:
    path = full(args.file)
    ls.settle(timeout=args.timeout)
    before = ls.semantics_changed
    draft = Path(args.draft).read_text(encoding="utf-8-sig") if args.draft else None
    ls.open(path, draft)
    ls.settle(timeout=10, since=before, quiet=0.5)
    return {"textDocument": {"uri": uri_of(path)}, "position": position(args)}


def cmd_hover(ls, args) -> int:
    result = ls.request("textDocument/hover", _doc(ls, args))
    text = plain(result.get("contents")) if result else ""
    print(text or "(nothing)")
    return 0 if text else 1


def cmd_complete(ls, args) -> int:
    result = ls.request("textDocument/completion", _doc(ls, args))
    items = result.get("items", []) if isinstance(result, dict) else (result or [])
    if args.prefix:
        items = [i for i in items if i["label"].lower().startswith(args.prefix.lower())]
    kinds = {2: "method", 3: "function", 5: "field", 6: "variable", 7: "class", 8: "interface", 9: "namespace",
             10: "property", 13: "enum", 14: "keyword", 20: "enum member", 21: "constant", 22: "struct", 25: "type"}
    for i in items[:args.limit]:
        detail = i.get("detail") or ""
        print(f"{i['label']:<32} {kinds.get(i.get('kind'), '')}  {detail}".rstrip())
    if len(items) > args.limit:
        print(f"... {len(items) - args.limit} more (--limit)")
    return 0 if items else 1


def cmd_definition(ls, args) -> int:
    result = ls.request("textDocument/definition", _doc(ls, args))
    locations = result if isinstance(result, list) else ([result] if result else [])
    for loc in locations:
        print(location_text(loc))
    return 0 if locations else 1


def cmd_symbols(ls, args) -> int:
    ls.settle(timeout=args.timeout)
    result = ls.request("workspace/symbol", {"query": args.query}) or []
    for s in result[:args.limit]:
        container = s.get("containerName") or ""
        print(f"{s['name']:<32} {container:<40} {location_text(s['location'])}")
    return 0 if result else 1


def cmd_tests(ls, args) -> int:
    ls.settle(timeout=args.timeout)
    for t in ls.tests:
        loc = t.get("sourceLocation", {})
        print(f"{t['name']:<80} {shown(Path(loc.get('file', '')))}:{loc.get('line', '')}")
    print(f"{len(ls.tests)} test(s)")
    return 0


def main(argv=None) -> int:
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    ap = argparse.ArgumentParser(description="The AX ST language server from the command line.")
    ap.add_argument("--timeout", type=float, default=90.0, help="longest wait for the analysis (s)")
    ap.add_argument("--project", help="the project folder to analyse (default: the one the file is in, "
                                      "the current folder's, or apps/warehouse-line)")
    sub = ap.add_subparsers(dest="command", required=True)
    c = sub.add_parser("check", help="diagnostics (all files, or these files / folders)")
    c.add_argument("files", nargs="*")
    c.add_argument("--errors", action="store_true", help="errors only")
    c.add_argument("--workspace", action="store_true", help="every installed project of the workspace")
    c.add_argument("--draft", action="append", metavar="FILE=DRAFT",
                   help="check DRAFT's text as if it were FILE (nothing is written)")
    for name, helptext in (("hover", "what a name is: its type, signature, documentation"),
                           ("complete", "what can be written here"),
                           ("definition", "where a name is declared")):
        s = sub.add_parser(name, help=helptext)
        s.add_argument("file")
        s.add_argument("line", type=int)
        s.add_argument("col", type=int)
        s.add_argument("--draft", metavar="DRAFT", help="ask about DRAFT's text as if it were FILE (unsaved)")
        if name == "complete":
            s.add_argument("--prefix", help="only items starting with this")
            s.add_argument("--limit", type=int, default=60)
    s = sub.add_parser("symbols", help="declarations whose names match")
    s.add_argument("query")
    s.add_argument("--limit", type=int, default=60)
    sub.add_parser("tests", help="the AxUnit tests the server found")
    args = ap.parse_args(argv)
    if args.command == "check":
        return cmd_check(args)
    if args.project:
        project = full(args.project)
    elif getattr(args, "file", None):
        project = project_of(full(args.file))
    else:
        project = project_of(Path.cwd())
    ls = StLanguageServer(project)
    try:
        return {"hover": cmd_hover, "complete": cmd_complete, "definition": cmd_definition,
                "symbols": cmd_symbols, "tests": cmd_tests}[args.command](ls, args)
    finally:
        ls.close()


if __name__ == "__main__":
    raise SystemExit(main())
