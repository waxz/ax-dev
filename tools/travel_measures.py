"""
tools/travel_measures.py - plan step 2c.0: which measure of a belt's travel
should the PLC track loads by, against the simulator?

One belt in the simulator's physics (a drive with ramps and a lag, its
`feedback` on), commanded by a PLC scanning every 10 ms of CPU time. The
PLC's frames carry the command out and the feedback back (plc_mock.PlcImage,
as on the wire). Five measures of the belt's travel, each by the library's
own classes run in st_sim:

  A  command x CPU time        ContinuousCarrier, FeedbackValid FALSE, now = CPU     (today's)
  B  drive speed x CPU time    ContinuousCarrier, SpeedFeedback_mps = actualSpeed, now = CPU
  C  command x sim time        ContinuousCarrier, FeedbackValid FALSE, now = the simulator's time
  D  drive speed x sim time    ContinuousCarrier, SpeedFeedback_mps, now = the simulator's time
  E  encoder                   BeltTracker.UpdateFromEncoder(encoderCount): no clock at all
  F  position feedback        the program: TravelFromCounts(previous, current, its scale) into the carrier's
                              TravelStep_um / TravelStepValid (2c.0's choice)

against the truth: the belt surface's real travel (its actual speed summed
over every physics step). Scenarios: the simulation at real time, the belt
started and stopped (the drive ramps), the simulation at half speed, and
short stalls (0.4 s, below the heartbeat's 0.5 s) with a jittery speed.

    $env:CONVEYOR_SIMULATOR = "<...>/python_sim"
    uv run --project $env:CONVEYOR_SIMULATOR python tools/travel_measures.py
"""
import math
import os
import random
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
sys.path.insert(0, str(HERE))
SIM = os.environ.get("CONVEYOR_SIMULATOR", "")
if SIM:
    sys.path.insert(0, SIM)

import st_sim  # noqa: E402

SOURCES = [str(p / "src") for p in sorted((ROOT / "libs").iterdir()) if (p / "src").is_dir()]
SCAN_S = 0.010                  # the PLC's scan (CPU time)
COUNTS_PER_M = 10000.0          # the simulated drive's encoder: 0.1 mm a count
MEASURES = ("A cmd x CPU", "B speed x CPU", "C cmd x sim", "D speed x sim", "E encoder", "F position")


# the motor-encoder drive train (train=True): a 1024-count encoder on a 1450 rpm
# motor, a 20:1 gearbox, a 0.1 m drum: the scale's first estimate is LinearScalePerCount_um's
TRAIN = {"encoderCountsPerRev": 1024, "gearRatio": 20.0, "drumDiameter": 0.1}


def layout(train: bool = False):
    from config_parser import Belt, DriveConfig, SimulatorConfig
    extra = TRAIN if train else {}
    belt = Belt(id="belt", type="linear", x=0.0, y=0.0, length=200.0, beltWidth=0.6, rotation=0.0, speed=1.0,
                directionAngle=0.0, color="#64748b", commandFormat="vfd", feedback=True,
                drive=DriveConfig(accel=2.0, decel=2.0, tau=0.05, countsPerM=COUNTS_PER_M, **extra))
    return SimulatorConfig(belts=[belt], physicsDt=0.004)


def scenario_rate(name: str, k: int, rng: random.Random) -> float:
    """Simulated seconds per CPU second during scan k."""
    t = k * SCAN_S
    if name == "slow":
        return 0.5
    if name == "stalls":
        if t % 3.0 < 0.4:
            return 0.0                              # a 0.4 s stall every 3 s
        return rng.uniform(0.6, 1.0)                # and a jittery speed in between
    return 1.0


def commanded(name: str, k: int) -> bool:
    """The PLC's run command: on, or (start-stop) 1.5 s on, 1.5 s off."""
    if name == "start-stop":
        return (k * SCAN_S) % 3.0 < 1.5
    return True


