#!/usr/bin/env python3
"""
test_logistics_equipment.py - axdev-logistics' equipment modules in lockstep
with their reference models (tools/logistics_models.py: the conveyor
simulator's own PLC program, in integer ns).

Each test drives the ST class (run by tools/st_sim.py) and the model with
the same random feedback, scan by scan, and compares every output. The line
starts and stops at random too: the ST class through IEquipment Start/Stop,
the model through its `running` flag.

    python tools/test_logistics_equipment.py
"""
import os
import random
import sys
import unittest
from pathlib import Path

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import st_sim  # noqa: E402
import st_sim_tests  # noqa: E402
import logistics_models as model  # noqa: E402

LIB = Path(HERE).parent / "libs" / "axdev-logistics"
PROGRAM = st_sim.load([p for p in st_sim_tests.sources(LIB, st_sim_tests.members()) if not p.endswith("test")])

DT = 10 * model.MS                       # a 10 ms task
SCANS = 3000                             # 30 s of plant per case


def new(name):
    return PROGRAM.new(f"AxDev.Logistics.{name}")


class Line:
    """The line's run flag for both sides: changes now and then."""

    def __init__(self, rng, p_toggle=0.002):
        self.rng, self.p, self.running = rng, p_toggle, True

    def step(self, *modules):
        if self.rng.random() < self.p:
            self.running = not self.running
        for m in modules:
            m.call("Start" if self.running else "Stop")
        return self.running


class Sticky:
    """A random signal that holds its value for a while (a parcel stands
    somewhere for some scans)."""

    def __init__(self, rng, p_change):
        self.rng, self.p, self.value = rng, p_change, False

    def __call__(self):
        if self.rng.random() < self.p:
            self.value = not self.value
        return self.value


class EquipmentTest(unittest.TestCase):
    def test_stopper(self):
        for seed in range(3):
            rng = random.Random(seed)
            st, py = new("Stopper"), model.Stopper(hold_ns=300 * model.MS, release_ns=200 * model.MS)
            st.call("Configure", hold_ns=300 * model.MS, release_ns=200 * model.MS)
            line, occupied = Line(rng), Sticky(rng, 0.05)
            releases = 0
            for k in range(SCANS):
                running, occ = line.step(st), occupied()
                st.call("Update", occupied=occ, now_ns=k * DT)
                expect = py.step(running, occ, DT if k else 0)
                self.assertEqual(st["Release"], expect, (seed, k))
                releases += expect
            self.assertGreater(releases, 0)                                  # the case exercised both phases

    def test_turntable(self):
        for seed in range(3):
            rng = random.Random(seed)
            st, py = new("Turntable"), model.Turntable(auto_from=0, auto_to=2, index=0)
            st.call("Configure", loadAt=0, unloadAt=2)
            line, occupied = Line(rng), Sticky(rng, 0.04)
            index, in_position, moving = 0, True, 0
            for k in range(SCANS):
                running, occ = line.step(st), occupied()
                st.call("Update", inPosition=in_position, index=index, occupied=occ, now_ns=k * DT)
                target, run = py.step(running, in_position, index, occ, DT if k else 0)
                self.assertEqual((st["TargetIndex"], st["RunBelt"]), (target, run), (seed, k))
                # the plant: the table turns to its target in 20 scans
                if target != index and moving == 0:
                    in_position, moving = False, 20
                if moving:
                    moving -= 1
                    if moving == 0:
                        index, in_position = target, True

    def test_elevator(self):
        for seed in range(3):
            rng = random.Random(seed)
            st, py = new("Elevator"), model.Elevator(auto_from=0, auto_to=1, level=0)
            st.call("Configure", loadAt=0, unloadAt=1)
            line, occupied = Line(rng), Sticky(rng, 0.03)
            level, at_level, moving = 0, True, 0
            for k in range(SCANS):
                running, occ = line.step(st), occupied()
                st.call("Update", atLevel=at_level, level=level, occupied=occ, now_ns=k * DT)
                target, run = py.step(running, at_level, level, occ, DT if k else 0)
                self.assertEqual((st["TargetLevel"], st["RunBelt"]), (target, run), (seed, k))
                if target != level and moving == 0:
                    at_level, moving = False, 30
                if moving:
                    moving -= 1
                    if moving == 0:
                        level, at_level = target, True

    def test_transfer_robot_chute(self):
        rng = random.Random(7)
        xfer, arm, chute = new("PalletTransfer"), new("RobotCell"), new("Chute")
        pyx, pya, pyc = model.Transfer(), model.RobotCell(), model.Chute()
        line = Line(rng)
        centered, present, full = Sticky(rng, 0.05), Sticky(rng, 0.02), Sticky(rng, 0.003)
        sig = {n: Sticky(rng, 0.05) for n in ("ready", "part", "place", "fault")}
        for k in range(SCANS):
            running = line.step(xfer, arm)
            c, p, f = centered(), present(), full()
            r, part, place, fault = (sig[n]() for n in ("ready", "part", "place", "fault"))
            reset = rng.random() < 0.01
            xfer.call("Update", centered=c, present=p, now_ns=k * DT)
            self.assertEqual(xfer["Lift"], pyx.step(running, c, p), k)
            arm.call("Update", ready=r, partAtPick=part, placeReady=place, robotFault=fault, resetRequest=reset,
                     now_ns=k * DT)
            self.assertEqual((arm["StartCycle"], arm["FaultReset"]),
                             pya.step(running, r, part, place, fault, reset), k)
            chute.call("Update", full=f, now_ns=k * DT)
            self.assertEqual(chute["Empty"], pyc.step(f, DT if k else 0), k)

    def test_scanners_and_diverters(self):
        """Two scanners teach one route book; three diverters fire on it."""
        rng = random.Random(3)
        book, pybook = new("RouteBook"), model.RouteBook(capacity=1024)
        scanners = [new("BarcodeScanner") for _ in range(2)]
        pyscanners = [model.Scanner(pybook) for _ in range(2)]
        for s in scanners:
            s.call("Configure", book=book)
        diverters, pydiverters = [], []
        for dest in (1, 2, 3):
            d = new("Diverter")
            d.call("Configure", branch=dest, speed=1.5, book=book)
            diverters.append(d)
            pydiverters.append(model.Diverter(pybook, dest))
        line = Line(rng)
        counts, codes = [0, 0], list(range(1000, 1060))
        fired = 0
        for k in range(SCANS):
            running = line.step(*diverters)
            for i, (s, ps) in enumerate(zip(scanners, pyscanners)):
                if rng.random() < 0.05:
                    counts[i] += 1
                code = rng.choice(codes + [0])
                dest = rng.choice((1, 2, 3, 4))
                s.call("Update", code=code, target=dest, readCount=counts[i], now_ns=k * DT)
                ps.step(code, dest, counts[i])
            for d, pd in zip(diverters, pydiverters):
                present = rng.choice(codes + [0, 0, 0, 77777])
                d.call("Update", presentCode=present, now_ns=k * DT)
                expect = pd.step(running, present)
                self.assertEqual(d["Divert"], expect, k)
                fired += expect
                self.assertEqual(d["CommandSpeed"], 1.5 if running else 0.0)    # still while stopped (S1)
        self.assertGreater(fired, 0)

    def test_route_book_forgets_the_oldest(self):
        book, py = new("RouteBook"), model.RouteBook(capacity=1024)
        for code in range(1, 1030):                                          # 5 more than it holds
            book.call("Learn", code=code, target=code % 7)
            py.learn(code, code % 7)
        book.call("Learn", code=600, target=99)                              # an update keeps its place
        py.learn(600, 99)
        self.assertEqual(book.call("Count"), 1024)
        self.assertEqual(book["Forgotten"], 5)
        for code in (1, 5, 6, 600, 1029, 4242):
            st_status = book.call("DestinationOf", code=code)
            found = py.destination_of(code)
            self.assertEqual(st_status == 0, found is not None, code)        # Status#Ok = 0



