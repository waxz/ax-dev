#!/usr/bin/env python3
"""
st_mcp.py - the AX ST language server (the one AX Code runs: st-ls.exe, one
per apax project, through tools/st_ls_router.py) as an MCP server, for any
agent: check a draft before writing it, ask about names, types and APIs, see
the impact of a change, preview a rename - without building. Kept warm: the
first question about a project starts its server (a few seconds), then
answers take milliseconds; files changed on disk are picked up.

Tools (FILE relative to the workspace or absolute; LINE / COLUMN 1-based, as
the editor shows them; TEXT optional: the file's unsaved content to use in
its place, the file on disk left alone):

  st_check(file, text?)                 errors and warnings (the stricter ones of
                                        `apax verify` as errors)
  st_hover(file, line, column, text?)   type, signature, documentation
  st_complete(file, line, column, text?) what may follow there (members after "x.")
  st_signature(file, line, column, text?) the parameters of the call there
  st_definition(file, line, column)     where it is declared
  st_references(file, line, column)     where it is used
  st_rename(file, line, column, new_name) the edits a rename makes (a preview: nothing written)
  st_outline(file)                      its declarations
  st_symbols(query)                     declarations by name, in every project in use

    claude mcp add st -- python tools/st_mcp.py          # Claude Code (from the workspace)
    {"mcpServers": {"st": {"command": "python", "args": ["<workspace>/tools/st_mcp.py"]}}}

MCP over stdio (JSON-RPC 2.0, one message per line); the standard library
only. tools/test_st_mcp.py.
"""
import json
import os
import subprocess
import sys
import threading
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import st_lsp  # noqa: E402
import st_ls_router  # noqa: E402

SERVER = {"name": "st-language-server", "version": "0.1.0"}
PROTOCOLS = ("2025-06-18", "2025-03-26", "2024-11-05")
SEVERITY = {1: "error", 2: "warning", 3: "info", 4: "hint"}
KINDS = {1: "file", 2: "module", 3: "namespace", 5: "class", 6: "method", 7: "property", 8: "field",
         9: "constructor", 10: "enum", 11: "interface", 12: "function", 13: "variable", 14: "constant",
         22: "enum member", 23: "struct", 25: "operator", 26: "type parameter"}


