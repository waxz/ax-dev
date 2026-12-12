"""
Python prototype + verification for the LaserBannerScanner shape/center
algorithm (libs/axdev-logistics/src/laser_banner_scanner.st, METHOD Update).

Workflow: implement the same logic here in Python, verify it against a
physical parcel simulation with independently tracked ground truth, then
port back to ST. Mirrors belt/controller.py's "prototype in Python, port to
ST" pattern.

Realism:
  - A `Parcel` is simulated as a true rotated rectangle (length, width,
    rotation angle) whose center is advanced by explicit numerical
    integration of a time-varying belt velocity - not a closed-form
    shortcut - exactly the way a real parcel's position on a real belt
    evolves tick by tick. It may be rotated relative to the travel
    direction, per the finding that the previous bounding-box-based shape
    computation over/under-reports width and length for a skewed parcel.
  - Ground truth (true crossing length, true center offset, true center Y,
    true peak cross-sectional width) is computed independently of the
    scanner under test: length/center via a second odometer accumulated in
    the simulation driver, and peak width via exact edge-intersection
    geometry on the parcel's true corners - not read back from the scanner,
    so a matching bug in the scanner can't cancel out against the test.
  - Beam readings are packed into an integer bitmask and dt is an integer
    nanosecond count, mirroring the DWORD `input` / LINT `dt_ns` types the
    ST method actually takes (decoded bit-by-bit like System.BitAccess.GetBit).

Run: python tools/laser_banner_scanner_sim.py          # the Python model
     python tools/laser_banner_scanner_sim.py --st     # the ST class itself, run by tools/st_sim.py
"""

import math