class LineTest(unittest.TestCase):
    def test_main_line_and_feeder(self):
        """A main line and a feeder merging into it, three phases a scan
        (sense, command, merge), random eyes, buttons and drive faults; the
        main line's eye 0 waits for a robot (no jam)."""
        for seed in range(4):
            rng = random.Random(seed)
            jam = 400 * model.MS
            main, feed = new("ConveyorLine"), new("ConveyorLine")
            main.call("Configure", jamLimit_ns=jam)
            feed.call("Configure", jamLimit_ns=jam, feeder=True)
            main["Waiting"][0] = True
            pm = model.ConveyorLine(jam_ns=jam, waiting={0})
            pf = model.ConveyorLine(jam_ns=jam, feeder=True)
            eyes = {name: [Sticky(rng, 0.02) for _ in range(4)] for name in ("main", "feed")}
            faults = {name: Sticky(rng, 0.002) for name in ("main", "feed")}
            buttons = {(name, b): Sticky(rng, 0.03) for name in ("main", "feed") for b in ("start", "stop", "reset")}
            seen = {"jam": 0, "hold": 0, "moving": 0}
            for k in range(SCANS):
                now = k * DT
                for name, st, py in (("main", main, pm), ("feed", feed, pf)):
                    values = [e() for e in eyes[name]]
                    fault = faults[name]() and rng.random() < 0.5
                    st.call("Sense", eyes=st_sim.array("BOOL", values), eyeCount=4, driveFault=fault, now_ns=now)
                    py.sense(values, fault, now)
                for name, st, py in (("main", main, pm), ("feed", feed, pf)):
                    start, stop, reset = (buttons[(name, b)]() and rng.random() < 0.3 for b in ("start", "stop", "reset"))
                    st.call("Command", start=start, stop=stop, reset=reset, feedsRunning=main["Running"])
                    py.command(start, stop, reset, feeds_running=pm.running)
                at_merge, busy = pf.occupied[3], pm.occupied[1]
                feed.call("Merge", feedsMoving=main.call("Moving"), atMerge=at_merge, mergeBusy=busy)
                pf.merge(pm.moving, at_merge, busy)
                for st, py in ((main, pm), (feed, pf)):
                    got = (st["Running"], st["Jammed"], st["JamEye"], st["Faulted"], st["Holding"],
                           st.call("Moving"), st["ResetPulse"])
                    want = (py.running, py.jammed is not None, -1 if py.jammed is None else py.jammed,
                            py.faulted, py.holding, py.moving, py.reset_pulse)
                    self.assertEqual(got, want, (seed, k))
                    self.assertEqual(list(st["Counts"].values[:4]), py.counts, (seed, k))
                seen["jam"] += pm.jammed is not None or pf.jammed is not None
                seen["hold"] += pf.holding
                seen["moving"] += pm.moving
                self.assertEqual(feed["Yields"], pf.yields)
            for what, n in seen.items():
                self.assertGreater(n, 0, (seed, what))                     # the case exercised it

if __name__ == "__main__":
    unittest.main(verbosity=2)