class Lsp:
    """The router as this server's language server (one, kept running)."""

    def __init__(self):
        self.proc = None
        self.lock = threading.Condition()
        self.answers, self.diagnostics, self.published = {}, {}, {}
        self.next_id = 0
        self.versions = {}
        self.abandoned = set()

    def start(self):
        if self.proc is not None and self.proc.poll() is None:
            return
        self.proc = subprocess.Popen([sys.executable, str(HERE / "st_ls_router.py")], stdin=subprocess.PIPE,
                                     stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                     env=dict(os.environ, ST_LS_WORKSPACE=str(st_lsp.ROOT)))
        threading.Thread(target=self._read, daemon=True).start()
        self.request("initialize", {"processId": os.getpid(), "rootUri": st_lsp.uri_of(st_lsp.ROOT),
                                    "capabilities": {}})
        self.notify("initialized", {})

    def _read(self):
        stream = self.proc.stdout
        while True:
            msg = st_ls_router.read_message(stream)
            if msg is None:
                return
            with self.lock:
                if msg.get("method") == "textDocument/publishDiagnostics":
                    uri = st_lsp.uri_of(st_lsp.path_of(msg["params"]["uri"]))
                    self.diagnostics[uri] = msg["params"]["diagnostics"]
                    self.published[uri] = time.time()
                elif "id" in msg and "method" not in msg:
                    if msg["id"] in self.abandoned:
                        self.abandoned.discard(msg["id"])
                    else:
                        self.answers[msg["id"]] = msg
                self.lock.notify_all()

    def send(self, msg):
        st_ls_router.write_message(self.proc.stdin, threading.Lock(), dict(msg, jsonrpc="2.0"))

    def notify(self, method, params):
        self.send({"method": method, "params": params})

    def request(self, method, params, timeout=120):
        with self.lock:
            self.next_id += 1
            rid = self.next_id
        self.send({"id": rid, "method": method, "params": params})
        end = time.time() + timeout
        with self.lock:
            while rid not in self.answers:
                if not self.lock.wait(max(0.0, end - time.time())):
                    self.abandoned.add(rid)                  # its late answer is dropped, not kept
                    raise TimeoutError(f"{method}: no answer in {timeout} s")
            msg = self.answers.pop(rid)
        if "error" in msg:
            raise RuntimeError(msg["error"].get("message", "error"))
        return msg.get("result")

    # -- documents --------------------------------------------------------------------------
    def with_text(self, path: Path, text):
        """The document as the server should see it: the file, or `text` in its place."""
        uri = st_lsp.uri_of(path)
        disk = path.read_text(encoding="utf-8-sig") if path.exists() else ""
        v = self.versions.get(uri, 0) + 1
        self.versions[uri] = v + 1
        self.notify("textDocument/didOpen", {"textDocument": {"uri": uri, "languageId": "st", "version": v,
                                                              "text": disk}})
        # the server analyses a document on a change, not on an open: always one (the text, or the file's)
        self.notify("textDocument/didChange", {"textDocument": {"uri": uri, "version": v + 1},
                                               "contentChanges": [{"text": disk if text is None else text}]})
        return uri, disk

    def restore(self, uri, disk):
        v = self.versions.get(uri, 0) + 1
        self.versions[uri] = v
        self.notify("textDocument/didChange", {"textDocument": {"uri": uri, "version": v},
                                               "contentChanges": [{"text": disk}]})
        self.notify("textDocument/didClose", {"textDocument": {"uri": uri}})

    def close(self, uri):
        """Close a document a tool opened from the file on disk: left open, the router would not announce
        later changes to that file (it trusts the client's copy), and answers about it would go stale."""
        self.notify("textDocument/didClose", {"textDocument": {"uri": uri}})

    def release(self, uri, disk, draft):
        """Done with a document of a tool call: a draft is put back to the file's text, then closed."""
        if draft:
            self.restore(uri, disk)
        else:
            self.close(uri)

    def diagnostics_after(self, uri, since, quiet=0.6, timeout=30.0):
        """The diagnostics the server publishes for `uri` after `since`, once it has been quiet
        a moment (it may publish more than once)."""
        end = time.time() + timeout
        with self.lock:
            while time.time() < end:
                t = self.published.get(uri, 0)
                if t > since and time.time() - t >= quiet:
                    return self.diagnostics.get(uri, [])
                self.lock.wait(0.1)
            return self.diagnostics.get(uri, []) if self.published.get(uri, 0) > since else None


LSP = Lsp()


# -- helpers ------------------------------------------------------------------------------------

def disk_text(path: Path) -> str:
    return path.read_text(encoding="utf-8-sig") if path.exists() else ""


def file_of(name: str, check: bool = True) -> Path:
    p = Path(name)
    p = (p if p.is_absolute() else st_lsp.ROOT / p).resolve()
    if check and p.suffix.lower() != ".st":
        raise ValueError(f"{name}: not an ST source (.st)")
    return p


def shown(uri_or_path) -> str:
    path = st_lsp.path_of(uri_or_path) if isinstance(uri_or_path, str) else uri_or_path
    try:
        return path.resolve().relative_to(st_lsp.ROOT.resolve()).as_posix()
    except ValueError:
        return str(path)


def where(loc) -> str:
    uri = loc.get("uri") or loc.get("targetUri")
    rng = loc.get("range") or loc.get("targetSelectionRange") or loc.get("targetRange") or {}
    start = rng.get("start", {})
    return f"{shown(uri)}:{start.get('line', 0) + 1}:{start.get('character', 0) + 1}"


