# axdev-schedule: design

Package `axdev-schedule` 0.1.0, namespace `AxDev.Schedule`. Source files:
[clock.st](../../libs/axdev-schedule/src/clock.st) (`IClock`), one file per class:
`high_res_clock.st`, `operating_time_clock.st`, `manual_clock.st`,
`stopwatch.st`, `deadline.st`, `periodic_trigger.st`, `on_delay.st`, `pwm.st`,
[scheduler.st](../../libs/axdev-schedule/src/scheduler.st).

## 1. Purpose and scope

Time, and spreading work over scans:
- the clocks, the only code in the libraries that reads the PLC's time;
- timing blocks driven by `now_ns` (stopwatch, deadline, periodic trigger,
  on-delay, PWM);
- a job scheduler that runs periodic work within a per-scan budget.

Not in scope: calendar time (date and time of day), retentive timers,
a time budget in µs for the scheduler (it counts jobs, not time).

## 2. Place in the system

- **Layer:** Services.
- **Depends on:** `axdev-types` (`Status`, `IsError`) and
  `@ax/simatic-1500-clocks` (`RuntimeMeasurement`, `GetOperatingTime`); see
  [apax.yml](../../libs/axdev-schedule/apax.yml).
- **Used by:** `axdev-logistics` and `apps/warehouse-line`. The app's
  `machine_program.st` and `plant_line_program.st` each own a `HighResClock`
  and read it once per scan; the time is passed down as `now_ns`.

## 3. Structure

| Item | File | Responsibility |
|---|---|---|
| `IClock` | clock.st | `NowNs() : LINT`, "never decreases" |
| `HighResClock` | high_res_clock.st | Sums `RuntimeMeasurement` intervals between calls: ns resolution |
| `OperatingTimeClock` | operating_time_clock.st | `GetOperatingTime()` (ms, wraps at 2^31 ms), unwrapped; `FromRaw(raw_ns)`, `Wraps`, `PERIOD_NS` |
| `ManualClock` | manual_clock.st | `Now_ns` set by the caller, `Advance(dt_ns)`: tests and simulation |
| `Stopwatch` | stopwatch.st | `Start(now)`, `Elapsed(now)`, `Stop(now)`; `Running`, `Last_ns` |
| `ScanMetrics` | scan_metrics.st | `Begin(now)`, `Mark(stage, now)`, `Finish(now)`, `Reset()`; cycle (current, min, max), execution (current, max), per stage (current, max), in ms (REAL); `Scans`, `Overruns` over `Overrun_ns` |
| `EventInterval` | scan_metrics.st | `Tick(now)`, `Reset()`; `Last_ms`, `Max_ms`, `Count` |
| `Deadline` | deadline.st | `Start(now, timeout_ns)`, `Expired(now)`, `Remaining(now)`, `Cancel()`; `Active` |
| `PeriodicTrigger` | periodic_trigger.st | `Configure(period, phase) : Status`, `Due(now)`: once per period on a fixed grid; `Missed` |
| `OnDelay` | on_delay.st | `Update(input, now)`: TRUE after `Delay_ns` of TRUE input; `Elapsed_ns` |
| `Pwm` | pwm.st | `Update(now)`: TRUE for `Duty` of each `Period_ns` |
| `IJob` | scheduler.st | `Run(now_ns) : Status` |
| `JobScheduler` | scheduler.st | `Add(job, period_ns, phase_ns, slot =>) : Status`, `Configure(perScan) : Status`, `JobCount()`, `Run(now_ns)`; per-job `Runs`, `Deferred`, `Overruns`, `Errors`, `LastStatus`; `Rejected`; `CAPACITY` 16 |

All classes are `FINAL`.

## 4. Contracts

- **Time base.** `now_ns` is LINT nanoseconds since an arbitrary start.
  A program reads one `IClock` once per scan and passes the value down
  (C2). Only the clock classes read the PLC's time.
