#!/usr/bin/env python3
"""
st_ls_router.py - one ST language server for the whole workspace, for an
editor or an agent that runs a single server per language (Claude Code's
plugin language servers: .claude/skills/st-lsp/). Speaks LSP on stdio to its
client and starts, per project, the server AX Code runs (st-ls.exe, as
tools/st_lsp.py starts it) the first time a file of that project is used:

  documents   didOpen / didChange / didClose / didSave go to the server of
              the file's project (the nearest apax.yml above it)
  requests    anything about a document (hover, completion, definition,
              references, rename, signature help, symbols, folding ...) to
              that server; its answer back under the client's id
  workspace   workspace/symbol asks every running server, the results merged;
              didChangeWatchedFiles / didChangeConfiguration go to every one
  diagnostics each server's, passed on; the warnings that are bugs here
              (st_lsp.STRICT) as errors, as `apax verify` counts them
  the disk    before a server answers, files of its project changed on disk
              by anything but the client (a generator, git, a script) are
              announced to it (didChangeWatchedFiles), so it never answers
              from a stale copy; a change in another project's sources (a
              library) restarts the servers that may use it at their next use

What a server asks of its client (configuration, capability registration,
progress) the router answers itself; the servers' own notifications (tests,
semantics events) stay here. Nothing but protocol goes to stdout.

    python tools/st_ls_router.py                       # on stdio (an editor / Claude Code starts it)
    ST_LS_WORKSPACE=<workspace> python st_ls_router.py # another workspace than this one
"""
from __future__ import annotations

import itertools
import json
import os
import subprocess
import sys
import threading
import time
from pathlib import Path
from typing import Dict, Optional

sys.path.insert(0, str(Path(__file__).resolve().parent))
import st_lsp  # noqa: E402

if os.environ.get("ST_LS_WORKSPACE"):
    st_lsp.ROOT = Path(os.environ["ST_LS_WORKSPACE"]).resolve()
    st_lsp.DEFAULT_PROJECT = st_lsp.ROOT / "apps" / "warehouse-line"

CAPABILITIES = {
    "textDocumentSync": {"openClose": True, "change": 1, "save": {"includeText": False}},
    "hoverProvider": True,
    "completionProvider": {"triggerCharacters": ["."], "resolveProvider": False},
    "signatureHelpProvider": {"triggerCharacters": ["(", ","]},
    "definitionProvider": True,
    "implementationProvider": True,
    "referencesProvider": True,
    "renameProvider": {"prepareProvider": True},
    "documentSymbolProvider": True,
    "workspaceSymbolProvider": True,
    "foldingRangeProvider": True,
    "codeActionProvider": True,
}
SOURCES = (".st",)
SKIP_DIRS = {".apax", "bin", "obj", "node_modules", ".git", "__pycache__"}
STRICT = st_lsp.STRICT
STARTED = itertools.count(1)       # each server gets its own plugin-config file: a restart must not share one


def log(*parts) -> None:
    if os.environ.get("ST_LS_ROUTER_LOG"):
        print("[st_ls_router]", *parts, file=sys.stderr, flush=True)


def read_message(stream) -> Optional[dict]:
    length = None
    while True:
        line = stream.readline()
        if not line:
            return None
        line = line.strip()
        if not line:
            if length is not None:
                break
            continue
        if line.lower().startswith(b"content-length:"):
            try:
                length = int(line.split(b":", 1)[1])
            except ValueError:
                length = None                       # a broken header: skip it, wait for the next message
    body = stream.read(length)
    if len(body) < length:
        return None                                 # the stream ended inside a message
    try:
        return json.loads(body)
    except ValueError:
        return {}                                   # not JSON: an empty message, ignored by the callers


def write_message(stream, lock, msg: dict) -> None:
    body = json.dumps(msg, ensure_ascii=False).encode("utf-8")
    with lock:
        stream.write(b"Content-Length: %d\r\n\r\n" % len(body) + body)
        stream.flush()


def canonical(uri: str) -> str:
    """The spelling the server uses (file:///c:/..., drive in lower case): another spelling
    would be another document to it."""
    try:
        return st_lsp.uri_of(st_lsp.path_of(uri))
    except (ValueError, OSError):
        return uri


