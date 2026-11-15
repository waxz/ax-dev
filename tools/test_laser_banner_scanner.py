#!/usr/bin/env python3
"""
test_laser_banner_scanner.py - the ST class AxDev.Logistics.LaserBannerScanner
(libs/axdev-logistics/src/laser_banner_scanner.st) run by tools/st_sim.py, without the AX
toolchain or a PLC:

  - every physical case of tools/laser_banner_scanner_sim.py (axis-aligned
    and rotated parcels, belt speed ramps and ripple, masks, both
    directions) on the ST class, checked against the simulated ground truth;
  - the ST class and the Python model side by side, scan for scan, on
    random beam patterns, belt speeds and banner sizes (8 .. 64 beams);
  - the class's own rules: Set, Mask, the size limits, the stuck-beam
    error, DWORD and byte input giving the same, beams beyond the count.

    python tools/test_laser_banner_scanner.py
"""
import contextlib
import io
import os
import random
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import laser_banner_scanner_sim as model  # noqa: E402
import st_sim  # noqa: E402

SOURCE = os.path.join(os.path.dirname(HERE), "libs", "axdev-logistics", "src", "laser_banner_scanner.st")
TYPES = os.path.join(os.path.dirname(HERE), "libs", "axdev-types", "src", "types.st")   # Status
PROGRAM = st_sim.load([TYPES, SOURCE])


class StScanner:
    """The ST class behind the Python model's interface (so the model's
    scenarios drive it unchanged)."""

    def __init__(self, beam_num=32, beam_dist=0.03, direction=True, mask_word=0, max_width=0.8, max_length=1.4):
        self.st = PROGRAM.new("AxDev.Logistics.LaserBannerScanner")
        self.status = self.st.call("Set", beam_buffer_num=beam_num, beam_buffer_dist=beam_dist,
                                   buffer_direction=direction, max_width=max_width, max_length=max_length)
        mask = self.st["_BEAM_BUFFER_MASK"]
        for i in range(8):
            mask[i] = (mask_word >> (8 * i)) & 0xFF
        self.beam_num = self.st["_BEAM_BUFFER_NUM"]
        self.beam_dist = beam_dist
        # The ST class takes the time (now_ns), the model the step (dt_ns):
        # one idle scan at 0 starts the class's clock, then now += dt.
        self.now = 0
        self.st.call("UpdateBeams", beltVel=0.0, now_ns=0, beams=st_sim.array("BYTE", [0] * 8))

    def update(self, beams_word, dt_ns, belt_vel):
        beams = st_sim.array("BYTE", [(beams_word >> (8 * i)) & 0xFF for i in range(8)])
        self.now += int(dt_ns)
        self.st.call("UpdateBeams", beltVel=float(belt_vel), now_ns=self.now, beams=beams)
        return self.st["_SHAPE_READY"]

    def __getattr__(self, name):
        st_name = {"shape_ready": "_SHAPE_READY", "shape_width": "_SHAPE_WIDTH", "shape_length": "_SHAPE_LENGTH",
                   "center_x": "_CENTER_X", "center_y": "_CENTER_Y", "scanner_active": "_SCANNER_ACTIVE",
                   "belt_pos": "_beltPos", "shape_error": "_SHAPE_ERROR", "sensor_error": "_SENSOR_ERROR"}[name]
        return self.st[st_name]


def scanner(**kw) -> StScanner:
    return StScanner(**kw)


class GroundTruthTest(unittest.TestCase):
    def test_every_physical_case_on_the_st_class(self):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            result = model.main(StScanner)
        self.assertEqual(result, 0, out.getvalue()[-3000:])
        self.assertIn("ALL CASES PASSED", out.getvalue())


class LockstepTest(unittest.TestCase):
    """The ST and the Python model, scan for scan (REAL is 32-bit in ST)."""

    def test_random_scans_match_the_model(self):
        rng = random.Random(11)
        for case in range(40):
            beam_num = rng.choice([8, 12, 20, 32, 48, 64])
            direction = rng.random() < 0.7
            mask_word = rng.choice([0, 0, 1, 1 << (beam_num - 1), 0b1010])
            settings = dict(beam_num=beam_num, beam_dist=rng.choice([0.01, 0.03, 0.06]), direction=direction,
                            mask_word=mask_word, max_width=rng.choice([0.3, 0.8]), max_length=rng.choice([0.2, 1.4]))
            st, py = StScanner(**settings), model.LaserBannerScanner(**settings)
            for tick in range(120):
                if rng.random() < 0.35:
                    word = 0
                else:
                    lo = rng.randrange(beam_num)
                    hi = rng.randrange(lo, min(beam_num + 3, 70))        # sometimes past the beam count
                    word = ((1 << (hi - lo + 1)) - 1) << lo
                    word &= (1 << 64) - 1
                dt_ns, vel = rng.choice([1_000_000, 4_000_000, 10_000_000]), rng.uniform(-0.2, 2.0)
                with self.subTest(case=case, tick=tick, settings=settings):
                    self.assertEqual(st.update(word, dt_ns, vel), py.update(word, dt_ns, vel))
                    for name in ("scanner_active", "shape_error", "sensor_error"):
                        self.assertEqual(getattr(st, name), getattr(py, name), name)
                    for name in ("shape_width", "shape_length", "center_x", "center_y"):
                        self.assertAlmostEqual(getattr(st, name), getattr(py, name), delta=2e-4, msg=name)