class LaserBannerScanner:
    """
    1:1 port target for CLASS LaserBannerScanner.Update in
    libs/axdev-logistics/src/laser_banner_scanner.st.

    A banner (light curtain) is a fixed-position line of `beam_num` parallel
    beams spaced `beam_dist` apart across Y. A parcel moving along X trips
    beams whose Y falls within its cross-section while it overlaps the
    curtain's X position.

    Shape/position are NOT the whole-pass bounding box of the beam data -
    for a parcel rotated relative to the travel direction, that bounding
    box is provably larger than the parcel's true footprint (its diagonal
    sweeps a wider Y range and a longer X range than its own edges). Instead:

      - shape_width  = the largest SINGLE-SCAN cross-section seen at any
        one instant during the pass (a running max, recomputed fresh each
        cycle from that cycle's own blocked-beam range). This equals the
        true width when the parcel is axis-aligned, and is a tighter,
        more representative estimate than the whole-pass envelope when
        it's rotated (though not exact - see AGENTS.md-style caveat below).
      - shape_length = total belt travel between the leading and trailing
        edge (unchanged) - this is the parcel's true footprint length
        projected onto the travel axis; for a rotated box this is the
        established meaning of "length" on light-curtain dimensioners
        (they don't recover the parcel's own un-rotated edge length either).
      - center_x/center_y are exact regardless of rotation, by symmetry: a
        rectangle's corners are symmetric about its own center under a
        180-degree rotation, so both the entry/exit odometer midpoint and
        the beam-index union midpoint land exactly on the true center.

    Caveat: shape_width is an approximation for a rotated box (it slightly
    overestimates true width, growing with the rotation angle) - an exact
    reconstruction of true width/length/angle is possible in principle from
    the ramp-up/plateau/ramp-down shape of the per-scan width trace, but
    that is materially more complex and assumes the object is a rectangle;
    out of scope here per current requirements.

    belt_pos is held at 0 whenever the scanner is idle (not mid-detection),
    so it only ever accumulates "distance traveled since the current
    detection started" instead of running for the machine's entire uptime,
    bounding it to roughly one parcel's length regardless of uptime.
    """

    MAX_BEAM_NUM = 64

    def __init__(self, beam_num=32, beam_dist=0.03, direction=True, mask_word=0, max_width=0.8, max_length=1.4):
        self.beam_num = max(1, min(beam_num, self.MAX_BEAM_NUM))
        self.max_width, self.max_length = max_width, max_length
        self.shape_error = False      # the last pass was wider / longer than the limits
        self.sensor_error = False     # a pass longer than twice max_length: a beam stuck or blocked
        self.beam_dist = beam_dist
        self.direction = direction
        self.mask_word = mask_word  # bit i set = beam i permanently ignored (mirrors _BEAM_BUFFER_MASK)

        # internal state (VAR PRIVATE / _SCANNER_ACTIVE in ST)
        self.scanner_active = False
        self.belt_pos = 0.0
        self.entry_pos = 0.0
        self.min_beam_idx = 0     # union of blocked beam indices across the WHOLE pass
        self.max_beam_idx = 0
        self.peak_width = 0.0     # running max of any single cycle's own blocked-beam width

        # outputs (VAR PUBLIC in ST)
        self.shape_ready = False
        self.shape_width = 0.0
        self.shape_length = 0.0
        self.center_x = 0.0
        self.center_y = 0.0

    def update(self, beams_word, dt_ns, belt_vel):
        """
        beams_word: int bitmask, bit i set = beam i currently blocked
                    (mirrors decoding the DWORD `input` via
                    System.BitAccess.GetBit(input, i) in ST).
        dt_ns: integer nanoseconds elapsed since the previous update call
               (mirrors the LINT `dt_ns` in-out parameter in ST).
        belt_vel: current belt linear velocity (m/s).
        Returns shape_ready (True only on the cycle a parcel finishes crossing).
        """
        dt_s = dt_ns * 1.0e-9

        if not self.scanner_active:
            self.belt_pos = 0.0  # hold at zero while idle to bound the accumulator
        self.belt_pos += belt_vel * dt_s

        # This cycle's own blocked-beam range, recomputed fresh every call -
        # deliberately NOT carried over from the previous cycle, since a
        # rotated parcel's cross-section changes cycle to cycle.
        local_min = None
        local_max = None
        for i in range(self.beam_num):
            blocked = (beams_word >> i) & 1
            masked = (self.mask_word >> i) & 1
            if blocked and not masked:
                if local_min is None:
                    local_min = i
                    local_max = i
                else:
                    local_min = min(local_min, i)
                    local_max = max(local_max, i)
        any_blocked = local_min is not None
        this_width = (local_max - local_min + 1) * self.beam_dist if any_blocked else 0.0

        if any_blocked:
            if not self.scanner_active:
                # Leading edge: parcel starts crossing the banner. Seed the
                # whole-pass union and the peak-width tracker from this cycle.
                self.scanner_active = True
                self.shape_error = self.sensor_error = False
                self.entry_pos = self.belt_pos
                self.min_beam_idx = local_min
                self.max_beam_idx = local_max
                self.peak_width = this_width
            else:
                # Mid-pass: extend the whole-pass union and peak width.
                self.min_beam_idx = min(self.min_beam_idx, local_min)
                self.max_beam_idx = max(self.max_beam_idx, local_max)
                self.peak_width = max(self.peak_width, this_width)
            self.shape_ready = False
            self.shape_length = abs(self.belt_pos - self.entry_pos)
            self.shape_width = self.peak_width
            if self.shape_length > 2.0 * self.max_length:
                self.sensor_error = True

        else:
            if self.scanner_active:
                # Trailing edge: parcel has fully cleared. Finalize shape/center.
                self.scanner_active = False

                self.shape_length = abs(self.belt_pos - self.entry_pos)
                self.shape_width = self.peak_width
                self.center_x = (self.belt_pos - self.entry_pos) / 2.0

                if self.direction:
                    self.center_y = (self.min_beam_idx + self.max_beam_idx) / 2.0 * self.beam_dist
                else:
                    self.center_y = (self.beam_num - 1) * self.beam_dist \
                        - (self.min_beam_idx + self.max_beam_idx) / 2.0 * self.beam_dist

                if self.shape_width > self.max_width or self.shape_length > self.max_length:
                    self.shape_error = True
                    self.shape_ready = False
                else:
                    self.shape_ready = True
            else:
                self.shape_ready = False

        return self.shape_ready


def _rotated_corners(length, width, angle_rad, cx, cy):
    """World-frame corners of a length x width rectangle centered at (cx, cy), rotated by angle_rad."""
    c, s = math.cos(angle_rad), math.sin(angle_rad)
    local = [(length / 2.0, width / 2.0), (length / 2.0, -width / 2.0),
             (-length / 2.0, -width / 2.0), (-length / 2.0, width / 2.0)]
    return [(cx + lx * c - ly * s, cy + lx * s + ly * c) for lx, ly in local]