def position(args) -> dict:
    return {"line": int(args["line"]) - 1, "character": int(args["column"]) - 1}


def at(args, text_allowed=True):
    path = file_of(args["file"])
    if not path.exists() and not args.get("text"):
        raise ValueError(f"no file {path}")
    uri, disk = LSP.with_text(path, args.get("text") if text_allowed else None)
    return path, uri, disk


def flat_symbols(items, depth=0, out=None):
    out = [] if out is None else out
    for s in items or []:
        loc = s.get("location") or {"uri": s.get("uri", ""), "range": s.get("selectionRange") or s.get("range", {})}
        out.append({"name": ("  " * depth) + s.get("name", ""), "kind": KINDS.get(s.get("kind"), s.get("kind")),
                    "detail": s.get("detail") or s.get("containerName") or "", "at": where(loc) if loc.get("uri") else
                    f"{(s.get('selectionRange') or s.get('range', {})).get('start', {}).get('line', 0) + 1}"})
        flat_symbols(s.get("children"), depth + 1, out)
    return out


# -- the tools ----------------------------------------------------------------------------------

PROBE = "\nST_MCP_PROBE_NOT_ST"           # appended: an error the server must report


def tool_check(args):
    """The server publishes diagnostics only when they change, and a clean file has none to
    publish - silence could be "clean" or "not analysed yet". So it is shown the text with a
    known error first (it must publish that), then the text itself (it must publish again:
    the text's diagnostics, an empty list when it is clean)."""
    path = file_of(args["file"])
    text = args.get("text")
    since = time.time()
    uri, disk = LSP.with_text(path, (disk_text(path) if text is None else text) + PROBE)
    diags = None
    try:
        if LSP.diagnostics_after(uri, since, quiet=0.2) is not None:
            since = time.time()
            v = LSP.versions.get(uri, 0) + 1
            LSP.versions[uri] = v
            LSP.notify("textDocument/didChange", {"textDocument": {"uri": uri, "version": v},
                                                  "contentChanges": [{"text": disk if text is None else text}]})
            diags = LSP.diagnostics_after(uri, since)
    finally:
        LSP.release(uri, disk, text is not None)      # also after a timeout: never leave the probe text open
    if diags is None:
        return {"file": shown(path), "error": "no diagnostics from the server in 30 s"}
    rows = [{"at": f"{shown(path)}:{d['range']['start']['line'] + 1}:{d['range']['start']['character'] + 1}",
             "severity": SEVERITY.get(d.get("severity"), "error"), "message": d.get("message", ""),
             "code": (d.get("code") or {}).get("value") if isinstance(d.get("code"), dict) else d.get("code")}
            for d in diags]
    rows.sort(key=lambda r: (r["severity"] != "error", r["at"]))
    return {"file": shown(path), "draft": args.get("text") is not None,
            "errors": sum(r["severity"] == "error" for r in rows),
            "warnings": sum(r["severity"] == "warning" for r in rows), "diagnostics": rows}


def _at_request(method, args, extra=None, text_allowed=True):
    path, uri, disk = at(args, text_allowed)
    try:
        return LSP.request(method, dict({"textDocument": {"uri": uri}, "position": position(args)}, **(extra or {})))
    finally:
        LSP.release(uri, disk, text_allowed and args.get("text") is not None)


def tool_hover(args):
    r = _at_request("textDocument/hover", args)
    return {"hover": st_lsp.plain(r.get("contents")) if r else ""}


def tool_complete(args):
    r = _at_request("textDocument/completion", args)
    items = r.get("items", []) if isinstance(r, dict) else (r or [])
    limit = int(args.get("limit", 100))
    return {"count": len(items), "items": [{"label": i.get("label"), "kind": i.get("kind"),
                                             "detail": i.get("detail", "")} for i in items[:limit]]}


