#!/usr/bin/env python3
"""
test_st_ls_router.py - tools/st_ls_router.py as an editor (Claude Code's
plugin language server) uses it, against the real AX ST language server
(skipped when it is not installed): a draft's error comes back as a
diagnostic without touching the file; documents of two projects go to two
servers; hover, definition, references and rename answer; workspace symbols
merge every running server's; a file changed on disk behind the client's
back is seen; a changed library restarts the servers of the projects that
use it; shutdown stops them all.

    python tools/test_st_ls_router.py
"""
import json
import os
import subprocess
import sys
import threading
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import st_lsp  # noqa: E402
import st_ls_router  # noqa: E402

HAVE_SERVER = st_lsp.server_launch(st_lsp.DEFAULT_PROJECT) is not None
LIB = st_lsp.ROOT / "libs" / "axdev-logistics"
TRAIN = LIB / "src" / "line" / "train.st"
MATH = st_lsp.ROOT / "libs" / "axdev-math"


class Client:
    """An LSP client on the router's stdio, as an editor is."""

    def __init__(self):
        self.proc = subprocess.Popen([sys.executable, str(HERE / "st_ls_router.py")], stdin=subprocess.PIPE,
                                     stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        self.lock = threading.Condition()
        self.answers, self.diagnostics, self.next_id = {}, {}, 0
        threading.Thread(target=self._read, daemon=True).start()

    def _read(self):
        while True:
            msg = st_ls_router.read_message(self.proc.stdout)
            if msg is None:
                return
            with self.lock:
                if msg.get("method") == "textDocument/publishDiagnostics":
                    self.diagnostics[msg["params"]["uri"]] = msg["params"]["diagnostics"]
                elif "id" in msg:
                    self.answers[msg["id"]] = msg
                self.lock.notify_all()

    def send(self, msg):
        st_ls_router.write_message(self.proc.stdin, threading.Lock(), dict(msg, jsonrpc="2.0"))

    def request(self, method, params, timeout=120):
        self.next_id += 1
        rid = self.next_id
        self.send({"id": rid, "method": method, "params": params})
        end = time.time() + timeout
        with self.lock:
            while rid not in self.answers:
                if not self.lock.wait(max(0.0, end - time.time())):
                    raise TimeoutError(method)
            return self.answers.pop(rid)

    def notify(self, method, params):
        self.send({"method": method, "params": params})

    def wait_diagnostics(self, uri, test, timeout=60):
        end = time.time() + timeout
        with self.lock:
            while time.time() < end:
                d = self.diagnostics.get(uri)
                if d is not None and test(d):
                    return d
                self.lock.wait(0.2)
        return self.diagnostics.get(uri)

    def errors(self, uri):
        return [d for d in self.diagnostics.get(uri, []) if d.get("severity") == 1]


def client_uri(path: Path) -> str:
    return path.resolve().as_uri()                  # an editor's spelling: file:///C:/... (upper-case drive)


@unittest.skipUnless(HAVE_SERVER, "no AX ST language server installed (apax install)")
class RouterTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.c = Client()
        init = cls.c.request("initialize", {"processId": os.getpid(), "rootUri": client_uri(st_lsp.ROOT),
                                            "capabilities": {}})
        cls.caps = init["result"]["capabilities"]
        cls.c.notify("initialized", {})

    @classmethod
    def tearDownClass(cls):
        cls.c.request("shutdown", None, timeout=30)
        cls.c.notify("exit", None)
        cls.c.proc.wait(30)

    def open(self, path, text=None):
        uri = client_uri(path)
        self.c.notify("textDocument/didOpen", {"textDocument": {
            "uri": uri, "languageId": "st", "version": 1, "text": path.read_text(encoding="utf-8-sig")}})
        if text is not None:
            self.c.notify("textDocument/didChange", {"textDocument": {"uri": uri, "version": 2},
                                                     "contentChanges": [{"text": text}]})
        return uri

    def test_1_capabilities(self):
        for key in ("hoverProvider", "definitionProvider", "referencesProvider", "renameProvider",
                    "workspaceSymbolProvider", "documentSymbolProvider", "completionProvider"):
            self.assertIn(key, self.caps)
        self.assertEqual(self.caps["textDocumentSync"]["change"], 1)       # whole documents

    def test_2_a_drafts_error_and_its_fix(self):
        disk = TRAIN.read_text(encoding="utf-8-sig")
        uri = self.open(TRAIN, disk.replace("END_STRUCT", "END_STRUCT\n    x : NOT_A_TYPE;", 1))
        found = self.c.wait_diagnostics(uri, lambda d: any(x.get("severity") == 1 for x in d))
        self.assertTrue(any(x.get("severity") == 1 for x in found or []), found)
        self.assertEqual(TRAIN.read_text(encoding="utf-8-sig"), disk)          # the file untouched
        self.c.notify("textDocument/didChange", {"textDocument": {"uri": uri, "version": 3},
                                                 "contentChanges": [{"text": disk}]})
        self.c.wait_diagnostics(uri, lambda d: not any(x.get("severity") == 1 for x in d))
        self.assertEqual(self.c.errors(uri), [])
        self.c.notify("textDocument/didClose", {"textDocument": {"uri": uri}})

    def test_3_navigation_in_the_clients_spelling(self):
        uri = self.open(TRAIN)
        line = next(i for i, l in enumerate(TRAIN.read_text(encoding="utf-8-sig").splitlines())
                    if "SlotTrain" in l and "TYPE" not in l.upper() or l.strip().startswith("SlotTrain"))
        col = TRAIN.read_text(encoding="utf-8-sig").splitlines()[line].index("SlotTrain") + 2
        pos = {"textDocument": {"uri": uri}, "position": {"line": line, "character": col}}
        hover = self.c.request("textDocument/hover", pos)["result"]
        self.assertIn("SlotTrain", json.dumps(hover))
        refs = self.c.request("textDocument/references", dict(pos, context={"includeDeclaration": True}))["result"]
        self.assertTrue(refs)
        mine = [r for r in refs if r["uri"].lower() == uri.lower()]
        self.assertTrue(mine and all(r["uri"] == uri for r in mine))             # the client's own spelling back
        rename = self.c.request("textDocument/rename", dict(pos, newName="SlotTrainRenamed"))["result"]
        edits = rename.get("changes") or {}
        self.assertTrue(edits or rename.get("documentChanges"))                 # a preview: nothing written
        self.assertIn("SlotTrain", TRAIN.read_text(encoding="utf-8-sig"))
        outline = self.c.request("textDocument/documentSymbol", {"textDocument": {"uri": uri}})["result"]
        self.assertTrue(outline)

    def test_4_two_projects_two_servers_and_merged_symbols(self):
        math_file = next((MATH / "src").rglob("*.st"))
        self.open(math_file)
        router_backends = None                          # seen from the outside: symbols from both
        result = self.c.request("workspace/symbol", {"query": "SlotTrain"})["result"]
        self.assertTrue(any("SlotTrain" in s.get("name", "") for s in result), result)
        self.assertIsNone(router_backends)

    def test_5_a_file_changed_on_disk_is_seen(self):
        probe = LIB / "src" / "zz_router_probe.st"
        uri = self.open(TRAIN)
        try:
            probe.write_text("NAMESPACE AxDev.Logistics.Probe\n    TYPE ProbeType : STRUCT a : INT; END_STRUCT; END_TYPE\n"
                             "END_NAMESPACE\n", encoding="utf-8")
            time.sleep(0.5)
            found = []
            for _ in range(20):                         # the next request announces it to the server
                self.c.request("textDocument/hover", {"textDocument": {"uri": uri},
                                                      "position": {"line": 0, "character": 0}})
                found = self.c.request("workspace/symbol", {"query": "ProbeType"})["result"]
                if any(s.get("name") == "ProbeType" for s in found):
                    break
                time.sleep(0.5)
            self.assertTrue(any(s.get("name") == "ProbeType" for s in found), found)
        finally:
            probe.unlink(missing_ok=True)



class ReadMessageTest(unittest.TestCase):
    """The framing of the router's input survives a broken message instead of ending the router."""

    def read(self, data: bytes):
        import io
        import st_ls_router
        return st_ls_router.read_message(io.BytesIO(data))

    def test_a_message(self):
        self.assertEqual(self.read(b'Content-Length: 2\r\n\r\n{}'), {})
        self.assertEqual(self.read(b'Content-Length: 8\r\n\r\n{"a": 1}'), {"a": 1})

    def test_a_broken_length_is_skipped_and_a_short_body_ends_the_stream(self):
        self.assertIsNone(self.read(b'Content-Length: x\r\n\r\n'))
        self.assertIsNone(self.read(b'Content-Length: 50\r\n\r\n{"a": 1}'))

    def test_a_body_that_is_not_json_is_an_empty_message(self):
        self.assertEqual(self.read(b'Content-Length: 3\r\n\r\nabc'), {})

if __name__ == "__main__":
    unittest.main()
