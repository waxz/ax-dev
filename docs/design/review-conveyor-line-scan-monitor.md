# Design report: `ConveyorLine` and `ScanMonitor` (for review)

Status: **reviewed 2026-11-11.**

**Review decisions:**
- **`ConveyorLine`:** a line comes in many variants: belts and rollers in
  different positions, connected, with diverters branching like a tree or a
  network, and sensors of different kinds (IR, banner, camera, QR scanner,
  weight). Design the abstract classes **Conveyor** (belt, roller, elevator,
  diverter) and **Equipment** (weight, QR scanner, laser banner) first. The
  design is [conveyor-network.md](conveyor-network.md), a draft for review;
  `ConveyorLine` stays unchanged until then.
- **Routing (second comment):** the topology and the routing logic are
  programmed by hand, following the layout, not generated. Devices of the
  same type may route differently, so each one gets its own router or
  handler object (conveyor-network.md sections 3.3 and 3.4).
- **Loads (third comment):** a load tracking and management class
  (`LoadManager`). Each load has a centre position and velocity integrated
  from its conveyor's travel and corrected by IR eyes, plus the properties
  its sensors measure (shape, weight, QR id, ...). At a branch the router
  decides on those properties (conveyor-network.md section 3.5).
- **Fourth comment:** further rounds of review are recorded in
  conveyor-network.md's review history, not here.
- **`ScanMonitor`:** keep it as it is today (not important).

The analysis below is kept as it was written for the review.

Sources:
[conveyor_line.st](../../libs/axdev-logistics/src/supervision/conveyor_line.st),
[scan_monitor.st](../../libs/axdev-profile/src/scan_monitor.st). Rules cited
are from [ax-design-guide.md](../ax-design-guide.md); safety principles S1-S8
from [README.md](README.md).

## 1. `ConveyorLine`

### Current design

One line of belts with its photo-eyes, driven in three phases per scan:

| Phase | Method | Does |
|---|---|---|
| 1 | `Sense(eyes, eyeCount, driveFault, now_ns)` | Counts parcels per eye, times blocked eyes, latches a jam (`Jammed`, `JamEye`), takes `Faulted` from the drives |
| 2 | `Command(start, stop, reset, feedsRunning)` | STOP as a level, START / RESET on their rising edge |
| 3 | `Merge(feedsMoving, atMerge, mergeBusy)` | Feeders only: hold at the merge (`Holding`, `Yields`) |

Its state is four public BOOLs, `Running`, `Jammed`, `Faulted` and `Holding`,
plus `Moving() = Running AND NOT Jammed AND NOT Faulted AND NOT Holding`.
These rules hold (each is tested):

- STOP held stops the line and refuses START (S2);
- a jam or a new drive fault clears `Running`, so after it is cleared only a new START runs the line (S3);
- a jam clears only once its eye is clear;
- RESET clears a jam, never restarts.

The class is about 250 lines and has no hidden state beyond the edge memories
and the eye timers. `tools/logistics_models.py` mirrors it, and the lockstep
tests compare the two scan by scan.

### Raised

Evaluation #9 / rule **D1**: equipment state should be one explicit state
(`EquipmentState`: Stopped, Starting, Running, Stopping, Held, Faulted,
Maintenance) rather than BOOL flags, so impossible combinations cannot be
expressed and the state can be shown and logged as one value.

### Options

| | Option | For | Against |
|---|---|---|---|
| A | **Keep the flags** (today) | Simple; each flag has one writer and one meaning; the lockstep model matches it 1:1; all rules tested | A reader combines four BOOLs to know the state; D1 not met |
| B | Flags kept, plus a derived `State()` view (Faulted > Stopped > Held > Running) | One value for HMI / logging; logic untouched | A second way to read the same thing; the view must be kept in step with the flags |
| C | Rebuild on `EquipmentState` (an explicit state machine, transitions in one `CASE`) | D1 met; illegal combinations impossible | Rewrites the logic the lockstep tests pin down. `Faulted` (a level from the drives) and `Jammed` (a latch) would share one state, so the jam latch needs its own field anyway. It is a belt-control redesign before the real plant is known (decision 8) |

### Recommendation

**A, for now.** The flags are few, independent and each one is tested; the
line logic is a demo until the real plant's layout exists (architecture-plan
decision 8). Revisit with **C** when the real plant's line control is
designed, and add **B** only if an HMI or log needs one state value.

Questions for the review:
1. Is D1 required for the demo line, or only for the real plant's control?
2. Should a jam and a drive fault stay distinguishable at the state level (two states, or Faulted plus a cause)?

## 2. `ScanMonitor`

### Current design

`Update(now_ns)` once per scan:

- `Period_ns` is the time since the last call;
- `Stats` (a `RunningStats`) holds the periods' count, mean, min and max;
- `Overruns` counts periods above `Expected_ns + Tolerance_ns`;
- `Jitter_ns()` returns max - min.

The settings, `Expected_ns` and `Tolerance_ns`, are public fields marked as
settings. A bad value only changes what counts as an overrun; it cannot fault
anything. `machine_program.st` uses it as `scan`, read from the monitor list.

### Raised

Evaluation #23 / rule **B3** (encapsulated state): `Stats` is a public
instance, so a caller can `Stats.Add(...)` or `Stats.Reset()` and corrupt the
figures. The same holds for `RunningStats`' own fields (`Count`, `Mean`, `Min`,
`Max`, see the math design document).

### Options

| | Option | For | Against |
|---|---|---|---|
| A | **Keep it** (today) | Simplest; the monitor list and the debugger read `scan.Stats.Mean` etc. directly | B3 not met: writable by any caller |
| B | `Stats` private, with read methods (`MeanPeriod_ns()`, `MinPeriod_ns()`, `MaxPeriod_ns()`) and a `Reset()` | B3 met; one owner of the figures | Methods can't be watched in a monitor list: the figures need copying into public output fields each scan, i.e. the same values twice |
| C | `Stats` private, its figures copied into public output fields (`MeanPeriod_ns`, `MinPeriod_ns`, `MaxPeriod_ns`) by `Update` | B3 met and still watchable; outputs are only outputs | A few more fields and copies per scan (O(1)) |

### Recommendation

**A, for now**, since it is a diagnostic block with one caller. If the review
wants B3 enforced across the libraries, take **C**: it keeps the figures
watchable, unlike B. Apply the same rule to `SectionProfiler`, whose
`_stats` are already private, and to `RunningStats` itself.

Questions for the review:
1. Is B3 to be enforced for diagnostic blocks, or only for control state?
2. If so, is the monitor list (watchable fields) a requirement, which decides C over B?

## 3. Not in scope

- `SectionProfiler`'s histogram limits table is written out by hand
  (evaluation #21): unchanged, listed for the same review.
- Nothing here affects safety behaviour. STOP, E-stop and RESET handling is
  in `ConveyorLine.Command` and is unchanged.
