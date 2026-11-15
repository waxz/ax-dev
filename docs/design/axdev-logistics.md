# axdev-logistics: design

`AxDev.Logistics`, the domain library of the workspace:
[libs/axdev-logistics](../../libs/axdev-logistics). It follows the template and the
safety principles S1-S8 of [README.md](README.md).

## 1. Purpose and scope

The building blocks of a warehouse conveyor line, with no plant layout:
- equipment modules: belts, photo-eyes, stoppers, turntables, elevators,
  transfers, robot cells, chutes;
- routing: barcode reads to destinations, diverters;
- supervision: one conveyor line under its panel (`ConveyorLine`), an
  operator station (`ControlBox`), alarms;
- tracking and measuring: belt travel, parcel positions, the laser banner
  dimensioner, merge synchronisation.

It is **not**:
- a plant: the layout, the I/O and the task structure belong to the
  application ([warehouse-line.md](warehouse-line.md));
- safety code. E-stop, guard doors and the safety relay are hardware safety
  circuits. This library only takes their status as an input (a `stop` level,
  an `emergency_stop` flag) and must never be the only protection.

The equipment, routing and supervision classes were ported one to one from the
conveyor simulator's own PLC program (`python_sim/plc_logic.py`). The older
classes in `src/` predate that port.

## 2. Place in the system

| | |
|---|---|
| Layer | Domain (above Foundation, Services) |
| Depends on | `axdev-types` (`Status`, `EquipmentState`, `IEquipment`, `Handle`, `Alarm`), `axdev-math` (encoder and kinematics helpers), `axdev-algorithm`, `axdev-schedule` (`OnDelay`, `Pwm`), `axdev-database` (`WordVector`); `@ax/system-math`, `@ax/system-bitaccess` ([apax.yml](../../libs/axdev-logistics/apax.yml)) |
| Used by | `apps/warehouse-line`: `ControlBox` in the `Machine` program; `ConveyorLine`, `BeltDrive`, the equipment and routing classes in `PlantControl` |
| Not used by the app | `AlarmList`, `BeltTracker`, `ParcelTracker`, `ParcelDispatcher`, `LaserBannerScanner`, `ConveyorSyncController`, `Chute`, `PhotoEye` |

No PROGRAM, CONFIGURATION, globals or I/O. Time comes in as `now_ns`.

## 3. Structure

