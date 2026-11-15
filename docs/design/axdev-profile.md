# axdev-profile: design

Package `axdev-profile` 0.1.0, namespace `AxDev.Profile`. One source file:
[profile.st](../../libs/axdev-profile/src/profile.st) (`SectionProfiler`),
[scan_monitor.st](../../libs/axdev-profile/src/scan_monitor.st),
[watermark.st](../../libs/axdev-profile/src/watermark.st).

## 1. Purpose and scope

Performance measured on the PLC itself:
- how long sections of a program take (`SectionProfiler`);
- how regular the task's cycle is (`ScanMonitor`);
- how full queues and tables get (`Watermark`).

It is diagnostics only: nothing in it changes the behaviour of the machine,
and no control decision should depend on it. Not in scope: reading a clock
(time comes in as `now_ns`), reporting to the Foxglove bridge (the planned
`ProfileReport` of [architecture-plan.md](../architecture-plan.md) 4.6 is
not built).

## 2. Place in the system

- **Layer:** Services.
- **Depends on:** `axdev-math` (`RunningStats`); see
  [apax.yml](../../libs/axdev-profile/apax.yml). Not on `axdev-schedule`:
  the clock is the caller's.
- **Used by:** `apps/warehouse-line`. `machine_program.st` owns a
  `ScanMonitor` and calls `scan.Update(now)` once per scan with its
  `HighResClock`'s time. `SectionProfiler` and `Watermark` are not used by
  the app today.

## 3. Structure

| Class | Responsibility | Public API |
|---|---|---|
| `SectionProfiler` | Duration of up to `CAPACITY` (16) sections, identified by an INT id | `Begin(id, now_ns)`, `End(id, now_ns) : LINT`, `Runs(id)`, `Mean_ns(id)`, `Max_ns(id)`, `Reset()`; fields `Last_ns[]`, `Budget_ns[]`, `OverBudget[]`, `Histogram[]`, `Unmatched`, `Reentered`, `BadTimes` |
| `ScanMonitor` | Period between calls, its statistics, overruns | `Update(now_ns)`, `Jitter_ns()`; fields `Expected_ns`, `Tolerance_ns`, `Period_ns`, `Stats : RunningStats`, `Overruns`, `Scans` |
| `Watermark` | A value's current and highest | `Update(value)`, `Reset()`; fields `Current`, `HighWater` |

All three are `FINAL`. `SectionProfiler` keeps a private `RunningStats` per
section and a private `_limits_ns` table of the seven histogram limits.

## 4. Contracts

- **Time.** All times are `now_ns` (LINT, ns), from the caller's clock. The
  README's example reads the clock twice per scan: once at the top, once at
  the section's end. That is the one deliberate exception to "one read per
  scan" (C2): a duration needs two readings.
- **Ids.** Section ids are `0 .. CAPACITY - 1`. `Runs`, `Mean_ns`, `Max_ns`
  return 0 for an id out of range.
- **Pairing.** `Begin(id)` then `End(id)`; `End` returns the duration, or -1
  when the section was not begun, the id is out of range or the duration is
  negative.
- **Histogram.** Bucket `b` of section `s` is `Histogram[s * BUCKETS + b]`;
  upper limits < 0.1, 0.25, 0.5, 1, 2, 5, 10 ms, then the rest.
- **Budget.** `Budget_ns[id] > 0` enables `OverBudget[id]` counting;
  0 disables it.
- **ScanMonitor.** `Update` once per scan, at the same point of the scan.
  The first call only stores the time.
- **Cost (S6).** `Begin`, `Runs`, `Mean_ns`, `Max_ns`, `ScanMonitor.Update`,
  `Watermark.Update` are O(1). `End` is O(`BUCKETS`) (the bucket search runs
  twice). `Reset` is O(`CAPACITY × BUCKETS`) and is not meant for every scan.

## 5. Behaviour

- **SectionProfiler.Begin.** Opens the section at `now`; on a section
  already open it counts `Reentered` and restarts it.
- **SectionProfiler.End.** Closes the section, computes `d = now - begin`.
  A negative `d` counts `BadTimes` and is not recorded. Otherwise it stores
  `Last_ns`, adds `d` to the section's statistics, increments its histogram
  bucket, and `OverBudget` if over budget.
- **ScanMonitor.Update.** From the second call on: `Period_ns = now - last`,
  added to `Stats`; `Overruns + 1` when `Period_ns > Expected_ns +
  Tolerance_ns`. `Jitter_ns()` is `Stats.Max - Stats.Min`.
