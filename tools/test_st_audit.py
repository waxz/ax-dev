#!/usr/bin/env python3
"""
test_st_audit.py - tools/st_audit.py: sorting the declarations nothing
refers to (test code, a configuration, used by another project by name, an
interface's or overridden method, used only by tests, unreferenced), the
ignore list, the reports; and a real run on one project against the AX ST
language server (skipped when it is not installed).

    python tools/test_st_audit.py
"""
import io
import contextlib
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import st_audit  # noqa: E402
import st_lsp  # noqa: E402

HAVE_SERVER = st_lsp.server_launch(st_lsp.DEFAULT_PROJECT) is not None

TEXTS = {
    "libs/lib/src/a.st": "INTERFACE IThing METHOD Run END_METHOD END_INTERFACE\n"
                         "CLASS Thing IMPLEMENTS IThing METHOD PUBLIC Run END_METHOD METHOD PUBLIC Dead END_METHOD END_CLASS\n"
                         "CLASS Base METHOD PUBLIC Step END_METHOD END_CLASS CLASS Sub EXTENDS Base METHOD OVERRIDE Step END_METHOD END_CLASS\n"
                         "FUNCTION Used : INT END_FUNCTION FUNCTION Tested : INT END_FUNCTION",
    "libs/lib/test/a_test.st": "CLASS ThingTest METHOD PUBLIC Check x := Tested(); END_METHOD END_CLASS",
    "apps/app/src/main.st": "CONFIGURATION PLC_1 END_CONFIGURATION\nPROGRAM P x := Used(); END_PROGRAM",
}


def owner(src):
    return src.split("/")[1]


def row(file, name, kind="method", container="", src=0, test=0):
    return {"file": file, "line": 1, "kind": kind, "name": name, "container": container,
            "refs_src": src, "refs_test": test}


class ClassifyTest(unittest.TestCase):
    def categories(self, rows):
        return {r["name"]: r["category"] for r in st_audit.classify(rows, TEXTS, project_of=owner)}

    def test_each_category(self):
        got = self.categories([
            row("libs/lib/src/a.st", "Used", "function"),            # the app calls it: by name elsewhere
            row("libs/lib/src/a.st", "Tested", "function", test=1),   # only its test
            row("libs/lib/src/a.st", "Run", container="Thing"),       # an interface's method
            row("libs/lib/src/a.st", "Step", container="Sub"),        # an override
            row("libs/lib/src/a.st", "Dead", container="Thing"),      # nothing
            row("libs/lib/test/a_test.st", "Check", container="ThingTest"),
            row("apps/app/src/main.st", "PLC_1", "module"),
            row("libs/lib/src/a.st", "Thing", "class", src=2),        # something uses it: not listed
        ])
        self.assertEqual(got, {"Used": "by another project", "Tested": "used only by tests",
                               "Run": "interface / override", "Step": "interface / override",
                               "Dead": "unreferenced", "Check": "test code", "PLC_1": "configuration"})

    def test_the_ignore_list(self):
        r = dict(row("libs/lib/src/a.st", "Dead", container="Thing"), category="unreferenced")
        self.assertTrue(st_audit.ignored(r, ["*::thing.dead"]))
        self.assertTrue(st_audit.ignored(r, ["libs/lib/*"]))
        self.assertFalse(st_audit.ignored(r, ["*::other.dead"]))
        with tempfile.TemporaryDirectory() as tmp:
            f = Path(tmp) / "ignore"
            f.write_text("# kept on purpose\n*::Thing.Dead   # the public API\n\n", encoding="utf-8")
            self.assertEqual(st_audit.load_ignore(f), ["*::thing.dead"])

    def test_reports(self):
        result = {"projects": ["libs/lib"], "files": 2, "seconds": 1.0, "asked": 3, "ignored": 0,
                  "diagnostics": [{"file": "libs/lib/src/a.st", "line": 3, "column": 5, "severity": "warning",
                                   "code": "X.Y", "message": "a warning"}],
                  "unused": [dict(row("libs/lib/src/a.st", "Dead", container="Thing"), category="unreferenced")]}
        text = st_audit.text_report(result)
        self.assertIn("0 error(s), 1 warning(s)", text)
        self.assertIn("libs/lib/src/a.st:1  method Thing.Dead", text)
        md = st_audit.markdown_report(result)
        self.assertIn("| 0 | 1 | 0 |", md)
        self.assertIn("`Thing.Dead`", md)

    def test_a_library_through_an_apps_packages_is_its_source(self):
        p = st_lsp.ROOT / "apps" / "warehouse-line" / ".apax" / "packages" / "axdev-math" / "src" / "x.st"
        self.assertEqual(st_audit.source_of(p), "libs/axdev-math/src/x.st")


@unittest.skipUnless(HAVE_SERVER, "no AX ST language server installed (apax install)")
class RunTest(unittest.TestCase):
    def test_one_project(self):
        out = io.StringIO()
        with tempfile.TemporaryDirectory() as tmp, contextlib.redirect_stdout(out):
            code = st_audit.main(["--project", "libs/axdev-math", "--json", os.path.join(tmp, "a.json"),
                                  "--markdown", os.path.join(tmp, "a.md")])
            result = json.loads(Path(tmp, "a.json").read_text(encoding="utf-8"))
            md = Path(tmp, "a.md").read_text(encoding="utf-8")
        self.assertEqual(code, 0, out.getvalue())
        self.assertEqual(result["projects"], ["libs/axdev-math"])
        self.assertGreater(result["asked"], 10)
        self.assertFalse([d for d in result["diagnostics"] if d["severity"] == "error"])
        self.assertTrue(all(r["category"] in st_audit.CATEGORIES for r in result["unused"]))
        self.assertIn("# ST audit", md)
        self.assertIn("ST audit: 1 project(s)", out.getvalue())


if __name__ == "__main__":
    unittest.main()
