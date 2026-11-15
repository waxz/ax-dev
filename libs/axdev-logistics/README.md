# axdev-logistics

`AxDev.Logistics`: The building blocks of a warehouse logistics line. No plant layout: that is the application's.

## Which to use

The library holds two generations. **A new line uses the network design**
(`src/network`, docs/design/conveyor-network.md): the rest is kept for its
own tests and for `apps/warehouse-line`.

| For | Use (`src/network`) | Not (older) |
|---|---|---|
| a belt's travel and drive | `ContinuousCarrier` (`SetDriveFeedback`, `Sense`, `Act`; `ICarrierScan` to hold carriers in one list) | `BeltTracker`, `BeltDrive` |
| eyes on a carrier | `ContinuousCarrier.AddEye(..., eye := EYE_X)` (the number named, not the call order) | `PhotoEye` |
| loads and their places | `LoadManager`, `Induct` (keep a slot with its `Id`: `IsLoad`) | `ParcelTracker`, `ParcelTable` |
| a laser banner | `BannerGauge`; at a joint `BannerGate` | `LaserBannerScanner` |
| the topology | `Network` (`Add`, `Connect`, `Check`) | `ConveyorLine` |
| routing | the program's policy: `LoadManager.SetRoute`, a diverter carrier's `ActiveOutlet` | `RouteBook`, `Diverter`, `BarcodeScanner` |
| a side induction's slot | `InductionController`, `SlotExchange` | `ParcelDispatcher`, `ParcelRequestVector` |
| syncing a belt to a slot | (design 4.8, plan 3a.4: not built yet) | `ConveyorSyncController` |
| a zone, a panel | `Zone`, `ControlPanel` | `ControlBox` |

The older classes say so in their first comment line (LEGACY).

## API

| Item | What | Cost |
|---|---|---|
| `BeltTracker` | A belt's `Speed_mps` and `Travel_m` from its encoder (`UpdateFromEncoder(counts, now)`, wrap-safe), drive rpm or speed (`UpdateFromSpeed`, trapezoid integration); `Configure(cpr, radius) : Status` (both > 0) | O(1) |
| `ParcelTracker` | Parcels on its own `ParcelTable` (generated, `CAPACITY` 256): `Induct`, `PositionOf(handle, beltTravel, position_m =>) : Status` = origin + belt travel since, `Resync` at a photo-eye, `FindAt(position, tolerance)`, `Leave`, `Get`, `Count()` | O(1); FindAt O(n) |
| `ParcelRecord`, `ParcelState`, `ParcelRequest` | Id, size, barcode, destination, belt, origin, offset, state, induct time | |
| `AlarmList` | Alarms with code and text: `Raise(code, level, source, text, now)`, `Clear`, `Acknowledge`, `AcknowledgeAll`, `IsActive`; `Items[0..Count-1]`, `ActiveCount`, `UnacknowledgedCount`, `Highest`, `Overflows`; `CAPACITY` 32 | O(CAPACITY) |
| `ControlBox` | An operator station: START / STOP / RESET / E-stop to lamps and buzzer; START and RESET held `HoldTime_ns`. One state (`MachineState`, `StateSince_ns`): E-stop and faults latch until RESET is held | O(1) |
| `LaserBannerScanner` | Parcel dimensions from a laser banner's beams (up to 64): `Set(...) : Status` (refuses, never clamps), `UpdateBeams(beltVel, now_ns, beams)` | O(bytes) |
| `ConveyorSyncController` | Merge / sync a belt to a target slot (smoothstep profile, P feedback): `Update(now_ns, ...)` | O(1) |
| `ParcelDispatcher`, `ParcelRequestVector` (generated vector) | A request queue from scanners and a small tracking table: `SubmitRequest`, `Update(beltVel, now_ns)` | O(MAX) |

### Equipment, routing and lines (`src/equipment`, `src/routing`, `src/supervision`)

Ported one-to-one from the conveyor simulator's own PLC program
(`python_sim/plc_logic.py` and its helpers), and tested in lockstep with it
(`tools/test_logistics_equipment.py`: `tools/logistics_models.py` is that
program in integer ns).