def tool_signature(args):
    r = _at_request("textDocument/signatureHelp", args) or {}
    return {"signatures": [{"label": s.get("label"), "parameters": [p.get("label") for p in s.get("parameters", [])],
                            "doc": st_lsp.plain(s.get("documentation")) if s.get("documentation") else ""}
                           for s in r.get("signatures", [])],
            "active": r.get("activeSignature"), "activeParameter": r.get("activeParameter")}


def tool_definition(args):
    r = _at_request("textDocument/definition", args, text_allowed=False)
    locs = r if isinstance(r, list) else ([r] if r else [])
    return {"definitions": [where(l) for l in locs]}


def tool_references(args):
    r = _at_request("textDocument/references", args, {"context": {"includeDeclaration": True}}, text_allowed=False)
    return {"count": len(r or []), "references": [where(l) for l in r or []]}


def tool_rename(args):
    r = _at_request("textDocument/rename", args, {"newName": args["new_name"]}, text_allowed=False) or {}
    edits = []
    for uri, changes in (r.get("changes") or {}).items():
        edits += [{"at": f"{shown(uri)}:{c['range']['start']['line'] + 1}:{c['range']['start']['character'] + 1}",
                   "end": f"{c['range']['end']['line'] + 1}:{c['range']['end']['character'] + 1}",
                   "new_text": c.get("newText", "")} for c in changes]
    for dc in r.get("documentChanges") or []:
        uri = (dc.get("textDocument") or {}).get("uri", "")
        edits += [{"at": f"{shown(uri)}:{c['range']['start']['line'] + 1}:{c['range']['start']['character'] + 1}",
                   "end": f"{c['range']['end']['line'] + 1}:{c['range']['end']['character'] + 1}",
                   "new_text": c.get("newText", "")} for c in dc.get("edits", [])]
    return {"preview": True, "files": len({e["at"].split(":")[0] for e in edits}), "edits": edits}


def tool_outline(args):
    path = file_of(args["file"])
    uri, _disk = LSP.with_text(path, None)
    try:
        r = LSP.request("textDocument/documentSymbol", {"textDocument": {"uri": uri}})
    finally:
        LSP.close(uri)
    rows = flat_symbols(r)
    for row in rows:
        if row["at"].isdigit():
            row["at"] = f"{shown(path)}:{row['at']}"
    return {"file": shown(path), "symbols": rows}


def tool_symbols(args):
    if args.get("project"):                       # make sure that project's server is running
        uri, _disk = LSP.with_text(file_of(args["project"], check=False) / "apax.yml", None)
        LSP.close(uri)
    r = LSP.request("workspace/symbol", {"query": args["query"]}) or []
    return {"count": len(r), "symbols": [{"name": s.get("name"), "kind": KINDS.get(s.get("kind"), s.get("kind")),
                                          "container": s.get("containerName", ""), "at": where(s["location"])}
                                         for s in r[:int(args.get("limit", 100))]]}


def _schema(props, required):
    return {"type": "object", "properties": props, "required": required}