| File | Class / type | Responsibility |
|---|---|---|
| [equipment/equipment_module.st](../../libs/axdev-logistics/src/equipment/equipment_module.st) | `EquipmentModule` (implements `IEquipment`) | The shared life: Stopped / Running / Faulted, `Start`, `Stop`, `Reset`, `Fault(code)`, `Tick(now_ns)`. Not `ABSTRACT`: AX requires an abstract method, and every module's `Update` has its own inputs |
| [equipment/belt_drive.st](../../libs/axdev-logistics/src/equipment/belt_drive.st) | `BeltDrive` | Speed output (signed, VFD run/reverse/magnitude, or Hz), optional ramp |
| [equipment/photo_eye.st](../../libs/axdev-logistics/src/equipment/photo_eye.st) | `PhotoEye` | Blocked, edges, count, debounce. Not an `EquipmentModule` |
| [equipment/stopper.st](../../libs/axdev-logistics/src/equipment/stopper.st) | `Stopper` | Holds `HoldTime_ns`, releases `ReleaseTime_ns` |
| [equipment/turntable.st](../../libs/axdev-logistics/src/equipment/turntable.st) | `Turntable` | Load / turn / unload cycle: `TargetIndex`, `RunBelt` |
| [equipment/elevator.st](../../libs/axdev-logistics/src/equipment/elevator.st) | `Elevator` | Load / lift / unload cycle: `TargetLevel`, `RunBelt` |
| [equipment/pallet_transfer.st](../../libs/axdev-logistics/src/equipment/pallet_transfer.st) | `PalletTransfer` | `Lift` once a pallet is centred, until it has left |
| [equipment/robot_cell.st](../../libs/axdev-logistics/src/equipment/robot_cell.st) | `RobotCell` | `Enable`, `Hold`, `StartCycle`, `FaultReset` for a robot with its own controller |
| [equipment/chute.st](../../libs/axdev-logistics/src/equipment/chute.st) | `Chute` | `Empty` after the bin has been full `SwapTime_ns` |
| [routing/routes.st](../../libs/axdev-logistics/src/routing/routes.st) | `IRouteBook`, `RouteRecord` | Code to destination interface |
| [routing/route_book.st](../../libs/axdev-logistics/src/routing/route_book.st) | `RouteBook` | 1024 codes; the oldest forgotten (`Forgotten`) |
| [routing/route_table.st](../../libs/axdev-logistics/src/routing/route_table.st), [code_queue.st](../../libs/axdev-logistics/src/routing/code_queue.st) | `RouteTable`, `CodeQueue` | Generated containers (`CAPACITY` 1024) |
| [routing/barcode_scanner.st](../../libs/axdev-logistics/src/routing/barcode_scanner.st) | `BarcodeScanner` | Books each new read in the route book |
| [routing/diverter.st](../../libs/axdev-logistics/src/routing/diverter.st) | `Diverter` | `Divert` while the code in its zone is booked to its `Destination` |
| [supervision/conveyor_line.st](../../libs/axdev-logistics/src/supervision/conveyor_line.st) | `ConveyorLine` | One line: `Sense`, `Command`, `Merge`; jam, drive fault, stop, feeder hold |
| [control_box.st](../../libs/axdev-logistics/src/control_box.st) | `ControlBox`, `MachineState` | Operator station: buttons and E-stop to one state, lamps, buzzer |
| [alarms.st](../../libs/axdev-logistics/src/alarms.st) | `AlarmList` | Alarms by (code, source); `CAPACITY` 32 |
| [belt_tracker.st](../../libs/axdev-logistics/src/belt_tracker.st) | `BeltTracker` | Belt speed and travel from encoder, rpm or speed |
| [parcels.st](../../libs/axdev-logistics/src/parcels.st) | `ParcelState`, `ParcelRecord`, `ParcelRequest` | Types |
| [parcel_tracker.st](../../libs/axdev-logistics/src/parcel_tracker.st), [parcel_table.st](../../libs/axdev-logistics/src/parcel_table.st) | `ParcelTracker`, `ParcelTable` (generated, `CAPACITY` 256) | Parcel positions as belt travel since last seen |
| [parcel_dispatcher.st](../../libs/axdev-logistics/src/parcel_dispatcher.st), [parcel_request_vector.st](../../libs/axdev-logistics/src/parcel_request_vector.st) | `ParcelDispatcher`, `ParcelRequestVector` (generated, `CAPACITY` 32) | Request queue and an 8-slot tracking table |
| [laser_banner_scanner.st](../../libs/axdev-logistics/src/laser_banner_scanner.st) | `LaserBannerScanner` | Parcel width, length and centre from up to 64 beams |
| [conveyor_sync_controller.st](../../libs/axdev-logistics/src/conveyor_sync_controller.st) | `ConveyorSyncController` | Velocity command to synchronise a belt to a target slot |

## 4. Contracts

**`IEquipment` / `EquipmentModule`:**
- `Start`: Running, `Ok`; `Invalid` while Faulted (nothing changes).
- `Stop`: Stopped, `Ok`; a Faulted module stays Faulted.
- `Reset`: Faulted to Stopped and `FaultCode := 0`; never to Running.
- `Fault(code)`: Faulted; the first code is kept until `Reset`, `Faults` counts.
- `State`, `IsRunning`, `StateSince_ns`, `TimeInState_ns`.

**`ConveyorLine`**, three phases per scan, each for all lines before the next:
1. `Sense(eyes, eyeCount, driveFault, now_ns)`: clears `ResetPulse`, counts edges, detects jams, takes the drive fault.
2. `Command(start, stop, reset, feedsRunning)`: `start` and `reset` act on their rising edge; `stop` is a level.
3. `Merge(feedsMoving, atMerge, mergeBusy)`: feeders only.