class RulesTest(unittest.TestCase):
    def run_pass(self, s: StScanner, word: int, scans: int, vel=1.0, dt_ns=10_000_000):
        for _ in range(scans):
            s.update(word, dt_ns, vel)
        return s.update(0, dt_ns, vel)

    def test_set_takes_the_beam_count_given(self):
        self.assertEqual(scanner(beam_num=20).beam_num, 20)                 # was ignored before
        for bad in (200, 0):                                                 # outside 1..MAX_BEAM_NUM
            s = scanner(beam_num=bad)
            self.assertEqual(s.status, 0x8005)                               # Status#Invalid, not clamped
            self.assertEqual(s.beam_num, 32)                                 # unchanged

    def test_mask_teaches_the_blocked_beams_and_clears(self):
        s = scanner(beam_num=32)
        s.update(0b11, 10_000_000, 0.0)                                      # a bracket under beams 0, 1
        s.st.call("Mask", enable=True)
        self.assertEqual(list(s.st["_BEAM_BUFFER_MASK"].values)[:2], [0b11, 0])
        s2 = scanner(beam_num=32)
        s2.st["_BEAM_BUFFER_MASK"][0] = 0b11
        self.assertFalse(self.run_pass(s2, 0b11, 5))                         # masked: no parcel
        s2.st.call("Mask", enable=False)                                     # was ignored before
        self.assertEqual(list(s2.st["_BEAM_BUFFER_MASK"].values), [0] * 8)
        self.assertTrue(self.run_pass(s2, 0b11, 5))

    def test_width_is_checked_against_max_width(self):
        s = scanner(beam_num=32, beam_dist=0.03, max_width=0.2, max_length=1.4)
        self.assertFalse(self.run_pass(s, (1 << 10) - 1, 5))                 # 0.30 m wide > 0.2
        self.assertTrue(s.shape_error)
        self.assertTrue(self.run_pass(s, 0b1111, 5))                         # 0.12 m: the error clears
        self.assertFalse(s.shape_error)
        wide = scanner(beam_num=32, beam_dist=0.03, max_width=0.8, max_length=0.6)
        self.assertTrue(self.run_pass(wide, (1 << 24) - 1, 5))               # 0.72 m wide: within max_width
                                                                             # (was compared with max_length)

    def test_a_stuck_beam_is_a_sensor_error(self):
        s = scanner(beam_num=32, max_length=1.0)
        for _ in range(250):                                                 # 2.5 m under the banner
            s.update(0b100, 10_000_000, 1.0)
        self.assertTrue(s.sensor_error)
        self.assertFalse(s.update(0, 10_000_000, 1.0))                       # too long: no result
        self.assertTrue(s.shape_error)

    def test_the_belt_position_is_held_while_idle(self):
        s = scanner()
        for _ in range(1000):
            s.update(0, 10_000_000, 2.0)                                     # 20 m of belt, no parcel
        self.assertAlmostEqual(s.belt_pos, 0.02, places=5)                   # only this scan's travel

    def test_dword_and_bytes_give_the_same(self):
        a, b = scanner(beam_num=32), scanner(beam_num=32)
        for word in (0, 0xF0000000, 0x0000FF00, 0x80000001, 0):
            a.update(word, 10_000_000, 1.0)
            b.st.call("Update", beltVel=1.0, input=word, now_ns=a.now)
            for name in ("_SCANNER_ACTIVE", "_SHAPE_READY", "_SHAPE_WIDTH", "_CENTER_Y", "_SHAPE_LENGTH"):
                self.assertEqual(a.st[name], b.st[name], (hex(word), name))

    def test_48_beams_and_beams_beyond_the_count(self):
        s = scanner(beam_num=48, beam_dist=0.02)
        word = (1 << 47) | (1 << 40) | (0xFF << 48)                          # beams 40, 47 (48..55 don't exist)
        self.assertTrue(self.run_pass(s, word, 3))
        self.assertAlmostEqual(s.shape_width, 8 * 0.02, places=5)            # beams 40..47
        self.assertAlmostEqual(s.center_y, (40 + 47) / 2 * 0.02, places=5)
        s20 = scanner(beam_num=20)
        self.assertFalse(self.run_pass(s20, 0xFFF << 20, 3))                 # only beams past 19: nothing


class BannerFunctionsTest(unittest.TestCase):
    """axdev-sim-exchange's BeamBlocked / AnyBeamBlocked (the generated
    frames' ARRAY OF BYTE banners), run by st_sim too."""

    def test_beams_from_the_bytes(self):
        lib = st_sim.load([os.path.join(os.path.dirname(HERE), "libs", "axdev-sim-exchange", "src",
                                        "laser_banner.st")])
        beams = st_sim.array("BYTE", [0x01, 0x02, 0, 0, 0, 0x80])
        self.assertEqual([i for i in range(-1, 50) if lib.function("BeamBlocked", index=i, beams=beams)], [0, 9, 47])
        self.assertFalse(lib.function("AnyBeamBlocked", beams=st_sim.array("BYTE", [0, 0, 0])))
        self.assertTrue(lib.function("AnyBeamBlocked", beams=st_sim.array("BYTE", [0, 0, 8])))


if __name__ == "__main__":
    unittest.main()