FILE = {"type": "string", "description": "the .st file, relative to the workspace or absolute"}
LINE = {"type": "integer", "description": "1-based, as the editor shows it"}
COL = {"type": "integer", "description": "1-based, as the editor shows it"}
TEXT = {"type": "string", "description": "optional: the file's unsaved content, used in its place (the file is not touched)"}
TOOLS = [
    ("st_check", tool_check, "Errors and warnings of an ST file, or of a draft of it (text) before it is written: "
     "the AX compiler front end's own diagnostics, as AX Code's Problems view.",
     _schema({"file": FILE, "text": TEXT}, ["file"])),
    ("st_hover", tool_hover, "Type, signature and documentation of the name at a position.",
     _schema({"file": FILE, "line": LINE, "column": COL, "text": TEXT}, ["file", "line", "column"])),
    ("st_complete", tool_complete, "What may be written at a position (after 'x.' the members of x).",
     _schema({"file": FILE, "line": LINE, "column": COL, "text": TEXT, "limit": {"type": "integer"}},
             ["file", "line", "column"])),
    ("st_signature", tool_signature, "The parameters of the call at a position.",
     _schema({"file": FILE, "line": LINE, "column": COL, "text": TEXT}, ["file", "line", "column"])),
    ("st_definition", tool_definition, "Where the name at a position is declared.",
     _schema({"file": FILE, "line": LINE, "column": COL}, ["file", "line", "column"])),
    ("st_references", tool_references, "Where the name at a position is used (its declaration included).",
     _schema({"file": FILE, "line": LINE, "column": COL}, ["file", "line", "column"])),
    ("st_rename", tool_rename, "The edits renaming the name at a position would make, in every file: a "
     "preview - nothing is written.",
     _schema({"file": FILE, "line": LINE, "column": COL, "new_name": {"type": "string"}},
             ["file", "line", "column", "new_name"])),
    ("st_outline", tool_outline, "The declarations of an ST file (namespaces, types, classes, methods, fields).",
     _schema({"file": FILE}, ["file"])),
    ("st_symbols", tool_symbols, "Declarations by name across the projects whose servers run (project: start "
     "that one's first, e.g. libs/axdev-logistics).",
     _schema({"query": {"type": "string"}, "project": {"type": "string"}, "limit": {"type": "integer"}}, ["query"])),
]
BY_NAME = {t[0]: t for t in TOOLS}


def handle(msg):
    method, mid = msg.get("method"), msg.get("id")
    if mid is None:
        return None
    try:
        if method == "initialize":
            asked = (msg.get("params") or {}).get("protocolVersion")
            result = {"protocolVersion": asked if asked in PROTOCOLS else PROTOCOLS[0],
                      "capabilities": {"tools": {"listChanged": False}}, "serverInfo": SERVER,
                      "instructions": "The SIMATIC AX ST language server (as in AX Code) on this workspace: check "
                                      "a draft with st_check before writing a .st file; confirm names and APIs "
                                      "with st_hover / st_complete / st_symbols instead of guessing; st_references "
                                      "before changing a declaration. apax build / apax test stay the final word."}
        elif method == "ping":
            result = {}
        elif method == "tools/list":
            result = {"tools": [{"name": n, "description": d, "inputSchema": s} for n, _f, d, s in TOOLS]}
        elif method == "tools/call":
            params = msg.get("params") or {}
            tool = BY_NAME.get(params.get("name"))
            if tool is None:
                return {"jsonrpc": "2.0", "id": mid, "error": {"code": -32602, "message": f"unknown tool {params.get('name')}"}}
            try:
                LSP.start()
                data = tool[1](params.get("arguments") or {})
                text, error = json.dumps(data, ensure_ascii=False), "error" in data
            except (OSError, ValueError, KeyError, RuntimeError, TimeoutError) as e:
                text, error = f"{type(e).__name__}: {e}", True
            result = {"content": [{"type": "text", "text": text}], "isError": bool(error)}
        else:
            return {"jsonrpc": "2.0", "id": mid, "error": {"code": -32601, "message": f"no method {method}"}}
    except Exception as e:  # noqa: BLE001 - a server answers, whatever happens
        return {"jsonrpc": "2.0", "id": mid, "error": {"code": -32603, "message": f"{type(e).__name__}: {e}"}}
    return {"jsonrpc": "2.0", "id": mid, "result": result}


def serve(stdin=sys.stdin, stdout=sys.stdout):
    for line in stdin:
        line = line.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except ValueError:
            stdout.write(json.dumps({"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": "parse error"}}) + "\n")
            stdout.flush()
            continue
        answer = handle(msg) if isinstance(msg, dict) else None
        if answer is not None:
            stdout.write(json.dumps(answer, ensure_ascii=False) + "\n")
            stdout.flush()


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8")
    sys.stdin.reconfigure(encoding="utf-8")
    serve()
