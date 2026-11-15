"""
tools/test_drive_feedback.py - AxDev.Math's drive feedback conversions
(libs/axdev-math/src/drive_feedback.st, run in st_sim) against what the
conveyor simulator's drives report.

The simulator's drive model (drive.py, drivetrain.py) reports, per belt with
`feedback` on: motorSpeed (rpm), outputFrequency (Hz), encoderCount (a
32-bit counter on the motor shaft, or a measuring wheel's countsPerM). Each
is converted the way a PLC program does it, raw x scale, with the scale
estimated by the ST functions from the same drive-train data the layout
gives the simulator (gear ratio, transmission ratio, drum radius, encoder
counts, the motor's nameplate), and compared with the belt's real speed and
travel over a start, a run and a stop, across the counter's wrap.

    $env:CONVEYOR_SIMULATOR = "<...>/python_sim"
    uv run --project $env:CONVEYOR_SIMULATOR python tools/test_drive_feedback.py
"""
import math
import os
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
sys.path.insert(0, str(HERE))
SIM = os.environ.get("CONVEYOR_SIMULATOR", "")
if SIM:
    sys.path.insert(0, SIM)

import st_sim  # noqa: E402

MATH = [str(ROOT / "libs" / "axdev-math" / "src")]
GEAR, TRANS, DRUM_D, CPR = 20.0, 2.0, 0.1, 1024          # the motor-encoder belt's train
RATED_RPM, RATED_HZ = 1450.0, 50.0
WHEEL_COUNTS_PER_M = 10000.0                              # the measuring-wheel belt
SCAN_S = 0.010


def simulator_ready() -> str:
    if not SIM or not os.path.isfile(os.path.join(SIM, "drive.py")):
        return "set CONVEYOR_SIMULATOR to the simulator's python_sim folder"
    try:
        import pymunk  # noqa: F401
    except ImportError:
        return "run with the simulator's Python: uv run --project %CONVEYOR_SIMULATOR% python ..."
    return ""


_math = None


def fn(name, **args) -> float:
    """An AxDev.Math function, run by st_sim."""
    global _math
    if _math is None:
        _math = st_sim.load(MATH)
    return float(_math.function(name, **args))


def run_belt(belt, seconds=6.0, start_count=None):
    """The belt in the simulator's physics: 50 Hz (or 1 m/s) for 3 s, then
    stopped. Yields (belt, true travel m, the true speed) every PLC scan."""
    from config_parser import SimulatorConfig
    from physics import PhysicsEngine
    cfg = SimulatorConfig(belts=[belt], physicsDt=0.004)
    engine = PhysicsEngine(cfg)
    b = cfg.belts[0]
    if start_count is not None:
        b.encoderCount = start_count
    truth, owed = 0.0, 0.0
    h = cfg.physicsDt
    for k in range(int(seconds / SCAN_S)):
        on = k * SCAN_S < seconds / 2
        b.run = on
        b.frequency = RATED_HZ if on else 0.0
        b.speed = 1.0
        owed += SCAN_S
        while owed >= h - 1e-12:
            engine.run_for(h)
            truth += b.actualSpeed * h
            owed -= h
        yield b, truth