`Moving() = Running AND NOT Jammed AND NOT Faulted AND NOT Holding`. The
caller runs the line's belts from `Moving()`; nothing in the class writes an
output. `ResetPulse` is TRUE for one scan only if `Sense` is called before
`Command` every scan.

**`ControlBox.Configure(holdFor_ns) : Status`** sets `HoldTime_ns` (`Invalid`
for `<= 0`). **`ControlBox.Update(start, stop, emergency_stop, reset, now_ns, led_*, buzz_error)`:**
`emergency_stop` is TRUE when the E-stop is active. A caller reading a
"circuit OK" status inverts it (as `Machine` does: `NOT EStopOk`); buttons
arrive pressed = TRUE from the simulator, whatever their wiring. `State` is the result. The class drives lamps only.

**Units and time:** `now_ns` is LINT nanoseconds, one clock read per scan,
passed down. Speeds are m/s (REAL, LREAL in `BeltTracker` and
`ConveyorSyncController`), distances m, frequencies Hz. Every module derives
its own step from consecutive `now_ns` values and treats a step `<= 0` as 0
(`EquipmentModule.Tick`, `LaserBannerScanner.Scan`,
`ParcelDispatcher.Update`) or counts it (`BeltTracker.BadSteps`).

**Capacities:** see section 7.

**Callers must:**
- call each module's `Update` exactly once per scan, with the scan's `now_ns`;
- call `Start` / `Stop` from their own supervision. No module starts itself;
- call `Configure` (where it exists) before use and check its `Status`.

## 5. Behaviour

All per-scan methods are O(1), except: `ConveyorLine.Sense` O(eyes, at most
16); `LaserBannerScanner.Scan` O(8 bytes); `AlarmList` O(32);
`ParcelTracker.FindAt` O(parcels, at most 256); `ParcelDispatcher.Update`
O(32 + 8); `RouteBook.Learn` O(n) for a new code, O(log n) otherwise (once
per read, not per scan).

**`EquipmentModule`:** `Stopped --Start--> Running --Stop--> Stopped`;
`any --Fault--> Faulted --Reset--> Stopped`. `Tick(now_ns)` sets `_dt_ns`
(0 on the first call or when time did not advance).

**Equipment behaviour while not Running** (the important case for safety):

| Module | Outputs while Stopped / Faulted | Internal cycle while stopped |
|---|---|---|
| `BeltDrive` | `Run := FALSE`; `Speed_mps` set to 0, or ramped to 0 at `Accel_mps2` | - |
| `Stopper` | `Release := FALSE` (up, holding) | Frozen: `Phase` and `_t_ns` kept; a `Releasing` phase resumes on Start |
| `Turntable` | `RunBelt := FALSE`; `TargetIndex` keeps its last value | Runs on feedback: timers and `_target` advance; `Cycles` counts only while Running |
| `Elevator` | `RunBelt := FALSE`; `TargetLevel` keeps its last value | Runs on feedback: `Phase`, timers, `Trips` advance |
| `PalletTransfer` | `Lift := FALSE` | - |
| `RobotCell` | `StartCycle := FALSE`; `Hold := TRUE`; `Enable` TRUE while Stopped, FALSE while Faulted; `FaultReset := robotFault AND resetRequest` | - |
| `Diverter` | `Divert := FALSE`; `CommandSpeed := 0` | `Unknown` still counted |
| `Chute` | Not gated: `Empty` follows the bin timer whatever the state | - |
| `BarcodeScanner` | No outputs; books reads whatever the state | - |

**`ConveyorLine`:**
- *Jam:* an eye blocked longer than `JamTime_ns` while `Moving()` and not
  `Waiting[i]` sets `Jammed`, `JamEye`, `Jams` and clears `Running`. The
  blocked time restarts while the line is not moving.