def run(name: str, seconds: float = 30.0, seed: int = 1, train: bool = False) -> dict:
    import copy

    import io_signals
    from physics import PhysicsEngine
    from plc_mock import PlcImage

    rng = random.Random(seed)
    cfg = layout(train)
    sim, plc = copy.deepcopy(cfg), copy.deepcopy(cfg)
    io_signals.at_rest(sim)
    io_signals.at_rest(plc)
    engine = PhysicsEngine(sim)
    wire_plc, wire_sim = PlcImage(plc), PlcImage(sim)
    sim_belt, plc_belt = sim.belts[0], plc.belts[0]

    program = st_sim.load(SOURCES)
    carriers = [program.new("AxDev.Logistics.ContinuousCarrier") for _ in range(5)]
    encoder = program.new("AxDev.Logistics.BeltTracker")
    encoder.call("Configure", cpr=int(COUNTS_PER_M), radius=1.0 / (2.0 * math.pi))   # a count = 0.1 mm
    for carrier, with_feedback in zip(carriers, (False, True, False, True, False)):
        carrier["FeedbackValid"] = with_feedback
    carriers[4]["TravelStepValid"] = True
    # the program's parameter: the scale, um a count
    if train:                                   # its first estimate from the drive train, as a PLC program would
        scale_um = float(program.function("LinearScalePerCount_um", countsPerRev=float(TRAIN["encoderCountsPerRev"]),
                                          gearRatio=TRAIN["gearRatio"], wheelRadius_m=TRAIN["drumDiameter"] / 2.0))
    else:                                       # a measuring wheel: the simulator's countsPerM
        scale_um = 1e6 / COUNTS_PER_M
    previous = 0

    h = sim.physicsDt
    truth_m, owed_s = 0.0, 0.0
    worst = [0.0] * len(MEASURES)
    start = [None] * len(MEASURES)
    for k in range(int(seconds / SCAN_S)):
        cpu_ns = k * int(SCAN_S * 1e9)
        # -- the PLC's scan: inputs (the last input frame), the measures, then its command ------
        sim_ns = int(round(engine.sim_time * 1e9))
        speed_fb = float(plc_belt.actualSpeed)
        command = 1.0 if commanded(name, k) else 0.0
        counts = int(plc_belt.encoderCount) & 0xFFFFFFFF
        for i, carrier in enumerate(carriers):
            carrier["SpeedCommand_mps"] = command
            carrier["SpeedFeedback_mps"] = speed_fb
            if i == 4:                                          # the program's conversion, its scale
                carrier["TravelStep_um"] = program.function("TravelFromCounts", previous=previous, current=counts,
                                                            scale=scale_um)
            carrier.call("Sense", now_ns=sim_ns if i in (2, 3) else cpu_ns)
        previous = counts
        encoder.call("UpdateFromEncoder", counts=counts, now_ns=cpu_ns + 1)
        measured = [c["Travel_um"] / 1e6 for c in carriers[:4]] + [encoder["Travel_m"], carriers[4]["Travel_um"] / 1e6]
        for i, m in enumerate(measured):                        # error of the travel since the first scan
            if start[i] is None:
                start[i] = m - truth_m
            worst[i] = max(worst[i], abs(m - start[i] - truth_m))
        plc_belt.run, plc_belt.speed = command > 0.0, 1.0
        wire_sim.output_msg.deserialize(wire_plc.send(plc), sim, skip_manual=True)
        # -- the simulator: as much simulated time as this scenario gives a scan -----------------
        owed_s += scenario_rate(name, k, rng) * SCAN_S
        while owed_s >= h - 1e-12:
            engine.run_for(h)
            truth_m += float(sim_belt.actualSpeed) * h
            owed_s -= h
        wire_plc.receive(wire_sim.input_msg.serialize(sim), plc)
    final = [m - s - truth_m for m, s in zip(measured, start)]
    return {"scenario": name, "truth_m": truth_m, "sim_s": engine.sim_time, "cpu_s": seconds,
            "worst_mm": [w * 1000.0 for w in worst], "final_mm": [f * 1000.0 for f in final]}


def main() -> int:
    if not SIM:
        print("set CONVEYOR_SIMULATOR to the simulator's python_sim folder")
        return 2
    results = [run(name) for name in ("real time", "start-stop", "slow", "stalls")]
    print(f"{'scenario':<11} {'belt moved':>10}   " + "  ".join(f"{m:>14}" for m in MEASURES))
    for r in results:
        print(f"{r['scenario']:<11} {r['truth_m']:>8.2f} m   "
              + "  ".join(f"{w:>11.1f} mm" for w in r["worst_mm"]))
    print("(the largest error of the measured travel against the belt's real travel, over 30 s of CPU time)")
    print()
    print("a motor-shaft encoder (1024 counts, gearbox 20:1, drum 0.1 m), the program's scale from LinearScalePerCount_um:")
    for name in ("real time", "slow", "stalls"):
        r = run(name, train=True)
        print(f"{name:<11} {r['truth_m']:>8.2f} m   F {r['worst_mm'][5]:.2f} mm")
    return 0


if __name__ == "__main__":
    sys.exit(main())