@unittest.skipIf(simulator_ready(), simulator_ready())
class DriveFeedbackTest(unittest.TestCase):
    def motor_encoder_belt(self):
        from config_parser import Belt, DriveConfig
        return Belt(id="belt", type="linear", x=0.0, y=0.0, length=200.0, beltWidth=0.6, rotation=0.0, speed=1.0,
                    directionAngle=0.0, color="#64748b", commandFormat="frequency", feedback=True,
                    drive=DriveConfig(accel=1.0, decel=1.0, tau=0.05, gearRatio=GEAR, transmissionRatio=TRANS,
                                      drumDiameter=DRUM_D, encoderCountsPerRev=CPR,
                                      motorRatedSpeed=RATED_RPM, motorRatedFrequency=RATED_HZ))

    def test_velocity_mode_rpm_is_the_belt_speed(self):
        scale = fn("LinearScalePerRpm_mps", gearRatio=GEAR, transmissionRatio=TRANS, wheelRadius_m=DRUM_D / 2)
        worst, top = 0.0, 0.0
        for b, _ in run_belt(self.motor_encoder_belt()):
            speed = fn("SpeedFromRpm", rpm=b.motorSpeed, scale=scale)
            worst = max(worst, abs(speed - b.actualSpeed))
            top = max(top, b.actualSpeed)
        self.assertGreater(top, 0.1)
        self.assertLess(worst, 1e-9, "rpm x scale is the surface speed, at every scan")

    def test_frequency_is_the_inverters_ramp_not_the_belt(self):
        """outputFrequency is the inverter's output (its ramp): x scale it is
        the speed the drive drives towards; the belt follows it with its lag
        (tau), so it equals the belt's speed only at steady speed."""
        scale = fn("LinearScalePerHz_mps", motorRatedRpm=RATED_RPM, motorRatedHz=RATED_HZ, gearRatio=GEAR,
                   transmissionRatio=TRANS, wheelRadius_m=DRUM_D / 2)
        steady = []
        for k, (b, _) in enumerate(run_belt(self.motor_encoder_belt())):
            speed = fn("SpeedFromHz", hz=b.outputFrequency, scale=scale)
            if 200 <= k < 290:                                  # 2.0 - 2.9 s: at speed
                steady.append(abs(speed - b.actualSpeed))
        self.assertLess(max(steady), 1e-6)
        self.assertAlmostEqual(scale * RATED_HZ, 1450 / 40 * math.pi * DRUM_D / 60, places=12)

    def test_position_mode_motor_encoder_travel(self):
        scale = fn("LinearScalePerCount_um", countsPerRev=float(CPR), gearRatio=GEAR, transmissionRatio=TRANS,
                   wheelRadius_m=DRUM_D / 2)
        travel_um, previous, worst, wrapped = 0.0, None, 0.0, False
        for b, truth in run_belt(self.motor_encoder_belt(), start_count=(1 << 32) - 5000):
            if previous is not None:
                travel_um += fn("TravelFromCounts", previous=previous, current=b.encoderCount, scale=scale)
                wrapped |= b.encoderCount < previous
            previous = b.encoderCount
            worst = max(worst, abs(travel_um * 1e-6 - truth))
        self.assertTrue(wrapped, "the counter wrapped during the run")
        self.assertGreater(truth, 0.5)
        self.assertLess(worst * 1e6, 2 * scale, "within a count or two (the counts are whole)")

    def test_position_mode_measuring_wheel_travel(self):
        from config_parser import Belt, DriveConfig
        belt = Belt(id="belt", type="linear", x=0.0, y=0.0, length=200.0, beltWidth=0.6, rotation=0.0, speed=1.0,
                    directionAngle=0.0, color="#64748b", commandFormat="vfd", feedback=True,
                    drive=DriveConfig(accel=2.0, decel=2.0, tau=0.05, countsPerM=WHEEL_COUNTS_PER_M))
        scale = 1e6 / WHEEL_COUNTS_PER_M                       # the wheel's datasheet: counts per metre
        travel_um, previous, worst = 0.0, None, 0.0
        for b, truth in run_belt(belt):
            if previous is not None:
                travel_um += fn("TravelFromCounts", previous=previous, current=b.encoderCount, scale=scale)
            previous = b.encoderCount
            worst = max(worst, abs(travel_um * 1e-6 - truth))
        self.assertGreater(truth, 1.0)
        self.assertLess(worst * 1e6, 2 * scale)

    def test_rotary_scale_matches_the_turntable_train(self):
        """A turntable's frequency drive: the simulator's Train.turn_speed (deg/s)."""
        from drivetrain import Train
        train = Train(RATED_RPM, RATED_HZ, 100.0, 5.0, DRUM_D, 50.0)
        scale = fn("RotaryScalePerHz_radps", motorRatedRpm=RATED_RPM, motorRatedHz=RATED_HZ, gearRatio=100.0,
                   transmissionRatio=5.0)
        for hz in (5.0, 25.0, 50.0):
            self.assertAlmostEqual(math.degrees(fn("SpeedFromHz", hz=hz, scale=scale)), train.turn_speed(hz), places=9)

    def test_linear_per_hz_matches_the_simulators_speed_per_hz(self):
        from drivetrain import Train
        for gear, trans, drum in ((20.0, 2.0, 0.1), (7.592182246175333, 1.0, 0.1), (15.0, 1.5, 0.08)):
            train = Train(RATED_RPM, RATED_HZ, gear, trans, drum, 50.0)
            scale = fn("LinearScalePerHz_mps", motorRatedRpm=RATED_RPM, motorRatedHz=RATED_HZ, gearRatio=gear,
                       transmissionRatio=trans, wheelRadius_m=drum / 2)
            self.assertAlmostEqual(scale, train.speed_per_hz, places=12)


if __name__ == "__main__":
    unittest.main()
