# Code evaluation against the AX design guide

The workspace's ST code measured against [ax-design-guide.md](ax-design-guide.md)
(rule IDs A1..I3), 2026-11-10.

**Scope:** every project's `src/` and `test/`, about 5,000 lines of
hand-written ST. Generated files are checked only for being treated as
generated.

**Baseline:** everything compiles cleanly in the AX language server, and all
73 AxUnit tests pass in Python. So this is about **design and practice**, not
about errors.

**How it was done:**
- **Reviews:** three independent reviews against the guide, one per group of
  projects, each citing `file:line`.
- **Spot-checks:** every high-severity finding was checked against the source
  before it went into this report.
- **Counts:** rule counts by script (access modifiers, globals, `REF_TO`,
  loops, `///`).

## Summary

Scores per area: 3 = follows the rules, 2 = mostly, 1 = partly, 0 = violates,
- = not applicable.

| Project | A arch | B OOP | C cyclic | D state | E errors | F data | G naming/docs | H tests | I library | Overall |
|---|---|---|---|---|---|---|---|---|---|---|
| libs/axdev-types | 3 | 3 | - | 3 | 3 | 2 | 2 | 2 | 3 | **88 %** |
| libs/axdev-schedule | 3 | 2 | 3 | 2 | 2 | 2 | 2 | 2 | 3 | **78 %** |
| libs/axdev-profile | 3 | 2 | 3 | - | 2 | 2 | 2 | 2 | 3 | **79 %** |
| libs/axdev-sim-exchange | 3 | 2 | 3 | 1 | 2 | 2 | 2 | 2 | 3 | **74 %** |
| tests/sim-exchange | 2 | 2 | 3 | 1 | 2 | 2 | 2 | 1 | 3 | **67 %** |
| libs/axdev-algorithm | 2 | 2 | 3 | - | 1 | 2 | 2 | 2 | 2 | **67 %** |
| libs/axdev-math | 2 | 2 | 3 | - | 1 | 2 | 1 | 1 | 2 | **58 %** |
| libs/axdev-logistics | 3 | 1 | 2 | 1 | 2 | 2 | 1 | 1 | 2 | **56 %** |
| apps/warehouse-line | 2 | - | 3 | 1 | 1 | 2 | 1 | 1 | 2 | **54 %** |
| libs/axdev-database | 3 | 1 | 3 | 1 | 1 | 1 | 1 | 1 | 2 | **52 %** |
| libs/axdev-communication | 2 | 1 | 2 | 1 | 1 | 2 | 1 | 1 | 1 | **44 %** |

### What is already good

- **Architecture (A):**
  - the layering holds, with dependencies pointing down only;
  - there are **no globals, I/O addresses or CONFIGURATIONs in any
    library**, and no `REF_TO` anywhere;
  - the app's CONFIGURATION is thin, and equipment works on the I/O image,
    not addresses.
- **Cyclic execution (C):**
  - time is injected as `now_ns` in all the new code;
  - `TcpClient` calls every OUC block and timer unconditionally (the retry
    fix);
  - `JobScheduler` gives a per-scan budget, and `PeriodicTrigger` counts
    missed periods instead of bursting.
- **The newer designs model the rules:** the `Status` named values and
  `Handle` (types), `IClock` with `ManualClock` (schedule), the keyed table
  template (database: one `CAPACITY`, generation-checked handles, documented
  costs), and `MagicFrameCodec.TryExtract`'s defensive length checks.

### Themes across the code

1. **Silent failures (E1, E5): the most common MUST violation.** Typical
   cases:
   - containers return `-1` or a default value instead of a `Status`;
   - `Configure` methods accept nonsense (zero periods, negative radius,
     a NULL job);
   - checksums truncate silently;
   - buffers are wiped, or list entries overwritten, without a count.
