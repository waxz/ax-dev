# Code evaluation against the AX design guide (second)

The workspace's ST code measured against [ax-design-guide.md](ax-design-guide.md)
(rule IDs A1..I3), 2026-11-10, after:
- the first evaluation's P1 and P2 fixes;
- architecture phases 3 to 5.

The first evaluation, with its fixes, is [code-evaluation-v1.md](code-evaluation-v1.md).

**Scope:** every project's `src/` and `test/`. That is about 7,100
hand-written lines, 3,900 generated and 2,900 of tests. Generated files are
judged only on being treated as generated; all six are current
(`--check`).

**Baseline:** `apax verify` is green:
- 11 projects consistent;
- no language-server errors;
- no st_check errors;
- 108 of 108 AxUnit tests and the lockstep tests pass in Python.

`apax build` / `apax test` still need a renewed licence. This is about
design and practice.

**How it was done:**
- **Reviews:** three independent reviews against the guide, one per group:
  - foundation (types, math, algorithm, schedule, database, profile);
  - communication (communication, sim-exchange, tests/sim-exchange);
  - logistics and the app.

  Each review read the current code fresh and cites `file:line`.
- **Spot-checks:** every finding in the P1 table below was checked against the
  source. The other findings are the reviews' and were not all re-checked.
- **Counts:** by script (below).
- **The plant code** (`apps/warehouse-line/src/plant`) is a demonstration and
  end-to-end test of the libraries, not the real plant's design
  ([architecture-plan.md](architecture-plan.md), decision 8). Its findings
  matter where they come from library code (`ConveyorLine`).

## Summary

Scores per area: 3 = follows the rules, 2 = mostly, 1 = partly, 0 = violates,
- = not applicable. "Before" is the first evaluation.

| Project | A | B | C | D | E | F | G | H | I | Now | Before |
|---|---|---|---|---|---|---|---|---|---|---|---|
| libs/axdev-types | 3 | 3 | - | - | 3 | 3 | 1 | 2 | 3 | **86 %** | 88 % |
| libs/axdev-math | 3 | 3 | 3 | - | 2 | 2 | 1 | 2 | 2 | **83 %** | 58 % |
| libs/axdev-schedule | 3 | 3 | 3 | 3 | 2 | 3 | 1 | 0 | 3 | **78 %** | 78 % |
| libs/axdev-algorithm | 3 | 3 | 3 | - | 1 | 2 | 1 | 2 | 3 | **75 %** | 67 % |
| libs/axdev-profile | 3 | 2 | 2 | - | 2 | 2 | 1 | 3 | 3 | **75 %** | 79 % |
| libs/axdev-database | 3 | 3 | 3 | 3 | 3 | 1 | 2 | 0 | 2 | **74 %** | 52 % |
| libs/axdev-logistics | 3 | 2 | 3 | 2 | 2 | 2 | 1 | 2 | 2 | **70 %** | 56 % |
| libs/axdev-communication | 3 | 2 | 2 | 2 | 1 | 2 | 1 | 2 | 3 | **67 %** | 44 % |
| libs/axdev-sim-exchange | 3 | 3 | 2 | 3 | 1 | 2 | 1 | 2 | 1 | **67 %** | 74 % |
| apps/warehouse-line | 2 | 2 | 3 | 1 | 2 | 3 | 1 | 2 | - | **67 %** | 54 % |
| tests/sim-exchange | 2 | - | 1 | 1 | 2 | 2 | 2 | 2 | 3 | **63 %** | 67 % |

The two evaluations aren't strictly comparable: the reviews were fresh and,
in places, stricter. The direction is still clear:
- **Most improved:** the older projects (communication, database, math,
  logistics, the app) rose by 13-30 points. They have `Status` returns,
  validated `Configure`, explicit state machines, `FINAL` classes and
  generated containers.
