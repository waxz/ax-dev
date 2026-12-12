"""
tools/tracking_error_sources.py - where the merge demo's tracking error comes
from, per induction (plan 2c.1b).

Each induction alone (no collisions), the PLC (MergeLine in st_sim) scanning
every SCAN ms of its own clock in lockstep with the simulator's physics,
which checks every tracked load (tracking.py, at the step the PLC saw). For
every load the along error is split into:

  placement   its error once its trailing edge placed it (the IR eye, or the
              banner): the edges are seen once per scan, so up to half a
              scan's travel either way - the scan's share
  drift       how much the error changes while the load rides each carrier
  slip        the parcel's own speed along the travel minus its belt's,
              integrated over its time on the carrier (the simulator's
              truth): what tracking on the belt's travel cannot see
  rest        drift - (-slip): geometry (a hand-over's place, a curve's
              radius), or the travel itself

and the belts' travel is checked against the encoders' (the PLC's travel
source since 2c.0). Run at several scan times:

    $env:CONVEYOR_SIMULATOR = "<...>/python_sim"
    uv run --project $env:CONVEYOR_SIMULATOR python tools/tracking_error_sources.py [--seconds 30]
"""
import argparse
import math
import os
import random
import statistics
import sys
from collections import defaultdict
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
SIM = os.environ.get("CONVEYOR_SIMULATOR", "")
if SIM:
    sys.path.insert(0, SIM)

INDUCTIONS = {"src_belt_5": "belt_5 (straight, IR)", "src_belt_2": "belt_2 (side, IR + banner)",
              "src_belt_4": "belt_4 (side, IR + banner)", "src_belt_3": "belt_3 (side, IR + banner)"}


def run(source_id: str, scan_s: float, seconds: float, seed: int = 7, size=None) -> dict:
    """size: (length, width) m - every source makes parcels of that size."""
    import devices
    import test_plant_demo as T
    random.seed(seed)
    b = T.Bench(with_physics=True)
    c, e = b.c, b.e
    for s in c.sources:
        if s.id != source_id:
            s.interval = 1e9
        if size:
            s.minWidth = s.maxWidth = size[0]           # a source's "width" is along its travel
            s.minHeight = s.maxHeight = size[1]
    assert b.frames.call("Configure") == 0
    b.frames["Line"]["UseScheduler"] = False        # the loads must cross the merges: no slot server yet
    line = b.frames["Line"]
    names = {int(line[n].call("CarrierId")): n for n in T.CARRIERS}
    belts = {x.id: x for x in c.belts}
    table = line["loads"]["_loads"]
    start = next(x for x in c.buttons if x.id == "panel_start")
    h = c.physicsDt
    state = {"owed": 0.0}

    def step():
        assert b.take() == 0
        b.frames["Tags"]["clock"] = int(round(e.sim_time * 1e9))
        b.frames.call("Scan", linkOk=True)
        b.give()
        state["owed"] += scan_s
        while state["owed"] >= h - 1e-12:
            e.run_for(h)
            state["owed"] -= h

    for _ in range(int(0.5 / scan_s)):
        step()
    devices.press(start)
    for _ in range(int(0.3 / scan_s)):
        step()
    devices.release(start)
    # per load: [(carrier, along error m)] in time order; per (load, carrier): slip integral
    errors = defaultdict(list)
    detail = defaultdict(list)                     # per load: (carrier, along, across, its width measured)
    slip = defaultdict(float)
    for _ in range(int(seconds / scan_s)):
        step()
        measured = {int(table[i]["Id"]): names.get(int(table[i]["Carrier"]))
                    for i in range(len(table)) if table[i]["Active"] and table[i]["LengthKnown"]}
        width_known = {int(table[i]["Id"]) for i in range(len(table)) if table[i]["Active"] and table[i]["WidthKnown"]}
        by_parcel = {p.id: p for p in e.parcels}
        for s in c.trackedLoads:
            lid = int(s.loadId)
            if not (s.active and s.matched and lid in measured):
                continue
            carrier = measured[lid]
            errors[lid].append((carrier, s.alongError))
            detail[lid].append((carrier, s.alongError, s.lateralError, lid in width_known))
            pid = e.logistics.tracking._matched.get(lid)
            parcel = by_parcel.get(pid)
            belt = belts.get(carrier)
            if parcel is None or belt is None:
                continue
            yaw = math.radians(s.loadYaw)
            v_parcel = parcel.body.velocity.x * math.cos(yaw) + parcel.body.velocity.y * math.sin(yaw)
            v_belt = float(belt.actualSpeed)
            if belt.type == "curved":                       # the surface's speed at the parcel's radius
                r = math.hypot(parcel.body.position.x - belt.x, parcel.body.position.y - belt.y)
                v_belt *= r / belt.radius
            slip[(lid, carrier)] += (v_parcel - v_belt) * scan_s
    return {"errors": errors, "detail": detail, "slip": slip, "report": e.logistics.tracking.report(recent=200),
            "line": line, "config": c}


def analyse(result: dict) -> dict:
    placement, drift, slips = [], defaultdict(list), defaultdict(list)
    for lid, rows in result["errors"].items():
        if not rows:
            continue
        placement.append(rows[0][1])
        segments = []
        for carrier, err in rows:
            if not segments or segments[-1][0] != carrier:
                segments.append([carrier, err, err])
            segments[-1][2] = err
        for i, (carrier, first, last) in enumerate(segments):
            entered = segments[i - 1][2] if i else first          # the error it brought onto this carrier
            drift[carrier].append(last - entered)
            slips[carrier].append(result["slip"].get((lid, carrier), 0.0))
    return {"placement": placement, "drift": drift, "slip": slips}


def mm(values, f=statistics.mean):
    return f(values) * 1000.0 if values else float("nan")


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--seconds", type=float, default=30.0)
    ap.add_argument("--scans", default="20,10,5", help="PLC scan times to try, ms")
    ap.add_argument("--inductions", default=",".join(INDUCTIONS))
    args = ap.parse_args()
    if not SIM:
        print("set CONVEYOR_SIMULATOR to the simulator's python_sim folder")
        return 2
    scans = [float(x) / 1000.0 for x in args.scans.split(",")]
    for source in args.inductions.split(","):
        print(f"\n== {INDUCTIONS.get(source, source)}")
        for scan_s in scans:
            a = analyse(run(source, scan_s, args.seconds))
            p = a["placement"]
            print(f"  scan {scan_s * 1000:4.0f} ms: placement mean {mm(p):+6.1f}  |max| {mm([abs(x) for x in p], max):5.1f}"
                  f"  (half a scan's travel at 1 m/s: {scan_s * 500:.0f})   loads {len(p)}")
            if scan_s == scans[-1] or len(scans) == 1:
                print(f"  {'carrier':<9} {'drift':>7} {'-slip':>7} {'rest':>7}   mm per load, mean")
                for carrier in a["drift"]:
                    d, s = mm(a["drift"][carrier]), mm(a["slip"][carrier])
                    print(f"  {carrier:<9} {d:+7.1f} {-s:+7.1f} {d + s:+7.1f}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
