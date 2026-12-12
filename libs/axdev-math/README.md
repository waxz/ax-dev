# axdev-math

`AxDev.Math`: Numeric utilities on top of System.Math, belt kinematics and running statistics.

## API

| Item | What | Cost |
|---|---|---|
| `Lerp`, `InverseLerp`, `Smoothstep`, `ApproxEqual`, `SafeDiv`, `WrapAngleDeg` | Scalar helpers (LREAL) | O(1) |
| `SpeedFromRpm(rpm, scale)`, `SpeedFromHz(hz, scale)`, `TravelFromCounts(previous, current, scale)`, `PositionFromCounts(counts, zero, scale)` | A drive's feedback to plant units, raw x scale, the scale the program's constant (`drive_feedback.st`; the table below) | O(1) |
| `EncoderDelta(previous, current)` | Counts between two readings of a 32-bit counter, across its wrap, signed | O(1) |
| `LinearScalePerRpm_mps`, `RotaryScalePerRpm_radps`, `LinearScalePerHz_mps`, `RotaryScalePerHz_radps`, `LinearScalePerCount_um`, `RotaryScalePerCount_rad` | The scales' first estimates from the drive train; 0 and `valid` FALSE on a value not positive | O(1) |
| `Travel(speed_mps, dt_ns)` | Distance in an interval: the integration step | O(1) |
| `RequiredGap`, `InterpolateCrossing`, `EvalSmoothstepProfile` | The merge / sync motion profile (from `belt/controller.py`) | O(1) |
| `RunningStats` | `Add(x)`: `Count`, `Mean`, `Min`, `Max`, `Variance()`, `StdDev()` (Welford, no samples kept) | O(1) |

## A drive's feedback

| the drive reports | function (plant value = raw x scale) | plant value | the scale's first estimate (program's constant) |
|---|---|---|---|
| motor speed, rpm (velocity mode) | `SpeedFromRpm(rpm, scale)` | m/s, rad/s | `LinearScalePerRpm_mps(gearRatio, transmissionRatio, wheelRadius_m)`, `RotaryScalePerRpm_radps(gearRatio, transmissionRatio)` |
| output frequency, Hz | `SpeedFromHz(hz, scale)` | m/s, rad/s | `LinearScalePerHz_mps(motorRatedRpm, motorRatedHz, gearRatio, transmissionRatio, wheelRadius_m)`, `RotaryScalePerHz_radps(...)` |
| a counter, endless axis (a belt; position mode) | `TravelFromCounts(previous, current, scale)` | um moved, rad turned | `LinearScalePerCount_um(countsPerRev, gearRatio, transmissionRatio, wheelRadius_m)`, `RotaryScalePerCount_rad(countsPerRev, gearRatio, transmissionRatio)`; a measuring wheel: 1E6 / its counts per metre |
| a position, bounded axis (an arm, a lift, a turntable; position mode) | `PositionFromCounts(counts, zero, scale)` | um, rad from the zero | as the counter |

Every estimate comes from one formula, the angle the driven wheel turns
per motor turn, `2 pi / (gearRatio x transmissionRatio)`: per count divide
by `countsPerRev`, per rpm by 60, per Hz multiply that by
`motorRatedRpm / motorRatedHz`; linear multiplies by `wheelRadius_m` (x 1E6
for um). Ratios not present are 1 (`transmissionRatio` defaults to 1; a
measuring wheel or a drum encoder: `gearRatio` 1). An estimate returns 0 and
`valid` FALSE when a value is not positive.

```
VAR CONSTANT
    BELT_2_UM_PER_COUNT : LREAL := LREAL#100.0;   // measured 2026-11-..; estimate: LinearScalePerCount_um(...)
END_VAR
VAR
    belt2LastCount : UDINT;
END_VAR

belt2.TravelStep_um := TravelFromCounts(previous := belt2LastCount, current := Tags.belt_2_encoderCount,
                                        scale := BELT_2_UM_PER_COUNT);
belt2.TravelStepValid := plantAlive;               // the feedback is current
belt2LastCount := Tags.belt_2_encoderCount;
```

To check a program's conversion: each drive has one scale constant with
its unit in the name and where it came from in a comment (the estimate's
inputs, or the measurement); each value goes through one function; the
carrier (or arm, lift) gets plant units only. To add a mode: one more
`<Value>From<Raw>` (raw x scale) and its `<Linear|Rotary>ScalePer<Raw>_<unit>`
estimate in `drive_feedback.st`, a test in `math_test.st`
(`DriveFeedbackTest`) and a check against the simulator's drive in
`tools/test_drive_feedback.py`.

## Use

In a project of the workspace, add it to `apax.yml` (`dependencies:`), then
`apax install` (or `apax deps_offline` at the root):

```yaml
dependencies:
  axdev-math: ^0.1.0
```

```st
USING AxDev.Math;
```

## Test

```powershell
python tools/st_sim_tests.py libs/axdev-math     # in Python, no licence
cd libs/axdev-math; apax test                    # on the compiler (licence)
```

Conventions (all axdev libraries): no PROGRAM, CONFIGURATION, I/O or
globals; time comes in as `now_ns` (LINT, ns); sizes are a class's `CAPACITY`
constant; per-scan methods are bounded (costs below). See
[docs/architecture-plan.md](../../docs/architecture-plan.md).