- *Eyes and time:* an `eyeCount` outside 0..`EYE_CAPACITY` or the array is
  clamped and counted (`BadEyeCounts`); eyes beyond the count are cleared.
  A `now_ns` earlier than the last call counts `TimeErrors` and restarts
  every eye's jam timer from now.
- *Drive fault:* a rising `driveFault` sets `Running := FALSE`. `Faulted`
  follows `driveFault` as a level (not latched).
- *STOP:* while `stop` is TRUE, `Running := FALSE` every scan, and a START
  edge is refused (`Refused`).
- *START edge:* clears a jam whose eye is clear, then sets `Running` unless
  stop, jam, fault or (feeder) the main line not running; otherwise
  `Refused`.
- *RESET edge:* clears a jam whose eye is clear, and sets `ResetPulse`.
- *Merge (feeders):* `Holding` while a parcel waits at the merge and the
  main line is not moving or its merge eye is busy; latched until both clear;
  `Yields` counts holds for a busy merge. A hold ends by itself: it is flow
  control, not a stop.

**`ControlBox`:** next state by priority each scan: E-stop, STOP, RESET
(held `HoldTime_ns`: state RESET; `StatusWords` cleared once, on entering
RESET), a fault word (ERROR, also while RESET is pressed but not yet held),
START held from STOP / RESET (AUTO). EMERGENCY_STOP and ERROR stay
until RESET is held; RESET returns to STOP when released. START and RESET
hold timers are fed `start AND NOT stop AND NOT emergency_stop` and
`reset AND NOT emergency_stop`, so a button held through a stop must be held
again afterwards.

**`LaserBannerScanner`:** a pass starts on the first blocked unmasked beam,
ends on the first scan with none. Length is belt travel during the pass,
width the widest single-scan cross-section. At the end: `_SHAPE_READY` (one
scan) or `_SHAPE_ERROR` (over `_MAX_WIDTH` / `_MAX_LENGTH`). A pass longer
than `2 * _MAX_LENGTH` sets `_SENSOR_ERROR`.

## 6. Failure modes and safety

**Where safety lives.** E-stop, guard doors and the safety relay are hardware
safety circuits. This library reads their status only. `ConveyorLine` sees
the E-stop as one more `stop` level; `ControlBox` as `emergency_stop`.
Neither can stop a drive that the safety circuit has not stopped, nor
release one that it has.

### Per equipment module

