# The conveyor network in AX code: where it is and how to use it

A guide for the PLC programmer who reads, uses or extends the conveyor
network code: which file holds what, which libraries an application needs,
and how a plant is written on them, step by step, with the merge demo
(`tests/plant-demo`) as the worked example.

Background, if needed:
- **Why it is built this way:** the design,
  [design/conveyor-network.md](design/conveyor-network.md), and its plan,
  [design/conveyor-network-plan.md](design/conveyor-network-plan.md).
- **How workspace libraries are installed and imported:**
  [workspace.md](workspace.md).
- **The rules the code follows:** [ax-design-guide.md](ax-design-guide.md)
  (rule IDs such as B5 or C2 below).

## Contents

1. [Where the code is](#1-where-the-code-is)
2. [How the pieces fit](#2-how-the-pieces-fit)
3. [The library: one file, one job](#3-the-library-one-file-one-job)
4. [Using it in an application](#4-using-it-in-an-application)
5. [Writing Configure: the plant, following the layout](#5-writing-configure-the-plant-following-the-layout)
6. [Every scan: the order](#6-every-scan-the-order)
7. [Routing: the program's policy code](#7-routing-the-programs-policy-code)
8. [The I/O: generated, never typed](#8-the-io-generated-never-typed)
9. [Checking it](#9-checking-it)
10. [A new plant, in steps](#10-a-new-plant-in-steps)

## 1. Where the code is

```
libs/axdev-logistics/                    the library AxDev.Logistics (a workspace library)
  src/network/
    geometry.st      Point3, Point3Of, SegmentKind, PathSegment, ConveyorPath   a carrier's path
    network.st       ICarrier, NetworkLink, NetworkProblem, Network              who feeds whom
    carrier.st       CarrierKind, EyeUse, PortPlace, CarrierEye, ContinuousCarrier   belts, chutes, diverters
    loads.st         TrackedLoad, LoadRecord, LoadManager, Induct                the loads, tracked
    zone.st          Zone, ControlPanel                                          start / stop / reset, lamps
  src/equipment/equipment_module.st      EquipmentModule (the one base: Start, Stop, Reset, Fault)
  test/
    network_test.st  paths and the network (AxUnit)
    carrier_test.st  eyes, travel, jam, ports, zone, panel, loads and routing (AxUnit)
    sort_demo.st     AxDev.Logistics.Demo.SortDemo: a complete small plant, routing as policy code

tests/plant-demo/                        the merge demo: an app on the simulator's merge_demo.json
  src/
    config.st        CONFIGURATION PlantDemoTest: one 10 ms task; the program's state as
                     VAR_GLOBAL (clock, link, line, Tags, ...), so a monitor names it plainly
    plant_demo.st    PROGRAM PlantDemoProgram: clock, exchange, tags, line (by VAR_EXTERNAL)
    plant_link.st    PlantLink: the TCP exchange with the simulator (connect, layout check, images)
    plant_frames.st  PlantFrames: payload -> tags -> line -> payload (for tests and other transports)
    merge_line.st    MergeLine: THE PLANT - 27 carriers, their links, the zone and the panel
    plant_io.st      GENERATED from the layout: Plant_Input / Plant_Output, their serializers,
                     Plant_Tags, ReadTags / WriteTags, SimIoContract (never edit)
  plant_tags.json    GENERATED: the tag table (name, address, comment) of the same layout
  test/merge_line_test.st   MergeLine on its tags (AxUnit)
  monitor/plant_demo.mon    what `apax run monplc` watches: the link, the zone, the chutes, the tags

libs/... the other workspace libraries the demo uses
  axdev-types          AxDev.Types: Status, EquipmentState, IEquipment
  axdev-schedule       AxDev.Schedule: HighResClock (the PLC's clock, read once per scan)
  axdev-communication  AxDev.Communication: TcpClient, TcpStreamParser, SoloSendState
  axdev-sim-exchange   AxDev.SimExchange: MagicFrameCodec (the simulator's frames), AnyBeamBlocked

tools/ (Python, no PLC and no licence needed)
  st_lsp.py            the AX language server from the command line (check, hover)
  st_sim.py            ST run in Python: AxUnit tests, a PROGRAM (its TCP blocks on real sockets)
  st_sim_tests.py      every project's AxUnit tests
  plant_topology.py    runs a plant's Configure, checks it, compares it with the layout, draws it
  test_plant_demo.py   the merge demo against the simulator: frames, TCP, physics
  sort_demo.py         the sorting demo against a small plant model
```

In the simulator's folder (`python_sim`), the layout and its tools:
- `merge_demo.json`: the layout, designed in its designer;
- `st_export.py`: writes `plant_io.st` and `plant_tags.json`;
- `ax_geometry.py`: every belt's path and every eye's position, as AX
  states them.

## 2. How the pieces fit

```
 CONFIGURATION PlantDemoTest  (config.st)
   TASK Main 10 ms -> PROGRAM PlantDemoProgram  (plant_demo.st)
                         |
     now := clock.NowNs()                          AxDev.Schedule.HighResClock: the time, once per scan (C2)
     link.Receive(now)        PlantLink            the input frame -> link.In : Plant_Input
     ReadTags(link.In, Tags)  plant_io.st          the frame -> the layout's tags (generated)
     line.Run(now, linkOk, Tags)  MergeLine        THE PLANT: tags in -> carriers -> tags out
     WriteTags(Tags, link.Out)    plant_io.st      the tags -> the output frame (generated)
     link.Send()              PlantLink            the layout check once, then the output frame
                         |
     MergeLine holds the library's objects:  Network, Zone, ControlPanel, ContinuousCarrier x 27
     (and, from step 2c: LoadManager, Induct, the routing policy)
```

Each layer knows only the one below it:
- **The program** reads the clock and wires the layers (A5). It holds no
  logic.
- **The exchange** (`PlantLink`) knows bytes and frames, not belts. On a
  real plant it is replaced by the PROFINET image; `PlantFrames` shows the
  same flow without TCP.
- **The plant** (`MergeLine`) knows the tags and the library, not the bytes.
  It is the application's only plant-specific class: the layout's topology,
  written by hand (review 2), and its policy code.
- **The library** (`AxDev.Logistics`) knows no plant (A1, A3). It has no
  PROGRAM, no I/O, no globals, and time comes in as `now_ns`.

## 3. The library: one file, one job

All in `NAMESPACE AxDev.Logistics`. Every per-scan method is bounded by a
class constant (C1).

### geometry.st: where a carrier is

| Item | What | Notes |
|---|---|---|
| `Point3Of(x_m, y_m, z_m) : Point3` | a point in the plant, metres | for writing paths in `Configure` |
| `ConveyorPath` | a carrier's path: **one** straight line or **one** arc | `AddLine(startPoint, endPoint)`, `AddArc(startPoint, endPoint, center, ccw)`: set once; a second call, a vertical line or unequal arc radii are refused (`Refused`). `Length_um`: what eyes and ports are placed along (0 = where loads enter) |

### network.st: who feeds whom

| Item | What | Notes |
|---|---|---|
| `ICarrier` | what the network and the loads need of a carrier: its number, ports, travel, `ConfigurationCheck` | 7 methods; `ContinuousCarrier` implements it |
| `Network` | the topology: `Add(carrier)` numbers it (1..), `Connect(fromCarrier, outlet, toCarrier, inlet)`, `Check()` once at the end | every refusal returns a `Status` and is counted. `Check` fails on an unlinked outlet or a carrier whose own check fails, and names the first one (`FirstProblem`, `FirstErrorCarrier`). `Downstream` / `DownstreamInlet` / `CarrierRef` are O(1). Capacities: 256 carriers, 512 links, 4 ports each |

### carrier.st: the conveyors

| Item | What | Notes |
|---|---|---|
| `CarrierKind` | `Belt`, `Roller`, `Chute` (no drive, a sink), `Stopper`, `Merge`, `Diverter` | a configuration, not a subclass |
| `EyeUse` | `Occupied`, `Jam` (blocked > `JamTime_ns` while moving: a fault), `Full` (a chute: `Indicator`), `Presence` | |
| `CarrierEye` | one IR eye: `Signal` in (TRUE = blocked); `State`, `Rose`, `Fell` out; the carrier's travel and time at the raw edge | a filter by travel (5 mm) and time (20 ms); flicker counted |
| `ContinuousCarrier` | a belt, roller, chute or diverter. **Settings:** `Kind`, `Path`, `Inlets` / `Outlets` (0 = a sink), `Width_m`, `DesignSpeed_mps`. **Setup:** `AddEye`, `PlaceInlet` / `PlaceOutlet` (a side port on its edge). **Per scan:** `Sense(now_ns)`, then `Act(permit)`. **Inputs, in plant units** (the program converts its drive's feedback with `AxDev.Math`'s per-mode functions and its own scales: design 3.4): `TravelStep_um` / `TravelStepValid` (position mode: `TravelFromCounts`), else `SpeedFeedback_mps` / `FeedbackValid` (velocity mode: `SpeedFromRpm`), else the command. **Outputs:** `Run`, `SpeedCommand_mps`, `Indicator`; a diverter's `ActiveOutlet` is written by the program's policy | extends `EquipmentModule` (`Start` / `Stop` / `Reset` / `State`), so a `Zone` drives it. `Travel_um`: the exact distance its surface moved (integer um, the scan's rounding carried); from the position feedback it needs no clock (plan 2c.0) |

### loads.st: the loads

| Item | What | Notes |
|---|---|---|
| `LoadManager` | a table of loads in process (64) and an archive of finished ones (128). A load rides on its carrier: its position = where it was placed + the carrier's travel since. **Every scan:** `Advance(network, now_ns)` hands each load over at its outlet, onto the next carrier or into a sink. **For the policy:** `Leading` / `Trailing(network, carrierId)` (the load nearest a carrier's end / start, and its distance), `Get`, `SetRoute`, `SetDestination` | O(64) per call. A load leaving a junction with no route, or one the junction does not have, takes outlet 0, counted |
| `Induct` | creates a load at an eye's leading edge; places it and measures its length at the trailing edge | one per induction eye |

### zone.st: start, stop, reset

| Item | What | Notes |
|---|---|---|
| `Zone` | carriers started and stopped together: `Add(carrier)`, every scan `Command(start, stop, reset, safetyOk)`; `Running` is the permit | STOP (and `safetyOk` FALSE) wins; a faulted member stops the zone; RESET never restarts; START and RESET on rising edges |
| `ControlPanel` | the panel's buttons in, lamps out: `RunLamp`, `FaultLamp` (blinking), `Buzzer` (until RESET); `Update(running, faulted, now_ns)` | |

## 4. Using it in an application

**1. Declare the libraries** in the app's `apax.yml`: every one whose names a
file uses (I2). From `tests/plant-demo/apax.yml`:

```yaml
dependencies:
  "@ax/system-serde": ^10.4.16          # the generated serializers
  "@ax/system-bitaccess": ^10.4.16
  "@ax/system-timer": ^10.4.16
  "@ax/simatic-communication": ^11.0.2  # the TCP blocks
  axdev-types: ^0.1.0
  axdev-communication: ^0.1.0
  axdev-sim-exchange: ^0.1.0
  axdev-logistics: ^0.1.0
  axdev-schedule: ^0.1.0
```

Then `apax install` in the app's folder, or `apax deps_offline` at the
workspace root without registry access ([workspace.md](workspace.md),
sections 4 and 9). A new library file needs a re-install before the
compiler and the language server see it.

**2. Import per file.** Each file has its own `USING`s, only the ones it
uses (G5). From `merge_line.st`:

```st
USING AxDev.Types;              // Status
USING AxDev.Logistics;          // Network, ContinuousCarrier, CarrierKind, EyeUse, Point3Of, Zone, ControlPanel
USING AxDev.SimExchange;        // AnyBeamBlocked
```

**3. Hold the objects in one plant class** (here `MergeLine`), one named
field per carrier, named as in the layout (`belt_2_a`). The monitor shows
`line.belt_2_a.Run`, and `plant_topology --layout` matches the carrier to
the layout's belt by that name.

**4. Put the program's state where a monitor finds it: CONFIGURATION
globals.** The objects live in `config.st` as `VAR_GLOBAL`; the program
reaches them by `VAR_EXTERNAL` and is the only one that writes them. From
`tests/plant-demo`:

```st
CONFIGURATION PlantDemoTest                     // config.st
    TASK Main(Interval := T#10ms, Priority := 1);
    PROGRAM P1 WITH Main : PlantDemoProgram;
    VAR_GLOBAL
        clock : HighResClock;
        link : PlantLink;
        line : MergeLine;
        Tags : Plant_Tags;
        Configured : Status := Status#NotConfigured;
        configureDone : BOOL := FALSE;
        now : LINT;
    END_VAR
END_CONFIGURATION

PROGRAM PlantDemoProgram                        // plant_demo.st
    VAR_EXTERNAL
        clock : HighResClock;
        link : PlantLink;
        // ... the same names and types, without initial values
    END_VAR
    ...
```

- **A monitor names a global plainly:** `link.LinkOk`, `line.zone.Running`,
  `line.belt_6.Jammed`, `Tags.chute_2_full` (a program's own variable would
  be `P1.link.LinkOk`). `monitor/plant_demo.mon` lists what to watch;
  `apax run monplc` attaches to the PLC with it.
- **The list is tested:** `tools/test_plant_demo.py` (the TCP test) watches
  every name in `plant_demo.mon` in the running program and fails on one it
  does not have, so a renamed field does not leave a stale monitor list.
- **Only the application has globals.** The libraries keep none (no
  PROGRAM, no I/O, no globals): a class gets what it needs as a parameter
  (`line.Run(now_ns, linkOk, tags)`). One program writes each global; a
  second task that needs one reads it, or gets its own.
- **The language server and `st_sim` see them**: `st_sim --run ... --watch
  link.LinkOk` resolves a dotted name on the program first, then on the
  CONFIGURATION's globals, as `apax mon` does.

## 5. Writing Configure: the plant, following the layout

`Configure` runs once (D3). It sets every carrier, links them, and checks
the whole network. If the check fails, `Run` does nothing (S1):
`Configured <> Status#Ok`.

```st
// a carrier: its path (from the layout), its eyes (distance along the path, um)
belt_2_a.Path.AddLine(startPoint := Point3Of(LREAL#-0.771281, LREAL#1.85, Z_M),
                      endPoint := Point3Of(LREAL#0.527757, LREAL#1.1, Z_M));
belt_2_a.AddEye(s_um := LINT#400000, use := EyeUse#Occupied);         // belt_2_induct
belt_2_a.AddEye(s_um := LINT#1500000, use := EyeUse#Presence);        // belt_2_gate (a banner)

// a carrier fed from its side: the inlet on its edge, at the angle loads arrive
infeed.Inlets := INT#4;
infeed.PlaceInlet(inlet := INT#1, s_um := LINT#2000000, lateral_m := REAL#0.25, relYaw_rad := REAL#-0.5235988);   // 30 deg

// a diverter: two outlets, the side one on its edge at 30 degrees
wheels.Kind := CarrierKind#Diverter;
wheels.Outlets := INT#2;
wheels.PlaceOutlet(outlet := INT#1, s_um := LINT#500000, lateral_m := REAL#-0.25, relYaw_rad := REAL#-0.5235988);

// a chute: a sink, no drive
chute1.Kind := CarrierKind#Chute;
chute1.Outlets := INT#0;

// the network: add every carrier, connect outlets to inlets, check once
network.Add(belt_2);   network.Add(infeed);   ...
network.Connect(fromCarrier := belt_2, outlet := INT#0, toCarrier := infeed, inlet := INT#1);
...
zone.Add(belt_2);   ...
Configured := network.Check();
```

**Where the numbers come from:**
- **The designer.** Select a belt; its property panel's "AX / PLC geometry"
  shows its start, end, heading and length, and **Copy ST** gives its
  `Path.AddLine` / `AddArc` and `Width_m`. For a cut belt (a merge or a
  branch) it uses the middles of its edges; ports can be set by hand there.
- **The whole layout at once:** in the simulator's folder,
  `python ax_geometry.py merge_demo.json --st out.st` writes every path,
  width and eye (`AddEye(s_um := ...)`), with notes on anything doubtful
  (an eye on a joint, a source after its eye).

The links, kinds, eye uses and ports are written by hand, following the
layout. The topology is the program's, never generated (review 2).

## 6. Every scan: the order

`MergeLine.Run(now_ns, linkOk, tags)`, the order every plant keeps (design
section 9; C6). Every carrier is registered once, in `MergeLine.List`:
`Put(carrier, speed, side)` gives it its design speed, adds it to the
network and the zone, and keeps it (an `ICarrierScan`: `Sense`, `Act`) in the
scan list with the side induction whose hold stops it and its drive's place
in the tag arrays (`ix.<belt>`, the generated `Plant_TagIndex`) - so Sense,
Act, `ReadDrives`, `WriteDrives` and `ShowLoads` are loops, and a new carrier
is one line there plus its geometry and links in `Configure`. The layout's
`axExport.tagArrays` (`belts`, `trackedLoads`) makes the generator emit those
kinds' tags as arrays of their wire STRUCTs (`Tags.beltVfdCommands[i]`,
`beltDriveFeedbacks`, `beltFreqCommands` / `Feedbacks` for a belt in Hz,
`trackedLoadCommands` / `Feedbacks`), indexed by the device's place in its
kind; every other tag stays a variable of its own (`Tags.panel_start`).

```
1. inputs     tags -> panel buttons, each eye's Signal (a banner: AnyBeamBlocked);
              each belt's drive feedback -> its carrier (ReadDrives: the counts moved x
              BELT_UM_PER_COUNT into TravelStep_um, its fault into DriveFault)
2. zone       zone.Command(start, stop OR estop, reset, safetyOk := relay ok AND linkOk)
3. sense      every carrier's Sense(now_ns): travel, eyes, jam, full  (a loop over the list)
4. loads      each IR eye's Induct (a load, its length), each gate's BannerGate (length, width,
              across, place), loads.Advance(network, now_ns)      (TrackLoads, step 2c.1b)
5. policy     the program's routing: SetRoute, a diverter's ActiveOutlet   (from step 2c)
6. act        every carrier's Act(permit := zone.Running AND NOT ChuteFull AND NOT its side
              induction's Hold), downstream first: the list backwards
7. panel      panel.Update(zone.Running, zone.Faulted, now_ns)
8. outputs    each carrier's Run and SpeedCommand_mps -> its tags (a Hz drive: speed x Hz per m/s);
              lamps, buzzer, the relay's reset, the diverter's command; the loads into the
              trackedLoads slots with the input's simHeartbeat (ShowLoads: drawn and checked
              by the simulator, sim_query.py tracking)
```

**Safe by default (D4):**
- A lost link (`linkOk` FALSE), the E-stop or the safety relay stop the
  zone like STOP.
- RESET never restarts; only a new START does.
- No carrier runs unless its zone permits it.

**A full chute holds the line** (`MergeLine.ChuteFull`). The demo's belts
carry loads without accumulating: running on with a full chute, a load
waits in front of it with the belts moving under it, its jam eye
(`chute_2_eye` on `belt_6`) stays blocked longer than `JamTime_ns` (3 s),
the carrier faults, the zone with it, and FAULT blinks. So while either
chute's full signal is on (`FullTime_ns := 0`: the simulator's signal is
already the bin's state), no carrier is permitted: nothing moves, a jam
timer counts only while moving, and nothing faults. The zone stays Running
(the RUN lamp blinks, 0.5 s on / 0.5 s off: held, not stopped; a stop - STOP, E-stop, the safety relay, the link lost for 1 s - turns it off, and only START runs the line again), and the line runs on by itself when the bin is emptied.
With routing (step 2c), the policy sends loads to the other chute instead,
and holds only when both are full.

**The link's heartbeat and watchdog, both ways** (the layout's
`LinkWatchdog`, tag names `watchdog_*`):

| Side | Sends | Watches | When it stands still |
|---|---|---|---|
| PLC (`SimHeartbeat` in `plant_link.st`, called in `PlantDemoProgram`) | `watchdog_plcHeartbeat`: +1 every scan | `watchdog_simHeartbeat` (+1 every simulation step) | 0.5 s (`Timeout_ns`): `MergeLine.PlantStalled`, the line **holds** like a full chute (nothing moves, no jam timed, RUN blinks) and runs on by itself when it moves |
| Simulator (`logistics.py`) | `watchdog_simHeartbeat` and `watchdog_plcAlive` | `watchdog_plcHeartbeat`, once it has moved | `timeoutMs` (1000 ms): every PLC command at rest (belts stop), HEALTH "PLC WATCHDOG", a `[WATCHDOG]` line; the PLC's commands apply again when it moves |

Frames that stop arriving altogether still trip the link's own watchdog
(`PlantLink`, 1 s): the line **stops** and needs START. The simulator's
heartbeat stands still while it is paused or stalls even though frames
keep coming, so a pause no longer times a jam on a load under an eye.

**Asking the running simulator** (no licence needed, unlike `apax mon`):
`python sim_query.py state` / `tags <names>` / `history <names>` /
`components <ids>` / `parcels` in `python_sim` - the simulator's state and
every PLC tag's live value as the simulator has it, from its query API on
127.0.0.1:8765 (the simulator's README).

**FAULT on: finding the cause.** In the merge demo only a jam faults the
line: a Jam eye (`infeed_jam` on `infeed`, `chute_2_eye` on `belt_6`,
`chute_1_eye` on `belt_7`) blocked for longer than `JamTime_ns` (3 s) while
its carrier is commanded to run. (`MergeLine` sets no `DriveFault`.) To see
which:
- on the PLC: `apax run monplc` shows `line.<carrier>.Jammed` and `JamEye`;
- in the simulator: F3 lists every eye blocked for over 1.5 s, red from 3 s,
  next to the FAULT lamp's state.

The 3 s are the PLC's CPU time, while the loads move in the simulator's
time. A simulator that stalls or falls behind real time (HEALTH in its
status bar, its F3 panel, `sim_stall.log`) holds a load under an eye
longer than the PLC expects. A stall over 1 s trips the link's watchdog
instead, which stops the line (RUN off) without a fault.

## 7. Routing: the program's policy code

The library carries loads; it never decides where they go (review 26). The
policy is a few lines of the application's code. It finds the load, sets
its route, and drives the diverter. From the sorting demo
(`libs/axdev-logistics/test/sort_demo.st`, `SortDemo.Policy`):

```st
// 1. decide: the next load to reach the wheels, once it is DECIDE_UM (1.5 m) before them
IF loads.Leading(network := network, carrierId := accumulation.CarrierId(), index => i, toEnd_um => d)
   AND d <= DECIDE_UM THEN
    loads.Get(index := i, load => load);
    IF load.Route < INT#0 THEN                                   // not decided yet
        IF load.Id MOD UDINT#2 = UDINT#0 THEN
            loads.SetRoute(index := i, outlet := CHUTE_EVEN);
        ELSE
            loads.SetRoute(index := i, outlet := CHUTE_ODD);
        END_IF;
    END_IF;
END_IF;
// 2. the wheels follow the load physically there (the last that applies wins):
//    the next load within SWITCH_UM (0.3 m); a load whose tail is still on them; the load on them
wheels.ActiveOutlet := CHUTE_ODD;
...
```

What to know:
- **The route is kept until the load leaves the junction.** Set it any time
  before; `Advance` uses it at the hand-over.
- **Outlet 0 is the safe way.** With no route, or a route the junction does
  not have, the load leaves by outlet 0, counted (`Defaulted`,
  `BadRoutes`) and marked on the load (`Issues`).
- **The distances are the program's constants** (`DECIDE_UM`, `SWITCH_UM`),
  chosen for the plant: the time the wheels need to turn, and the time the
  answer may take.

## 8. The I/O: generated, never typed

A plant's I/O is the layout's tags: one STRUCT `Plant_Tags`, a field per
signal, named after the component (`belt_2_a_run`, `belt_2_a_speed`,
`infeed_jam`, `panel_start`, ...).
- **Generated:** `plant_io.st` and `plant_tags.json` are generated from the
  layout by the simulator (`python st_export.py merge_demo.json`, its saved
  export settings), and checked byte for byte against the simulator
  (`python tools/check_sim_serde.py merge_demo.json`). Never edit them;
  re-export after changing the layout, and the layout check (the
  fingerprints in `SimIoContract`) reports a stale one at run time.
- **The plant class reads and writes only `Plant_Tags`.** On the simulator,
  `ReadTags` / `WriteTags` fill it from the TCP frames. On a real plant, the
  same tags are mapped to PROFINET, and the plant class does not change (A4).
- **Units:**
  - drives commanded in m/s get `SpeedCommand_mps`;
  - a frequency inverter gets Hz (`belt_2`: 35.36 Hz per m/s, from its drive
    train in the layout);
  - lamp modes are bytes (0 off, 1 on, 2 blink);
  - a laser banner is an `ARRAY OF BYTE` (`AnyBeamBlocked` for "anything
    there").

### Units: the AX code and the simulator

Every name carries its unit (`_um`, `_m`, `_mps`, `_ns`, `_rad`, `_Hz`);
the tags carry it in their comment (`plant_io.st`, `plant_tags.json`,
e.g. `div_1_commandAngle : REAL; // %QD112 [deg, added to the divert angle]`).

| Quantity | AX network library | Simulator, layout and tags | Where it is converted |
|---|---|---|---|
| Position along a carrier | `LINT` um (`s_um`, `Length_um`) | m | `ax_geometry.py` / `plant_geometry.py` (x 1 000 000, rounded once) |
| Coordinates, widths | m (`Point3Of`, `Width_m`, `lateral_m`) | m | none |
| Angles | **radians** (`relYaw_rad`; poses in `plant_geometry.py`) | **degrees** (`rotation`, `divertAngle`, `startAngle` / `endAngle`, turntable `angles`, tags `commandAngle`, `directionAngle`, `targetYaw`, robot joints) | `plant_topology.py` compares in radians; in ST write the tag in degrees |
| Angle sign | counter-clockwise +, heading 0 = +x (a side port: `lateral_m` + = left of the travel) | the same (y up, CCW +) | none |
| Speed | m/s (`DesignSpeed_mps`, `SpeedCommand_mps`) | m/s (`speed`, `commandSpeed`, `actualSpeed`) | none |
| A belt's travel | `LINT` um (`Travel_um`, from `TravelStep_um`) | `encoderCount` (UDINT, counts; the measuring wheel's `countsPerM`) | the program (`ReadDrives`: `TravelFromCounts` x `BELT_UM_PER_COUNT`; design 3.4) |
| Frequency drive | Hz = m/s x Hz per m/s (`BELT_2_HZ_PER_MPS`, from the drive train) | Hz (`frequency`); its `speed` is the speed at 50 Hz | the program (`WriteDrives`) |
| Time | `LINT` ns (`now_ns`, `JamTime_ns`) | s (`physicsDt`, `emptyTime`); the `clock` tag is the simulator PC's **wall clock** in ns, not simulated time | none: the program times by the CPU clock |
| Mass, sizes from a scanner | - | kg (`weight`), m (`measuredLength` ...) | none |

The only radians in the plant are the library's port yaws; every angle that
crosses to the simulator is in degrees.

## 9. Checking it

| Check | Command | Needs |
|---|---|---|
| The language server: names, types, every file | `python tools/st_lsp.py check --workspace` | nothing |
| Static rules, all projects | `python tools/st_sim.py --check libs apps tests` | nothing |
| AxUnit, all projects, in Python | `python tools/st_sim_tests.py` | nothing |
| The plant's topology (Configure run, checked, drawn) | `python tools/plant_topology.py --project tests/plant-demo --class AxDev.Tests.PlantDemo.MergeLine --html out.html` | nothing |
| ... against the layout: every belt's ends, every eye | `apax plant_demo` (its second command) | the simulator |
| The exchange one signal at a time, the TCP link and parser on real sockets, the panel in the physics | `apax plant_demo` (`tools/test_plant_demo.py`) | the simulator |
| Everything offline | `apax verify` | nothing |
| Watch the running program: link, zone, jams, chutes, tags | in `tests/plant-demo`: `apax run monplc` (`monitor/plant_demo.mon`) | the program on PLCSIM / a PLC |
| Compile and AxUnit on the compiler | `apax build`, `apax test` in the project | an AX licence |
| On PLCSIM / a PLC | in `tests/plant-demo`: `apax run play` (the hardware image from `apps/warehouse-line`, then build and load), or `apax run dlplc` (build and load only); then the simulator over TCP | an AX licence; PLCSIM Advanced at 192.168.10.20; the simulator on 192.168.10.11:5001 |

**The PLC is the app's.** Its hardware configuration (`hc/`), PLC user and
certificate are in `apps/warehouse-line`, the project with the hardware
packages. `tests/plant-demo`'s scripts use them from there (`APP` in its
`apax.yml`) and load only its own program onto the same PLC.

**The AX licence** is a file apax downloads during `apax install` / `add` /
`update` / `update-license`, while logged in to the SIMATIC AX registry. It
is valid for 30 days (`~/.apax/app/current/docs/09_offline_licensing.md`).
The offline install (`apax deps_offline`) does not refresh it. When
`apax build` reports "Verification of license 'simatic-ax' failed", run
`apax login`, then `apax update-license`.

[testing.md](testing.md) gives what each prints when it passes, and
[development-workflow.md](development-workflow.md) the order to run them in.

## 10. A new plant, in steps

1. **Design the layout** in the simulator's designer: belts (one line or
   one arc each), widths, drives, eyes, panel. Save it, and run the
   designer's checks.
2. **Run it in the simulator** with its mock PLC (`plc_mock.py`): the layout
   works before any AX code exists.
3. **Export the I/O** (`st_export.py <layout>`) into the new app's `src/`,
   and check it (`tools/check_sim_serde.py <layout>`).
4. **Create the app** (copy `tests/plant-demo/apax.yml`; its CONFIGURATION,
   PROGRAM and `PlantLink` / `PlantFrames` can be copied as they are, with
   the generated names) and install it.
5. **Write the plant class** like `MergeLine`:
   - its `Configure` from the designer's AX geometry (section 5);
   - its `Run` in the order of section 6;
   - its policy code (section 7).
6. **Check it** (section 9):
   - `plant_topology --layout` clean;
   - the loop check and the panel demo in the simulator's physics;
   - `apax verify`.
7. **Then build, load and run it on PLCSIM**: a hardware step, with the
   target confirmed first.
