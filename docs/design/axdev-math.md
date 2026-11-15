# axdev-math: design

Package `axdev-math` 0.1.0, namespace `AxDev.Math`. Source files:
[scalar.st](../../libs/axdev-math/src/scalar.st),
[kinematics.st](../../libs/axdev-math/src/kinematics.st),
[statistics.st](../../libs/axdev-math/src/statistics.st).

## 1. Purpose and scope

Numeric helpers on top of `System.Math`: interpolation and tolerant
comparison, belt kinematics (encoder counts and drive speed to belt speed
and distance), the merge / sync motion profile ported from
`belt/controller.py`, and running statistics.

Not in scope: control loops, state, time sources, I/O. Everything is a pure
function of its inputs, except `RunningStats`, which keeps four numbers.
The geometry (`Vec2`, rectangles, polylines) and histogram percentiles
planned in [architecture-plan.md](../architecture-plan.md) 4.2 do not
exist.

## 2. Place in the system

- **Layer:** Foundation.
- **Depends on:** `@ax/system-math` (`Clamp`, `FMod`, `IsValid`), the only
  dependency in [apax.yml](../../libs/axdev-math/apax.yml).
- **Used by:** `axdev-profile` (`RunningStats` inside `SectionProfiler` and
  `ScanMonitor`), `axdev-logistics` (`EncoderDelta`, `SpeedPerHz`,
  `RequiredGap` and friends in `belt_drive.st`, `belt_tracker.st`,
  `conveyor_sync_controller.st`) and `apps/warehouse-line`.

## 3. Structure

| Item | File | Responsibility |
|---|---|---|
| `Lerp(a, b, t)` | scalar.st | `a + (b - a) * t`, not clamped |
| `InverseLerp(a, b, x)` | scalar.st | `(x - a) / (b - a)`, 0 when `|b - a| < 1e-12` |
| `Smoothstep(t)` | scalar.st | `3s² - 2s³` of `s = Clamp(t, 0, 1)` |
| `ApproxEqual(a, b, tolerance)` | scalar.st | `|a - b| <= tolerance` |
| `SafeDiv(a, b, fallback)` | scalar.st | `a / b`, or `fallback` when `|b| < 1e-12` |
| `WrapAngleDeg(angle_deg)` | scalar.st | Angle into (-180, 180] via `FMod` |
| `Pi()` | kinematics.st | π as LREAL |
| `SpeedFromRpm(rpm, scale)`, `SpeedFromHz(hz, scale)` | drive_feedback.st | A drive's speed feedback x the program's scale: m/s or rad/s |
| `EncoderDelta(previous, current)` | drive_feedback.st | Signed counts between two readings of a 32-bit counter, across its wrap |
| `TravelFromCounts(previous, current, scale)` | drive_feedback.st | An endless axis' counts moved x scale: um or rad |
| `PositionFromCounts(counts, zero, scale)` | drive_feedback.st | A bounded axis' counts from its zero x scale: um or rad |
| `RotaryScalePerCount_rad`, `LinearScalePerCount_um`, `RotaryScalePerRpm_radps`, `LinearScalePerRpm_mps`, `RotaryScalePerHz_radps`, `LinearScalePerHz_mps` (`valid =>`) | drive_feedback.st | The scales' first estimates from the drive train, all from `2 pi / (gearRatio x transmissionRatio)` per motor turn ([README](../../libs/axdev-math/README.md#a-drives-feedback)) |
| `Travel(speed_mps, dt_ns)` | kinematics.st | m moved in `dt_ns` |
| `RequiredGap(v0_mps, vf_mps, aMax_mps2, valid =>)` | kinematics.st | `0.75 (vf - v0)² / aMax` (m); `valid` FALSE for `aMax_mps2 <= 0` |
| `InterpolateCrossing(t0_s, t1_s, gap0_m, gap1_m, threshold_m)` | kinematics.st | Time (s) where a gap crosses a threshold, clamped to [t0_s, t1_s] |
| `EvalSmoothstepProfile(v0_mps, vf_mps, aMax_mps2, t_s, a_mps2 =>, x_m =>, valid =>)` | kinematics.st | Smoothstep velocity ramp: v, a, x at time t_s; `valid` FALSE for `aMax_mps2 <= 0` |
| `RunningStats` | statistics.st | `Add(x)`, `Variance()`, `StdDev()`, `Reset()`; public `Count`, `Rejected`, `Mean`, `Min`, `Max` (Welford) |

## 4. Contracts

- **Types and units.** All arithmetic in LREAL. Distances in m, speeds in
  m/s, time in the kinematics functions as `dt_ns : LINT` (ns, the unit of
  `AxDev.Schedule`). `RequiredGap`, `InterpolateCrossing` and
  `EvalSmoothstepProfile` take seconds, m/s and m/s², and every parameter
  says so (`t_s`, `v0_mps`, `aMax_mps2`, `gap0_m`, `x_m`).
- **Time.** No function reads a clock; the caller passes `dt_ns` or `t_s`.
- **Cost.** Every function and `RunningStats.Add` is O(1), no loops.
- **Encoder wrap.** `EncoderDelta` is correct while the belt moves fewer
  than 2^31 counts between two readings. It relies on `TO_DINT` of a UDINT
  keeping the bit pattern.
- **RunningStats.** `Variance()` is the sample variance (n - 1), 0 below
  two values. `Min` / `Max` are 0 until the first `Add`. No samples are
  stored.
- **Callers:** call `RunningStats.Add` at most once per value; no call order
  for the functions.

## 5. Behaviour