| Item | What | Cost |
|---|---|---|
| `EquipmentModule` | The base of every module: `IEquipment` (`Start`, `Stop`, `Reset`, `State`), `Fault(code)`, `IsRunning`, `StateSince_ns`, `TimeInState_ns`, `FaultCode`; `Tick(now_ns)` gives a scan's step | O(1) |
| `BeltDrive` | Signed speed, or run / reverse / magnitude (VFD), at its design speed while Running; optional ramp (`Configure(designSpeed, accel)`) | O(1) |
| `PhotoEye` | `Blocked` (invert for light-on outputs, optional debounce), `Rising` / `Falling`, `Count`, `BlockedFor_ns` | O(1) |
| `Stopper` | Holds what arrives `HoldTime_ns` (2 s), lowers `ReleaseTime_ns` (1 s) | O(1) |
| `Turntable`, `Elevator` | Load at `AutoFrom` (belt runs until loaded), move to `AutoTo`, unload (until empty), back: `TargetIndex` / `TargetLevel`, `RunBelt` | O(1) |
| `PalletTransfer` | `Lift` once a pallet is centred, until it has left | O(1) |
| `RobotCell` | `StartCycle` when a part waits and the place point is ready; `FaultReset` with the line's reset | O(1) |
| `Chute` | `Empty` the bin `SwapTime_ns` (5 s) after it filled | O(1) |
| `IRouteBook`, `RouteBook` | Code to destination (`Learn`, `DestinationOf`); 1024 codes (`RouteTable`, `CodeQueue`, generated), the oldest forgotten (`Forgotten`) | O(log n); a new code O(n) |
| `BarcodeScanner` | Each new read (read counter changed) books its code's destination | O(log n) |
| `Diverter` | `Divert` while the code in its zone is booked to its `Destination`; `CommandSpeed`, `CommandAngle` (0); `Unknown` codes counted | O(log n) |
| `ConveyorLine` | One line under its panel, in three phases a scan over all lines: `Sense(eyes, eyeCount, driveFault, now)` (counts, jam: an eye blocked > `JamTime_ns` while moving; a new drive fault stops it), `Command(start, stop, reset, feedsRunning)` (a jam clears only with its eye clear; a feeder starts only with its main line running), `Merge(feedsMoving, atMerge, mergeBusy)` (a feeder holds at the merge, latched); `Moving()`, `ResetPulse`, `Waiting[]` (eyes where parcels wait on purpose); up to 16 eyes | O(eyes) |

### The conveyor network (`src/network`)

The plant as a network of carriers along which loads are tracked (design
[conveyor-network.md](../../docs/design/conveyor-network.md)). Where each
file is, and how an application uses them, step by step:
[docs/network-code-guide.md](../../docs/network-code-guide.md).

| Item | What | Cost |
|---|---|---|
| `ConveyorPath`, `Point3Of` (`geometry.st`) | A carrier's path: one line or one arc (`AddLine` / `AddArc`, set once); `Length_um` | O(1) |
| `Network`, `ICarrier` (`network.st`) | The topology: `Add`, `Connect`, `Check` once; `Downstream`, `DownstreamInlet`, `CarrierRef` | O(1); Check O(carriers) |
| `ContinuousCarrier`, `CarrierEye` (`carrier.st`) | A belt, roller, chute or diverter: path, ports (`PlaceInlet` / `PlaceOutlet` on its edges), eyes (`AddEye`), `Width_m`, one drive; `Sense(now)` then `Act(permit)`; `Run`, `SpeedCommand_mps`, `ActiveOutlet` (written by the program's policy) | O(eyes) |
| `LoadManager`, `Induct` (`loads.st`) | Loads riding on their carriers' travel, handed over along the links (`Advance`), archived in a sink; for the policy: `Leading`, `Trailing`, `Get`, `SetRoute`, `SetDestination` | O(LOAD_CAPACITY) |
| `Zone`, `ControlPanel` (`zone.st`) | Start / stop / reset for a group of carriers (STOP wins, no restart by RESET); the panel's lamps and buzzer | O(members) |

Routing is the application's policy code, not the library's: see the
sorting demo, `test/sort_demo.st` (`SortDemo.Policy`).

Not ported: the simulator program's frequency-commanded belts (they need the
drive train's data) and its one-button toggle panel.

A parcel's position is not updated every scan: it is its belt's travel
since it was last seen, plus where it was seen. Tracking costs nothing per
scan, whatever the number of parcels.

## Use

In a project of the workspace, add it to `apax.yml` (`dependencies:`), then
`apax install` (or `apax deps_offline` at the root):

```yaml
dependencies:
  axdev-logistics: ^0.1.0
```

```st
USING AxDev.Logistics;
```

## Test

```powershell
python tools/st_sim_tests.py libs/axdev-logistics     # in Python, no licence
cd libs/axdev-logistics; apax test                    # on the compiler (licence)
```

Conventions (all axdev libraries): no PROGRAM, CONFIGURATION, I/O or
globals; time comes in as `now_ns` (LINT, ns); sizes are a class's `CAPACITY`
constant; per-scan methods are bounded (costs below). See
[docs/architecture-plan.md](../../docs/architecture-plan.md).
