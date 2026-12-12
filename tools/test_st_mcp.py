#!/usr/bin/env python3
"""
test_st_mcp.py - tools/st_mcp.py, the ST language server as MCP tools, over
stdio against the real AX ST language server (skipped when it is not
installed): the handshake and tool list; a draft's error found and the file
left alone; hover, completion, definition, references, a rename preview,
the outline and symbols, with 1-based positions.

    python tools/test_st_mcp.py
"""
import json
import subprocess
import sys
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import st_lsp  # noqa: E402

HAVE_SERVER = st_lsp.server_launch(st_lsp.DEFAULT_PROJECT) is not None
TRAIN = "libs/axdev-logistics/src/line/train.st"


@unittest.skipUnless(HAVE_SERVER, "no AX ST language server installed (apax install)")
class McpTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.proc = subprocess.Popen([sys.executable, str(HERE / "st_mcp.py")], stdin=subprocess.PIPE,
                                    stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, encoding="utf-8")
        cls.next_id = 0
        init = cls.rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}})
        assert init["result"]["capabilities"]["tools"] is not None
        cls.proc.stdin.write(json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}) + "\n")
        cls.proc.stdin.flush()
        cls.text = (st_lsp.ROOT / TRAIN).read_text(encoding="utf-8-sig")
        lines = cls.text.splitlines()
        cls.line = next(i for i, l in enumerate(lines) if l.strip().startswith("SlotTrain")) + 1
        cls.col = lines[cls.line - 1].index("SlotTrain") + 3

    @classmethod
    def tearDownClass(cls):
        cls.proc.stdin.close()
        cls.proc.wait(30)

    @classmethod
    def rpc(cls, method, params):
        cls.next_id += 1
        cls.proc.stdin.write(json.dumps({"jsonrpc": "2.0", "id": cls.next_id, "method": method, "params": params}) + "\n")
        cls.proc.stdin.flush()
        return json.loads(cls.proc.stdout.readline())

    def call(self, name, **args):
        r = self.rpc("tools/call", {"name": name, "arguments": args})["result"]
        text = r["content"][0]["text"]
        self.assertFalse(r["isError"], text)
        return json.loads(text)

    def test_tools(self):
        names = [t["name"] for t in self.rpc("tools/list", {})["result"]["tools"]]
        self.assertEqual(names, ["st_check", "st_hover", "st_complete", "st_signature", "st_definition",
                                 "st_references", "st_rename", "st_outline", "st_symbols"])

    def test_check_a_file_and_a_draft(self):
        self.assertEqual(self.call("st_check", file=TRAIN)["errors"], 0)
        bad = self.text.replace("END_STRUCT", "END_STRUCT\n    x : NOT_A_TYPE;", 1)
        t = time.time()
        r = self.call("st_check", file=TRAIN, text=bad)
        self.assertTrue(r["draft"])
        self.assertGreater(r["errors"], 0, r)
        self.assertRegex(r["diagnostics"][0]["at"], r"^libs/axdev-logistics/src/line/train\.st:\d+:\d+$")
        self.assertLess(time.time() - t, 20)
        self.assertEqual((st_lsp.ROOT / TRAIN).read_text(encoding="utf-8-sig"), self.text)   # left alone
        self.assertEqual(self.call("st_check", file=TRAIN)["errors"], 0)      # the server back on the file

    def test_navigation(self):
        pos = dict(file=TRAIN, line=self.line, column=self.col)
        self.assertIn("SlotTrain", self.call("st_hover", **pos)["hover"])
        defs = self.call("st_definition", **pos)["definitions"]
        self.assertTrue(defs and defs[0].startswith(TRAIN))
        refs = self.call("st_references", **pos)
        self.assertGreaterEqual(refs["count"], 2)
        rename = self.call("st_rename", new_name="SlotTrainX", **pos)
        self.assertTrue(rename["preview"] and rename["edits"])
        self.assertIn("SlotTrain", (st_lsp.ROOT / TRAIN).read_text(encoding="utf-8-sig"))   # nothing written
        outline = self.call("st_outline", file=TRAIN)["symbols"]
        self.assertTrue(any("SlotTrain" in s["name"] for s in outline))
        found = self.call("st_symbols", query="SlotTrain")
        self.assertTrue(any(s["name"] == "SlotTrain" for s in found["symbols"]), found)

    def test_completion_of_members(self):
        # after "train." in a draft of TrainAdvance: the members of a SlotTrain
        lines = self.text.splitlines()
        n = next(i for i, l in enumerate(lines) if l.strip().startswith("train.Speed_mps := speed_mps;"))
        indent = lines[n][:len(lines[n]) - len(lines[n].lstrip())]
        lines.insert(n, indent + "train.")
        r = self.call("st_complete", file=TRAIN, line=n + 1, column=len(indent) + 7, text="\n".join(lines))
        labels = [i["label"] for i in r["items"]]
        self.assertIn("Speed_mps", labels, labels[:20])



class ToolBookkeepingTest(unittest.TestCase):
    """No server needed: what the tools tell the language server about the documents they open."""

    def setUp(self):
        import st_mcp
        self.st_mcp = st_mcp
        self.sent = []
        self.lsp = st_mcp.Lsp()
        self.lsp.notify = lambda method, params: self.sent.append((method, params))

    def test_a_document_opened_from_disk_is_closed_again(self):
        # left open, the router would trust the (old) copy and not announce the file's later changes
        self.lsp.release("file:///x.st", "text", draft=False)
        self.assertEqual([m for m, _ in self.sent], ["textDocument/didClose"])

    def test_a_draft_is_put_back_and_closed(self):
        self.lsp.release("file:///x.st", "disk text", draft=True)
        self.assertEqual([m for m, _ in self.sent], ["textDocument/didChange", "textDocument/didClose"])
        self.assertEqual(self.sent[0][1]["contentChanges"], [{"text": "disk text"}])

    def test_only_st_sources_are_taken(self):
        with self.assertRaises(ValueError):
            self.st_mcp.file_of("tools/st_mcp.py")
        self.assertTrue(str(self.st_mcp.file_of("libs/axdev-math/src/x.st")).endswith("x.st"))


if __name__ == "__main__":
    unittest.main()