def _vertical_extent_at_x(corners, x):
    """
    Exact (y_min, y_max) where the polygon `corners` (ordered) intersects the
    vertical line at world-X = x, or None if the line misses the polygon.
    Used only for independent ground truth - never called by the scanner.
    """
    ys = []
    n = len(corners)
    for i in range(n):
        x1, y1 = corners[i]
        x2, y2 = corners[(i + 1) % n]
        if x1 == x2:
            if x1 == x:
                ys.append(y1)
                ys.append(y2)
            continue
        lo, hi = (x1, x2) if x1 <= x2 else (x2, x1)
        if lo <= x <= hi:
            t = (x - x1) / (x2 - x1)
            ys.append(y1 + t * (y2 - y1))
    if not ys:
        return None
    return min(ys), max(ys)


class Parcel:
    """
    Ground-truth physical parcel state: a rigid length x width rectangle,
    optionally rotated by `angle_deg` relative to the travel (X) direction,
    tracked independently of the scanner under test. Its center is advanced
    by explicit numerical integration of the (possibly time-varying) belt
    velocity - the same way a real parcel's position on a real belt evolves.
    """

    def __init__(self, length, width, y_center, x_center0, angle_deg=0.0):
        self.length = length
        self.width = width
        self.y_center = y_center
        self.x_center = x_center0
        self.angle_rad = math.radians(angle_deg)

    def step(self, dt_s, belt_vel):
        self.x_center += belt_vel * dt_s

    def corners(self):
        return _rotated_corners(self.length, self.width, self.angle_rad, self.x_center, self.y_center)

    def true_extent_at_banner(self):
        """Exact (y_min, y_max) at the fixed banner x=0, or None if not covering it."""
        return _vertical_extent_at_x(self.corners(), 0.0)

    def covers_banner(self):
        return self.true_extent_at_banner() is not None

    def beam_blocked(self, beam_y):
        extent = self.true_extent_at_banner()
        return extent is not None and extent[0] <= beam_y <= extent[1]

    def min_corner_x(self):
        return min(c[0] for c in self.corners())


def constant_velocity(v):
    return lambda t: v


def ramp_velocity(v0, v1, t_start, duration):
    """Linearly ramps belt speed from v0 to v1 over [t_start, t_start+duration]."""
    def f(t):
        if t <= t_start:
            return v0
        if t >= t_start + duration:
            return v1
        frac = (t - t_start) / duration
        return v0 + (v1 - v0) * frac
    return f


def oscillating_velocity(v0, amplitude, freq_hz):
    """Sinusoidal belt speed ripple around v0 (e.g. drive cogging/PID hunting)."""
    def f(t):
        return v0 + amplitude * math.sin(2.0 * math.pi * freq_hz * t)
    return f


def simulate_crossing(scanner, parcel, velocity_fn, dt_ns, trail_margin=0.05):
    """
    Drives `scanner` and independent ground-truth trackers through
    `parcel`'s true crossing of the fixed banner at x=0, sampling
    `velocity_fn(t_seconds) -> m/s` every dt_ns-nanosecond tick.

    Returns (results, ground_truth, max_belt_pos):
      results: list of (shape_length, shape_width, center_x, center_y)
               captured on cycles where scanner.update() pulses shape_ready.
      ground_truth: dict of true_length / true_center_offset / true_width
               (peak cross-section, from exact corner geometry) / true_center_y,
               or None if the parcel never crossed the banner during the run.
      max_belt_pos: peak |scanner.belt_pos| observed (overflow-guard check).
    """
    beam_y = [i * scanner.beam_dist for i in range(scanner.beam_num)]
    dt_s = dt_ns * 1.0e-9

    t = 0.0
    results = []
    max_belt_pos = 0.0

    true_odometer = 0.0
    true_was_covered = False
    true_entry_odo = None
    true_exit_odo = None
    true_peak_width = 0.0

    while parcel.min_corner_x() < trail_margin:
        v_now = velocity_fn(t)

        beams_word = 0
        for i, y in enumerate(beam_y):
            if parcel.beam_blocked(y):
                beams_word |= (1 << i)

        extent = parcel.true_extent_at_banner()
        covered_now = extent is not None
        if covered_now:
            true_peak_width = max(true_peak_width, extent[1] - extent[0])
        if covered_now and not true_was_covered:
            true_entry_odo = true_odometer
        elif (not covered_now) and true_was_covered:
            true_exit_odo = true_odometer
        true_was_covered = covered_now

        if scanner.update(beams_word, dt_ns, v_now):
            results.append((scanner.shape_length, scanner.shape_width, scanner.center_x, scanner.center_y))
        max_belt_pos = max(max_belt_pos, abs(scanner.belt_pos))

        parcel.step(dt_s, v_now)
        true_odometer += v_now * dt_s
        t += dt_s

    ground_truth = None
    if true_entry_odo is not None and true_exit_odo is not None:
        true_length = true_exit_odo - true_entry_odo
        ground_truth = {
            "true_length": true_length,
            "true_center_offset": true_length / 2.0,
            "true_width": true_peak_width,
            "true_center_y": parcel.y_center,
        }

    return results, ground_truth, max_belt_pos