- **Watermark.** `Update` sets `Current` and raises `HighWater`; `Reset`
  sets `HighWater` to `Current` (not to 0).

## 6. Failure modes and safety

| Class | Bad input or event | What happens |
|---|---|---|
| `SectionProfiler.Begin`, `End` | id out of range | `Unmatched + 1`; `End` returns -1; no array access |
| `SectionProfiler.End` | section not begun (or ended twice) | `Unmatched + 1`, returns -1 |
| `SectionProfiler.Begin` | section already open | The start time is overwritten; `Reentered + 1` (tested) |
| `SectionProfiler.End` | time going backwards | Negative duration: `BadTimes + 1`, returns -1, nothing recorded (tested) |
| `SectionProfiler` | more than 2^32 runs | `RunningStats.Count` wraps; min / max / mean restart from the next value |
| `ScanMonitor.Update` | time going backwards | Negative period: no overrun, but `Jitter_ns` grows |
| `ScanMonitor.Update` | called twice in a scan | A short period is recorded: jitter grows; not detected |
| `ScanMonitor` | `Expected_ns`, `Tolerance_ns` nonsense | Public fields, not validated: overruns always or never counted |
| `ScanMonitor` | `Scans` wrapping after 2^32 calls | The next call stores the time without measuring: one period lost |
| `Watermark.Update` | negative value | Accepted |

**Safe state (S1).** All counters start at 0, no section open. Nothing here
drives an output, so its safe state is "no data".

**Principles kept.** S4: every id is checked against `CAPACITY` before use.
S6: O(1) per call in the scan path, with no loops but the seven-step bucket
search. S7: `Unmatched`, `Reentered`, `BadTimes`, `OverBudget`, `Overruns`
are public; the module is itself the diagnostics. `SectionProfiler.Reset`
clears `Unmatched` but not `Reentered` or `BadTimes`.

**Deliberately not done.** No time-going-backwards detection in
`ScanMonitor`, no settings validation, no reporting.

## 7. Configuration and limits

| Setting | Default | Valid | Set by |
|---|---|---|---|
| `SectionProfiler.CAPACITY` | 16 | constant | source |
| `SectionProfiler.BUCKETS` | 8 | constant; must equal the length of `_limits_ns` + 1 | source |
| `SectionProfiler.Budget_ns[id]` | 0 (none) | `>= 0` | public field |
| `ScanMonitor.Expected_ns` | 10 ms | `> 0` (not checked) | public field |
| `ScanMonitor.Tolerance_ns` | 1 ms | `>= 0` (not checked) | public field |

The `_limits_ns` initializer lists seven values by hand. Changing `BUCKETS`
without changing that list leaves the initializer the wrong length
(evaluation #21).

## 8. Verification

[profile_test.st](../../libs/axdev-profile/test/profile_test.st), five tests:
- `section_times`: two runs of section 3, `Last_ns`, `Runs`, `Mean_ns`,
  `Max_ns`, budget overrun, three histogram buckets including the last;
  `Runs(99) = 0`;
- `unmatched_ends`: `End` without `Begin` and `Begin` with id 99 count
  `Unmatched = 2`;
- `scan_monitor`: a 10 ms task with one 14 ms scan: one overrun, 4 ms jitter;
- `watermark`: `HighWater` and `Reset`;
- `reentry_and_time_going_back`: `Begin` on an open section counts
  `Reentered`; an `End` before its `Begin` in time returns -1, counts
  `BadTimes` and records no run.

Not covered: `SectionProfiler.Reset`, `ScanMonitor` with time going
backwards.
`SectionProfiler` has not been run on PLCSIM ("measured scan cost" is under
"Not covered" in [code-evaluation.md](../code-evaluation.md)).

## 9. Open issues

- **#15 (fixed):** `SectionProfiler.Begin` on an open section is counted in
  `Reentered`; a negative duration in `BadTimes`.
- **#21:** derive the histogram's limits table from `BUCKETS`.
- **#22 (fixed):** one class per file.
- **#23 (partly fixed):** `Expected_ns`, `Tolerance_ns`, `Budget_ns` are
  marked as settings (compared only: a bad value cannot fault).
  `ScanMonitor.Stats` stays a public instance: kept as it is (review
  2026-11-11, [review-conveyor-line-scan-monitor.md](review-conveyor-line-scan-monitor.md)).
- **#19 (fixed):** the classes carry `///` comments.
- Planned but absent: `ProfileReport` (architecture plan 4.6). The plan's
  `MAX_SECTIONS = 32` is `CAPACITY` 16 in the code.