def project_files(project: Path) -> Dict[str, float]:
    """Every ST source of a project (not its installed packages) and when it last changed."""
    out = {}
    for base, dirs, files in os.walk(project):
        dirs[:] = [d for d in dirs if d not in SKIP_DIRS]
        for f in files:
            if f.lower().endswith(SOURCES):
                p = os.path.join(base, f)
                try:
                    out[st_lsp.uri_of(Path(p))] = os.path.getmtime(p)
                except OSError:
                    pass
    return out


def project_name(project: Path) -> str:
    try:
        for line in (project / "apax.yml").read_text(encoding="utf-8", errors="replace").splitlines():
            if line.startswith("name:"):
                return line.split(":", 1)[1].strip().strip("'\"")
    except OSError:
        pass
    return project.name


def workspace_dependencies(project: Path) -> set:
    """The workspace's own libraries a project is installed with (its .apax/dependencies.json)."""
    try:
        deps = json.loads((project / ".apax" / "dependencies.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return set()
    return {name for name, d in deps.items() if isinstance(d, dict) and d.get("workspace")}


class Backend:
    """One project's st-ls.exe."""

    def __init__(self, router: "Router", project: Path):
        self.router, self.project = router, project
        command, self.config = st_lsp.server_command(project, tag=f"_{next(STARTED)}")
        self.proc = subprocess.Popen(command, cwd=project, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                     stderr=subprocess.DEVNULL)
        self.lock = threading.Lock()
        self.alive = True
        self.stale = False
        self.next_id = 0
        self.waiting: Dict[int, threading.Event] = {}
        self.answers: Dict[int, dict] = {}
        self.open_docs: set = set()
        self.files = project_files(project)
        self.checked = time.time()
        threading.Thread(target=self._read, daemon=True).start()
        try:
            self._initialize(project)
        except BaseException:
            self.stop()                             # never leave the process or its config file behind
            raise

    def _initialize(self, project: Path) -> None:
        uri = st_lsp.uri_of(project)
        answer = self.call("initialize", {
            "processId": os.getpid(), "rootUri": uri, "workspaceFolders": [{"uri": uri, "name": project.name}],
            "capabilities": {
                "textDocument": {
                    "synchronization": {"dynamicRegistration": True, "didSave": True},
                    "publishDiagnostics": {"relatedInformation": True},
                    "hover": {"dynamicRegistration": True, "contentFormat": ["markdown", "plaintext"]},
                    "completion": {"dynamicRegistration": True,
                                   "completionItem": {"documentationFormat": ["markdown", "plaintext"]}},
                    "definition": {"dynamicRegistration": True}, "references": {"dynamicRegistration": True},
                    "rename": {"dynamicRegistration": True, "prepareSupport": True},
                    "signatureHelp": {"dynamicRegistration": True},
                    "documentSymbol": {"dynamicRegistration": True, "hierarchicalDocumentSymbolSupport": True},
                    "implementation": {"dynamicRegistration": True},
                    "foldingRange": {"dynamicRegistration": True},
                    "codeAction": {"dynamicRegistration": True}},
                "workspace": {"configuration": True, "workspaceFolders": True,
                              "symbol": {"dynamicRegistration": True},
                              "didChangeWatchedFiles": {"dynamicRegistration": True}}}}, timeout=120)
        if answer is None:
            raise RuntimeError(f"{project}: the language server did not start")
        self.send({"jsonrpc": "2.0", "method": "initialized", "params": {}})
        log("started", project)

    # -- protocol ---------------------------------------------------------------------------
    def send(self, msg: dict) -> None:
        try:
            write_message(self.proc.stdin, self.lock, msg)
        except (OSError, ValueError):
            self.alive = False

    def call(self, method: str, params, timeout: float = 60.0) -> Optional[dict]:
        """A request of the router's own (not the client's): its answer, or None."""
        with self.lock:
            self.next_id += 1
            rid = f"r{self.next_id}"
            event = self.waiting[rid] = threading.Event()
        self.send({"jsonrpc": "2.0", "id": rid, "method": method, "params": params})
        if not event.wait(timeout):
            with self.lock:
                self.waiting.pop(rid, None)         # a late answer finds no waiter: dropped
            return None
        return self.answers.pop(rid, None)

    def _read(self) -> None:
        stream = self.proc.stdout
        while True:
            try:
                msg = read_message(stream)
            except (OSError, ValueError):
                msg = None
            if msg is None:
                self.alive = False
                self.router.backend_gone(self)
                return
            method = msg.get("method")
            if method and "id" in msg:                  # the server asks its client: answered here
                result = None
                if method == "workspace/configuration":
                    result = [None] * len((msg.get("params") or {}).get("items", []))
                self.send({"jsonrpc": "2.0", "id": msg["id"], "result": result})
            elif method == "textDocument/publishDiagnostics":
                self.router.diagnostics(msg)
            elif method:
                continue                                # its own events (tests, semantics, logs)
            elif isinstance(msg.get("id"), str) and msg["id"] in self.waiting:
                self.answers[msg["id"]] = msg
                self.waiting.pop(msg["id"]).set()
            else:
                self.router.answer_from_backend(self, msg)

    def sync_disk(self) -> None:
        """Announce the project's sources changed on disk since the last look (not the documents
        the client has open: those come as didChange)."""
        if time.time() - self.checked < 0.3:
            return
        self.checked = time.time()
        now = project_files(self.project)
        changes = []
        for uri, mtime in now.items():
            if uri in self.open_docs:
                continue
            if uri not in self.files:
                changes.append({"uri": uri, "type": 1})
            elif self.files[uri] != mtime:
                changes.append({"uri": uri, "type": 2})
        changes += [{"uri": uri, "type": 3} for uri in self.files if uri not in now and uri not in self.open_docs]
        self.files = now
        if changes:
            log(self.project.name, "files changed on disk:", len(changes))
            self.send({"jsonrpc": "2.0", "method": "workspace/didChangeWatchedFiles",
                       "params": {"changes": changes}})
            self.router.sources_changed(self, [c["uri"] for c in changes])

    def stop(self) -> None:
        if self.alive:
            self.call("shutdown", None, timeout=5)
            self.send({"jsonrpc": "2.0", "method": "exit"})
        try:
            self.proc.wait(3)
        except subprocess.TimeoutExpired:
            self.proc.kill()
        try:
            self.config.unlink()
        except OSError:
            pass


class Router:
    def __init__(self, stdin, stdout):
        self.stdin, self.stdout = stdin, stdout
        self.out_lock = threading.Lock()
        self.lock = threading.RLock()
        self.backends: Dict[Path, Backend] = {}
        self.pending: Dict[tuple, dict] = {}        # (backend, its id) -> {"client": id, "fan": key}
        self.fans: Dict[str, dict] = {}             # a request asked of several servers
        self.next_id = 0
        self.docs: Dict[str, dict] = {}             # canonical uri -> {"client": uri, "text": str, "version": int}
        self.client_uri: Dict[str, str] = {}        # canonical -> the client's spelling

    # -- to the client -----------------------------------------------------------------------
    def to_client(self, msg: dict) -> None:
        write_message(self.stdout, self.out_lock, msg)

    def back(self, uri: str) -> str:
        return self.client_uri.get(uri, uri)

    def diagnostics(self, msg: dict) -> None:
        params = msg.get("params", {})
        for d in params.get("diagnostics", []):
            code = d.get("code")
            if isinstance(code, dict):
                code = code.get("value")
            if code in STRICT:
                d["severity"] = 1
        params["uri"] = self.back(params.get("uri", ""))
        self.to_client({"jsonrpc": "2.0", "method": "textDocument/publishDiagnostics", "params": params})

    # -- the servers ---------------------------------------------------------------------------
    def backend_for(self, uri: str) -> Optional[Backend]:
        path = st_lsp.path_of(uri)
        project = st_lsp.project_of(path)
        with self.lock:
            b = self.backends.get(project)
            if b is not None and (not b.alive or b.stale):
                log("restarting", project.name, "(stale)" if b.stale else "(gone)")
                self.backends.pop(project, None)
                if b.alive:
                    threading.Thread(target=b.stop, daemon=True).start()
                b = None
            if b is None:
                try:
                    b = Backend(self, project)
                except (SystemExit, RuntimeError, OSError) as e:
                    log("cannot start", project, e)
                    return None
                self.backends[project] = b
                for canon, doc in self.docs.items():      # the client's open documents of that project
                    if st_lsp.project_of(st_lsp.path_of(canon)) == project:
                        self._open_in(b, canon, doc)
            b.sync_disk()
            return b

    def _open_in(self, b: Backend, canon: str, doc: dict) -> None:
        b.open_docs.add(canon)
        b.send({"jsonrpc": "2.0", "method": "textDocument/didOpen", "params": {"textDocument": {
            "uri": canon, "languageId": "st", "version": doc["version"], "text": doc["text"]}}})

    def backend_gone(self, b: Backend) -> None:
        with self.lock:
            lost = [k for k in self.pending if k[0] is b]
            for k in lost:
                entry = self.pending.pop(k)
                self._done(entry, None, error={"code": -32603, "message": "the ST language server stopped"})

    def sources_changed(self, b: Backend, uris) -> None:
        """A project's sources changed: the running servers of the projects that use it (a
        library of the workspace, in their .apax/dependencies.json) start again at their next
        use, from the files as they are now."""
        name = project_name(b.project)
        with self.lock:
            for other in self.backends.values():
                if other is not b and other.alive and name in workspace_dependencies(other.project):
                    other.stale = True

    # -- requests -----------------------------------------------------------------------------
    def forward(self, b: Backend, msg: dict, fan: Optional[str] = None) -> None:
        with self.lock:
            self.next_id += 1
            rid = self.next_id
            self.pending[(b, rid)] = {"client": msg.get("id"), "fan": fan, "method": msg.get("method")}
        out = dict(msg, id=rid)
        b.send(out)

    def answer_from_backend(self, b: Backend, msg: dict) -> None:
        with self.lock:
            entry = self.pending.pop((b, msg.get("id")), None)
        if entry is None:
            return
        self._done(entry, msg.get("result"), msg.get("error"))

    def _done(self, entry: dict, result, error=None) -> None:
        fan = entry.get("fan")
        if fan is None:
            reply = {"jsonrpc": "2.0", "id": entry["client"]}
            if error is not None:
                reply["error"] = error
            else:
                reply["result"] = self._client_uris(result)
            self.to_client(reply)
            return
        with self.lock:
            f = self.fans.get(fan)
            if f is None:
                return
            f["left"] -= 1
            if isinstance(result, list):
                f["results"].extend(result)
            if f["left"] > 0:
                return
            self.fans.pop(fan)
        seen, merged = set(), []
        for item in f["results"]:
            key = json.dumps(item, sort_keys=True)
            if key not in seen:
                seen.add(key)
                merged.append(item)
        self.to_client({"jsonrpc": "2.0", "id": f["client"], "result": self._client_uris(merged)})

    def _client_uris(self, value):
        """Locations in an answer: in the client's spelling for the documents it opened."""
        if isinstance(value, dict):
            return {k: (self.back(v) if k in ("uri", "targetUri") and isinstance(v, str) else
                        {self.back(u): self._client_uris(e) for u, e in v.items()} if k == "changes" and
                        isinstance(v, dict) else self._client_uris(v)) for k, v in value.items()}
        if isinstance(value, list):
            return [self._client_uris(v) for v in value]
        return value

    def handle(self, msg: dict) -> bool:
        """One message from the client; False: exit."""
        method, mid = msg.get("method"), msg.get("id")
        params = msg.get("params") or {}
        if method == "initialize":
            self.to_client({"jsonrpc": "2.0", "id": mid, "result": {
                "capabilities": CAPABILITIES, "serverInfo": {"name": "st-ls (per project, st_ls_router)"}}})
            return True
        if method in ("initialized", "$/setTrace"):
            return True
        if method == "shutdown":
            for b in list(self.backends.values()):
                b.stop()
            self.backends.clear()
            self.to_client({"jsonrpc": "2.0", "id": mid, "result": None})
            return True
        if method == "exit":
            return False
        if method and method.startswith("textDocument/did"):
            return self._document(method, params) or True
        if method in ("workspace/didChangeWatchedFiles", "workspace/didChangeConfiguration"):
            if method == "workspace/didChangeWatchedFiles":
                for c in params.get("changes", []):
                    c["uri"] = canonical(c["uri"])
            for b in list(self.backends.values()):
                b.send({"jsonrpc": "2.0", "method": method, "params": params})
            return True
        if method == "$/cancelRequest":
            with self.lock:
                for (b, rid), entry in list(self.pending.items()):
                    if entry["client"] == params.get("id"):
                        b.send({"jsonrpc": "2.0", "method": "$/cancelRequest", "params": {"id": rid}})
            return True
        if mid is None:
            return True                                  # another notification: nothing to do
        if method == "workspace/symbol":
            running = [b for b in self.backends.values() if b.alive]
            if not running:
                b = self.backend_for(st_lsp.uri_of(st_lsp.DEFAULT_PROJECT / "apax.yml"))
                running = [b] if b else []
            if not running:
                self.to_client({"jsonrpc": "2.0", "id": mid, "result": []})
                return True
            key = f"fan{mid}"
            with self.lock:
                self.fans[key] = {"client": mid, "left": len(running), "results": []}
            for b in running:
                b.sync_disk()
                self.forward(b, msg, fan=key)
            return True
        doc = params.get("textDocument") or {}
        if "uri" in doc:
            canon = canonical(doc["uri"])
            b = self.backend_for(canon)
            if b is None:
                self.to_client({"jsonrpc": "2.0", "id": mid, "error": {
                    "code": -32603, "message": f"no ST language server for {doc['uri']} (is its project installed?)"}})
                return True
            if canon not in b.open_docs and canon not in self.docs:
                path = st_lsp.path_of(canon)
                if path.is_file():                       # asked about a file the client never opened
                    self.docs[canon] = {"client": doc["uri"], "text": path.read_text(encoding="utf-8-sig"),
                                        "version": 1, "implicit": True}
                    self._open_in(b, canon, self.docs[canon])
            fwd = json.loads(json.dumps(msg))
            fwd["params"]["textDocument"]["uri"] = canon
            self.forward(b, fwd)
            return True
        self.to_client({"jsonrpc": "2.0", "id": mid, "error": {"code": -32601, "message": f"no method {method}"}})
        return True

    def _document(self, method: str, params: dict) -> None:
        doc = params.get("textDocument") or {}
        client = doc.get("uri", "")
        canon = canonical(client)
        if not canon.lower().endswith(SOURCES):
            return
        self.client_uri[canon] = client
        if method == "textDocument/didOpen":
            self.docs[canon] = {"client": client, "text": doc.get("text", ""), "version": doc.get("version", 1)}
            b = self.backend_for(canon)
            if b is not None and canon not in b.open_docs:
                self._open_in(b, canon, self.docs[canon])
            return
        b = self.backend_for(canon)
        if b is None:
            return
        if method == "textDocument/didChange":
            changes = params.get("contentChanges") or []
            if changes and "range" not in changes[-1]:
                entry = self.docs.setdefault(canon, {"client": client, "version": 1})
                entry["text"], entry["version"] = changes[-1].get("text", ""), doc.get("version", 1)
            if canon not in b.open_docs:
                self._open_in(b, canon, self.docs.get(canon, {"text": "", "version": 1}))
            fwd = json.loads(json.dumps(params))
            fwd["textDocument"]["uri"] = canon
            b.send({"jsonrpc": "2.0", "method": method, "params": fwd})
        elif method == "textDocument/didSave":
            b.send({"jsonrpc": "2.0", "method": method, "params": {"textDocument": {"uri": canon}}})
            path = st_lsp.path_of(canon)
            try:
                b.files[canon] = os.path.getmtime(path)
            except OSError:
                pass
            self.sources_changed(b, [canon])
        elif method == "textDocument/didClose":
            self.docs.pop(canon, None)
            if canon in b.open_docs:
                b.open_docs.discard(canon)
                b.send({"jsonrpc": "2.0", "method": method, "params": {"textDocument": {"uri": canon}}})

    def run(self) -> int:
        while True:
            msg = read_message(self.stdin)
            if msg is None:
                break
            try:
                if not self.handle(msg):
                    break
            except Exception as e:  # noqa: BLE001 - a router keeps serving
                log("error on", msg.get("method"), type(e).__name__, e)
                if msg.get("id") is not None and msg.get("method"):
                    self.to_client({"jsonrpc": "2.0", "id": msg["id"],
                                    "error": {"code": -32603, "message": f"{type(e).__name__}: {e}"}})
        for b in list(self.backends.values()):
            b.stop()
        return 0


def main() -> int:
    return Router(sys.stdin.buffer, sys.stdout.buffer).run()


if __name__ == "__main__":
    sys.exit(main())