- **Unchanged:** documentation (G).
- **Dropped in places:** tests (H), because of shared test fixtures I
  introduced in the P1/P2 work.

### Counts

| Project | Hand-written lines | Generated | Test lines | Tests | Classes (FINAL) | `///` | Files with 2+ classes | Untyped literals (approx.) |
|---|---|---|---|---|---|---|---|---|
| apps/warehouse-line | 732 | 1,939 | 79 | 3 | 2 (2) | 0 | 0 | 32 |
| libs/axdev-logistics | 2,468 | 766 | 702 | 26 | 20 (19) | 0 | 0 | 19 |
| libs/axdev-communication | 1,612 | 0 | 413 | 12 | 9 (9) | 0 | 3 | 2 |
| libs/axdev-sim-exchange | 530 | 0 | 475 | 19 | 3 (3) | 0 | 1 | 7 |
| libs/axdev-schedule | 377 | 0 | 140 | 6 | 9 (9) | 0 | 2 | 1 |
| libs/axdev-algorithm | 376 | 0 | 144 | 9 | 4 (4) | 0 | 1 | 2 |
| libs/axdev-math | 349 | 0 | 131 | 8 | 1 (1) | 0 | 0 | 1 |
| libs/axdev-profile | 209 | 0 | 69 | 4 | 3 (3) | 0 | 1 | 2 |
| libs/axdev-types | 120 | 0 | 41 | 3 | 0 | 0 | 0 | 7 |
| libs/axdev-database | 15 | 687 | 533 | 12 | 0 (generated) | 0 | 0 | 0 |
| tests/sim-exchange | 328 | 543 | 172 | 6 | 1 (1) | 0 | 0 | 2 |
| **total** | **7,116** | **3,935** | **2,899** | **108** | **52 (51)** | **0** | **8** | **75** |

The one class that isn't `FINAL` is the `EquipmentModule` base, by design.
No `VAR` block lacks an access modifier. The literal count is a rough script
count of numbers other than 0 and 1 in assignments.

### What is good

- **Architecture (A):**
  - every library is free of globals, I/O and CONFIGURATION;
  - dependencies point down;
  - time is injected as `now_ns`, and the timing blocks need no call every
    scan;
  - the plant works on a generated tag image (A4).
- **Interfaces (B1):**
  - `IClock`, `IJob`, `ITransport` with its test double `ManualTransport`,
    `IFrameCodec`, `IMessageHandler`, `IRouteBook`, `IEquipment`;
  - one small PackML-like base for every equipment module.
- **Errors (E):**
  - containers reject and count (`DroppedInserts`, `StaleAccesses`);
  - handles are checked by generation;
  - `Configure` refuses bad input and keeps the old settings;
  - the parser and codec distrust every length.
- **Cyclic execution (C):**
  - work per scan is bounded everywhere;
  - `TcpClient` is one connection state machine whose OUC blocks run every
    scan.
- **Tests (H):**
  - beyond unit tests, the logistics modules run in lockstep with the
    simulator's own PLC program;
  - the plant runs end to end in the simulator's physics.
- **Tooling:** st_check now catches case-only name clashes, fields and methods
  hidden by locals, reserved words used as names, and duplicate tests.

### Themes across the code

1. **Software interlocks and safe restart (D4): the most important new
   theme.**
   - `ConveyorLine` takes STOP only on its rising edge, so START runs the
     line while E-stop or STOP is still held (the plant's link-loss
     interlock too).
   - A jam resumes on RESET alone, without START.
   - A failed layout check doesn't stop the exchange: `PlantLine` and the
     demo both keep scanning and sending.
