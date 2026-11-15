# axdev-schedule

`AxDev.Schedule`: Time, and spreading work over scans. The libraries never read a clock: a program reads one per scan and passes `now_ns` down, so tests set the time.

## API

| Item | What | Cost |
|---|---|---|
| `IClock` (`NowNs() : LINT`) | The time source: `HighResClock` (RuntimeMeasurement, ns, on the PLC), `OperatingTimeClock` (ms), `ManualClock` (tests: `Now_ns`, `Advance`) | O(1) |
| `Stopwatch` | `Start(now)`, `Elapsed(now)`, `Stop(now)` | O(1) |
| `ScanMetrics` | A program's timing on one clock: `Begin(now)` at the scan's start, `Mark(stage, now)` after each stage (0..`LAST_STAGE` 7), `Finish(now)` at its end; `Cycle_ms` / `CycleMin_ms` / `CycleMax_ms` (start to start), `Exec_ms` / `ExecMax_ms`, `Stage_ms[]` / `StageMax_ms[]`, `Scans`, `Overruns` (cycles over `Overrun_ns`); `Reset()` the extremes | O(1) |
| `EventInterval` | `Tick(now)` per event (an input frame): `Last_ms`, `Max_ms`, `Count`; `Reset()` | O(1) |
| `Deadline` | `Start(now, timeout_ns)`, `Expired(now)`, `Remaining(now)`, `Cancel()` | O(1) |
| `PeriodicTrigger` | `Configure(period, phase) : Status` (period > 0, phase >= 0), `Due(now)`: once per period on a fixed grid; `Missed` counts skipped periods | O(1) |
| `OnDelay` | `Update(input, now)`: TRUE after `Delay_ns` of TRUE input; unlike an IEC TON it needs no call every scan | O(1) |
| `Pwm` | `Update(now)`: TRUE for `Duty` of each `Period_ns` (flashing lamps) | O(1) |
| `JobScheduler` + `IJob` | `Add(job, period_ns, phase_ns, slot =>) : Status` (`Invalid` for a NULL job or a bad period, `Full`; counted in `Rejected`), `JobCount()`, `Run(now)`: due jobs run, at most `MaxPerScan` per scan, in turn; `Runs`, `Deferred`, `Errors`, `LastStatus` per job; `CAPACITY` 16 | O(CAPACITY) |

## Use

In a project of the workspace, add it to `apax.yml` (`dependencies:`), then
`apax install` (or `apax deps_offline` at the root):

```yaml
dependencies:
  axdev-schedule: ^0.1.0
```

```st
USING AxDev.Schedule;
```

## Test

```powershell
python tools/st_sim_tests.py libs/axdev-schedule     # in Python, no licence
cd libs/axdev-schedule; apax test                    # on the compiler (licence)
```

Conventions (all axdev libraries): no PROGRAM, CONFIGURATION, I/O or
globals; time comes in as `now_ns` (LINT, ns); sizes are a class's `CAPACITY`
constant; per-scan methods are bounded (costs below). See
[docs/architecture-plan.md](../../docs/architecture-plan.md).