2. **Encapsulation (B3).**
   - Many settings and internal signals are writable `VAR PUBLIC`
     (`TcpClient.SendExecute`, `ParcelTracker.Parcels`,
     `JobScheduler.Count`, the scanner's buffers).
   - `VAR CONSTANT` blocks without a modifier default to PROTECTED, so even
     `CAPACITY` isn't public.
   - No class is `FINAL`.
3. **Tests (H1, H2).**
   - Happy paths are covered; edge cases are not (full, stale, oversized,
     boundary values).
   - Several classes have no test at all: `TcpClient`, the MQTT client,
     `FoxgloveReporter`, `ParcelDispatcher`, `ConveyorSyncController`,
     `EvalSmoothstepProfile`, the app's station logic.
   - Several fixtures **share fields between tests** (`AlarmListTest`,
     `TableTest`, `VectorTest`, `SimIoTest`, `ProfileTest`). They depend on a
     fresh fixture per test, which `st_sim` provides but which isn't
     confirmed for AxUnit. Use per-test fields or a `{TestSetup}` reset.
4. **State machines (D1).** Moded behaviour is written as BOOL flags and
   integer states (0/1/2) instead of an enumeration with one `CASE`: the
   connection lifecycle in `TcpClient`, `FoxgloveReporter`, the demo's
   layout check, and `ControlBox`.
5. **Documentation (G3).** No file uses `///` comments, so AX Code's hovers
   show no documentation for any library. The `//` comments are good and
   could mostly be converted line for line.
6. **Older vs newer code.** The code predating the guide scores lowest:
   `axdev-communication`, the vectors, the laser banner scanner,
   `ParcelDispatcher`, `ConveyorSyncController`. Typical problems:
   - untyped literals;
   - mixed naming (`TCP_StreamParser`, `Laser_Banner_Scanner`, `_UPPER`
     public fields);
   - time as `dt_ns` or LREAL seconds;
   - parallel arrays.

## Action plan

### Priority 1: safety and correctness (fix first)

**Status: all nine fixed, 2026-11-10.** Each fix has a test, except #1
(the app has no tests yet) and #8. The scores above predate them.
- **#1:** a global `EStopOk : BOOL := FALSE` feeds `emergency_stop := NOT EStopOk`. It fails safe: every station stays in E-stop until it is wired to the safety relay's status contact. Added to `monitor/machine.mon`.
- **#2:** the hold timers update first, with inputs `start AND NOT stop AND NOT emergency_stop` and `reset AND NOT emergency_stop`. Test: `start_held_through_stop`.
- **#5:** `DroppedSubscribeCount`.
- **#6:** `OverflowCount` and `RejectedFrameCount`. A rejected answer drops one byte, not the buffer. Tests in `stream_parser_test.st`.
- **#7:** `JobScheduler.Rejected`.
- **#8:** `BadChunkCount`. `BlockMove` also returns on a count of 0, which used to loop to the maximum UDINT.

| # | Rule | Where | What | Effort |
|---|---|---|---|---|
| 1 | D4 | apps/warehouse-line/src/programs/machine_program.st:35,39,43 | `emergency_stop := FALSE` is hard-wired into all three control boxes, so the E-stop path is disabled. Wire the real signal; until then fail safe (E-stop active), or write down why not | S |
| 2 | C4 | libs/axdev-logistics/src/control_box.st:63-81 | The E-stop and STOP branches `RETURN` before the START / RESET hold timers update. START held across a STOP then gives AUTO at once on release, skipping the 500 ms hold. Update the timers first, unconditionally | S |
| 3 | E4 | libs/axdev-algorithm/src/search.st:20-23 | `BinarySearchUdint` trusts `count`. Too large a count reads outside the array, which may stop the PLC. Clamp it to the array | S |
| 4 | E4 | libs/axdev-sim-exchange/src/magic_frame_codec.st:39-41,61-64,292-293 | `MagicMatcher` and `TryExtract` index an `ARRAY[*]` from 0 and don't check `BufferLength` against its bounds. Use `LOWER_BOUND` and clamp | S |
| 5 | E1 | libs/axdev-communication/src/mqtt_client.st:184-185 | A full subscription list wraps to slot 0 and overwrites the first topic. Refuse and count | S |
| 6 | E1 | libs/axdev-communication/src/tcp_client_lib.st:563-566,626 | `TCP_StreamParser` wipes the whole stream buffer on overflow or bad codec sizes, without a count. Refuse the chunk and count it | S |
| 7 | E5 | libs/axdev-schedule/src/scheduler.st:48-49,74 | `JobScheduler.Add` accepts a NULL job, which is dereferenced in `Run`. Reject it, and a zero period | S |
| 8 | E4 | libs/axdev-communication/src/mqtt_client.st:85-92 | `LatestMessageSink` copies `actualLength` bytes from `dataOffset` without a bounds check | S |
| 9 | H2 | logistics_test.st:88, table_test.st:12, vector_test.st:11, sim_io_test.st:11, profile_test.st:9 | Shared fixture fields: per-test fields or a `{TestSetup}` reset | S |

### Priority 2: robustness and API (next minor versions)

**Status: done 2026-11-10.** The open part of #14 was finished in phase 3.
- **#10:** the vectors, `KeyOf`, `PositionOf` and `JobScheduler.Add` return `Status`, with the value in a `VAR_OUTPUT`. The vectors count `DroppedInserts` and `HighWater`.
- **#11:** `Configure(...) : Status` refuses bad input and leaves the settings unchanged. `Laser_Banner_Scanner.Set` refuses instead of clamping. The MQTT client takes its connection id and ports as parameters (defaults unchanged).
- **#12:** these are now private:
  - the OUC execute signals, with `TcpClient.IsSending()` as the query;
  - `ParcelTracker`'s table and id counter, with `Count()` and `Get`;
  - `JobScheduler`'s count, with `JobCount()`;
  - `SectionProfiler`'s statistics, with `Runs`, `Mean_ns` and `Max_ns`;
  - `Bucket`.

  Every library class is `FINAL`, and every `VAR CONSTANT` has an explicit modifier.
- **#13:** `TcpConnectionState` (TcpClient), `SoloSendState` (FoxgloveReporter, the demo's layout check), and `ControlBox` as one priority-ordered transition plus one `CASE`. E-stop and faults now latch until RESET, and the lamps keep flashing in them.
- **#14:** new tests for `ParcelDispatcher`, `ConveyorSyncController`, `EvalSmoothstepProfile`, `StationLogic`, `RateLimiter` and the E-stop latch. **Phase 3 added** `ITransport` and its test double `ManualTransport`. `FoxgloveReporter` is now tested through it, and `LatestMessageSink`, `CopyBytes`, `MessageRouter` and `LinkWatchdog` have tests too. `TcpClient` itself is covered by the Python simulation (retry, reconnect). `MqttConnection` still needs a PLC or a broker.
- **#15:** the vectors are generated (`generate_st_table.py --kind vector`), and `VectorBase` is gone. `Resize` no longer moves the start to slot 0, which made the next `PushBack` overwrite an element. The profiler's buckets come from a limits table.
- **#16:** `Laser_Banner_Scanner`, `ParcelDispatcher` and `ConveyorSyncController` take `now_ns`. The sync controller keeps its times as ns differences.

| # | Rule | What |
|---|---|---|
| 10 | E1 | Fallible container and query methods return `Status` with the value in `VAR_OUTPUT`: vectors (`PushBack`, `PopFront`, ...), `ParcelRequestVector`, `KeyOf`, `PositionOf`, `JobScheduler.Add`. Add `DroppedInserts` / `HighWater` to the vectors |
| 11 | E5 / D3 | `Configure(...) : Status` that validates its input: `BeltTracker` (cpr, radius), `Laser_Banner_Scanner.Set` (no silent clamping), `PeriodicTrigger`, `Hysteresis` (Low <= High), `RateLimiter`, `ReusableMqttClient` (connection id and ports as parameters, not hard-coded `WORD#1`) |
| 12 | B3 | Explicit modifiers on every `VAR CONSTANT` (`VAR CONSTANT PUBLIC CAPACITY`); internal signals and owned objects `PRIVATE` with queries (`TcpClient.SendExecute`/`ConnectExecute`, `ParcelTracker.Parcels`/`NextId`, `JobScheduler.Count`, `SectionProfiler.Stats`, `Bucket`); `FINAL` on concrete classes |
| 13 | D1 | Explicit state machines (enumeration plus one `CASE`): the `TcpClient` connection, `FoxgloveReporter`, the demo's layout check, `ControlBox` (on `EquipmentState`) |
| 14 | H1 / H3 | Tests for what has none: `TcpClient`, `FoxgloveReporter` and the MQTT client, behind a transport interface so a test double replaces OUC; also `ParcelDispatcher`, `ConveyorSyncController`, `EvalSmoothstepProfile`, `StationLogic`. Add edge cases everywhere |
| 15 | F1 / F5 | Generate the typed vectors from a template, as the tables are (their copies differ only in the element type). Derive `SectionProfiler`'s histogram from `BUCKETS`, and `MagicFrameCodec`'s overhead from `HEADER_SIZE + TRAILER_SIZE` |
| 16 | C2 | The older classes take `now_ns` instead of `dt_ns` or LREAL seconds (`Laser_Banner_Scanner`, `ParcelDispatcher`, `ConveyorSyncController`) |

### Priority 3: readability (with the next touch of each file)

| # | Rule | What |
|---|---|---|
| 17 | G3 | `///` on the public API of every library (convert the existing `//` headers) |
| 18 | G1 / F2 / F6 | PascalCase (`TcpStreamParser`, `LaserBannerScanner`); typed literals; unit suffixes (`beltSpeed_mps`, `now_ns`); rename `RunningStats.Min`/`Max` (G2: they shadow `MIN`/`MAX`) |
| 19 | G4 | One class per file (filters, timing, profile) |
| 20 | I1 / I2 | *(MQTT documented in the communication README, and sim-exchange's unused `simatic-communication` removed: phase 3)* Remove unused dependencies (`axdev-types` from math and algorithm; the app's many unused ones); document the MQTT client in the communication README or move it out |
| 21 | - | Clean up dead code and stale comments: stray text, commented-out code and `_cross_boundry` in the communication library and the vectors; references to the deleted `tcp_client.st` |

### For the application (phase 5)

The app is a skeleton. The review's recommended shape, matching
[architecture-plan.md](architecture-plan.md) section 5:
- **`src/config`:** fast (2 ms), main (10 ms) and slow (100 ms) tasks; I/O
  image globals only.
- **`src/io`:** the generated image, plus PROFINET and simulator mapping
  adapters, which are missing today (A4).
- **`src/units`:** classes composing logistics equipment behind `IEquipment`,
  configured once and tested.
- **An alarm catalog** (E3).
- **Thin `src/programs`:** read the clock, map inputs, run the units, map
  outputs, profile.

The buzzer outputs currently go nowhere (E2/D2).

## Not covered

- **The real compiler and the PLC.** `apax build` / `apax test` need a
  renewed licence.
- **Measured scan cost.** Wrap the sections in
  `AxDev.Profile.SectionProfiler` on PLCSIM to get it.
- **AxUnit's fixture lifetime.** The installed AxUnit's documentation doesn't
  say whether fixture fields are fresh per test; `st_sim` makes them fresh.
  The H2 fixes make the question irrelevant.
- **The credentials in `apps/warehouse-line/apax.yml` `variables:`.** The PLC
  password is stored in plain text: a deployment concern, not ST design.