2. **Reconnect hygiene (C5, D4).** *(The `TcpClient` part is fixed: P1 #4. MQTT remains, #10.)*
   - `TcpClient`'s mailboxes survive a lost link, so the last frame is
     replayed after reconnecting.
   - The metric mailbox overwrites the primary's buffer.
   - `PublishBusy` can stick after a disconnect. (The finding that MQTT
     topics aren't re-subscribed after a reconnect was wrong: Siemens'
     `MQTTClient` subscribes its slots again itself.)
3. **Silent failures still left (E1, E4).** *(The length checks and copy status are fixed: P1 #5. The rest remain, P2.)*
   - `CopyBytes`' status is ignored.
   - Lengths aren't checked against the caller's array: `QueueSend`, `Append`,
     `MagicFrameCodec.Pack`.
   - `Crc32` / `Fnv1a32` clamp the length unseen.
   - A job due again while still pending is absorbed by the scheduler.
   - `PlantControl.Configure` ignores its children's statuses.
4. **Test independence (H2): regressions.** Three fixtures share state
   between tests again, all from the P1/P2 work:
   - the vector tests' `basic`;
   - the table tests' `stale`;
   - the scheduler tests' job `a`.

   The rule's own fix (a field per test) was applied unevenly.
5. **Documentation (G3): unchanged.** Not one `///` comment in 7,100 lines,
   so AX Code's hovers show nothing for any library.
6. **The older classes.**
   - They have the most naming and literal findings: `Laser_Banner_Scanner`
     and its public `_UPPER` fields, `TCP_StreamParser`, `ParcelDispatcher`'s
     parallel arrays, untyped literals.
   - Size constants aren't named `CAPACITY` (`MAX_EYES`, `MAX_TRACKED`,
     `BUFFER_LENGTH` as a last index).

## Action plan

### Priority 1: safety and correctness (fix first; each checked against the source)

**Status: all eight fixed, 2026-11-10,** each with a test:
- **#1:** STOP is a level in `ConveyorLine.Command`, so START is refused while it is held. Tests: `start_is_refused_while_stop_is_held` in the library, and the E-stop case in the app's `plant_test.st`. The lockstep model was changed the same way.
- **#2:** `PlantLine` and the demo send outputs, and `PlantLine` scans the plant, only after `LayoutChecked AND LayoutOk`. `PlantLine` counts mismatches (`LayoutMismatches`); the demo doesn't, and repeats its layout request after a mismatch (see #26).
- **#3:** the demo's bridge client runs every scan.
- **#4:** the primary mailbox has its own buffer, copied in at send time. Both mailboxes are cleared when a connection is made and when it is lost, and `QueueSend` accepts a frame while a send is busy (the latest wins). Test: `TcpClientMailboxTest` in tools/test_st_sim.py, against a real server.
- **#5:** `QueueSend`, `QueueMetricSend`, `Append` (`BadChunkCount`) and `MagicFrameCodec.Pack` check the caller's array and the copy status. Test for `Pack`: `pack_longer_than_the_payload_is_dropped`.
- **#6:** `Scan` clamps the beam count (`InvalidSettings`).
- **#7:** `OperatingTimeClock` unwraps (`FromRaw`, `Wraps`).
- **#8:** a field per test. st_check now reports shared fixture fields (`Check.SharedFixture`), which found four more: `rec`, `r`, `link` and `codec`, all fixed.

| # | Rule | Where | What |
|---|---|---|---|
| 1 | D4 / E1 | libs/axdev-logistics/src/supervision/conveyor_line.st, `Command` | STOP acts only on its rising edge. START with E-stop / STOP held (or the link-loss interlock on) sets `Running` and the belts move. STOP must be a level that blocks START and forces `Running := FALSE`. Test: START with E-stop held |
| 2 | E1 | apps/warehouse-line/src/programs/plant_line_program.st; tests/sim-exchange/src/sim_exchange_demo.st | Outputs are sent and the plant scanned whatever `LayoutOk`. Gate both on `LayoutChecked AND LayoutOk`; count mismatches |
| 3 | C4 | tests/sim-exchange/src/sim_exchange_demo.st (`bridge.Run()`) | The bridge's `TcpClient.Run` is called only while `ReportToBridge`. Call it every scan; gate only the reporting |
| 4 | C5 / D4 | libs/axdev-communication/src/tcp_client_lib.st (`sendQueued`, metric arbitration) | `sendQueued` is never cleared and the primary re-sends `sendBuffer` every period. A metric send copies into that same buffer, so the primary then re-sends the metric frame (latent: nothing calls `QueueMetricSend` today). Neither mailbox is cleared on link loss, so stale frames are replayed after reconnecting. Give the primary its own buffer; clear both mailboxes when `Connection` leaves `Connected` |
| 5 | E4 / E1 | tcp_client_lib.st `QueueSend`, `QueueMetricSend`, `Append`; libs/axdev-sim-exchange/src/magic_frame_codec.st `Pack` | Lengths are checked against the constants but not against the caller's array, and `CopyBytes`' status is ignored, so stale bytes are sent or parsed. Check both; refuse and count |
| 6 | E4 / B3 | libs/axdev-logistics/src/laser_banner_scanner.st (`_BEAM_BUFFER_NUM`) | A public field written directly above 64 makes `Scan` index past `_BEAM_BUFFER`. Make the settings private behind `Set`, or clamp `usedBytes` |
| 7 | C2 | libs/axdev-schedule/src/clock.st (`OperatingTimeClock`) | It implements `IClock` ("never decreases") but wraps after about 24.8 days. Unwrap it (add 2^31 ms on a wrap), or don't make it an `IClock` |
| 8 | H2 | libs/axdev-database/test/vector_test.st (`basic`), table_test.st (`stale`), libs/axdev-schedule/test/schedule_test.st (`a`, `slot`) | Fields shared between tests: the result depends on the order. One field per test |

### Priority 2: robustness (next)

**Status 2026-11-10: fixed, each with a test unless noted.**

| # | Fix |
|---|---|
| 9 | A jam clears `Running`, so START is needed. `ConveyorLine` on `EquipmentState` stays open (D1) |
| 10 | MQTT:<br>- topics are not subscribed again after a drop: Siemens' `MQTTClient` does it itself on every reconnect (subscribing again would fill its 8 slots);<br>- a pending or busy publish is dropped on disconnect (`Reconnects`);<br>- `PublishErrorCount`;<br>- `QueuePublish` refuses while disconnected and checks the caller's array and the copy;<br>- the sink's `MessageLen` counts stored bytes, `MessageReady` starts FALSE, the stub is gone.<br>`MqttConnection` is tested in st_sim against the broker on port 1883 (`MqttBrokerTest`, on a model of `MQTTClient` written from the Siemens docs) |
| 11 | `JobScheduler.Overruns[]`; `Configure(perScan)` refuses < 1 |
| 12 | `clipped` outputs on `CountBits`, `Crc32`, `Fnv1a32` |
| 13 | `PlantControl.Configure` ANDs its children's statuses (`ConfigureErrors`; nothing runs until Ok); `BarcodeScanner.LearnErrors`; `RouteBook` checks its queue |
| 14 | `Turntable` counts cycles only while running; `RobotCell.Hold` while not running, `Enable` FALSE while faulted |
| 15 | `RateLimiter` never jumps (first call, time going back) and has `Reset`; `SectionProfiler.Reentered` / `BadTimes`; tables count `Duplicates`, `KeyOf` counts stale handles, the generation wrap is documented |
| 16 | The generated header says never edit |
| 17 | `@ax/system-math` declared |
| 18 | `NextFrame` makes at most `MAX_DISCARDS_PER_CALL` (64) discarding passes per call; a pass can drop many bytes (no test) |
| 26 | The demo clears its input image on a lost link; `LinkOk` needs an input on this connection; `LayoutMismatches` |
| 27 | `TcpClient.Configure` validates and returns `Status`; `SendsDone` counts primary sends only |
| 28 | `valid` outputs on `RequiredGap`, `EncoderToSpeed`, `EvalSmoothstepProfile` |
| 29 | `BarcodeLength`; `RunningStats` and `MovingAverage` refuse non-finite values (test in Python); `MovingAverage` recomputes its sum once per window |
| 30 | `Deadline` can't overflow; `ConveyorLine` restarts jam timing when the clock goes back (`TimeErrors`); profiler `BadTimes` |
| 31 | `Status` defaults to `Fault` |
| 33 | `ControlBox`: a fault shows while RESET is merely pressed; faults are cleared once on entering RESET; `Configure(holdFor_ns)`. Buttons: the simulator configures and applies NO / NC and sends the final state (TRUE = pressed); the AX code reads that state only |
| 34 | `Diverter.CommandSpeed` 0 while stopped; `ConveyorLine.BadEyeCounts`, eyes beyond the count cleared. `Chute` runs whatever the line does, by design (the bin swap) |
| 35 | `PlantLine` uses connection id 5; watchlist.mon cleaned; `{Test}` everywhere |

| # | Rule | What |
|---|---|---|
| 9 | D4 | *(Fixed: a jam clears `Running`, so START is needed; tested.)* Remaining: `ConveyorLine` on `EquipmentState` instead of BOOL flags (D1) |
| 10 | E1 / D3 / S5 | MQTT:<br>- re-subscribe topics after a reconnect;<br>- count publish errors;<br>- reset `PublishBusy` on disconnect;<br>- `MessageLen` counts clipped bytes;<br>- remove the `NewMessage` stub;<br>- `QueuePublish`: check the length against the caller's array and the copy status, and drop a publish queued while disconnected;<br>- tests (none yet) |
| 11 | E1 | `JobScheduler`: count a firing absorbed while pending; validate `MaxPerScan` (0 defers everything) |
| 12 | E1 | `Crc32` / `Fnv1a32` / `CountBits`: report a length outside the array (a `Status`) |
| 13 | E1 | `PlantControl.Configure` ignores its children's statuses; `BarcodeScanner` doesn't count a `Learn` failure; `RouteBook` ignores `PushBack`'s result (safe only while both capacities are 1024) |
| 14 | D1 / E2 / D4 | `Turntable` counts cycles while stopped; `RobotCell.Enable` is TRUE while stopped or faulted |
| 15 | E1 | `RateLimiter`: an unlimited first step and a negative dt; `SectionProfiler.Begin` on an open section overwrites it; the table template doesn't count `Duplicate` and doesn't document `KeyOf`'s stale count or the UINT generation wrap |
| 16 | F5 | Generated headers say "regenerate rather than edit, except CAPACITY": make it "regenerate with --capacity; never edit" |
| 17 | I2 | `axdev-sim-exchange` uses `System.Math` without declaring `@ax/system-math` |
| 18 | C1 | Document `TCP_StreamParser`'s worst case per scan (skips and one-byte rejects slide the buffer), or cap it |
| 26 | S3 / S5 | The sim-exchange demo after a reconnect: `LinkOk` turns TRUE before new input arrives (`InputFrameCount` is never reset, `simIn` never cleared), so for up to 1 s the stations run on the old image. A START held in it restarts a station without a new START. Use `LinkWatchdog` and clear `simIn` on loss. Also count layout mismatches there |
| 27 | E5 / D3 | `TcpClient.Configure` validates nothing and returns no `Status` (port 0, connection id 0); `ITransport.SendsDone` also counts metric sends (a sender waiting for its own frame could take a metric send for it) |
| 28 | S4 / S7 | Fallbacks that read as a valid, unsafe value: `RequiredGap` returns 0 ("no gap needed") for `aMax <= 0`; `EncoderToSpeed` returns 0 (a stopped belt) for `dt_ns <= 0` or a bad `countsPerRev`; `EvalSmoothstepProfile` jumps to `vf` for `aMax <= 0`. Return a `Status` (or a valid flag) and count |
| 29 | S4 | `Barcode.Length` (USINT) isn't bounded to its 48-byte `Data`: every reader must clamp it. A NaN fed to `RunningStats` or `MovingAverage` poisons them until `Reset` (and `MovingAverage`'s running sum is never recomputed, so rounding builds up) |
| 30 | S4 / C2 | Time going backwards is detected nowhere in axdev-schedule (each block tolerates it differently), and `SectionProfiler` records a negative duration as valid; `Deadline.Start` overflows on a huge timeout and expires at once |
| 31 | D4 | `Status`'s default is `Ok`: a method that forgets to set its result on some path reports success. Consider a failing default, or a rule in st_check |
| 32 | S2 / S3 | *(Fixed while writing the design documents:)*<br>- `PlantLine` didn't scan the plant after a closed connection, so the forced STOP never reached the line, which could resume without START after a reconnect. It now scans with STOP held until the link and layout are confirmed.<br>- `PlantControl` didn't read the safety relay or the guard door. `NOT safety_1_ok` and `NOT door_1_closed` now hold STOP.<br>- `AutoStart` waits for a scan without STOP held. |
| 33 | D4 | `ControlBox`: a pressed but not yet held RESET skips the fault check; a held RESET clears `StatusWords` every scan (losing faults raised meanwhile); `HoldTime_ns` unchecked. Station 1's STOP buttons are read as normally-open (a broken wire wouldn't stop; no motion today) |
| 34 | D4 / S4 | Library details: `Chute` ignores Start/Stop/Faulted; `Diverter.CommandSpeed` stays at its setting while stopped; `ConveyorLine` doesn't count a bad `eyeCount`, and eyes dropped from the count keep stale values; a simulator restart sends an earlier clock, which suppresses jam detection until the clock passes the old stamps; `EquipmentModule.Fault` is never called by the app (no drive feedback) |
| 35 | - | Configuration and text: `connectionID` 3 is used by both `PlantLine` and tests/sim-exchange; comments in plant_control.st / plant_frames.st name `PlantLink`; monitor/watchlist.mon lists globals that no longer exist; laser_banner_scanner_test.st writes `{test}` (other files `{Test}`) |