No per-scan state except `RunningStats`. `Add` ignores a non-finite value
(NaN, infinity) and counts it in `Rejected`; otherwise it increments
`Count`, sets `Min` / `Max` from the first value, then updates `Mean` and
the private `_m2` by Welford's recurrence. `Reset` zeroes `Count`, `Mean`,
`Min`, `Max` and `_m2` (`Rejected` is kept).

`EvalSmoothstepProfile` with `vf > v0` and `aMax > 0` ramps over
`rampTime = 1.5 (vf - v0) / aMax`; peak acceleration `aMax` at the middle.
Before `t = 0` it returns `v0`, after the ramp `vf`. A decrease
(`vf <= v0`) is not ramped: it returns `vf` at once (tested in
`smoothstep_profile`).

## 6. Failure modes and safety

What each function does with bad input. None returns a `Status`; the
guarded ones return a fixed value instead, and `RequiredGap`,
`EvalSmoothstepProfile` and the scale estimates also set `valid := FALSE`.

| Function | Bad input | Result |
|---|---|---|
| `SafeDiv` | `|b| < 1e-12` | `fallback` |
| `InverseLerp` | `a = b` (within 1e-12) | 0 |
| a `*ScalePer*` estimate | any input `<= 0` | 0, `valid = FALSE` (a scale of 0 freezes the travel: the program checks `valid` once, at start-up) |
| `RequiredGap` | `aMax <= 0` | 0, `valid = FALSE` (the 0 does not mean "no gap required") |
| `EvalSmoothstepProfile` | `aMax <= 0` | `vf` at once, no ramp, `valid = FALSE` |
| `InterpolateCrossing` | `gap0 = gap1` (within 1e-9) | `t0`; `t1 < t0` is not checked |
| `Travel` | `dt_ns < 0` | A negative distance |
| any function | NaN / infinity | Propagates; no `IsValid` check in the functions |
| `RunningStats.Add` | NaN / infinity | Ignored, counted in `Rejected` (tested in `NonFiniteTest`) |
| `RunningStats.Add` | more than 2^32 values | `Count` wraps to 0; the next value resets `Min`/`Max` and `Mean` |

**Safe state.** There is none to speak of: pure functions. The guards make
division by zero impossible (S4: no exception can stop the PLC) and every
call is O(1) (S6).

**Where the guard's value is not the safe one.** A fallback of 0 is safe
for a speed shown on a screen, not always for a decision:
- `RequiredGap` returns 0 for a misconfigured `aMax <= 0`, so a caller
  that compares the gap against it would see "enough gap" and start a merge.
- a scale estimate returns 0 for a bad drive-train value, which converts
  every reading to a stopped axis.

Both now say so in their `valid` output (S7); a caller that ignores
`valid` still gets the unsafe 0. `ConveyorSyncController` does not read
`valid` (it calls `RequiredGap` and `EvalSmoothstepProfile` without it), so
settings must still be validated in the caller's own `Configure` (E5).

**Deliberately not done.** No `Status` returns (the functions stay usable in
expressions); no clamping of `Lerp`; no ramp for deceleration in the
smoothstep profile.

## 7. Configuration and limits

No settings and no `CAPACITY`. Thresholds hard-coded in the code: 1e-12
(`InverseLerp`, `SafeDiv`), 1e-9 (`InterpolateCrossing`). `RunningStats.Count`
is UDINT (2^32 values).

## 8. Verification

[math_test.st](../../libs/axdev-math/test/math_test.st), nine tests:
- `ScalarTest.interpolation`, `ScalarTest.guards`: Lerp, InverseLerp
  (including `a = b`), Smoothstep clamping, SafeDiv by 0, ApproxEqual,
  WrapAngleDeg at 270 and -180;
- `KinematicsTest.travel_step`: `Travel`;
- `KinematicsTest.encoder_wraps`: across the 2^32 wrap, both directions;
- `KinematicsTest.sync_profile`, `smoothstep_profile`, `linear_scale_per_hz`
  (including `gearRatio = 0`);
- `KinematicsTest.invalid_inputs_are_flagged`: `valid = FALSE` from
  `RequiredGap` and `EvalSmoothstepProfile` with `aMax <= 0`;
- `DriveFeedbackTest`: rpm, Hz (linear and rotary), a belt's counts across
  the wrap and backwards, an arm's angle, a scale refused;
- `StatisticsTest.mean_variance_min_max`, including `Reset`.

[tools/test_st_sim.py](../../tools/test_st_sim.py) `NonFiniteTest` feeds NaN
and infinity to `RunningStats` (refused and counted).

Not covered: negative `dt_ns` in `Travel`, NaN input to the functions,
`RunningStats` count wrap, `InterpolateCrossing` with `gap0 = gap1`.

## 9. Open issues

- **Unsafe-direction fallbacks** (`RequiredGap`, the scale estimates): fixed
  in the functions (`valid` output); `ConveyorSyncController` does not yet
  check it.
- **Unit suffixes (fixed):** every parameter of `RequiredGap`,
  `InterpolateCrossing` and `EvalSmoothstepProfile` carries its unit
  (evaluation #20).
- **Unused import:** `USING System.Math` in kinematics.st (evaluation #22).
  statistics.st now uses it (`IsValid`); the `axdev-types` dependency is
  gone.
- **`RunningStats` fields are public and writable** (`Count`, `Mean`, `Min`,
  `Max`): a caller can corrupt the state (B3, evaluation #23 in spirit).
- **Documentation (evaluation #19, fixed):** the functions carry `///`
  comments.
- **Planned but absent:** geometry and percentiles (architecture plan 4.2).