def _check(label, actual, expected, tol):
    ok = abs(actual - expected) <= tol
    status = "PASS" if ok else "FAIL"
    print(f"  [{status}] {label}: actual={actual:.5f} expected={expected:.5f} tol={tol:.5f}")
    return ok


def run_case(label, *, length, width, y_center, velocity_fn, v_peak, dt_ns,
             beam_num=32, beam_dist=0.03, direction=True, lead_gap=0.2,
             angle_deg=0.0, mask_word=0, max_belt_pos_bound=None, make_scanner=None):
    print(f"Case: {label}")
    make_scanner = make_scanner or LaserBannerScanner
    scanner = make_scanner(beam_num=beam_num, beam_dist=beam_dist, direction=direction, mask_word=mask_word)

    # Start the parcel's leading-most corner lead_gap meters before the banner.
    probe = Parcel(length, width, y_center, x_center0=0.0, angle_deg=angle_deg)
    leading_reach = max(c[0] for c in probe.corners())
    parcel = Parcel(length, width, y_center, x_center0=-lead_gap - leading_reach, angle_deg=angle_deg)

    results, truth, max_belt_pos = simulate_crossing(scanner, parcel, velocity_fn, dt_ns)

    if truth is None:
        print("  [FAIL] parcel never crossed the banner (check lead_gap / velocity_fn)\n")
        return False
    if len(results) != 1:
        print(f"  [FAIL] expected exactly 1 shape_ready pulse, got {len(results)}\n")
        return False

    shape_length, shape_width, center_x, center_y = results[0]

    dt_s = dt_ns * 1.0e-9
    step = abs(v_peak) * dt_s  # worst-case one-cycle time-discretization slop

    # For a rotated parcel, the true blocked-beam sliver at each corner starts
    # at zero width and only registers once it's wide enough to actually reach
    # a discrete beam (spaced beam_dist apart) - this delays the apparent
    # entry and advances the apparent exit by a bounded amount independent of
    # dt (verified: this does not shrink as dt -> 0). It's a real sensor
    # resolution limit, not a bug, so length/center_x need slack for it on
    # top of the time-step slop; axis-aligned parcels incur ~0 of this since
    # their leading/trailing edges are full-width, not a point.
    beam_slack = beam_dist if angle_deg != 0.0 else 0.0

    expected_center_y = truth["true_center_y"] if direction \
        else (beam_num - 1) * beam_dist - truth["true_center_y"]

    print(f"  ground truth: length={truth['true_length']:.5f} peak_width={truth['true_width']:.5f} "
          f"center_offset={truth['true_center_offset']:.5f} center_y={truth['true_center_y']:.5f} "
          f"(angle={angle_deg:.0f} deg)")

    all_ok = True
    all_ok &= _check("shape_length", shape_length, truth["true_length"], tol=2 * step + beam_slack + 1e-9)
    all_ok &= _check("shape_width (peak)", shape_width, truth["true_width"], tol=beam_dist + 1e-9)
    all_ok &= _check("center_x", center_x, truth["true_center_offset"], tol=step + beam_slack / 2.0 + 1e-9)
    all_ok &= _check("center_y", center_y, expected_center_y, tol=beam_dist + 1e-9)

    print(f"  belt_pos peak during run: {max_belt_pos:.5f} m (lead_gap was {lead_gap:.1f} m)")
    if max_belt_pos_bound is not None:
        bounded = max_belt_pos <= max_belt_pos_bound
        print(f"  [{'PASS' if bounded else 'FAIL'}] belt_pos stayed <= {max_belt_pos_bound:.3f} m "
              f"(accumulator did not grow with lead_gap)")
        all_ok &= bounded

    print(f"  => {'PASS' if all_ok else 'FAIL'}\n")
    return all_ok