### Priority 3: readability (with the next touch of each file)

**Status 2026-11-10:**
- **#19, partly:** the `//` comment blocks directly above declarations are now `///` (679 lines, 47 files; hovers show them). Fields' trailing comments and the generated files are still `//`.
- **#20, partly:** `TcpStreamParser`, `LaserBannerScanner` (its `_UPPER` fields kept: the Python model harness reads them), `DintVector`. Open: typed literals in the older classes, unit suffixes in the math parameters, `TcpClient`'s `connect : Connect` field names.
- **#22, partly:** unused imports and dependencies removed (the laser scanner's `USING Siemens` / `System.BitAccess`, `axdev-types` in math, `@ax/system-data` in database). Open: one class per file.
- **#24, partly:** `RouteBook` eviction in AxUnit, `QueueMetricSend` through `TcpClientMailboxTest`. Open: `RobotCell` lockstep exists, but `PlantLine`'s link handling has no automated test.
- **#25:** fixed.
- **Open:** #21 (size constants named `CAPACITY`) and #23 (settings as public fields; `FindAt`'s counter).

**Status 2026-11-11:**
- **#20:** `TcpClient`'s OUC blocks are `connectJob` / `disconnectJob` / `sendJob` / `receiveJob` (no field differs from its type only in case); its commented-out old code is gone; literals typed in `TcpStreamParser`, the frame codec, the laser scanner, `plant_control`'s indexes and the `CAPACITY` constants. Unit suffixes on the math parameters: `RequiredGap(v0_mps, vf_mps, aMax_mps2)`, `InterpolateCrossing(t0_s, t1_s, gap0_m, gap1_m, threshold_m)`, `EvalSmoothstepProfile(v0_mps, vf_mps, aMax_mps2, t_s, a_mps2 =>, x_m =>)`.
- **#21:** fixed. `BUFFER_CAPACITY` / `PAYLOAD_CAPACITY` (sizes), `EYE_CAPACITY`, `TRACK_CAPACITY`, `MqttConnection.SUBSCRIBE_CAPACITY`; `ParcelDispatcher` keeps one `ARRAY OF TrackedParcel`. Open: `SectionProfiler`'s limits table is still written out by hand.
- **#22:** fixed. One class per file: filters.st, timing.st (removed), messaging.st, mqtt_client.st, tcp_client_lib.st, profile.st, clock.st and magic_frame_codec.st keep at most one class, plus their interfaces, types and functions.
- **#23:** fixed. Settings are marked `setting` in every library; a bad value written directly is harmless (a negative `RateLimiter` rate holds the value, tested; periods <= 0 are refused at run time). `ParcelTracker.FindAt` is a query; `ReportUnexpected` counts.
- **#9 / D1 and `ScanMonitor.Stats` (#23):** reviewed ([design/review-conveyor-line-scan-monitor.md](design/review-conveyor-line-scan-monitor.md)): `ScanMonitor` stays as it is; `ConveyorLine` is to be replaced by abstract `Conveyor` / `Equipment` classes in a network ([design/conveyor-network.md](design/conveyor-network.md), draft for review).
- **Buttons (2026-11-11, later):** the simulator now sends each button's final state (TRUE = pressed) and applies NO / NC itself; the generated contact constants and `ContactPressed` are gone, and the AX code reads the state only.
- **MQTT:** `MqttConnection` no longer subscribes again after a drop (Siemens' `MQTTClient` does it, see #10), subscribes earlier topics in `Configure`, and is tested against the broker on port 1883 (`MqttBrokerTest`).

| # | Rule | What |
|---|---|---|
| 19 | G3 | `///` on the public API of every library (convert the `//` headers) |
| 20 | G1 / G2 / F2 / F6 | Names and literals:<br>- PascalCase: `TcpStreamParser`, `LaserBannerScanner` and its fields, `MachineState` members;<br>- `IntVector` holds DINT: `DintVector`;<br>- `connect : Connect` differs from its type only in case;<br>- typed literals in the older classes;<br>- unit suffixes in `InterpolateCrossing` / `EvalSmoothstepProfile` |
| 21 | F1 / F4 | Size constants named `CAPACITY` (`MAX_EYES`, `MAX_TRACKED`, `BUFFER_LENGTH` as a size); `ParcelDispatcher`'s parallel arrays as a STRUCT array; `SectionProfiler`'s limits table derived from `BUCKETS` |
| 22 | G4 / G5 / I2 | One class per file (8 files hold two or more); unused `USING`s (kinematics.st, statistics.st, laser_banner_scanner.st) and dependencies (`axdev-types` in math, `@ax/system-data` in database) |
| 23 | B3 / B8 | Settings that are public fields not marked as settings; `ParcelTracker.FindAt` (a query) changes a counter |
| 24 | H1 | Tests still missing: `RobotCell` (AxUnit), `RouteBook` eviction (AxUnit), `QueueMetricSend`, `MqttConnection` (needs a transport seam), START with E-stop held (with #1) |
| 25 | - | Stale text: records.st mentions `VectorBase`; tcp_client_lib.st line 6 reads "123A generic ..."; sim_io_test.st points to `src/demo/sim_exchange/sim_io.st` (the laser scanner test's path is fixed) |

## Not covered

- **The real compiler and the PLC:** `apax build` / `apax test` need a
  renewed licence.
- **Measured scan cost:** `SectionProfiler` on PLCSIM.
- **The plant's real design:** the simulator's layout is a test fixture
  ([architecture-plan.md](architecture-plan.md), decision 8).
