"""
tools/gate_check.py - the merge demo's sensor gates: what they measure of a
load and how they place it (plan 2c.1b, 2c.2).

Every induction has an IR eye that creates a load (its length; the width a
default) and a gate after it: the straight induction an IR eye (one
dimension again), the side inductions a laser banner (length, width, where
across). At the gate the PLC measures the load again and re-places it. Each
induction alone, in the simulator's physics, the simulator checking every
load against its parcel (tracking.py):

  sensors   where the PLC has each eye and banner (its carrier's path at the
            eye's S) against the layout's sensor: along / across its carrier
  shape     the gate's length / width against the parcel's own box (a
            banner's width is good to a beam pitch: the edge lies between
            the last blocked beam and the first clear one)
  before    the position error (along, across) just before the gate's pass
  after     ... just after it: the gate's correction

    $env:CONVEYOR_SIMULATOR = "<...>/python_sim"
    uv run --project $env:CONVEYOR_SIMULATOR python tools/gate_check.py [--scan 10] [--seconds 30] [--size 0.30,0.25]

--size L,W: every source makes parcels of that size (m), so each gate's
measurement is listed per load against one known shape.
"""
import argparse
import math
import statistics
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import tracking_error_sources as tes  # noqa: E402

GATE = {"src_belt_5": ("belt_5_a", "IR eye"), "src_belt_2": ("belt_2_a", "banner"),
        "src_belt_4": ("belt_4_a", "banner"), "src_belt_3": ("belt_3_a", "banner")}


def before_after(rows, banner: bool):
    """The error the scan before and after the gate's correction: a banner's
    pass ends when the load's width becomes known; an IR gate's when the
    along error jumps on the gate's carrier (its re-placement)."""
    for k in range(1, len(rows)):
        if banner and rows[k][3] and not rows[k - 1][3]:
            return rows[k - 1], rows[k]
    return None, None


EYES = (("belt_5_a", 0, "belt_5_induct"), ("belt_5_a", 1, "belt_5_gate"),
        ("belt_2_a", 0, "belt_2_induct"), ("belt_2_a", 1, "belt_2_gate"),
        ("belt_4_a", 0, "belt_4_induct"), ("belt_4_a", 1, "belt_4_gate"),
        ("belt_3_a", 0, "belt_3_induct"), ("belt_3_a", 1, "belt_3_gate"))


def sensor_table(line, config):
    """Each eye as the PLC has it - its carrier's path (ConveyorPath, read
    from the ST) at the eye's S - against the layout's sensor."""
    import plant_geometry as geo
    sensors = {s.id: s for s in config.sensors}
    print("  sensor          PLC (x, y)          layout (x, y)       along / across mm")
    for carrier, k, sid in EYES:
        path = geo.from_st(line[carrier]["Path"])
        s_um = int(line[carrier]["Eyes"][k]["S_um"])
        _st, pose = path.pose_at(s_um)
        s = sensors[sid]
        dx, dy = s.x - pose.x_m, s.y - pose.y_m
        along = dx * math.cos(pose.yaw_rad) + dy * math.sin(pose.yaw_rad)
        across = -dx * math.sin(pose.yaw_rad) + dy * math.cos(pose.yaw_rad)
        print(f"  {sid:<15} ({pose.x_m:7.3f}, {pose.y_m:6.3f})  ({s.x:7.3f}, {s.y:6.3f})  "
              f"{along * 1000:+7.1f} / {across * 1000:+7.1f}")


def mm(values):
    return (f"mean {statistics.mean(values) * 1000:+6.1f}  |max| {max(abs(v) for v in values) * 1000:5.1f}"
            if values else "-")


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--scan", type=float, default=10.0, help="the PLC's scan, ms")
    ap.add_argument("--seconds", type=float, default=30.0)
    ap.add_argument("--size", help="L,W (m): every parcel this size")
    args = ap.parse_args()
    if not tes.SIM:
        print("set CONVEYOR_SIMULATOR to the simulator's python_sim folder")
        return 2
    size = tuple(float(v) for v in args.size.split(",")) if args.size else None
    shown = False
    for source, (gate_carrier, kind) in GATE.items():
        r = tes.run(source, args.scan / 1000.0, args.seconds, size=size)
        if not shown:
            print("\n== the sensors: where the PLC has them")
            sensor_table(r["line"], r["config"])
            shown = True
        # only the loads past their gate (a load still before it has its induction's or a default shape)
        past = {lid for lid, rows in r["detail"].items()
                if (kind == "banner" and any(x[3] for x in rows))
                or (kind == "IR eye" and any(x[0] != gate_carrier for x in rows))}
        loads = [x for x in r["report"]["recentLoads"] if x["loadId"] in past]
        line = r["line"]
        print(f"\n== {tes.INDUCTIONS[source]}: gate {kind} on {gate_carrier}, scan {args.scan:.0f} ms, "
              f"{len(loads)} loads")
        if size:
            print(f"  per load (true {size[0] * 1000:.0f} x {size[1] * 1000:.0f} mm): " + ", ".join(
                f"{size[0] * 1000 + x['length']:.0f} x "
                + (f"{size[1] * 1000 + x['width']:.0f}" if kind == "banner" else "-") for x in loads))
        print(f"  shape at the gate:  length {mm([x['length'] / 1000 for x in loads])}   "
              + (f"width {mm([x['width'] / 1000 for x in loads])}" if kind == "banner" else "width: the default"))
        if kind == "banner":
            b4, af = [], []
            for rows in r["detail"].values():
                before, after = before_after(rows, banner=True)
                if before:
                    b4.append(before)
                    af.append(after)
            print(f"  along   before {mm([x[1] for x in b4])}   after {mm([x[1] for x in af])}")
            print(f"  across  before {mm([x[2] for x in b4])}   after {mm([x[2] for x in af])}")
            print(f"  passes {int(line['Gauged'])}, no load at the banner {int(line['GaugeMisses'])}")
        else:
            on_gate = [[x for x in rows if x[0] == gate_carrier] for rows in r["detail"].values()]
            after = [rows[-1][1] for rows in on_gate if rows]
            print(f"  along on {gate_carrier} after the gate (its last sample there) {mm(after)}")
            print(f"  passes {int(line['EyeGated'])}, no load at the eye {int(line['EyeGateMisses'])}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