| Module | Safe state | Stopped by | Restart needs START (S3) | Fault | Stale or wrong input | Time going backwards |
|---|---|---|---|---|---|---|
| `EquipmentModule` (all) | Stopped (initial) | `Stop`, `Fault` | Yes: only `Start` makes it Running; `Reset` leaves it Stopped | Latched until `Reset`; `Start` refused (`Invalid`). Nothing in the library or the app calls `Fault` | - | `_dt_ns := 0`; `TimeInState_ns` can go negative |
| `BeltDrive` | `Run` FALSE, speed 0 | `Stop` / `Fault` (Run drops in the same `Update`) | Yes (via `Start`) | `driveFault` is only stored in `FaultInput`; the drive does not stop itself (by design: `ConveyorLine` does) | `Configure`: negative accel refused; `designSpeed` not range-checked, and 0 means 1 m/s | Ramp step 0 for that scan |
| `PhotoEye` | `Blocked` FALSE at start | - | - | - | `Invert` wrong reads every parcel inverted; negative debounce refused | Debounce waits until time passes the old stamp; `BlockedFor_ns` can be negative |
| `Stopper` | Up (`Release` FALSE) | Not Running | Yes; a release interrupted by Stop finishes after Start | Release FALSE | `occupied` taken as is | Timing pauses |
| `Turntable` | Belt off; target frozen | Not Running | Yes, but the cycle advanced while stopped, so the table may turn at once on Start | Belt off, target frozen | `index` not range-checked; `Configure` refuses negative or equal positions | Timers pause |
| `Elevator` | Belt off; target frozen | Not Running | As `Turntable` | As `Turntable` | `level` not range-checked; `Configure` as above | Timers pause |
| `PalletTransfer` | `Lift` FALSE | Not Running | Yes | `Lift` FALSE | - | No timing |
| `RobotCell` | `StartCycle` FALSE; `Hold` TRUE; `Enable` FALSE while Faulted | Not Running (no new cycle; `Hold` pauses the robot's program) | Yes for new cycles | `Enable` FALSE; `FaultReset` pulses on the line's RESET whatever the state | - | No timing |
| `Chute` | None: not gated by the state | Nothing | - | Ignored | - | Timer pauses |
| `Diverter` | `Divert` FALSE, `CommandSpeed` 0 | Not Running | Yes | `Divert` FALSE, `CommandSpeed` 0 | A code stuck in its zone keeps it firing while Running; `speed` not checked; NULL book refused | - |
| `BarcodeScanner` | No outputs | - | - | - | The first `Update` books a non-zero read counter seen at start-up; `Learn` failures counted in `LearnErrors` | - |

**What a STOP does not do.** `Turntable` and `Elevator` output a target
position, not a motion enable. On Stop the target is frozen, so a move
already commanded continues to that target under the axis's own control.
There is no halt output. `RobotCell` has a `Hold` output (TRUE while not
Running), which the app writes to `robot_1_hold`.

### `ConveyorLine`

- **Safe state:** `Running` FALSE (initial), so `Moving()` FALSE.
- **What stops it:**
  - a `stop` level (STOP, E-stop status, link loss as the app wires them): S2. The STOP level is now applied before START in `Command`, and a START edge while it is held is refused and counted (evaluation #1, fixed);
  - a new drive fault (`Sense`);
  - a jam (`Running` cleared, `Moving()` FALSE);
  - a feeder hold (`Holding`; resumes by itself).
- **Restart (S3):**
  - after STOP: a new START edge is needed. A START held through the stop does not count: `_startWas` is updated every scan;
  - after a drive fault: START, refused while `driveFault` is still present;
  - **after a jam: `Running` is cleared when the jam is detected, so RESET or START clears the jam (eye clear) and only START runs the line again (S3; evaluation #9, fixed). Test: `jam_until_reset_with_the_eye_clear`.**
  - after an E-stop: `ConveyorLine` does not latch it. When the E-stop status returns, a START edge alone restarts the line. RESET is not required by this class; any latching is the safety relay's.
- **Wrong input:**
  - `eyeCount` is clamped to 0..`EYE_CAPACITY` and to the array's size, and counted in `BadEyeCounts`;
  - if `eyeCount` shrinks between scans, eyes above it are cleared (no stale "blocked"), so a jam on such an eye can then be cleared.
- **Time going backwards:** counted in `TimeErrors`; every eye's jam timer
  restarts from the new time, so jams are detected again after
  `JamTime_ns`. A forward jump can raise a jam early (safe direction).
  Test: `bad_counts_and_time_going_back`.

### `ControlBox`

- **Safe state:** STOP (initial).
- **Stopped by:** `emergency_stop` (EMERGENCY_STOP, latched), `stop` (STOP, not latched), a fault word (ERROR, latched), a held RESET (RESET, then STOP).
- **Restart:** after E-stop or ERROR: RESET held 500 ms, release, then START held 500 ms (S3). Test: `e_stop_waits_for_reset`, `start_held_through_stop`.
- **Faults and RESET:** a fault word shows (ERROR) while RESET is pressed but not yet held; once held, `StatusWords` is cleared once, on entering RESET, so a fault raised while RESET is still held is kept. Test: `a_fault_shows_while_reset_is_pressed`.
- **Deviations:**
  - `Configure` refuses a hold time `<= 0`, but `HoldTime_ns` is still a writable public field: 0 or negative written directly makes START and RESET act at once;
  - `State` is only an output. In the app nothing moves on it ([warehouse-line.md](warehouse-line.md)).

### `ControlBox` and `ConveyorLine` overlap

Both turn START / STOP / RESET / E-stop into a run state, with different
rules:

| | `ControlBox` | `ConveyorLine` |
|---|---|---|
| START / RESET | Held `HoldTime_ns` | Rising edge |
| E-stop | Latched until RESET | A `stop` level; START alone after release |
| Faults | Status words, latched | Drive fault level; jam latched |
| Used by | `Machine` (station 1) | `PlantControl` (simulator plant) |

There is no single panel model yet. A real line must choose one.

### Other classes

- **`LaserBannerScanner`:**
  - `Set` refuses a bad beam count, pitch or limit;
  - `Scan` clamps a beam count written directly into the public field to 1..64 and counts it in `InvalidSettings` (evaluation #6, fixed; test `a_bad_beam_count_is_clamped`);
  - `_BEAM_BUFFER_DIST`, `_MAX_WIDTH`, `_MAX_LENGTH` are also public and not re-checked in `Scan`;
  - an input array shorter than 8 bytes reads the missing beams as clear;
  - a stuck beam raises `_SENSOR_ERROR` only while the belt moves;
  - a masked beam detects nothing until `Mask(FALSE)`.
- **`BeltTracker`:** `Configure` refuses `cpr <= 0` or `radius <= 0`; a step `<= 0` is counted (`BadSteps`) and ignored; the encoder counter's wrap is handled (`EncoderDelta`).
- **`ParcelTracker` / `ParcelTable`:** full refused (`Status#Full`, `DroppedInserts`); stale handles refused and counted (`StaleAccesses`).
- **`ParcelDispatcher`:** a full queue or table is counted (`DroppedRequestCount`, `DroppedTrackingCount`). The drain loop is bounded by the queue's 32 entries. A parcel on a belt running backwards is never retired.
- **`AlarmList`:** full refused (`Status#Full`, `Overflows`); unknown code `NotFound`.
- **`RouteBook`:** code 0 refused; when full, the oldest code is forgotten and counted (test `the_oldest_code_is_forgotten`); if `_order.PushBack` ever fails, the code is removed again and `Learn` returns `Full`.
- **`ConveyorSyncController`:** `maxAccel` is not validated, and `vCmd` is not limited. The caller must clamp the command. A backwards step is not handled: `step` goes negative into `InterpolateCrossing`.

### S-principles kept

| | Kept | Not kept |
|---|---|---|
| S1 | Every module starts Stopped with outputs off (`RobotCell.Hold` TRUE) | `BeltDrive` default design speed 1 m/s; `Chute` ungated |
| S2 | `ConveyorLine` STOP level; equipment off while not Running | Turntable / elevator targets not halted |
| S3 | `EquipmentModule.Reset` never starts; `ConveyorLine` after STOP, a jam and a drive fault needs START | E-stop not latched in `ConveyorLine` (START restarts once released; `ControlBox` latches until RESET) |
| S4 | `Configure` / `Set` refuse bad settings; containers refuse and count; `eyeCount` clamped and counted | Positions, speeds, sync gains unchecked |
| S5 | `BarcodeScanner` acts on read-counter changes only | First counter seen is booked |
| S6 | Bounded per-scan cost; `now_ns` passed in | - |
| S7 | Counters: `Refused`, `Jams`, `BadEyeCounts`, `TimeErrors`, `Faults`, `LearnErrors`, `InvalidSettings`, `BadSteps`, drops | `FaultCode` never set by the app |
| S8 | Tests for STOP priority, refused START, jam clear, bad eye count and time going back, beam clamp, E-stop latch, robot hold | See section 8 |

**Deliberately not done:**
- no safety function;
- no drive-fault handling inside `BeltDrive`;
- no automatic restart after a feeder hold is treated as a stop (it is flow control).

## 7. Configuration and limits

| Setting | Class | Default | Valid range (checked by) |
|---|---|---|---|
| `JamTime_ns`, `IsFeeder` | `ConveyorLine` | 5 s, FALSE | `> 0` (`Configure`) |
| `Waiting[i]` | `ConveyorLine` | all FALSE | public field, unchecked |
| `EYE_CAPACITY` | `ConveyorLine` | 16 | constant |
| `Design_mps`, `Accel_mps2` | `BeltDrive` | 1.0, 0 (no ramp) | accel `>= 0`; design speed any, 0 means 1.0 (`Configure`) |
| `SpeedPerHz` | `BeltDrive` | 0 (not in Hz) | `> 0` (`ConfigureFrequency`) |
| `Invert`, `Debounce_ns` | `PhotoEye` | FALSE, 0 | debounce `>= 0` |
| `HoldTime_ns`, `ReleaseTime_ns` | `Stopper` | 2 s, 1 s | `>= 0` |
| `AutoFrom`, `AutoTo` | `Turntable`, `Elevator` | 0, 1 | `>= 0`, different |
| `LoadedTime_ns`, `EmptyTime_ns` | `Turntable` / `Elevator` | 0.3 s / 0.5 s; 0.5 s / 0.5 s | public fields, unchecked |
| `SwapTime_ns` | `Chute` | 5 s | public field, unchecked |
| `ProgramNumber` | `RobotCell` | 1 | unchecked |
| `Destination`, `Speed_mps` | `Diverter` | 0, 1.0 | book not NULL; rest unchecked |
| `HoldTime_ns` | `ControlBox` | 0.5 s | `> 0` (`Configure`; field also writable) |
| `CountsPerRev`, `WheelRadius_m` | `BeltTracker` | 1024, 0.05 m | both `> 0` |
| Beam count, pitch, limits | `LaserBannerScanner` | 32, 0.03 m, 0.8 m, 1.4 m | 1..64, `> 0` (`Set`); count clamped in `Scan` |
| `KP` | `ConveyorSyncController` | 8.0 | constant |

| Capacity | Value |
|---|---|
| `AlarmList.CAPACITY` | 32 |
| `ParcelTable.CAPACITY` | 256 |
| `RouteTable.CAPACITY`, `CodeQueue.CAPACITY` | 1024 |
| `ParcelRequestVector.CAPACITY` | 32 |
| `ParcelDispatcher.TRACK_CAPACITY` | 8 (`TRACK_LENGTH` 5 m) |
| `LaserBannerScanner.MAX_BEAM_NUM` | 64 (8 bytes) |

## 8. Verification

**AxUnit** ([test/](../../libs/axdev-logistics/test)), run in Python by
`python tools/st_sim_tests.py libs/axdev-logistics`; `apax test` needs a
licence:
- [equipment_test.st](../../libs/axdev-logistics/test/equipment_test.st):
  - `start_fault_reset` (Start refused while Faulted, Stop keeps the fault, Reset to Stopped);
  - `stopper_holds_then_releases`, `belt_drive_ramps`, `photo_eye_invert_and_debounce`, `turntable_cycle`, `elevator_cycle`, `transfer_and_chute`, `robot_holds_while_stopped` (`Hold` while stopped, `Enable` FALSE when faulted);
  - routing: `read_then_divert`, `the_oldest_code_is_forgotten` (`RouteBook` eviction);
  - `ConveyorLine`: `jam_until_reset_with_the_eye_clear`, `start_is_refused_while_stop_is_held`, `feeder_holds_at_the_merge`, `bad_counts_and_time_going_back` (`BadEyeCounts`, cleared eyes, `TimeErrors`, jam timing after the clock went back).
- [laser_banner_scanner_test.st](../../libs/axdev-logistics/test/laser_banner_scanner_test.st): `measures_from_bytes`, `set_takes_the_beam_count`, `mask_and_unmask`, `width_limit`, `a_bad_beam_count_is_clamped`.
- [logistics_test.st](../../libs/axdev-logistics/test/logistics_test.st): `BeltTracker` (2), `ParcelTracker` (1), `AlarmList` (2), `ControlBox` (`start_fault_stop`, `start_held_through_stop`, `e_stop_waits_for_reset`, `a_fault_shows_while_reset_is_pressed`), `ParcelDispatcher` (3), `ConveyorSyncController` (1).

**Lockstep:** [tools/test_logistics_equipment.py](../../tools/test_logistics_equipment.py)
drives each equipment module, `RouteBook` and `ConveyorLine` with random
feedback, buttons and faults against [tools/logistics_models.py](../../tools/logistics_models.py)
(the simulator's program in integer ns, with STOP changed to a level) and
compares every output. [tools/test_laser_banner_scanner.py](../../tools/test_laser_banner_scanner.py)
checks the scanner against rotated parcels.

**Not covered:**
- time going backwards for the equipment modules (only `BeltTracker`'s zero step and `ConveyorLine` are tested);
- the `ConveyorLine` E-stop-release restart;
- `Diverter` outputs while stopped;
- `ConveyorSyncController` limits;
- the lockstep model confirms equivalence with the simulator's program, not that the program is safe.

## 9. Open issues

From [code-evaluation.md](../code-evaluation.md). Priority 1 items #1 and #6
are fixed, and #13, #14, #16, #24 and #25 since.

| # | Issue |
|---|---|
| 9 | *(The jam part is fixed: START is needed.)* `ConveyorLine` keeps its BOOL flags until the network design ([conveyor-network.md](conveyor-network.md), draft for review) replaces it |
| 13 | *(Fixed.)* `BarcodeScanner` counts `LearnErrors`; `RouteBook` checks `_order.PushBack` |
| 14 | *(Fixed.)* `Turntable` counts `Cycles` only while Running; `RobotCell` has `Hold`, and `Enable` is FALSE while Faulted |
| 16 | *(Fixed.)* The generated headers say "never edit by hand; regenerate (--capacity sets CAPACITY)" |
| 19 | Partly fixed: most classes carry `///`; the generated containers do not |
| 20 | *(`Laser_Banner_Scanner` is now `LaserBannerScanner`; its literals are typed.)* Its `_UPPER` fields stay (the Python model harness reads them), and so do the `MachineState` members |
| 21 | *(Fixed.)* `ConveyorLine.EYE_CAPACITY`, `ParcelDispatcher.TRACK_CAPACITY` (were `MAX_EYES`, `MAX_TRACKED`); the dispatcher's six parallel arrays are one `ARRAY OF TrackedParcel` |
| 22 | *(Fixed.)* Unused `USING` in laser_banner_scanner.st |
| 23 | *(Fixed.)* The laser scanner's settings are marked `setting (Set)`; `FindAt` is a query, a photo-eye that saw an unexpected parcel calls `ReportUnexpected` |
| 24 | *(Fixed.)* `robot_holds_while_stopped`, `the_oldest_code_is_forgotten` |
| 25 | *(Fixed.)* The laser scanner test's comment points to `src/laser_banner_scanner.st` |

**Found while writing this document (not in the evaluation):**
- `ConveyorLine` does not latch the E-stop. START alone restarts after the status returns.
- `Turntable` / `Elevator`: Stop freezes the target but does not halt a move in progress (no halt output). Their cycle also advances while stopped, so they can move at once on Start.
- `Diverter.CommandSpeed` stayed at `Speed_mps` while stopped: fixed, it is 0 while not Running.
- `Chute` ignores Start / Stop / Faulted entirely.
- `BeltDrive.Configure(designSpeed := 0)` means 1 m/s, not stopped, and no design speed is range-checked.
- `ControlBox`: fixed: a fault shows while RESET is pressed, faults are cleared once on entering RESET, and `Configure` checks the hold time (the field stays writable).
- `ConveyorLine.Sense`: fixed: a bad `eyeCount` is counted (`BadEyeCounts`), eyes dropped from the count are cleared, and time going back is counted (`TimeErrors`).
- `ConveyorSyncController`: `maxAccel` is not validated, `vCmd` is not limited, and a backwards step is not handled.
- Nothing calls `EquipmentModule.Fault` outside the tests, so the Faulted state and `FaultCode` are unused in the application.