- **IClock promise.** `NowNs` never decreases.
  - `HighResClock` keeps it: it only adds elapsed intervals. Its first call
    returns 0.
  - `OperatingTimeClock` keeps it across the counter's wrap: a reading lower
    than the previous adds `PERIOD_NS` = 2^31 ms (`FromRaw`). `GetOperatingTime`
    returns LTIME (ns, ms resolution), converted with `TO_LINT`.
  - `ManualClock` does not enforce it: `Advance` with a negative step or a
    direct write of `Now_ns` moves it back.
- **No call every scan needed.** The timing blocks compare `now_ns` with what
  they stored, so unlike an IEC `TON` they keep time when skipped.
- **JobScheduler.** `Run(now_ns)` once per scan. Jobs are registered once
  (`Add`), never removed. A job's `Run` must itself be bounded: the
  scheduler limits how many jobs run, not how long they take.
- **Cost (S6).** Everything is O(1), except `JobScheduler.Run`, which is
  O(`CAPACITY`) plus the cost of at most `MaxPerScan` jobs.

## 5. Behaviour

- **PeriodicTrigger.** The first `Due` after `Configure` sets the grid at
  `now + Phase_ns`. When `now >= next`, it fires once, adds the whole
  periods skipped to `Missed` and moves `next` to the next grid point after
  `now`. There is no burst of catch-up firings.
- **OnDelay.** The rising edge of the input stores the time; the output is
  TRUE while the input has been TRUE for `Delay_ns`; FALSE at once when the
  input falls.
- **Deadline.** `Start` computes `end = now + timeout`, saturated at the
  LINT maximum. `Expired` is `Active AND now >= end`; `Remaining` is never
  negative.
- **JobScheduler.Run.**
  1. Every registered job's trigger is asked `Due(now)`; due jobs are marked
     pending. A job due again while still pending counts one `Overruns`
     (the two firings merge into one run).
  2. Starting at `_next`, pending jobs run until `MaxPerScan` have run; each
     run sets `LastStatus`, increments `Runs` and, for an error status,
     `Errors`. A pending job beyond the budget increments `Deferred` and
     waits. `LastStatus` is `Fault` (the `Status` default) until the job's
     first run.
  3. `_next` moves past the last job that ran, so jobs take turns
     (tested in `jobs_take_turns_within_the_budget`).

## 6. Failure modes and safety

| Item | Bad input or event | What happens |
|---|---|---|
| `JobScheduler.Add` | NULL job, `period_ns <= 0`, `phase_ns < 0` | `Invalid`, `slot = -1`, `Rejected + 1` |
| `JobScheduler.Add` | 16 jobs registered | `Full`, `Rejected + 1` |
| `JobScheduler.Run` | a job returns an error | `Errors + 1`, `LastStatus` kept; the job keeps running at its period |
| `JobScheduler.Run` | a job due again while still pending | It runs once; the merged firing is counted in `Overruns[slot]` (tested) |
| `JobScheduler.Configure` | `perScan < 1` | `Invalid`, `MaxPerScan` unchanged (tested) |
| `JobScheduler` | `MaxPerScan <= 0` written directly (public field) | No job ever runs; `Deferred` grows |
| `PeriodicTrigger.Configure` | `period <= 0`, `phase < 0` | `Invalid`, settings unchanged |
| `PeriodicTrigger` | `Period_ns <= 0` written directly | `Due` always FALSE, not counted |
| `PeriodicTrigger` | time going backwards | Not due until time passes `next` again; nothing counted |
| `Stopwatch` | time going backwards | `Elapsed` / `Stop` negative |
| `Deadline.Start` | negative timeout | Expired at once |
| `Deadline.Start` | `now + timeout` beyond LINT | The end saturates at the LINT maximum: never expires (tested) |
| `OnDelay` | time going backwards | `Elapsed_ns < Delay_ns`: output FALSE (the safe side) |
| `Pwm` | `Period_ns <= 0` | Output FALSE |
| `Pwm` | `now_ns < 0` | Negative remainder: TRUE |
| `OperatingTimeClock` | warm restart | Counter and (non-retentive) instance both restart at 0; time starts again at 0 |
| `OperatingTimeClock` | instance made RETAIN, then a warm restart | The reset counter is taken for a wrap: time jumps forward 2^31 ms |
| `OperatingTimeClock` | not called for more than 24.8 days | A wrap is missed: time falls back |
| `OperatingTimeClock.FromRaw` | called by user code with other values | Public (for tests): it changes the clock's state |

