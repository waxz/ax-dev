#!/usr/bin/env python3
"""
test_plant_topology.py - the validation workflow (docs/design/
conveyor-network-plan.md, step 1):

  - AxDev.Logistics.ConveyorPath (ST, run by st_sim) in lockstep with its
    Python port (tools/plant_geometry.py): random lines and arcs (and calls
    that must be refused), every computed field equal; the same refusals;
  - tools/plant_topology.py on the fixture topology (tools/fixtures/
    topology_demo.st): no errors; and on broken copies of it: each problem
    reported;
  - the comparison with a simulator layout, in the simulator's environment
    (skipped when CONVEYOR_SIMULATOR or uv is not available).

    python tools/test_plant_topology.py
"""
import json
import math
import os
import random
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
sys.path.insert(0, str(HERE))

import st_sim  # noqa: E402
import plant_geometry as geo  # noqa: E402
import plant_topology as topo  # noqa: E402

LIB_SOURCES = [str(f / "src") for f in sorted((ROOT / "libs").glob("*")) if (f / "src").is_dir()]
FIXTURE = HERE / "fixtures" / "topology_demo.st"
# PoseAt's outputs, kept where Python can read them (call() returns only the result)
POSE_PEEK = ("pose_peek.st", """
NAMESPACE LockstepHelpers
    CLASS PosePeek
        VAR PUBLIC
            X : LREAL;
            Y : LREAL;
            Yaw : LREAL;
            S : LINT;
            Lateral : LINT;
        END_VAR
        METHOD PUBLIC Peek : AxDev.Types.Status
            VAR_IN_OUT
                path : AxDev.Logistics.ConveyorPath;
            END_VAR
            VAR_INPUT
                s : LINT;
            END_VAR
            Peek := path.PoseAt(s_um := s, x_m => X, y_m => Y, yaw_rad => Yaw);
        END_METHOD
        METHOD PUBLIC Find : AxDev.Types.Status
            VAR_IN_OUT
                path : AxDev.Logistics.ConveyorPath;
            END_VAR
            VAR_INPUT
                x : LREAL;
                y : LREAL;
            END_VAR
            Find := path.Locate(x_m := x, y_m := y, s_um => S, lateral_um => Lateral);
        END_METHOD
    END_CLASS
END_NAMESPACE
""")
PROGRAM = st_sim.load(LIB_SOURCES, sources=[POSE_PEEK])
STATUS = topo.status_names(PROGRAM)
EPS = 1e-9


def point(p):
    return PROGRAM.function("AxDev.Logistics.Point3Of", x_m=st_sim.TV(p[0], "LREAL"),
                            y_m=st_sim.TV(p[1], "LREAL"), z_m=st_sim.TV(p[2], "LREAL"))