def main(make_scanner=None):
    all_ok = True
    def case(label, **kw):                    # every case on the scanner under test
        return run_case(label, make_scanner=make_scanner, **kw)

    all_ok &= case(
        "basic box, axis-aligned, direction=True",
        length=0.40, width=0.24, y_center=0.45,
        velocity_fn=constant_velocity(1.0), v_peak=1.0, dt_ns=1_000_000,
    )

    all_ok &= case(
        "basic box, axis-aligned, direction=False (mirrored Y)",
        length=0.40, width=0.24, y_center=0.45,
        velocity_fn=constant_velocity(1.0), v_peak=1.0, dt_ns=1_000_000, direction=False,
    )

    all_ok &= case(
        "coarser cycle time (10 ms, matches T#10ms task)",
        length=0.50, width=0.18, y_center=0.60,
        velocity_fn=constant_velocity(1.5), v_peak=1.5, dt_ns=10_000_000,
    )

    all_ok &= case(
        "slow belt, fine dt",
        length=0.30, width=0.30, y_center=0.15,
        velocity_fn=constant_velocity(0.2), v_peak=0.2, dt_ns=2_000_000,
    )

    all_ok &= case(
        "off-center narrow parcel near array edge",
        length=0.25, width=0.06, y_center=0.87,
        velocity_fn=constant_velocity(0.8), v_peak=0.8, dt_ns=1_000_000,
    )

    all_ok &= case(
        "masked background beam excluded from shape",
        length=0.40, width=0.24, y_center=0.45,
        velocity_fn=constant_velocity(1.0), v_peak=1.0, dt_ns=1_000_000,
        mask_word=1,  # beam 0 permanently blocked by fixture structure
    )

    all_ok &= case(
        "long idle gap before parcel arrives (overflow guard)",
        length=0.40, width=0.24, y_center=0.45,
        velocity_fn=constant_velocity(1.0), v_peak=1.0, dt_ns=1_000_000,
        lead_gap=500.0, max_belt_pos_bound=0.5,
    )

    all_ok &= case(
        "belt accelerating while parcel crosses the banner",
        length=0.40, width=0.24, y_center=0.45,
        velocity_fn=ramp_velocity(v0=0.8, v1=1.6, t_start=0.0, duration=2.0),
        v_peak=1.6, dt_ns=1_000_000, lead_gap=0.30,
    )

    all_ok &= case(
        "belt speed ripple during crossing",
        length=0.40, width=0.24, y_center=0.45,
        velocity_fn=oscillating_velocity(v0=1.0, amplitude=0.15, freq_hz=5.0),
        v_peak=1.15, dt_ns=1_000_000,
    )

    # --- Rotated parcels: the case this whole fix is for. ---

    all_ok &= case(
        "box rotated 15 deg to travel direction",
        length=0.40, width=0.24, y_center=0.45, angle_deg=15.0,
        velocity_fn=constant_velocity(1.0), v_peak=1.0, dt_ns=1_000_000,
    )

    all_ok &= case(
        "box rotated 30 deg to travel direction",
        length=0.40, width=0.24, y_center=0.45, angle_deg=30.0,
        velocity_fn=constant_velocity(1.0), v_peak=1.0, dt_ns=1_000_000,
    )

    all_ok &= case(
        "box rotated 45 deg (worst case skew) to travel direction",
        length=0.40, width=0.24, y_center=0.45, angle_deg=45.0,
        velocity_fn=constant_velocity(1.0), v_peak=1.0, dt_ns=1_000_000,
    )

    all_ok &= case(
        "box rotated 30 deg, direction=False (mirrored Y)",
        length=0.40, width=0.24, y_center=0.45, angle_deg=30.0,
        velocity_fn=constant_velocity(1.0), v_peak=1.0, dt_ns=1_000_000, direction=False,
    )

    all_ok &= case(
        "box rotated 20 deg, off-center Y, slow belt",
        length=0.50, width=0.20, y_center=0.75, angle_deg=20.0,
        velocity_fn=constant_velocity(0.3), v_peak=0.3, dt_ns=2_000_000,
    )

    print("=" * 40)
    print("ALL CASES PASSED" if all_ok else "SOME CASES FAILED")
    return 0 if all_ok else 1


if __name__ == "__main__":
    import sys
    if "--st" in sys.argv:
        from test_laser_banner_scanner import StScanner      # the ST class, run by st_sim.py
        raise SystemExit(main(StScanner))
    raise SystemExit(main())
