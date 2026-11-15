"""
tools/test_travel_measures.py - plan step 2c.0's decision, kept true: a
carrier tracks its belt by the drive's position feedback (the program
converts the counts with its scale, AxDev.Math.TravelFromCounts, into the
carrier's TravelStep_um), which follows the simulated belt whatever the
simulation's speed; the command integrated over the CPU's time does not.
The full comparison: tools/travel_measures.py.

    $env:CONVEYOR_SIMULATOR = "<...>/python_sim"
    uv run --project $env:CONVEYOR_SIMULATOR python tools/test_travel_measures.py
"""
import os
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import travel_measures as tm  # noqa: E402

A_CMD_CPU, B_SPEED_CPU, D_SPEED_SIM, E_TRACKER, F_CARRIER = 0, 1, 3, 4, 5


def simulator_ready() -> str:
    if not tm.SIM or not os.path.isfile(os.path.join(tm.SIM, "physics.py")):
        return "set CONVEYOR_SIMULATOR to the simulator's python_sim folder"
    try:
        import pymunk  # noqa: F401
    except ImportError:
        return "run with the simulator's Python: uv run --project %CONVEYOR_SIMULATOR% python ..."
    return ""


@unittest.skipIf(simulator_ready(), simulator_ready())
class TravelMeasureTest(unittest.TestCase):
    def test_the_encoder_follows_the_belt_at_any_simulation_speed(self):
        for scenario in ("start-stop", "slow", "stalls"):
            with self.subTest(scenario=scenario):
                r = tm.run(scenario, seconds=8.0)
                self.assertLess(r["worst_mm"][F_CARRIER], 1.0, "the carrier's travel from the position feedback")
                self.assertLess(r["worst_mm"][E_TRACKER], 1.0, "BeltTracker's, the same counts")

    def test_the_cpu_clock_drifts_when_the_simulation_is_slow(self):
        r = tm.run("slow", seconds=8.0)
        self.assertGreater(r["worst_mm"][A_CMD_CPU], 1000.0, "the command over the CPU's time")
        self.assertGreater(r["worst_mm"][B_SPEED_CPU], 1000.0, "the drive's speed over the CPU's time")
        self.assertLess(r["worst_mm"][D_SPEED_SIM], 10.0, "the speed over the simulator's time would do too")

    def test_the_scale_from_the_drive_train_is_exact_on_the_simulated_train(self):
        """A motor-shaft encoder behind a gearbox: LinearScalePerCount_um's
        estimate from counts per turn, gear ratio and drum radius."""
        for scenario in ("real time", "stalls"):
            with self.subTest(scenario=scenario):
                r = tm.run(scenario, seconds=8.0, train=True)
                self.assertGreater(r["truth_m"], 1.0)
                self.assertLess(r["worst_mm"][F_CARRIER], 0.5)


if __name__ == "__main__":
    unittest.main()