class PathLockstepTest(unittest.TestCase):
    """The same random path (one line or one arc, then a second call that must
    be refused) built in ST and in Python: every computed field equal, and
    the pose along it (PoseAt / pose_at) at its ends, inside and off it."""

    def test_paths_agree(self):
        rng = random.Random(20261113)
        for case in range(200):
            st = PROGRAM.new("AxDev.Logistics.ConveyorPath")
            py = geo.ConveyorPath()
            here = (rng.uniform(-5, 5), rng.uniform(-5, 5), rng.uniform(0, 2))
            heading = rng.uniform(-math.pi, math.pi)
            for _call in range(rng.randint(1, 2)):                         # a second: always refused (Full)
                kind = rng.choice(["line", "line", "arc", "vertical", "radii"])
                if kind in ("line", "vertical"):
                    d = rng.uniform(0.2, 4.0) if kind == "line" else 0.0
                    end = (here[0] + d * math.cos(heading), here[1] + d * math.sin(heading),
                           here[2] + rng.uniform(-0.5, 0.5) + (1.0 if kind == "vertical" else 0.0))
                    args = ("AddLine", dict(startPoint=point(here), endPoint=point(end)))
                    expected = py.add_line(here, end)
                else:
                    r, ccw = rng.uniform(0.5, 3.0), rng.random() < 0.5
                    side = heading + (math.pi / 2 if ccw else -math.pi / 2)
                    center = (here[0] + r * math.cos(side), here[1] + r * math.sin(side), here[2])
                    a0 = math.atan2(here[1] - center[1], here[0] - center[0])
                    a1 = a0 + (1 if ccw else -1) * rng.uniform(0.2, 2 * math.pi)
                    r1 = r if kind == "arc" else r + 0.01                   # unequal radii: refused
                    end = (center[0] + r1 * math.cos(a1), center[1] + r1 * math.sin(a1), here[2] + rng.uniform(-1, 1))
                    args = ("AddArc", dict(startPoint=point(here), endPoint=point(end), center=point(center),
                                           ccw=st_sim.TV(ccw, "BOOL")))
                    expected = py.add_arc(here, end, center, ccw)
                got = STATUS[int(st.call(args[0], **args[1]))]
                self.assertEqual(got, expected, f"case {case}: {args[0]}")
            self.assertEqual(int(st["Length_um"]), py.length_um, f"case {case}")
            self.assertEqual(int(st["Refused"]), py.refused, f"case {case}")
            self.assertEqual(bool(st["Defined"]), bool(py.segments), f"case {case}")
            peek = PROGRAM.new("LockstepHelpers.PosePeek")                  # PoseAt along it, and off it
            for s in sorted({-1, 0, py.length_um // 3, py.length_um // 2, py.length_um, py.length_um + 1,
                             rng.randint(0, max(0, py.length_um))}):
                got = STATUS[int(peek.call("Peek", path=st, s=st_sim.TV(s, "LINT")))]
                status, pose = py.pose_at(s)
                self.assertEqual(got, status, f"case {case}: PoseAt({s})")
                if status == "Ok":
                    for f, name in (("x_m", "X"), ("y_m", "Y"), ("yaw_rad", "Yaw")):
                        self.assertAlmostEqual(float(peek[name]), getattr(pose, f), delta=EPS,
                                               msg=f"case {case}: PoseAt({s}).{f}")
            if py.segments:                                                 # Locate: beside it, before, past it
                for _probe in range(6):
                    s = rng.randint(-py.length_um // 4, py.length_um + py.length_um // 4)
                    lateral = rng.uniform(-0.4, 0.4)
                    _st, base = py.pose_at(min(max(s, 0), py.length_um))
                    ahead = (s - min(max(s, 0), py.length_um)) * 1e-6           # past an end: along its heading
                    x = base.x_m + ahead * math.cos(base.yaw_rad) - lateral * math.sin(base.yaw_rad)
                    y = base.y_m + ahead * math.sin(base.yaw_rad) + lateral * math.cos(base.yaw_rad)
                    got = STATUS[int(peek.call("Find", path=st, x=st_sim.TV(x, "LREAL"), y=st_sim.TV(y, "LREAL")))]
                    status, s_py, lat_py = py.locate(x, y)
                    self.assertEqual(got, status, f"case {case}: Locate")
                    self.assertLessEqual(abs(int(peek["S"]) - s_py), 1, f"case {case}: Locate s")
                    self.assertLessEqual(abs(int(peek["Lateral"]) - lat_py), 1, f"case {case}: Locate lateral")
                    if 0 <= s <= py.length_um:                              # on the path: back where it came from
                        self.assertLessEqual(abs(s_py - s), 2, f"case {case}: round trip s")
                        self.assertLessEqual(abs(lat_py - round(lateral * 1e6)), 2, f"case {case}: round trip lateral")
            imported = geo.from_st(st)                                      # what the tool reads
            if py.segments:
                a, b = imported.segments[0], py.segments[0]
                self.assertEqual((a.kind, a.length_um, a.ccw), (b.kind, b.length_um, b.ccw))
                for f in ("radius_m", "start_angle_rad", "sweep_rad", "yaw_rad"):
                    self.assertAlmostEqual(getattr(a, f), getattr(b, f), delta=EPS, msg=f"case {case}: {f}")


class ValidatorTest(unittest.TestCase):
    def check(self, text):
        _program, top = topo.run(LIB_SOURCES, "AxDev.Fixtures.DemoPlant", texts=[("topology_demo.st", text)])
        if top.configure_status not in (None, "Ok"):
            top.add("error", f"Configure returned {top.configure_status}")
        topo.check_paths(top, PROGRAM, 0.005, 2.0)
        return top

    def errors(self, text):
        return [f.text for f in self.check(text).errors]

    def fixture(self):
        return FIXTURE.read_text(encoding="utf-8")

    def test_the_fixture_is_clean(self):
        top = self.check(self.fixture())
        self.assertEqual(top.configure_status, "Ok")
        self.assertEqual(top.errors, [])
        self.assertEqual(sorted(c.name for c in top.carriers.values()),
                         ["chute1", "chute2", "curve", "diverter", "induction", "infeed", "run", "straight"])
        self.assertEqual({c.name: c.kind for c in top.carriers.values()}["diverter"], "Diverter")
        self.assertEqual(len(top.links), 7)
        self.assertEqual(len(top.panels), 1)
        svg = topo.svg_views(top)
        for mark in ("<svg", "out1", "inlet 0", "eye 0: jam", "panel",
                     "infeed: induction covers 1.646..2.354 m of its edge"):
            self.assertIn(mark, svg)

    def test_an_unlinked_outlet(self):
        text = self.fixture().replace(
            "            network.Connect(fromCarrier := diverter, outlet := INT#1, toCarrier := chute1, inlet := INT#0);\n", "")
        errors = self.errors(text)
        self.assertTrue(any("diverter: outlet 1 is not linked" in e for e in errors), errors)
        self.assertTrue(any("Check: Invalid" in e for e in errors), errors)

    def test_a_gap_at_a_join(self):
        text = self.fixture().replace("endPoint := Point3Of(LREAL#4.0, LREAL#0.0, LREAL#0.8));",
                                      "endPoint := Point3Of(LREAL#3.99, LREAL#0.0, LREAL#0.8));", 1)
        errors = self.errors(text)
        self.assertTrue(any("infeed.outlet[0] -> diverter.inlet[0]: the ports don't meet: a gap of 10.0 mm" in e
                            for e in errors), errors)

    def test_a_gap_at_a_side_port(self):
        """The branch must start where the diverter's side outlet is."""
        text = self.fixture().replace("chute1.Path.AddLine(startPoint := Point3Of(LREAL#4.3, LREAL#-0.25, LREAL#0.8),",
                                      "chute1.Path.AddLine(startPoint := Point3Of(LREAL#4.3, LREAL#-0.45, LREAL#0.8),")
        errors = self.errors(text)
        self.assertTrue(any("diverter.outlet[1] -> chute1.inlet[0]: the ports don't meet: a gap of 200.0 mm" in e
                            for e in errors), errors)

    def test_placements(self):
        """Where things are on a carrier: each misplacement reported."""
        cases = [
            ("diverter.PlaceOutlet(outlet := INT#1, s_um := LINT#300000,",
             "diverter.PlaceOutlet(outlet := INT#1, s_um := LINT#900000,",
             "diverter: 1 configuration call(s) refused in Configure"),                # beyond its 0.6 m
            ("infeed.AddEye(s_um := LINT#600000, use := EyeUse#Occupied);",
             "infeed.AddEye(s_um := LINT#4600000, use := EyeUse#Occupied);",
             "infeed: 1 configuration call(s) refused in Configure"),
            ("            straight.Path.AddLine(startPoint := Point3Of(LREAL#10.0, LREAL#2.0, LREAL#0.8),\n"
             "                                  endPoint := Point3Of(LREAL#10.0, LREAL#4.0, LREAL#0.8));",
             "            straight.Path.AddLine(startPoint := Point3Of(LREAL#10.0, LREAL#2.0, LREAL#0.8),\n"
             "                                  endPoint := Point3Of(LREAL#10.0, LREAL#3.0, LREAL#0.8));\n"
             "            straight.Path.AddLine(startPoint := Point3Of(LREAL#10.0, LREAL#3.0, LREAL#0.8),\n"
             "                                  endPoint := Point3Of(LREAL#10.0, LREAL#4.0, LREAL#0.8));",
             "straight.Path: 1 call(s) refused in Configure"),                    # a second segment
        ]
        for old, new, expected in cases:
            text = self.fixture()
            self.assertIn(old, text)
            top = self.check(text.replace(old, new))
            self.assertTrue(any(expected in f.text for f in top.findings), (expected, [f.text for f in top.findings]))

    def test_widths(self):
        """Width_m where carriers join: a side join's footprint (width / sin angle)
        within the path, a side port on the edge, no narrower next carrier."""
        self.assertEqual([], [f.text for f in self.check(self.fixture()).errors])
        cases = [
            # a 0.5 m branch at 45 degrees covers 0.71 m: more than the 0.6 m module
            ("chute1.Width_m := REAL#0.4;", "chute1.Width_m := REAL#0.5;",
             "diverter: chute1 (outlet 1, 0.5 m wide at 45 degrees) covers -0.054..0.654 m of its edge, past its path"),
            # the induction belt's merge reaches past the infeed's start
            ("infeed.PlaceInlet(inlet := INT#1, s_um := LINT#2000000,",
             "infeed.PlaceInlet(inlet := INT#1, s_um := LINT#200000,",
             "infeed: induction (inlet 1, 0.5 m wide at 45 degrees) covers -0.154..0.554 m of its edge, past its path"),
            ("infeed.PlaceInlet(inlet := INT#1, s_um := LINT#2000000, lateral_m := REAL#0.25,",
             "infeed.PlaceInlet(inlet := INT#1, s_um := LINT#2000000, lateral_m := REAL#0.1,",
             "infeed: inlet 1 is 0.100 m across, inside its edge (0.250 m): a side port sits on the edge"),
            ("            infeed.Inlets := INT#2;",
             "            infeed.Inlets := INT#2;\n            infeed.Width_m := REAL#0.3;",
             "infeed: inlet 1 is 0.250 m across, past its edge (0.150 m, Width_m 0.3): off its surface"),
            ("            infeed.Inlets := INT#2;",
             "            infeed.Inlets := INT#2;\n            infeed.Width_m := REAL#0.0;",
             "infeed: width 0 m: a carrier needs a positive Width_m"),
            ("            run.Kind := CarrierKind#Belt;",
             "            run.Kind := CarrierKind#Belt;\n            run.Width_m := REAL#0.4;",
             "diverter (0.5 m) -> run (0.4 m): the next carrier is narrower"),
        ]
        for old, new, expected in cases:
            text = self.fixture()
            self.assertIn(old, text)
            top = self.check(text.replace(old, new))
            self.assertTrue(any(expected in f.text for f in top.findings), (expected, [f.text for f in top.findings]))

    def test_merges(self):
        """Merges onto a side (design 4.7), each fault reported."""
        cases = [
            ("infeed.AddEye(s_um := LINT#600000, use := EyeUse#Occupied);",
             "infeed.AddEye(s_um := LINT#600000, use := EyeUse#Occupied);\n"
             "            infeed.AddEye(s_um := LINT#2100000, use := EyeUse#Jam);",
             "infeed: eye 1 (jam) at 2.100 m lies inside induction's side join (1.646..2.354 m)"),
            ("induction.Kind := CarrierKind#Belt;",
             "induction.Kind := CarrierKind#Belt;\n            induction.DesignSpeed_mps := REAL#2.0;",
             "infeed (1 m/s) is slower than induction's speed along it (1.41 m/s at 45 degrees): merged loads pile up"),
            ("            induction.AddEye(s_um := LINT#300000, use := EyeUse#Occupied);   // its induction eye\n", "",
             "induction: nothing feeds it, and it has no induction (occupied) eye"),
        ]
        for old, new, expected in cases:
            text = self.fixture()
            self.assertIn(old, text)
            top = self.check(text.replace(old, new))
            self.assertTrue(any(expected in f.text for f in top.findings), (expected, [f.text for f in top.findings]))

    def test_side_joins_overlap(self):
        """Two induction belts merging onto the same edge, 0.3 m apart: each covers 0.71 m."""
        text = self.fixture()
        for old, new in (
            ("            induction : ContinuousCarrier;",
             "            induction : ContinuousCarrier;\n            induction2 : ContinuousCarrier;"),
            ("            infeed.Inlets := INT#2;", "            infeed.Inlets := INT#3;\n"
             "            infeed.PlaceInlet(inlet := INT#2, s_um := LINT#2300000, lateral_m := REAL#0.25,\n"
             "                              relYaw_rad := REAL#-0.7853982);\n"
             "            induction2.Path.AddLine(startPoint := Point3Of(LREAL#1.2393398, LREAL#1.3106602, LREAL#0.8),\n"
             "                                    endPoint := Point3Of(LREAL#2.3, LREAL#0.25, LREAL#0.8));"),
            ("            network.Add(induction);", "            network.Add(induction);\n"
             "            network.Add(induction2);\n"
             "            network.Connect(fromCarrier := induction2, outlet := INT#0, toCarrier := infeed, inlet := INT#2);"),
        ):
            self.assertIn(old, text)
            text = text.replace(old, new)
        top = self.check(text)
        self.assertTrue(any("overlap on its left edge (1.946..2.354 m)" in f.text for f in top.findings),
                        [f.text for f in top.findings])

    def test_start_and_end_in_the_report(self):
        top = self.check(self.fixture())
        text = topo.report(top)
        self.assertIn("diverter: (4.000, 0.000, 0.800) 0.0 -> (4.600, 0.000, 0.800) 0.0", text)
        self.assertIn("chute1: (4.300, -0.250, 0.800) -45.0", text)
        svg = topo.svg_views(top)
        self.assertIn('fill="url(#hatch)"', svg)                        # the wheel diverter's square
        self.assertIn("diverter outlet 1</title>", svg)                  # every outlet is marked
        self.assertIn("diverter (Diverter)</text>", svg)                 # its label, beside its badge
        self.assertIn("<td>diverter</td><td>Diverter</td>", svg)         # and its row in the carrier table
        self.assertIn("<title>(4.00, 0.00)</title>", svg)                # every start / end point, with its coordinates
        self.assertIn('class="plotsvg" data-x0=', svg)                   # the pointer's coordinates
        tree = topo.tree_view(top)
        flow = tree[:tree.index("<b>Equipment</b>")]                      # the network, in flow order
        self.assertLess(flow.index('data-carrier="infeed"'), flow.index('data-carrier="diverter"'))
        self.assertLess(flow.index('data-carrier="diverter"'), flow.index('data-carrier="chute1"'))
        self.assertIn("outlet 1 at (4.30, -0.25), -45&deg; &#8594; chute1", flow)
        self.assertIn('diverter <span class="cls">ContinuousCarrier &middot; Diverter</span>', tree)

    def test_a_perpendicular_branch_is_flagged(self):
        """A side outlet at 90 degrees: a warning (a load cannot turn that sharply at once)."""
        text = self.fixture().replace("relYaw_rad := REAL#-0.7853982);", "relYaw_rad := REAL#-1.5707963);")
        top = self.check(text)
        self.assertTrue(any(f.level == "warning" and "diverter: outlet 1 leaves at 90 degrees" in f.text
                            for f in top.findings), [f.text for f in top.findings])

    def test_a_turn_at_a_join(self):
        text = self.fixture().replace(
            "diverter.Path.AddLine(startPoint := Point3Of(LREAL#4.0, LREAL#0.0, LREAL#0.8),\n"
            "                                  endPoint := Point3Of(LREAL#4.6, LREAL#0.0, LREAL#0.8));",
            "diverter.Path.AddLine(startPoint := Point3Of(LREAL#4.0, LREAL#0.0, LREAL#0.8),\n"
            "                                  endPoint := Point3Of(LREAL#4.6, LREAL#0.05, LREAL#0.8));")
        errors = self.errors(text)
        self.assertTrue(any("infeed.outlet[0] -> diverter.inlet[0]: the direction turns" in e for e in errors), errors)

    def test_the_sort_demo_topology(self):
        try:
            import st_sim_tests                  # needs PyYAML (the project files)
        except ImportError as exc:
            self.skipTest(f"{exc}: run with the workspace's Python")
        lib = ROOT / "libs" / "axdev-logistics"
        _program, top = topo.run(st_sim_tests.sources(lib, st_sim_tests.members()), "AxDev.Logistics.Demo.SortDemo")
        topo.check_paths(top, _program, 0.005, 2.0)
        self.assertEqual(top.configure_status, "Ok")
        self.assertEqual(top.errors, [])
        self.assertEqual(sorted(c.kind for c in top.carriers.values()),
                         ["Belt", "Belt", "Belt", "Belt", "Belt", "Chute", "Chute", "Diverter"])

    def test_a_refused_segment(self):
        # a line with no horizontal length (vertical: that is a lift) is refused
        text = self.fixture().replace("endPoint := Point3Of(LREAL#10.0, LREAL#4.0, LREAL#0.8));",
                                      "endPoint := Point3Of(LREAL#10.0, LREAL#2.0, LREAL#1.8));")
        errors = self.errors(text)
        self.assertTrue(any("straight.Path: 1 call(s) refused" in e for e in errors), errors)

    def test_a_carrier_never_added(self):
        text = self.fixture().replace("            network.Add(chute2);\n", "")
        top = self.check(text)
        self.assertTrue(any("chute2: a carrier the network does not contain" in f.text for f in top.findings))
        self.assertTrue(top.errors)                       # straight -> chute2 cannot be connected: refused

    def test_command_line(self):
        out = tempfile.mkdtemp()
        try:
            html_file = os.path.join(out, "t.html")
            code = topo.main(["--project", str(FIXTURE.parent), "--class", "AxDev.Fixtures.DemoPlant",
                              "--html", html_file, "--json", os.path.join(out, "f.json")])
            self.assertEqual(code, 0)
            self.assertIn("<svg", Path(html_file).read_text(encoding="utf-8"))
            self.assertIsInstance(json.loads(Path(out, "f.json").read_text(encoding="utf-8")), list)
        finally:
            shutil.rmtree(out, ignore_errors=True)


SIMULATOR = os.environ.get("CONVEYOR_SIMULATOR", "")


@unittest.skipUnless(SIMULATOR and os.path.isdir(SIMULATOR) and shutil.which("uv"),
                     "the layout comparison needs CONVEYOR_SIMULATOR and uv")
class LayoutTest(unittest.TestCase):
    """The fixture against a layout drawn to match it, then a moved belt."""

    def layout(self, infeed_x):
        def belt(id_, x, y, length, rotation):
            return {"id": id_, "type": "linear", "x": x, "y": y, "length": length, "beltWidth": 0.6,
                    "rotation": rotation, "speed": 1.0, "directionAngle": 0.0, "color": "#888"}
        curve = {"id": "curve", "type": "curved", "x": 8.0, "y": 2.0, "length": 0.0, "beltWidth": 0.6, "rotation": 0.0,
                 "radius": 2.0, "startAngle": -90.0, "endAngle": 0.0, "speed": 1.0, "directionAngle": 1.0, "color": "#888"}
        # the program's `curve` is this arc; its `straight` is the layout's `curveOut` (--map)
        # the wheel diverter is its own 0.6 m module between the infeed and the run belt
        return {"belts": [belt("infeed", infeed_x, 0.0, 4.0, 0.0), belt("diverter", 4.3, 0.0, 0.6, 0.0),
                          belt("run", 6.3, 0.0, 3.4, 0.0), curve, belt("curveOut", 10.0, 3.0, 2.0, 90.0)],
                "connections": [{"fromBelt": "infeed", "toBelt": "diverter"}, {"fromBelt": "diverter", "toBelt": "run"},
                                {"fromBelt": "run", "toBelt": "curve"}, {"fromBelt": "curve", "toBelt": "curveOut"}]}

    def run_tool(self, layout):
        out = tempfile.mkdtemp()
        try:
            path = os.path.join(out, "layout.json")
            Path(path).write_text(json.dumps(layout), encoding="utf-8")
            env = dict(os.environ, PYTHONIOENCODING="utf-8")
            proc = subprocess.run(["uv", "run", "--project", SIMULATOR, "python", str(HERE / "plant_topology.py"),
                                   "--project", str(FIXTURE.parent), "--class", "AxDev.Fixtures.DemoPlant",
                                   "--layout", path, "--map", "straight=curveOut"],
                                  capture_output=True, text=True, env=env, timeout=600)
            return proc.returncode, proc.stdout + proc.stderr
        finally:
            shutil.rmtree(out, ignore_errors=True)

    def test_matching_layout_and_a_moved_belt(self):
        code, out = self.run_tool(self.layout(2.0))
        self.assertEqual(code, 0, out)
        self.assertNotIn("not available", out)
        code, out = self.run_tool(self.layout(2.3))                  # the layout's infeed is 0.3 m further on
        self.assertEqual(code, 1, out)
        self.assertIn("infeed (infeed): the inlet is at (0.000, 0.000)", out)


if __name__ == "__main__":
    unittest.main(verbosity=1)
