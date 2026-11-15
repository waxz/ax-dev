#!/usr/bin/env python3
"""
test_line_topology.py - the validator of a line on the data-and-functions
library (tools/line_topology.py): the fixture line (tools/fixtures/line_demo)
is clean, and each broken copy reports its own problem - and the count of
what it read, so a validator that reads nothing cannot pass.

    python tools/test_line_topology.py
"""
import shutil
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import line_topology as lt  # noqa: E402

FIXTURE = HERE / "fixtures" / "line_demo"
CLASS = "AxDev.Fixtures.LineDemo"


def validate(replace=()):
    """The fixture, with (old, new) replacements, read and checked."""
    tmp = Path(tempfile.mkdtemp())
    try:
        text = (FIXTURE / "line_demo.st").read_text(encoding="utf-8")
        for old, new in replace:
            assert old in text, old
            text = text.replace(old, new)
        (tmp / "line_demo.st").write_text(text, encoding="utf-8")
        sources, own = lt.project_files(str(tmp))
        line = lt.read(sources, own, CLASS, "Configure")
        lt.check(line)
        return line
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def errors(line):
    return [f.text for f in line.findings if f.level == "error"]


class LineTopologyTest(unittest.TestCase):
    def test_the_fixture_is_clean_and_fully_read(self):
        line = validate()
        self.assertEqual(errors(line), [])
        self.assertEqual(len(line.belts), 5, sorted(line.belts))           # what it read: never nothing
        self.assertEqual(len(line.hand_overs), 4)
        self.assertEqual(len(line.eyes), 2)
        self.assertEqual([line.name(b) for b in line.eye_belts["TRACK_SIDE_EYE"]], ["track_side"])

    def test_a_belt_that_hands_nothing_on(self):
        line = validate([("            HandOver(fromBelt := track_outfeed, toBelt := track_chute);\n", "")])
        self.assertTrue(any("track_outfeed: hands no load on" in e for e in errors(line)), errors(line))

    def test_a_gap_at_an_end_to_end_join(self):
        line = validate([("endPoint := Point3Of(LREAL#5.0, LREAL#0.0, LREAL#0.75));\n            track_chute",
                          "endPoint := Point3Of(LREAL#4.97, LREAL#0.0, LREAL#0.75));\n            track_chute")])
        self.assertTrue(any("30.0 mm apart" in e for e in errors(line)), errors(line))

    def test_a_side_join_written_as_end_to_end(self):
        line = validate([("HandOver(fromBelt := track_side, toBelt := track_main, side := TRUE);",
                          "HandOver(fromBelt := track_side, toBelt := track_main);")])
        self.assertTrue(any("track_side -> track_main" in e and "side := TRUE" in e for e in errors(line)),
                        errors(line))

    def test_a_side_join_off_the_surface(self):
        line = validate([("endPoint := Point3Of(LREAL#2.0, LREAL#0.25, LREAL#0.75));",
                          "endPoint := Point3Of(LREAL#2.0, LREAL#0.6, LREAL#0.75));")])
        self.assertTrue(any("not on track_main's surface" in e for e in errors(line)), errors(line))

    def test_an_eye_without_its_belt_and_an_unknown_name(self):
        line = validate([("            EyeUpdate(eye := track_side_eye, belt := track_side, now_ns := now);\n", ""),
                         ("HandOver(fromBelt := track_feed, toBelt := track_main);",
                          "HandOver(fromBelt := track_feed, toBelt := track_mian);")])
        found = errors(line)
        self.assertTrue(any("track_side_eye: updated with 0 belt(s)" in e for e in found), found)
        self.assertTrue(any("HandOver names no tracked belt: track_mian" in e for e in found), found)

    def test_an_eye_off_its_belt(self):
        line = validate([("track_side_eye.S_um := LINT#300000;", "track_side_eye.S_um := LINT#3000000;")])
        self.assertTrue(any("track_side_eye: at 3000 mm, off track_side" in e for e in errors(line)), errors(line))

    def test_the_drawing_has_every_belt_and_join(self):
        line = validate()
        top = lt.to_topology(line)
        self.assertEqual(sorted(c.name for c in top.carriers.values()),
                         ["chute", "feed", "main", "outfeed", "side"])        # the common track_ taken off
        self.assertEqual(len(top.links), 4)
        main = next(c for c in top.carriers.values() if c.name == "main")
        self.assertEqual(main.inlets, 2)                                  # its start, and the side join
        out = Path(tempfile.mkdtemp()) / "line.html"
        try:
            lt.write_html(line, str(out), "line demo")
            self.assertIn("<svg", out.read_text(encoding="utf-8"))
        finally:
            shutil.rmtree(out.parent, ignore_errors=True)

    def test_a_layout_compared_with_nothing_is_an_error(self):
        line = validate()
        lt.check_layout(line, "no_such_layout.json", prefix="track_")
        self.assertTrue(any("nothing compared" in e or "no tracked belt compared" in e for e in errors(line)),
                        errors(line))


if __name__ == "__main__":
    unittest.main(verbosity=1)