**Safe state (S1).** Every block starts inactive: `Stopwatch.Running`,
`Deadline.Active`, `OnDelay.Output`, `Pwm.Output` FALSE; an empty
scheduler runs nothing.

**Principles kept.** S6: bounded per call; one clock read per scan by
design (C2). S7: `Rejected`, `Runs`, `Deferred`, `Overruns`, `Errors`,
`LastStatus`, `Missed`, `Wraps` are public. S4 for the scheduler: a NULL job is refused at
`Add`, so `Run` never calls through NULL.

**Gaps.** Time going backwards is not detected or counted anywhere.

**Deliberately not done.** No job removal, no time-based budget, no
retentive time.

## 7. Configuration and limits

| Setting | Default | Valid | Set by |
|---|---|---|---|
| `JobScheduler.CAPACITY` | 16 | constant | source |
| `JobScheduler.MaxPerScan` | 2 | `>= 1` | `Configure` (field also writable, unchecked) |
| `PeriodicTrigger.Period_ns`, `Phase_ns` | 100 ms, 0 | `> 0`, `>= 0` | `Configure` (fields writable) |
| `OnDelay.Delay_ns` | 500 ms | `>= 0` | public field |
| `Pwm.Period_ns`, `Duty` | 1 s, 0.5 | `> 0`, 0..1 | public fields |
| `OperatingTimeClock.PERIOD_NS` | 2^31 ms in ns | constant | source |

## 8. Verification

[schedule_test.st](../../libs/axdev-schedule/test/schedule_test.st), eight
tests:
- `TimingTest.operating_time_unwraps`: across the 2^31 ms wrap via
  `FromRaw`, `Wraps = 1`;
- `TimingTest.manual_clock`, `stopwatch_and_deadline`, `periodic_trigger`
  (refused `Configure`, a 35 ms gap fires once with `Missed = 2`),
  `on_delay_and_pwm`;
- `TimingTest.deadline_never_overflows`: a timeout near the LINT maximum
  does not expire;
- `SchedulerTest.jobs_take_turns_within_the_budget`,
  `bad_jobs_are_refused` (NULL job, period 0, full; `Rejected = 3`),
  `overruns_are_counted` (`Configure(0)` refused; a waiting job due again
  counts an overrun).

Since evaluation #8 every fixture field is used by one test only; the
`Check.SharedFixture` rule of tools/st_check.py now reports a fixture field
that one test changes and another uses (tested in tools/test_st_sim.py
`CheckTest`).

Not covered: `HighResClock` and `OperatingTimeClock.NowNs` (they need the
PLC), time going backwards, `MaxPerScan <= 0` written directly, a job
returning an error.

## 9. Open issues

- **#11 (fixed):** `Overruns` counts a firing absorbed while pending;
  `Configure` validates the per-scan budget (the field stays writable).
- **#7 (fixed):** `OperatingTimeClock` now unwraps; the RETAIN and
  "not called for 24.8 days" cases above remain.
- **#22 (fixed):** one class per file.
- **#23 (fixed):** `MaxPerScan`, `Period_ns`, `Phase_ns`, `Delay_ns` and `Pwm`'s are marked as settings; a
  period <= 0 written directly is refused at run time (`PeriodicTrigger`, `Pwm`), never a division by zero.
- **#19 (fixed):** the public items carry `///` comments.
- Not in the evaluation: no detection of time going backwards
  (`Deadline.Start` overflow is fixed).
