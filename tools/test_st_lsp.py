#!/usr/bin/env python3
"""
test_st_lsp.py - tools/st_lsp.py against the real AX ST language server
(skipped when .apax/packages has no st-ls): the project has no errors, a
draft's errors are found without touching the file, and the server answers
hover / definition / completion questions.

    python tools/test_st_lsp.py
"""
import io
import contextlib
import os
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import st_lsp  # noqa: E402

HAVE_SERVER = (st_lsp.DEFAULT_PROJECT / ".apax" / "packages" / "@ax" / "st-ls-win-x64" / "bin" / "st-ls.exe").is_file()
SCANNER = str(st_lsp.ROOT / "libs" / "axdev-logistics" / "src" / "laser_banner_scanner.st")
DEMO = str(st_lsp.ROOT / "tests" / "sim-exchange" / "src" / "sim_exchange_demo.st")


def run(*argv):
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        code = st_lsp.main(list(argv))
    return code, out.getvalue()


@unittest.skipUnless(HAVE_SERVER, "no AX ST language server installed (apax install)")
class StLspTest(unittest.TestCase):
    def test_the_project_has_no_errors(self):
        code, out = run("check", "--workspace", "--errors")
        self.assertEqual(code, 0, out)
        self.assertIn("0 error(s)", out)

    def test_a_draft_is_checked_and_the_file_left_alone(self):
        path = st_lsp.ROOT / SCANNER
        before = path.read_bytes()
        original = path.read_text(encoding="utf-8")
        line = "tail := SHR(BYTE#16#FF, TO_USINT(INT#8 - beams MOD INT#8));"
        self.assertIn(line, original, "the line this test edits moved: update the test (else it checks no change)")
        text = original.replace(line, "tail := TO_BYTE(SHL(WORD#1, TO_USINT(beams MOD INT#8)) - WORD#1);")
        with tempfile.NamedTemporaryFile("w", suffix=".st", delete=False, encoding="utf-8") as f:
            f.write(text)
        try:
            code, out = run("check", "--errors", "--draft", f"{SCANNER}={f.name}")
        finally:
            os.unlink(f.name)
        self.assertEqual(code, 1, out)
        self.assertIn("not defined for WORD as left operand and WORD as right operand", out)
        self.assertEqual(path.read_bytes(), before)

    def test_hover_definition_completion(self):
        line = next(i for i, l in enumerate((st_lsp.ROOT / DEMO).read_text(encoding="utf-8").split("\n"), 1)
                    if "blocked := AnyBeamBlocked(beams := simIn.sensor_1_2_1)" in l)
        col = (st_lsp.ROOT / DEMO).read_text(encoding="utf-8").split("\n")[line - 1].index("AnyBeamBlocked") + 1
        code, out = run("hover", DEMO, str(line), str(col))
        self.assertIn("AnyBeamBlocked(beams : ARRAY [*] OF BYTE) : BOOL", out)
        code, out = run("definition", DEMO, str(line), str(col))
        self.assertIn("libs/axdev-sim-exchange/src/laser_banner.st", out.replace("\\", "/"))
        lines = (st_lsp.ROOT / DEMO).read_text(encoding="utf-8").split("\n")
        run_line = next(i for i, l in enumerate(lines) if l.strip() == "tcpClient.Run();")
        lines.insert(run_line + 1, "    tcpClient.")
        with tempfile.NamedTemporaryFile("w", suffix=".st", delete=False, encoding="utf-8", newline="\n") as f:
            f.write("\n".join(lines))
        try:
            code, out = run("complete", DEMO, str(run_line + 2), "15", "--draft", f.name, "--limit", "200")
        finally:
            os.unlink(f.name)
        self.assertIn("IsConnected", out)
        self.assertIn("QueueSend", out)


if __name__ == "__main__":
    unittest.main(verbosity=2)
