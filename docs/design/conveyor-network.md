# Design: the plant as a network of carriers and stations

Status: **in progress.** Steps 1, 2 and 2b are built, 2c in part; see
[conveyor-network-plan.md](conveyor-network-plan.md). **The direction since
review 30 (2026-11-15): data and functions, essential objects** (section 15):
the concepts below are written as plain data types and functions over them;
the classes this document names are the concepts, and where it still says
"class" for one that section 15 lists as data, the data form is meant
(the rules: [ax-design-guide.md](../ax-design-guide.md), section P). It
replaces `ConveyorLine` as the plan for the plant logic. Rules cited are from
[ax-design-guide.md](../ax-design-guide.md); safety principles S1-S8 are from
[README.md](README.md). Architecture decision 8 holds: the simulator's
layouts are test fixtures, not the real plant, so the design must fit any
layout.

## Review history

| # | Decided |
|---|---|
| 1 | Many line variants (placement, branches as tree / network, many sensor kinds): design general building blocks, not one `ConveyorLine`. `ScanMonitor` stays as it is |
| 2 | Topology and routing are **programmed by hand**, following the layout; never generated. Devices of one type may route differently |
| 3 | Loads are tracked: position integrated from the carrier's travel, corrected by sensors; loads carry their measured properties; routing decides on them |
| 4 | Lines and curves; work stations beside logistics; Python parses the program to visualise and validate; capacities as `CONSTANT`s; occupied / jam eyes, end-position switches; N inlets on junctions; a module may have several motors; devices differ by protocol; tolerances from real conditions |
| 5 | Asynchronous device protocols; 3D segment ends; 4-DOF load pose; relative or absolute placement; no precision loss (64-bit integers); a chute's full sensor and lamp; positions in `Configure`; efficient load lookup; no preprocessor; calibration reported, set by a person; reach switches are control, hardware limiters are safety |
| 6 | Micrometres in `LINT`, metres in `LREAL`; poses on demand, loads looked at only at their points; TCP first, RS-485 later; check the complexity |
| 7 | **Two patterns.** Carriers (belt, chute, stopper, merge, diverter, turntable, elevator, transfer) are **ports + sensors + motors + a router policy**. Code reader, weight scale, process station, robot and AGV are **an asynchronous request and response**. Make the design solid and clear |
| 8 | **Separate configurable classes**, clean to read and extend (Q18). **One way to decide:** every policy is the application's program code (a class or a function); it may take several scans and flags its answer when finished (Q19). **Induction as in a real warehouse:** a worker scans the code, then puts the load on the conveyor; or puts it on, and it passes a scanner and a scale (Q20) |
| 9 | Rule tables and other methods are also **program code** (Q19). A destination comes from a **rule table** in the program, or from a **server** (Q21). The hand scan is **trusted**; some lines add a **second verification** (Q22). Each carrier has its **own default**, configured (Q23) |
| 10 | The server link is **TCP** for now (Q24). **Reject rules are not built into the library classes**: they are implemented in a concrete class of the application (Q25). The library records what happened; the program decides what it means |
| 11 | **Angles in radians** (`SIN` / `COS` directly). A placement is a **position and a direction** (an IR eye is a point and a beam direction). Loads carry **timestamps**. `LoadManager` keeps a **running** database for loads in process and an **archive** for finished ones: a load at its final destination is no longer tracked. Evaluate the structure's complexity and the runtime cost again (section 13) |
| 12 | Paths become an **integration / update function** for the load's pose. Motors: velocity and position mode over PROFINET, pulse train (PTO) or plain I/O, behind **one interface with adapters**. Sensors record timestamps, **filter noise and detect faults**. Merges, stoppers, diverters and indexed carriers need a **schedule / route policy that avoids collisions** and sends each load to the right port. **No verification scan**: the reject policy covers it. **First build a simple `ContinuousCarrier` and the validation workflow** (Q26). Capacities stay `CONSTANT`s; sizes and the CPU later (Q27, Q28) |
| 13 | A **control panel** (start, stop, reset; run and fault lamps, a buzzer) per zone (8) |
| 14 | A side outlet leaves at **30-45 degrees**, never square: a load cannot change direction or speed at once (4.2) |
| 15 | The validator checks **start / end, placements and port joins**, and draws them as a sketch: positions exist only as `Configure` sets them (7.2) |
| 16, 17 | **Every carrier is one segment**, a straight line or an arc; a turn and a straight run are two carriers (2.2, 4.2) |
| 18 | **A wheel diverter is a carrier of its own**, between the carrier feeding it and the one leaving straight on; its decision and switch are asked **ahead**, on the feeding carrier (4.2) |
| 19 | **Width** is part of a carrier: a side join covers `width / sin(angle)` of the edge it meets, checked by `ConfigurationCheck` and the validator (4.2) |
| 20 | Re-evaluated on the demo layout's **induction belts merging onto the infeed's side** (belt_2, belt_3, belt_4 onto the infeed, belt_5 at its start): a merge is the **main carrier's side inlet** and its zone; layout checks for merges (4.7) |
| 21 | **Collisions are avoided by the schedule** (the program's policy), for every merge, including side inductions merging with a straight one; the library carries it out and only interlocks. A common N-to-1 merge uses a **lock** (one load in the zone, released at the safety distance). Side inductions onto a running main line are **synchronised** into **slots** (belt_control's `ConveyorSyncController`, one per sync belt, sharing one `SlotTable`) (4.5, 4.7) |
| 22 | The **slot length is a parameter** the schedule may set per slot, 1.2 m by default. **Each motor is declared** as speed-controlled (a setpoint) or I/O speed-select (stop and fixed speeds); only speed-controlled belts are synchronised. A side induction is **a chain of short belts**, not one long belt: its I/O belts meter the loads, its speed-controlled belts before the port form the **sync section**, driven together while a load is on them (3.2, 4.7) |
| 23 | **The schedule is a dynamic policy**, not a decision: a plan over many loads and inductions, revised until each part is committed; bounded and deterministic per scan; reference policies in the library; a log, counters and a time-space diagram to judge it. *(Its first form, a schedule pushing requests into the merge, is replaced by review 24.)* (4.8) |
| 24 | **Induction by request**: an `InductionController` per induction, when it has a load to add, **requests** a slot from a **slot server** (in this PLC or another; the exchange: review 25), waits for a **valid grant**, then **tracks** the slot's position and speed (belt_control) until the load is on it, and stops controlling. The merge line may be several carriers, lines and arcs, with side inductions anywhere: positions, speeds and the slot table are **normalised** to the line (`S_line_um`), and the exchange carries the slot's distance to the asking port (4.8) |
| 25 | **The exchange is two arrays**, `Requests` (each written by its induction) and `Responses` (written by the server), one entry per induction: one request per induction, an id the response echoes (and `IdCheck` against torn copies), states that only go forward, rewritten every scan; times relative, the round trip measured, so no common clock. The same arrays cross PLCs as **PROFINET cyclic data** (I-device transfer areas), not TCP (4.8.2) |
| 26 | **Simpler for a PLC programmer** (evaluated against the design guide): routing is the program's **policy code** end to end (`CarrierDecision`, the leads and the actuator ownership removed; `LoadManager` gives `Leading` / `Trailing` / `SetRoute`); a path is **one segment** (`ConveyorPath` without lifts, joins, `PoseAt` / `Advance`); `ICarrier` has 7 methods (was 14); unused API removed (`Network.Upstream` / `LinkAt`, `LoadManager.FindArchived`, carrier kinds not built). The network code is 1 437 lines (was 1 873) (2.2, 4.4) |
| 27 | **Operating against a simulator** (the PLCSIM runs, lessons in `docs/lessons-learned.md`): **hold is not stop** - waiting conditions (a full chute, the plant not moving) hold the zone's carriers with `Running` kept and resume by themselves, RUN blinking; faults, safety and a lost link stop (8, 11 S3, S9); a **heartbeat both ways** on the link (S9); plant events timed only while the plant moves, and the **travel measured from the plant** (drive speed or encoder) when it is available - the CPU's clock is not the plant's (3.4, Q30) |
| 34 | **A merge policy** (2026-11-15, the user, in step 2p): several feeding belts onto one receiving belt need a **lock** (one turn at a time: the next waits until the load let go has left its feeder), **pitch control** (and until the receiver has moved a pitch since the last turn) and a **fair chance** for each feeder (turns in proportion to its `Share`, by stride scheduling: each turn costs a feeder 1 / Share, the lowest waiting goes next, a tie round the inputs, an idle feeder starts from the merge's current pass: no starvation, no burst). A feeder joining a moving line cannot see the loads already on it: no turn while the receiver is `blocked` at the merge point (a window eye, or the tracker). `Merge` with **its feeders one array** (two, three or more belts: the user) and `MergePolicy(merge, feeders, ...)` running over it - as the feeders' own control does; it is the local form of the slot server's schedule (4.8), which adds speed matching later (1, 15) |
| 36 | **The schedule is a train of slots** (2026-11-15, the user, in step 2p.2): the server keeps the merge line's slots as one array that runs like a **train** - cars a pitch apart, each moved every scan by the line's travel (its belt's measured speed integrated over the scan: `BeltSense`'s `ScanTravel_um`, exact in um), a car coupling on at the line's start as the last moves on, uncoupling past its end. A **client** (one per induction) **asks** for a slot; the server **grants** it a free car it can reach (its lead window before its port), first come first served, the nearest first, and tells it every scan where that car is; the **client moves its load into that car** (its sync tracker) and reports landed or missed. Built: `SlotTrain` with `TrainAdvance` and `TrainServe` over the clients' array of `SlotClient` (`src/line/train.st`) (4.8.4, 15) |
| 35 | **Side inductions are scheduled and tracked, not locked** (2026-11-15, the user, in step 2p.2): a side induction onto the running infeed is not the N-to-1 merge of review 34. It needs the **slot schedule** - a **server** that gives each load a slot on the main line, each induction a **client** that asks for one and reports (4.8) - and a **tracker** that drives the sync section's **speed** (a feedforward ramp and a **PID** on the position error to the slot) so the load reaches the port in its slot, at the line's speed along it. `MergePolicy` stays for a merge module whose feeders stop and start (4.7 item 3); the demo's inductions use the slots (4.7 item 4). In the style of section 15: the merge line's slots data (a train of them, review 36: `SlotTrain`) with the server's scan functions (`TrainAdvance`, `TrainServe`) and the policy the application's function; the client's protocol a small class (it guards the exchange's rules); the tracker data (`SyncTrack`) with `SyncTrackStep` (1, 4.7, 4.8, 15) |
| 33 | **A belt's control policy** (2026-11-15, the user, in step 2p): a belt is not just on / off by its jam eye: its control has a **policy** - `GapPolicy` (a feeder holds a load at its end until the next belt has moved a **pitch** since the last one: the loads land a pitch apart, at the edge of two belts) or `IndexPolicy` (a belt **fills itself** a pitch per load arriving at its entry, holds full, runs out when released), or none (it runs while permitted). Both need only the belt's **end eyes and travel** - no geometry: the belt's control measures its travel (from its drive's feedback), and the tracker reads it (one measurement). Per belt: `BeltSense`, its policy, `BeltAct` (1, 15) |
| 32 | **Control apart from tracking** (2026-11-15, the user, in step 2p): a belt's **control** needs only its start / stop, its jam and occupied eyes and its drive's fault - `Belt` with `BeltControl`, `ChuteBin` with `ChuteControl`, no geometry, no loads; **only the load tracker** knows where things are - each `TrackedBelt`'s path and travel, each `Eye`'s place, the loads and the hand-overs between belts (`HandOver(fromBelt, toBelt)`), and a program tracks loads only where it needs them (routing, merging) (1, 15) |
| 31 | **By name, no network object** (2026-11-15, the user, at the start of step 2p): equipment is **named variables** (`belt_2_a : Carrier`, `belt_2_gate : Eye`, named as in the layout), **not array entries** - an index is hard to read and to check; arrays only for anonymous, interchangeable slots (the loads on a carrier, the display slots, the exchange's entries). **No `Network`**: the flow is the program's `HandOver(fromCarrier := ..., toCarrier := ...)` calls, by name, in flow order; **loads ride inside their carrier** (no global table: a hand-over moves the load) (15, 7.1) |
| 30 | **Data and functions, essential objects** (**the direction**, decided 2026-11-15; first slice on branch `pilot-data-functions`): state in plain structs held in arrays, logic in functions over them, the **array index as the identity** everywhere (tags, carriers, links); a class only where it guards a protocol or rule, an interface only for real variety - to lower the learning curve for a PLC programmer and avoid the class traps met in AX (15, Q31) |
| 29 | **Nothing by an order nobody checks** (a code review of the library and the merge demo, 2026-11-14): what a program refers to by number is checked - an **eye by the number it is given** (`AddEye(..., eye := EYE_GATE)`; a number twice refused, one skipped fails `Check`: 4.2), a **load by its slot and its `Id`** (`IsLoad`: a slot is reused once its load finishes; 5.5); a load's place along its carrier computed in **one place** (`LoadManager`); a line holds its carriers **in one list** (`ICarrierScan`: registered once, `Sense` / `Act` / the drives in loops) and **one scan sequence** for the PLC and the tests (`MergeLine.Cycle`: 9); the programmed topology is **compared with the layout in a test**, which also counts what it compared and checks each named eye at its sensor (7.2: a refactor had made the comparison compare nothing, without an error); the checks **fail on the warnings that are bugs** here (a class copied where a reference was meant, a field hidden by a parameter); the generated tags **as arrays** for kinds a program loops over (belts, tracked loads; `Plant_TagIndex`); the older classes are marked **LEGACY** (12) |
| 28 | **Tracking against the plant** (plan 2c, built and measured against the simulator): a carrier's travel comes from the drive's **position feedback** (counts x a scale), converted by the program with one function per drive mode (`AxDev.Math` `drive_feedback.st`), the scale the program's constant - no clock in the travel (3.4); a load has a **width and a place across** (`Lateral_um`), a pose in the plant (`ConveyorPath.PoseAt`) and is handed over at a **side port where it is in the plant** (`Locate`); an IR eye measures one dimension, a **laser banner** two (`BannerGauge`, on the load's own travel), each **gate re-places** the load; an edge is taken **between two scans** and an eye's own width taken off (3.3); the simulator **checks every tracked load** against its parcel at the step the PLC saw (5.6); the **first induction controller**: request, the exchange's rules, hold until a fresh grant (4.8.3; `Rank`, not `Priority`: reserved in AX) |

## 1. The design in one page

The plant is a **network of carriers**, along which **loads** move. Beside
the carriers stand **stations** that the PLC sends requests to.

| Building block | What it is | Written as (section 15) |
|---|---|---|
| **Belt control** | runs a belt by a **policy**: a pitch between the loads it hands on (gap), or filling itself a pitch per load (index), or plain run; its end eyes, its travel, its jam eye, its drive's fault; a chute's full eye | named variables of `Belt` (`belt_2_a`) and `ChuteBin`; per scan `BeltSense`, its policy (`GapPolicy`, `IndexPolicy`), `BeltAct`; `ChuteControl`: **no geometry, no loads** (reviews 32, 33) |
| **Merge** | a merge module - several feeding belts that stop and start, onto one receiving belt (a side induction onto a running line is the **Schedule** row, review 35): one at a time (a lock), a pitch between the merged loads, a fair turn for each feeder | a named variable of `Merge`, its feeders **one array** of `Belt` (`merge_out_feeders : ARRAY[1..3] OF Belt`, entries named by the program's constants); per scan the feeders' `BeltSense` in a loop, `MergePolicy(merge, feeders, receiverTravel_um, blocked)`, their `BeltAct` in a loop (review 34) |
| **Load tracker** | follows loads where the program needs them (routing, merging): each belt's path, each eye's place, the loads riding on the belts, on the travel the belts' control measures | named variables of `TrackedBelt` and `Eye` (named as the layout's belts and sensors), functions `TrackTravel` (the belt's `Travel_um`), `EyeUpdate`; only the tracker knows geometry |
| **Station** | serves a load: sends a **request** to a device and acts on its **response**, which may come scans later | a **class** (`MeasureStation`, `JobStation`): it guards a protocol with a device; its link behind `IDeviceLink` |
| **Decision** | a choice about one load (which outlet, when to release) is **the application's policy code**: it finds the load, sets its route and drives the actuator; the library only carries the load along the route (4.4, review 26) | the application's functions over the line's data (`LeadingLoad`, `SetRoute`) |
| **Schedule** | the order and place of loads merging: an **induction asks** a slot server (in this PLC, or another over PROFINET cyclic data) for a slot, the server answers, the induction **tracks** the slot until its load is on it; two arrays, one entry per induction, matched by id (4.8) | the exchange's two arrays are data; the induction controller a **class** (it guards the exchange's rules); the slots, the server's scan and the tracker data and functions (reviews 35, 36: the slots a train, `SlotTrain` with `TrainAdvance` and `TrainServe`, the policy the application's function; `SyncTrack` and `SyncTrackStep` - a feedforward ramp and a PID on the position error - driving the sync section's speed). For every induction onto a running line, in this PLC or across PLCs; a merge module whose feeders stop and start is a `Merge` (review 34) |
| **Load** | a tracked product: its position along its belt, its measured properties, its destination | data `Load`, **inside its tracked belt**; functions `CreateLoad`, `PlaceLoad`, `NearestLoad`, `LeadingLoad`, `PoseOfLoad`; its identity its `Id` |
| **Induction** | where loads enter: an eye creates them; a gate measures and re-places them | data `Induct`, `Banner`; functions `InductUpdate`, `GateUpdate` |
| **Flow** (was: network) | how loads go from belt to belt, as the tracker follows them | **no object**: the tracker's `HandOver(fromBelt := ..., toBelt := ...)` calls, by name, in flow order (a side or junction hand-over says where); the validator reads them. Belt control knows no flow |
| **Zone** | start / stop / reset for a group of carriers and stations | data `Zone`, functions `ZoneCommand`; each carrier's permit written by name in the program |
| **Device link** | how a station talks to its device: TCP first, discrete I/O; later Modbus, RS-485, MQTT | a **class** per transport behind `IDeviceLink` (real variety) |

**How it is kept clean (review 30; it replaces the class structure of
reviews 7 and 8):**
- **Data by name.** Every carrier, eye, gate and zone is a named variable
  of a plain type, named as in the layout (`belt_2_a`, `belt_2_gate`), in
  the application's data: read, monitored and checked by name, in the shape
  a PLC programmer knows from data blocks and user types. Arrays only for
  anonymous slots (the loads on a carrier).
- **Logic in functions.** Each step of the scan is a function over that
  data (`BeltSense`, `GapPolicy`, `BeltAct`, `HandOver`, ...): its inputs and
  outputs are its parameters, no hidden state; a pure calculation
  (`TravelFromCounts`, `PathPoseAt`) is a function of values only. Tested
  as data in, data out.
- **The flow is written out.** No network object, no registration, no
  ids: the tracker's `HandOver(fromBelt := track_belt_2_e, toBelt := track_belt_2)` per link, in flow order;
  loads ride in their carrier and a hand-over moves them. A load's identity
  is its `Id`.
- **Objects only where they earn it.** A class guards a protocol or a rule
  the caller must not break (a station's request and response, the slot
  exchange, the TCP link); an interface only where several implementations
  stand behind one call (`IDeviceLink`). A kind of equipment is a
  configuration of its data, never a subclass.
- **Every decision is program code** (Q19): the library never routes on its
  own. The application's functions find the load and set its route; they
  may take several scans (asking a host system), and a deadline protects
  the load (4.4).
- **To extend:** a new kind of equipment is a new configuration of a
  carrier's data; a new flow is a new function; a new device is a new
  `IDeviceLink` class; new routing is new program code.

**Not in scope (for now):** a belt control algorithm for the real plant
(decision 8); motion control of robot or drill axes (they have their own
controllers, reached by a job station); AGV fleet control and direct axis
control (review 5, Q11 / Q12, deferred); safety functions (hardware: the
program reads the safety circuit and refuses to run while it is open).

## 2. Numbers, units and geometry

### 2.1 Units (review 5, 6)

| Quantity | Type | Unit | Why |
|---|---|---|---|
| travel of a carrier's surface | `LINT` | micrometre (`_um`) | exact; 290,000 years at 1 m/s to wrap; never reset |
| position along a path (`s`), segment lengths, sensor positions | `LINT` | micrometre | differences of travels: exact |
| plant coordinates (x, y, z) | `LREAL` | metre (`_m`) | computed on demand; sub-micrometre across kilometres |
| angles (yaw, pitch, directions) | `REAL` (`LREAL` in geometry) | **radian** (`_rad`) | used directly by `SIN`, `COS`, `ATAN2`; no conversions in the code (review 11). Degrees only in comments, the HMI and the layout files |
| speeds, weights, sizes | `REAL` | m/s, kg, m | measured values, not summed |
| time | `LINT` | nanosecond (`_ns`) | as `AxDev.Schedule` |

Each step is added to the travel **exactly**: encoder counts through an
integer ratio with the remainder kept, or `speed x dt` rounded to
micrometres with the rounding remainder carried to the next scan.

### 2.2 Paths: one line or one arc per carrier (reviews 4, 5, 12, 16, 17, 26)

A carrier's path is **one segment**, given by its **start and end point in
3D**: where loads enter and where they leave. It is held by a small FINAL
class, `ConveyorPath` (`libs/axdev-logistics/src/network/geometry.st`):
data and two methods.

| Segment | Set by | Between start and end |
|---|---|---|
| `Line` | `AddLine(startPoint, endPoint)` | straight: level, incline, decline |
| `Arc` | `AddArc(startPoint, endPoint, center, ccw)` | around `center`: a curve (level, or a helix when z changes); start = end is a full turn |

- **One per carrier** (reviews 16, 17), whatever its kind (belt, roller,
  chute, ...). A turn followed by a straight run is two carriers, linked. A
  second `AddLine` / `AddArc` is refused (`Full`).
- **Refused and counted** (`Refused`), the path unchanged: a vertical line
  (an elevator's, later), an arc whose start and end are not at one radius,
  a second segment. The carrier's `ConfigurationCheck` fails then, and
  `Network.Check` with it, so a wrong shape never runs; the validator names
  the carrier.
- **What the PLC uses** is `Length_um`, rounded to whole micrometres once
  (`TO_LINT`): eyes and ports are placed along it, loads ride along it.
- **No poses in the PLC** (review 26): nothing at run time needs a load's
  x, y, z. The validator draws poses from the same segment in Python
  (`tools/plant_geometry.py`, the same formulas and rounding, kept equal to
  the ST by a lockstep test). A station that needs a pose (a robot picking)
  brings it back, for one segment, when it is built.

### 2.3 Placement: position and direction (review 5, 11)

Every sensor and station has a **placement**: where it is **and which way it
points**. An IR eye is a point and a beam direction; a laser banner is a
line of beams with a direction; a camera or scanner looks in a direction.

```
TYPE Placement : STRUCT
    // relative to a carrier (used for tracking)
    Carrier : UINT;
    S_um : LINT;                   // along the path, where the beam / view axis crosses the path's centre line
    Lateral_m : REAL;              // across, from the centre line
    Yaw_rad : REAL;                // the beam / view direction relative to the travel: PI/2 = straight across
    // absolute in the plant (used for the view and the validator)
    X_m, Y_m, Z_m : LREAL;
    AbsYaw_rad, Pitch_rad : REAL;  // the direction in the plant; pitch: e.g. a banner looking down = -PI/2
END_STRUCT;
```

Either half may be given in `Configure`; the other is computed from the
carrier's path and checked (S4: refused when the beam does not cross the
path, or crosses too far from the given point). Both halves are kept.

**Why the direction matters:** a beam that is **not square to the travel**
meets a load's edge at a point that depends on where the load is across
the belt. For a beam at `Yaw_rad` to the travel, a load edge at lateral
offset `d` is seen at

```
s_edge_um = S_um + d / TAN(Yaw_rad)          // = S_um when the beam is square (Yaw_rad = PI/2)
```

The correction (5.3) uses the load's `Lateral_m` when a banner has measured
it, and otherwise widens the window by the beam's skew across the belt's
width. Diagonal beams are common at curves and merges, so this is not a
corner case.

## 3. Shared parts

### 3.1 Module lifecycle

Today's `EquipmentModule` stays, as the **one** shared base (one level, no
second): `Stopped`, `Running`, `Held`, `Faulted`; `Start`, `Stop`, `Reset`,
`Fault(code)`; `Tick(now_ns)`. The two carriers and the two stations extend it. It is
renamed `Module` / `IModule`.

### 3.2 Motors: one interface, an adapter per protocol (review 12)

A carrier commands its motors in two modes and never knows how the drive is
wired. Each motor is an **`IDrive`**, and an **adapter** turns the commands
into the drive's protocol:

```
INTERFACE IDrive
    METHOD RunVelocity : Status    // (speed_mps): velocity mode; 0 = stop with the drive's ramp
    METHOD MoveTo : Status         // (position_um, speed_mps): position mode; a level, an angle, a stroke
    METHOD Halt : Status           // stop now (ramp), in either mode
    METHOD Reset : Status          // acknowledge the drive's fault
    METHOD Feedback                // per scan: actual speed, actual position, InPosition, Ready, Fault (FaultCode)
END_INTERFACE
```

| Adapter | Drive interface | Velocity mode | Position mode |
|---|---|---|---|
| `IoDrive` | digital outputs: run, forward / reverse, speed-select bits; a fault input | fixed speeds by the select bits | to a reach switch (3.3), then stop |
| `FrequencyDrive` | an inverter: run, reverse, a frequency setpoint (analog or fieldbus); today's `BeltDrive` frequency mode | speed / `SpeedPerHz` | to a reach switch |
| `ProfinetDrive` | a PROFIdrive drive over PROFINET: control and status words, setpoints (e.g. a standard speed telegram; a positioning telegram for drives with a basic positioner) | the speed setpoint | the drive's own positioner, or the PLC's to a reach switch |
| `PtoDrive` | a pulse train output (a stepper or servo amplifier) | a pulse frequency | a pulse count |

- **The carrier only calls `IDrive`.** A belt calls `RunVelocity`. An
  elevator calls `RunVelocity` on its transport and `MoveTo` on its lift. A
  pusher calls `MoveTo(out)` and then `MoveTo(home)`.
- **Adapters live beside the carrier**, one per motor, declared by the
  application and handed to the carrier in `Configure`
  (`lift.SetDrive(1, liftDrive)`). Changing a drive's protocol changes one
  line there.
- **Feedback feeds the travel** (3.4): the encoder, else the actual speed;
  the actual position on a `Lift`.
- **Each adapter is small.** It maps the commands onto the outputs or
  telegram words, and the feedback back, with its fault and timeouts.
  Exact telegram layouts and pulse blocks are taken from the drive's and the
  CPU's documentation when an adapter is built, and checked against the
  real device.

A carrier has up to `MOTOR_CAPACITY` drives: a belt one; an elevator two
(transport, lift); a turntable two (transport, rotate); a pusher diverter
two (transport, pusher).

**Each motor is declared, with what it can do** (review 22). The program
says in `Configure` which kind every drive is, and its limits; the carrier,
the merges (4.7) and the validator read them:

| Declared as | Adapters | Speed | Used for |
|---|---|---|---|
| **Speed-controlled** (`DriveKind#Velocity`) | `FrequencyDrive`, `ProfinetDrive`, `PtoDrive` | any setpoint `0..MaxSpeed_mps`, ramped at `Accel_mps2` / `Decel_mps2` | everything below, and the **control variable of a synchronised induction**: the speed a `ConveyorSyncController` commands (4.7) |
| **I/O speed-select** (`DriveKind#SpeedSelect`) | `IoDrive` | stop, or one of up to `SPEED_SELECT_CAPACITY` (4) fixed speeds, chosen by output bits | transport, accumulation, metering: start / stop and a slow / fast choice; never synchronised |

The limits (`MaxSpeed_mps`, `Accel_mps2`, `Decel_mps2`) are declared with
the drive, from its data sheet and parameters: the stopping distance (a gate
eye's place), the reachability of a slot and the sync ramp are computed from
them.

### 3.3 Sensor: timestamps, filtering, fault detection (review 12)

```
CLASS FINAL Sensor
    Kind : (Eye, Banner, Reach)
    Use  : (Occupied, Jam, Full, Presence)       // Eye: what the carrier does with it (one eye may do several)
    Placement : Placement;                       // where it is and which way it points (2.3)
    // filtering (settings)
    OnFilter_um, OffFilter_um : LINT;            // an edge counts only after this much travel in the new state
    OnFilter_ns, OffFilter_ns : LINT;            // ... or this much time while the carrier stands
    // outputs
    State : BOOL;                                // the filtered state
    Rose, Fell : BOOL;                           // this scan's filtered edges
    Rise_ns, Fall_ns : LINT;                     // when they happened (the raw edge's time, not the filter's end)
    RiseTravel_um, FallTravel_um : LINT;         // the carrier's travel at the raw edge: for the position correction
    Fault : BOOL;  FaultCode : SensorFault;      // see below
    Edges, Flicker, Misses : UDINT;              // counters
END_CLASS
```

**Timestamps.** Each edge carries the **time and the carrier's travel of
the raw edge**, the moment the signal changed, not the moment the filter
accepted it. The position correction (5.3) uses that travel, so the filter
adds no position error. The raw edge happened between the scan that saw it
and the one before: its travel and time are **the middle of the two**
(review 28; the error is then at most half a scan's travel either way, not
up to a whole one always late). An eye that sees over a length of the
travel (its beam's width, `Induct.Spot_um`) is blocked that much longer:
the length is taken off and the edges are at either side of it. Measured
against the simulator (plan 2c.2a): an IR gate's length to the scan's
resolution, a banner's width to a beam pitch.

**Noise filtering.** A change counts only once it has held for a minimum
**travel** while the carrier moves (a gap between rollers, a strap or a
label flapping is shorter than any load), or a minimum **time** while it
stands. Shorter pulses are dropped and counted (`Flicker`).

**Fault detection:**

| Fault | Seen as | Then |
|---|---|---|
| `StuckOn` | blocked for more travel than the longest load plus a margin, while the loads it should see don't match | the sensor faulted; the carrier holds (a jam eye's own jam is not a sensor fault: it is a jam) |
| `StuckOff` | `Misses`: loads tracked past it without an edge, several in a row (5.3) | the sensor faulted; tracking on that carrier is widened until it is fixed |
| `Chatter` | too many filtered edges per metre of travel | the sensor faulted |
| `Diagnosis` | the I/O module's or IO-Link device's own diagnosis bit (wire break, power) | the sensor faulted at once |

A faulted sensor makes no corrections and its carrier reports
`SensorFault`. Whether the zone stops is the carrier's setting: a jam eye's
fault stops it, a counting eye's need not.

| Kind | Reads | Gives |
|---|---|---|
| `Eye` (IR) | one bit | edges. **Occupied**: the zone is taken (`InletReady`, accumulation). **Jam**: blocked longer than `JamTime_ns` while moving. **Full**: a chute full. **Every edge corrects the load's position** (5.3) |
| `Banner` (laser) | beam bits, and the carrier's travel | while any beam is blocked: length (by travel), width and lateral centre (by beams), a shape profile. Its edges correct the position along, its centre across (review 4) |
| `Reach` | an end-position switch | a drive **has arrived** (top level, a quarter turn, full stroke): it stops there. Made unexpectedly, or not within its time: the carrier faults |

**Reach switches are control signals** (review 5, Q14). The hardware safety
limiters are in the safety circuit, and the program only reads their status
(S2).

### 3.4 Travel and point schedule

Each carrier counts its own `Travel_um` (2.1) from the best source it has,
each in plant units:
1. the position feedback: `TravelStep_um` (the surface's travel since the
   last scan), `TravelStepValid`;
2. the speed feedback: `SpeedFeedback_mps`, `FeedbackValid`;
3. the commanded speed, ramped.

**A drive's units stay in the program.** A drive reports in its own units,
which depend on its mode. The program converts each value with one
`AxDev.Math` function (`drive_feedback.st`) and a scale per drive, its own
constant, and hands the carrier (or an arm, a lift) plant units; no class
holds a drive's units or its scale:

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
`valid` FALSE when a value is not positive. The program keeps the value calibrated on the plant
(slip, lagging, belt thickness), with the estimate as its comment. A belt
in position mode, per scan:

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

The output frequency is the inverter's output, its ramp: the belt follows
it with the drive's lag, so it is the belt's speed only at steady speed; the
motor speed and the counts follow the belt itself. Verified against the
simulator's drive model by `tools/test_drive_feedback.py`.

To check a program's conversion: each drive has one scale constant with
its unit in the name and where it came from in a comment (the estimate's
inputs, or the measurement); each value goes through one function; the
carrier (or arm, lift) gets plant units only. To add a mode: one more
`<Value>From<Raw>` (raw x scale) and its `<Linear|Rotary>ScalePer<Raw>_<unit>`
estimate in `drive_feedback.st`, a test in `math_test.st`
(`DriveFeedbackTest`) and a check against the simulator's drive in
`tools/test_drive_feedback.py`.

The position needs no clock: the travel is the counts moved since the last
scan times the scale, whatever the scan's time, so it follows the plant
whether it is real, a simulator at real time, slow, or stalled. The carrier
counts no step on the first valid scan, nor on the first after the feedback
was lost (it falls back to 2 or 3 meanwhile): the program's previous count
is then not a reference, and there is no jump.

The second and third integrate a speed over the CPU's time: right only
while the plant runs in real time. Against a simulator that runs slower,
or stalls for less than the heartbeat's timeout, the tracked loads run
ahead of the real ones (review 27). The third is also wrong on every ramp.
Measured by `tools/travel_measures.py` (the simulator's physics, a drive
with ramps; the largest error against the belt's real travel over 30 s):

| measure (scan 10 ms CPU) | real time | start-stop | sim at half speed | 0.4 s stalls, jitter |
|---|---|---|---|---|
| A command x CPU time (before 2c.0) | 298 mm | 298 mm | 15 294 mm | 9 514 mm |
| B drive speed x CPU time | 4 mm | 4 mm | 14 700 mm | 8 738 mm |
| C command x simulated time | 296 mm | 296 mm | 296 mm | 296 mm |
| D drive speed x simulated time | 3.2 mm | 3.2 mm | 0.8 mm | 2.3 mm |
| E/F the position feedback, counts x scale (no clock) | 0.1 mm | 0.1 mm | 0.1 mm | 0.1 mm |

A tracked carrier therefore takes the position feedback (the simulator's belt with
`feedback` on reports `encoderCount`, in the input frame under its own
tags); the simulator's time on the wire is not needed. The third is for a
line that only runs belts. (Q30, decided; the plan's step 2c.0.)

On a `Lift` segment the travel is the lift motor's position. Each carrier
also keeps its **points**, ordered by `s`:
- its sensors' positions;
- its stations' trigger points;
- its decision point;
- its outlet.

A point reacts when a load reaches it (5.2).

## 4. Carriers: ports, sensors, motors, decisions

### 4.1 Two classes, one shape (Q18)

*Written as data and functions (section 15): `Carrier` and `IndexedCarrier`
are data types - since review 32 a belt's control (`Belt`: `BeltSense`, its policy, `BeltAct`) apart from the tracker's view of it (`TrackedBelt`, `TrackTravel`) - (and the
indexed ones'); "class" below means the concept.*

Loads move in one of two ways, and each way is one FINAL class. Both have
the same shape, so reading one teaches the other:

```
CLASS FINAL ContinuousCarrier EXTENDS Module IMPLEMENTS ICarrier     // loads flow while it runs
CLASS FINAL IndexedCarrier    EXTENDS Module IMPLEMENTS ICarrier     // one load at a time, moved between ports
    VAR CONSTANT PUBLIC  PORT_CAPACITY : INT := INT#4;  SENSOR_CAPACITY : INT := INT#8;  MOTOR_CAPACITY : INT := INT#2;  END_VAR
    VAR PUBLIC
        // configuration (Configure)
        Id : UINT;  Path : ConveyorPath;             // segments; poses by PoseAt (2.2)
        Inlets, Outlets : INT;                          // 0 outlets: a sink (a chute)
        Drives  : ARRAY[0..MOTOR_CAPACITY - 1] OF IDrive;   // adapters, set by the application (3.2)
        Sensors : ARRAY[0..SENSOR_CAPACITY - 1] OF Sensor;
        Decision : Decision;                            // what it asks the program (4.4)
        // state (outputs)
        Travel_um : LINT;  Speed_mps : REAL;
        Moving, Jammed, Full, ReachFault : BOOL;
        Indicator : BOOL;                               // a lamp: a chute's "full"
    END_VAR
    METHOD PUBLIC Sense                                 // 1: motors' feedback -> travel, speed; sensors -> edges
    METHOD PUBLIC Act                                   // 2 (permit): reach switches, then the flow (4.2 / 4.3)
    METHOD PUBLIC InletReady : BOOL                     // (port)
END_CLASS
```

- **Parts do the shared work:** `TravelCounter` (2.1), `PointSchedule`
  (3.4), `Sensor` (3.3), `Decision` (4.4) and the drives (`IDrive`, 3.2). Each class
  holds them and calls them in `Sense` and `Act`. A fix in a part fixes
  both classes.
- **The I/O is plain fields**, copied in and out by the program (no
  `REF_TO`, B7).
- **What differs is only the flow**: about one screen of `Act` each.

### 4.2 `ContinuousCarrier`: belt, roller, chute, stopper, merge, diverter

1. The transport motor runs while the zone permits, the carrier isn't
   jammed or faulted, and the next carrier is `InletReady` (or the head load
   is not yet at the outlet). Otherwise it holds (S5).
2. On a carrier with more than one outlet (a diverter), a load leaves by its
   **route**, the outlet the program's policy set for it (4.4); none set: by
   outlet 0, counted.
3. **A wheel diverter is a carrier of its own** (review 18): the module, a
   short square (one segment, e.g. 0.6 m), between the carrier feeding it
   and the carrier leaving straight on. Its side outlet leaves its edge at
   30-45 degrees. The program decides **before** the load reaches it, on the
   feeding carrier, and sets its wheels (`ActiveOutlet`) for the load that
   is physically there (4.4): its policy code says how far before (e.g.
   decide at 1.5 m, set the wheels at 0.3 m) and keeps them set until the
   load's tail is off them.
4. **Width and side joins** (review 19): every carrier has a `Width_m`
   (default 0.5 m). A side port, a merge's inlet (`PlaceInlet`, e.g. an
   induction belt onto an infeed) or a diverter's outlet (`PlaceOutlet`),
   sits on its edge, `Lateral_m = +/- Width_m / 2`; `ConfigurationCheck`
   rejects a port past the edge, or no width. The carrier joining there
   crosses that edge at the port's angle, so it covers
   `its Width_m / |sin(RelYaw_rad)|` of the edge, centred on the port: a
   0.5 m belt at 45 degrees covers 0.71 m, more than a 0.6 m wheel module
   (the demos' branch is 0.4 m: 0.57 m). The validator checks that this
   stretch lies within the path, that two joins on one edge don't overlap,
   and warns when a carrier joined end to end is narrower than the one
   before it; the drawing marks each stretch on the edge.
5. **Eyes by number, not by order** (review 29): a program names each eye
   it uses by a constant and gives that number to `AddEye(s_um, use, eye
   := EYE_GATE)`, so `Eyes[EYE_GATE]` is the gate whatever the order of the
   calls (left out, the next number). A number placed twice is refused
   (`Duplicate`); a number skipped makes `ConfigurationCheck` - and so
   `Network.Check` - fail: `Eyes[i]` would be no eye. The merge demo's test
   checks each named eye at its layout sensor (7.2).

| Kind | Inlets / outlets | Motors | Sensors | Asks |
|---|---|---|---|---|
| Belt, roller | 1 / 1 | transport | occupied eyes, a jam eye | nothing. Its path: one line or one arc (2.2) |
| Chute | 1 / 0 (sink) | none | **full eye**; drives its **full lamp** (on when full, blinking when nearly full); emptied by the operator | nothing |
| Stopper | 1 / 1 | transport, gate | an eye at the gate | `Release`: when the held load goes on (scheduled, 4.5) |
| Merge | N / 1 | transport | an eye per inlet, at the merge | nothing asked: its order is the program's **schedule** (`Grant`, 4.7, 4.8) |
| Diverter (wheels; a pusher only where loads may be pushed) | 1 / N | transport, swivel wheels | eyes, reach switches | `Outlet`: which way the load goes (routed and checked, 4.5). A side outlet leaves at **30-45 degrees** to the travel (its `PortPlace.RelYaw_rad`), never square: a load cannot change direction or speed at once (review 14); the validator warns above 45 degrees |

### 4.3 `IndexedCarrier`: turntable, elevator, transfer

```
Idle --load announced at inlet i--> ToInlet     (position motor: to the inlet's level / angle; reach switch)
ToInlet --in position--> Receiving              (transport in, until the load is centred: eye)
Receiving --centred--> Deciding                 (asks its Decision: outlet o; waits, holding the load)
Deciding --answered--> ToOutlet                 (position motor: to the outlet's level / angle)
ToOutlet --in position, next carrier ready--> Delivering    (transport out, until the outlet eye clears)
Delivering --cleared--> Idle
any --reach fault, motor fault, timeout--> Faulted          (Reset; never resumes by itself, S3)
```

| Kind | Inlets / outlets | Motors | Sensors | Asks |
|---|---|---|---|---|
| Turntable | N / M | transport, rotate | a centre eye, reach switches per angle | `Outlet`; with several inlets, their order from a schedule (4.8) |
| Elevator | a port per level, each side | transport, lift | a platform eye, reach switches per level | `Outlet` |
| Transfer (right angle) | 1 or more / 2 or more | transport, lift and cross | a centre eye, reach switches up / down | `Outlet` |

While indexing it is `InletReady` for no inlet. The load rides with it: the
lift raises its z, the rotation turns its yaw (2.2). A transfer moves it
**sideways without turning it**, so its length along the travel becomes its
former width (5.1).

### 4.4 Decisions: always the program's code (Q19, review 26)

Every choice a carrier cannot make alone is the application's. A choice
about **one load at one carrier** (which outlet, release now) is a
**decision**, made in the program's policy code. The order and the place of
loads **merging** is a **schedule** (4.8). Neither has built-in routing
tables or priority rules in the library.

**Review 26: the policy code makes the decision, end to end.** The first
version asked the program through a protocol in the library
(`CarrierDecision`: Ask, Take, Expire, Decide; leads on the junction; a
look-ahead and actuator ownership in `LoadManager`). It worked, but a PLC
programmer could not verify a route by reading one place. Now the library
gives the program three plain things, and the program does the rest where
it can be read top to bottom:

| The library | What it gives |
|---|---|
| `LoadManager.Leading(carrier)` / `Trailing(carrier)` | the load nearest a carrier's end (the next to leave) / start (the last to enter), and its distance |
| `LoadManager.Get(load)` | its record: id, destination, length, route, issues |
| `LoadManager.SetRoute(load, outlet)` | the outlet it takes at the next junction; `Advance` carries it out at the hand-over (none set, or one the junction does not have: outlet 0, counted, an issue on the load) |

and the program writes the decision and the actuator, e.g. the sorting
demo (`libs/axdev-logistics/test/sort_demo.st`):

```
// 1. decide: the next load to reach the wheels, once it is 1.5 m before them
IF loads.Leading(network, accumulation.CarrierId(), index => i, toEnd_um => d) AND d <= DECIDE_UM THEN
    loads.Get(i, load => load);
    IF load.Route < 0 THEN
        loads.SetRoute(i, SEL(load.Id MOD 2 = 0, CHUTE_ODD, CHUTE_EVEN));
    END_IF;
END_IF;
// 2. the wheels follow the load that is physically there (the last that applies wins):
//    the next load within 0.3 m; a load whose tail is still on them; the load on them
wheels.ActiveOutlet := STRAIGHT;
...
```

**(The rest of this section is the first version's wording: where it
says "asked", "Decide" or "deadline", read: the policy code sets the route
before the load reaches the junction.)**

**The program answers in its own code**, a class or a function the
application writes, called every scan (9, step 5). It may take **several
scans**: wait for a scan to arrive, ask a warehouse host system for the
destination, wait for a chute to empty. It calls `Decide` when it is
finished:

```
CLASS FINAL SorterPolicy                         // the application's policy: plain code
    METHOD PUBLIC Run
        // diverter 1: by destination
        IF div1.Decision.Pending AND NOT div1.Decision.Answered THEN
            loads.Get(handle := div1.Decision.Load, load => load);
            CASE load.Destination OF
                1:    div1.Decision.Decide(answer := INT#1);     // chute 1
                2, 3: div1.Decision.Decide(answer := INT#2);     // chutes 2 and 3 share a branch
            ELSE
                IF load.Destination <> UINT#0 OR load.Rejected THEN
                    div1.Decision.Decide(answer := INT#0);       // straight on
                END_IF;                                          // unknown yet: ask again next scan
            END_CASE;
        END_IF;
        // diverter 2: by weight, the same kind of carrier with different logic (review 2)
        IF div2.Decision.Pending AND NOT div2.Decision.Answered THEN
            loads.Get(handle := div2.Decision.Load, load => load);
            IF load.WeightValid THEN
                div2.Decision.Decide(answer := SEL(load.Weight_kg > REAL#20.0, INT#0, INT#1));   // heavy: outlet 1
            END_IF;                                              // no weight yet: ask again next scan
        END_IF;
        // merges are not asked here: the program's schedule plans them (4.8)
    END_METHOD
END_CLASS
```

- **Rule tables and other methods are program code too** (Q19). A
  destination -> outlet table, a code-range table, round-robin over free
  chutes: each is a small class or function **the program owns and calls**
  from its policy code. The library may offer ready-made ones
  (`RuleTable`: rows of *condition -> answer*, filled in `Configure`;
  `NextReadyOutlet`), but a carrier never consults them by itself. So every
  decision can be traced from the carrier's question to one place in the
  program.
- **Deadlines** protect the load:
  - for a continuous carrier, the deadline is when the load reaches the
    actuator's switch point; the carrier computes it from the travel
    threshold (5.2);
  - an indexed carrier holds the load while it waits, up to a timeout
    setting;
  - a stopper waits without limit, since holding is what it does;
  - a merge has no deadline: a load without a plan waits at its gate
    (4.8).
- **Fail safe (S4):**
  - no answer by the deadline, an answer out of range, or an outlet not
    linked: the carrier's **configured default** (`Decision.Default`),
    counted (`Defaulted`);
  - an answer after the deadline is ignored and counted (`Late`);
  - a load marked `Rejected` takes the default whatever the answer;
  - a load whose position is too uncertain is never pushed (5.4).
- **Each carrier's default is its own** (Q23), set in `Configure` and
  checked by `Network.Check`: it must be a linked outlet (or, for a stopper,
  "hold"). Typical choices:

  | Carrier | A safe default |
  |---|---|
  | a diverter before the reject line | straight on, towards the reject |
  | a diverter on a recirculation loop | straight on, around the loop again (the load gets another chance) |
  | a turntable or elevator | the outlet towards the reject or the loop; or hold the load (fault after its timeout) |
  | a merge | no plan, no entry: side loads wait at their gates, the main line runs on (4.8) |
  | a stopper | hold |

### 4.5 Schedule and route without collisions (reviews 12, 21)

A merge, a stopper, a diverter and an indexed carrier move a load **into
space another load may need**. **Collisions are avoided by the schedule**
(review 21): the program's policy plans each load's turn and place before
it moves; the library carries the plan out and guards it. Three layers,
kept apart on purpose:

| Layer | Who | Decides |
|---|---|---|
| **Schedule** | the program's policy (4.4) | which outlet (route); which load next and into which window (merge, indexed, 4.7); when to release (stopper) |
| **Mechanism** | the carrier's parts, in the library | carries the plan out: a lock, a slot and a synchronised feeder (4.7), wheels, a gate |
| **Guard** | the carrier, in the library | the interlock: the plan is acted on only when it is still safe (no collision, the safety distance kept, the right port ready); otherwise the load is held and the schedule asked again |

The guard is machine protection, like "never push an uncertain load"
(5.4), so it stays in the library (5.7). The policy can never make it skip a
check. A good schedule never meets the guard; the guard's counters
(`Held`, `Missed`, `Blocked`) show where a schedule is not good enough.

**The guard's checks, before acting:**

| Carrier | Acts when |
|---|---|
| Merge (the schedule's turn or slot, 4.7, 4.8) | lock: the zone is free and the last load `MinGap_um` past it; slot: the window is still free and reachable, and the load is on its slot at the commit point |
| Stopper (release) | the carrier downstream is `InletReady` and has room for the load's extent plus `MinGap_um` |
| Diverter (outlet o) | the target outlet's carrier is `InletReady` with room for the load; the pusher is home; the **next** load is far enough behind that the pusher's stroke and return finish before it arrives (`CycleTravel_um` of the actuator) |
| Indexed (inlet i -> outlet o) | it is empty and in position for the inlet; later, the outlet's carrier is ready, before delivering |

**What the guard does when it is not safe:**
- a merge or a stopper **waits**, holding the load;
- a diverter whose chosen outlet is **not ready** when the load passes cannot
  wait. The load goes the carrier's default way (4.4), and `Blocked` is
  counted. The policy can avoid this by looking at the outlets' readiness
  before it answers;
- a diverter whose **next load is too close** for a second stroke lets that
  load go straight on (counted). A policy that wants both diverted must
  meter the loads upstream (a stopper or a merge with a gap).

**The information the policy gets** for a good answer is read through the
carrier: each outlet's `InletReady` and free room, the gap to the next load
(`LoadManager`), and the waiting time per inlet. A scheduling policy is
plain program code, like routing:
- first come, first served;
- the main line first;
- the longest queue first;
- alternate.

**Routing to the right port** is checked twice:
1. `Network.Check`, at start-up: every outlet the program may answer is
   linked to a carrier that leads somewhere. The validator also shows which
   destinations can reach which chute (7.2).
2. The guard, at run time: an answer out of range or not linked gives the
   default (4.4).

### 4.6 Where destinations come from (Q21)

A load's `Destination` is set by the program, from one of two sources, or
both:

| Source | How | When it arrives |
|---|---|---|
| **A rule table in the program** | a `RuleTable` (or the program's own code) maps a code, a code range, a weight class or a size to a destination; filled in `Configure`, or from today's `RouteBook` | at once, when the code / weight is known |
| **A server** (a warehouse host, WMS) | the program sends the code to the server over a `TcpLink` (TCP for now, Q24; 6.4), tagged with the load's handle; the server answers with the destination | scans later; matched to the load by its tag, wherever the load is |

- The server is **one more device link** with its own codec (decoding into
  `StationResult.Destination`), used by the program's policy code. It is not a station: it serves no point on a
  carrier.
- **No answer from the server in time:** the program may fall back to its
  rule table; otherwise it records `NoDestination`, its reject policy
  decides (5.7), and at a decision point without an answer the carrier's
  default applies (4.4).
- Asking early (at identification) leaves the most time before the first
  decision point.

### 4.7 Merges: the schedule, a lock, and synchronised induction (reviews 20, 21)

The demo layout feeds its infeed from four belts: `belt_5` at its start
(straight, inlet 0), `belt_2` and `belt_3` onto its left edge and `belt_4`
onto its right edge (side inlets, 45 degrees). Today nothing keeps their
loads apart: every feeder runs whenever the zone permits.

**1. Collisions are avoided by the schedule** (review 21). Every load that
enters a shared carrier gets its place there from a **schedule**, the
program's policy (its contract: 4.8), before it moves into it: *which* load goes next,
and *where* (which window) it lands. The library carries the plan out and
checks it (4.5); it never invents an order of its own.

| Layer | Who | Does |
|---|---|---|
| **Schedule** | the program's policy, in the slot server (4.8.4) | orders the requests and gives each a **window** (a lock turn, or a slot on the merge line): main line first, longest wait first, alternate, by destination, ... |
| **Mechanism** | the library: `MergeLock` (3), or the `SlotServer` and an `InductionController` per induction (4, 4.8) | holds a load until its turn, or drives its sync section so it lands in its slot |
| **Interlock** | the library: the server's checks, the controller's commit point | the safety distance is never broken: no overlapping or unreachable grant; a load not on its slot at the commit point is **stopped** before the edge and its slot given back; counted (`Held`, `Missed`). The policy cannot switch it off |

The **same schedule** serves every merge, whichever mechanism carries it
out: a merge module where N inlets meet one outlet, and the main induction
line where side inductions merge into the loads already arriving straight
on (`belt_5`). On the infeed, the straight loads take windows too: they are
part of the plan, not a stream the side loads must dodge.

**2. A merge is a port, and its zone.** A side inlet is the main carrier's
port (`PlaceInlet`, 4.2 item 4); its **merge zone** is the stretch of the
main carrier a merging load covers (`width / sin(angle)` of the edge, plus
its own extent, 5.1). A merge module of its own (the `Merge` kind) is a
short carrier whose whole length is the zone.

**3. A common merge (N inlets, 1 outlet): a lock.** For a merge module, or
any merge where the feeders stop and start:
- **`MergeLock`**: one load at a time in the zone. The schedule grants the
  lock to the next waiting inlet; that feeder runs, the others hold their
  head loads at their **gate eyes** (`EyeUse#Gate`, `Hold` on the feeder).
- **Released** when the load's tail has left the zone **and** it is the
  **safety distance** (`MinGap_um`) past it on the outlet: the next load
  can never close in on it. The release is by tracked travel, confirmed by
  the zone's exit eye where there is one.
- It is today's wheel ownership (`Engage` / `ReleaseActuator` /
  `Holding`) generalised: an owner, a release point, a conflict counter.
- **Simple, safe, and slow**: the outlet carries one load per lock cycle
  (the zone length plus the safety distance over the outlet speed). Good
  for merges of a few loads a minute; too slow for an induction line.

**4. Side induction onto a moving main line: slots and synchronisation**
(review 21, [belt_control](https://github.com/waxz/belt_control)). The
main line never stops; the side loads are **landed into gaps**:
- **`SlotTable`** (a part of the slot server, 4.8.4): the windows on the
  merge line, each a stretch `[S_line_um, S_line_um + Length_um)` in the
  line's own coordinate (4.8.1: the merge line may be several carriers,
  lines and arcs) that moves with the travel of the carrier it is on;
  free, **granted** (to a load not yet on it), or **occupied**. Straight
  loads take theirs at their induction; each side load is granted one on
  request.
- **The slot length is a parameter** (review 22): `DefaultSlot_um`,
  **1.2 m** unless the program sets it, and the schedule may give a slot
  its own length when it reserves it (a long load, a wider gap after a
  heavy one). The interlock refuses a load whose extent along the travel
  (5.1) plus `MinGap_um` does not fit its slot.
- **A side induction is a chain of short belts** (review 22), each a
  carrier of its own (one segment, 4.2), each with its declared drive
  (3.2). From its induction eye to the main carrier's port:

  ```
  induct eye                                   gate eye        commit point   port
     | [io belt] -> [io belt] -> [io belt] ->  |  [sync belt] -> [sync belt]  |  -> main carrier (side inlet)
       metering: start / stop, fixed speeds       sync section: speed-controlled, driven together
  ```

  - **The last belt is mitred** along the main line's edge: its end is the
    edge itself (`width / sin(angle)` long), so the whole load leaves it
    onto the line; a square end would leave a triangle of it beside the
    line (step 2b's demo layout).
  - **Metering belts** (I/O speed-select, or speed-controlled used as
    such): accumulate and space the loads, one load per short belt; the
    last holds its head load at the **gate eye** at the sync section's
    entry until the section is free.
  - **The sync section**: the contiguous speed-controlled belts before the
    port. It takes **one load at a time** (a lock on the section, as in 3),
    and **all its belts get the same speed command** while that load is on
    any of them, so it crosses their joins without slip. Its length (gate
    eye to commit point) is the distance the controller has.
  - The validator finds both from the declared drives and the links: a
    sync section must be speed-controlled throughout and long enough
    (item 6); an I/O belt after the gate, or between sync belts, is an
    error.
- **`InductionController`** (one per induction, bound to its sync
  section; its request and its cycle: 4.8.3): it drives the section's load
  so that it reaches the port **when its slot does, at the speed along the
  main line**. This is
  belt_control's controller, which is `ConveyorSyncController` here
  (`libs/axdev-logistics`); the **control variable is the sync section's
  speed setpoint**:
  - in the section's own coordinate, measured to the port along its path:
    the load at `-d_load`; its slot at `-d_slot / cos(angle)`, moving at
    `v_main / cos(angle)` (the slot reaches the port in `d_slot / v_main`;
    in that time the load must cover `d_load` and arrive at that speed, so
    its speed along the main line matches);
  - trigger when the gap crosses the required distance, then the smoothstep
    ramp (`EvalSmoothstepProfile`) with proportional position feedback;
    the load may enter the section moving (a metering belt's fixed speed)
    or from standstill at the gate: the ramp starts from its speed.
- **What the library adds to belt_control**, whose controller is one
  parcel and one target and never resets:
  - **one controller per induction, reset for each load**, bound to the
    load and its slot, and running only while it has a load to add;
  - **feasibility before the grant**: the request carries the earliest
    (and latest) time the load can reach the port, from the sync section's
    remaining length and its belts' declared `MaxSpeed_mps` and
    `Accel_mps2` (the smallest of them); the server grants only a slot
    reachable in that window, and the controller checks it again;
  - **the command clamped** to `0..v_max` (today's port does not clamp,
    and does not check `maxAccel`, axdev-logistics.md);
  - **the interlock**: at the **commit point** (the last point where the
    sync section can still stop before the edge, from its declared
    `Decel_mps2`) the load's position error must be within its slot's
    margin. Otherwise the section stops the load there, the slot is given
    back, and `Missed` is counted;
  - positions from the tracked load (5.2, integer um), turned into short
    `LREAL` distances to the port only for the controller.
- **Several side inductions** each have their own sync section and
  controller, and all of them ask the **one slot server** of their merge
  line: its schedule is where they are coordinated.

**5. Which one where.** A merge module, or feeders that may stop: the lock
(3). An induction line onto a main line that keeps running: slots and
sync (4). Both take their order from the schedule (1), and both keep the
interlock.

**6. What a layout must satisfy** (the validator, 7.2):
- side joins as in 4.2 item 4: on the edge, within the path, not
  overlapping;
- no side inlet between a junction's decision point and the junction: a
  load merged there would never be asked (4.2 item 3);
- no occupied, jam or full eye inside a merge zone: merging loads block it
  sideways, at odd times;
- the main carrier at least as fast as a feeder's speed along it
  (`v_main >= v_feed x cos(angle)`);
- every source carrier has an induction eye;
- with the lock: a gate eye on every feeder, at least its stopping
  distance (`DesignSpeed_mps^2 / (2 x Decel_mps2)`) plus a margin before
  its outlet;
- with sync: every side induction's chain ends in a sync section of
  speed-controlled belts (declared, 3.2), long enough for the ramp from
  standstill to `v_main / cos(angle)` at the section's `Accel_mps2` plus the
  commit distance; no I/O belt after the gate eye; a gate eye at the
  section's entry;
- the slot length (default 1.2 m) at least the longest expected load plus
  `MinGap_um`, and the main carrier's speed times the time between slots
  covering the inductions' rate (a warning: the line is over its capacity).

**Not in this step:** loads straightened by a guide rail are taken as
straightened at once; a merging load lands on the edge's half across (a
banner corrects it). No re-slotting of a load already committed.

### 4.8 Induction by request: the slot server and the induction controller (reviews 23, 24)

A merge's policy is dynamic: many loads, several inductions, one stretch of
main line, a plan that changes every scan (review 23). Review 24 places it:
**the induction asks, the schedule answers, the induction tracks.** It is
the stations' pattern (6), an asynchronous request and response, applied
to slots:

```
 induction controller i (Requests[i])              slot server (Responses[i])
 ------------------------------------              ---------------------------------------
 a load ready at its gate: new Id, Requesting -->  Seen; the schedule policy decides
                                                    when, which slot, how long
 waiting (no motion into the merge)          <--  Granted: the slot, its distance to port i,
                                                    its speed there, its length (every scan)
 Tracking: drive the sync section so the     <--  D_um, V_mps rewritten every scan
 load meets the slot's position and speed
 Committed (past the stop point)             -->  the slot frozen
 Landed: on the main line, synchronised      -->  the slot occupied
 idle once the server has Closed the Id      <--  Closed
```

**The induction controller runs only when it has a load to add**, and stops
controlling once that load is synchronised with its slot: on it within the
slot's margin, at its speed within `SyncTolerance_mps`, and handed over onto
the main line. Between loads it is idle: its belts follow their
plain run command (metering, 4.7).

**The slot server may be in this PLC or in another one.** They exchange
two arrays of state, one entry per induction, matched by the request's id
(4.8.2): in this PLC shared in memory, across PLCs as **PROFINET cyclic
data** (an I-device's transfer areas), with no TCP. Either way the
controller never assumes an answer in the same scan, and never moves a
load into the merge without a valid one.

#### 4.8.1 One coordinate for the merge line

The merged line is **not always one straight belt**. It may be several
carriers, lines and arcs (one segment each, 4.2), with side inductions on
any of them, on either edge, on a curve too. So everything the server and
the controllers exchange is **normalised** to the line, never to a carrier:

- **The line coordinate** `S_line_um` (`LINT`, um): the distance along the
  merge line's centre path from its start, continuous across its carriers
  (each carrier's `Path.Length_um` added in link order). A `MergeLine`
  part lists its carriers in order and maps both ways: (carrier, S on it)
  to `S_line_um`, and back.
- **The line speed** `V_line_mps`: the surface speed along that path at a
  given `S_line_um` (the speed of the carrier there). Slots move through
  each carrier's own travel, so carriers of the line may run at different
  speeds (a slower curve); a slot's speed is the speed where it is.
- **Each port** has its `S_line_um` (its carrier's offset plus its S) and
  its **angle to the line's tangent there** (on an arc, the tangent at the
  port, from `PoseAt`). That is all a controller needs of the line's shape.
- **The slot table** is kept in `S_line_um` (integer, so exact and without
  drift, review 6): each slot a stretch `[S_line_um, S_line_um +
  Length_um)` advanced every scan by the travel of the carrier it is on.
  On an arc the length is on the centre path; the validator checks the
  inner edge still leaves `MinGap_um` (4.7, item 6).
- **The exchange carries distances to the asking port, not positions**:
  "your slot's centre is `D_um` before your port, moving at `V_mps` there"
  (4.8.2). A controller in another PLC then needs no copy of the line's
  geometry, and a curve or a speed change upstream changes nothing in it.

#### 4.8.2 The exchange: two arrays, matched by id (review 25)

The client and the server share **two arrays**, one entry per induction:
`Requests[i]`, written only by induction i's controller, and `Responses[i]`,
written only by the server. There are no messages and no queue; each side
writes its entry as **state**, every scan, and reads the other's:

```
                 Requests[0..INDUCTION_CAPACITY-1]   (each written by its controller)
 controller i  ------------------------------------------------------------>  slot server
               <------------------------------------------------------------
                 Responses[0..INDUCTION_CAPACITY-1]  (all written by the server)
```

```
TYPE SlotRequest : STRUCT          // Requests[i]: induction i's one request (28 bytes)
    Id : UDINT;                    // this request; a new load, a new id (never 0). 0: no request
    State : USINT;                 // Requesting, Tracking, Committed, Landed, Missed, Cancelled
    Rank : USINT;                  // what the schedule may weigh (4.8.4; not Priority: reserved in AX)
    Destination : UINT;
    Load : UDINT;                  // the load's id
    Length_um : DINT;              // its extent along the line (5.1); 0: unknown, the default slot
    EarliestIn_ms : UINT;          // from now: the soonest it can reach the port
    LatestIn_ms : UINT;            // from now: the latest it can wait before its metering backs up (0: any)
    EchoSample : UDINT;            // the last Responses[i].Sample it read (the server measures the round trip)
    IdCheck : UDINT;               // Id again, written last (a torn read shows)
END_STRUCT;

TYPE SlotResponse : STRUCT         // Responses[i]: the server's answer to induction i (28 bytes)
    Id : UDINT;                    // the request it answers: the client acts only when it equals its own
    Result : USINT;                // Seen (not decided yet), Granted, Wait, Refused, Revoked, Closed
    Slot : USINT;                  // the slot granted
    RoundTrip_ms : UINT;           // measured from EchoSample: how old the client's view is
    D_um : DINT;                   // the slot's centre: how far before induction i's port (> 0: still to come)
    V_mps : REAL;                  // its speed at that port
    Length_um : DINT;              // the slot's length
    Sample : UDINT;                // the server's counter, one up each scan it writes: fresh data, not a frozen copy
    IdCheck : UDINT;               // Id again, written last: a torn read (half old, half new) shows as Id <> IdCheck
END_STRUCT;
```

**The rules, both sides:**
- **One request per induction.** The controller writes a new `Id` only when
  it is idle, which is after the server has `Closed` its last one: a
  landing or a miss is never overwritten before the server has read it, so
  a granted slot can never leak.
- **The id is the match.** A response counts only when `Id` (and
  `IdCheck`) equal the controller's own request (and a request only when
  its `Id` equals its `IdCheck`); anything else is an old
  answer, or none yet. The server treats a new `Id` in `Requests[i]` as a
  new request, and the same `Id` with a new `State` as the client's report.
- **States only go forward**: the client `Requesting` -> `Tracking` ->
  `Committed` -> `Landed` (or `Missed`, or `Cancelled` before commit); the
  server `Seen` -> `Granted` (or `Wait`, `Refused`) -> `Revoked` (only
  before `Committed`) -> `Closed`.
- **State, not events: written every scan.** While a slot is tracked, the
  server rewrites `D_um` and `V_mps` each scan; a lost update is just an
  older value, never a lost event.
- **Fresh or stale.** `Sample` must keep counting. A response whose
  `Sample` has not moved for `MaxAge_ns` is stale (the server or the link is
  gone): a controller not yet committed stops at its gate or commit point
  and starts again; one committed lands on its own (it is past stopping).
- **Time without a common clock.** Every time in the exchange is relative
  (`EarliestIn_ms`, `LatestIn_ms`), and the distance is the server's latest.
  The controller extrapolates from when it read it, by half the measured
  `RoundTrip_ms`: `D(t) = D_um - V_mps x (t - t_read + RoundTrip / 2)`. The
  error left is the round trip's jitter times the line speed (a 2 ms
  jitter at 2 m/s: 4 mm), well inside a slot's margin; the validator and
  the log show it.

**Where the arrays live:**

| Server | The arrays | Each scan |
|---|---|---|
| **In this PLC** | two arrays of the program (a `SlotExchange` instance the server and the controllers share) | written and read in place; the server and the controllers run in the same task, in scan order 5b (section 9) |
| **In another PLC** | the same two arrays, copied to and from **PROFINET cyclic data**: the client PLC is an I-device of the server PLC (or the reverse), `Requests` in its outputs, `Responses` in its inputs, through transfer areas | copied in step 1 and out in step 8 of the scan (section 9), like any I/O; no TCP, no connection to open, no protocol state |

- **Size:** 28 bytes each way per induction: 8 inductions take 224 bytes
  each way, well inside one PROFINET IO frame (1440 bytes) and a
  transfer area.
- **Consistency:** each entry must arrive whole. One PLC: one task writes
  both. PROFINET: the transfer area is configured consistent (S7-1500 I-device
  transfer areas are), and `Id` / `IdCheck` catch a torn copy wherever
  that is not guaranteed (a copy split over two blocks, or another
  transport).
- **Byte order and layout:** only fixed-size types (`UDINT`, `DINT`, `UINT`,
  `USINT`, `REAL`), no `LINT` and no strings, so both PLCs' layouts match
  field for field; distances to the port fit in `DINT` um (+/- 2147 m). The
  pack and unpack functions for the transfer areas come from the project's
  generator (`tools/generate_st_serde.py`), not by hand.
- **Update time:** the PROFINET update time (1 to 4 ms typically) and both
  scans make up the round trip; it is measured, not assumed.

#### 4.8.3 The induction controller

A library class, one per induction, bound to its induction chain's sync
section (4.7): `InductionController`. (Built so far, plan 2c.2b: the
request, the exchange's rules - its own id, `IdCheck`, a fresh `Sample` -
and the hold until `Granted`; `Tracking` lets the load go without the sync
control yet; `Closed` frees it.) Its cycle, every scan:

```
Idle --load at the gate eye--> Requesting     (a new Id; EarliestIn_ms / LatestIn_ms from its distance, speed, limits)
Requesting --Responses[i]: our Id, Granted--> Tracking   (ConveyorSyncController bound to the load and the slot)
Requesting --our Id, Wait--> Requesting        (the load stays at the gate; metering belts accumulate)
Requesting --our Id, Refused; or stale--> Cancelled -> (Closed) -> Idle -> a new request after RetryDelay_ns
Tracking --commit point, on its slot--> Committed  (no stopping from here on)
Tracking --off its slot at the commit point, Revoked, or stale--> Missed   (stopped before the edge)
Committed --handed over onto the main line--> Landed
Landed / Missed / Cancelled --our Id, Closed--> Idle    (a missed load asks again, from where it stopped)
```

- **Tracking** is belt_control's law (`ConveyorSyncController`, hardened:
  4.7): in the sync section's own coordinate, the target is the slot's
  centre at `-D(t) / cos(a)` moving at `V_mps / cos(a)`, `a` the port's angle
  to the line's tangent; the load is at minus its distance to the port; the
  command is the sync section's speed (`SpeedRequest_mps` on each of its
  belts, review 22), clamped to their declared limits.
- **It controls only while it has a load to add.** In `Idle` and `Waiting`
  it commands nothing beyond holding the gate; from `Landed` it hands the
  sync section back to its plain run command.
- **The interlock is the controller's own** (4.5): it never passes the
  commit point without a valid, current grant and the load on its slot.
- **A straight induction** (onto the line's start, or end to end) is the
  same controller with angle 0.

#### 4.8.4 The slot server and its schedule policy

**Built as a train** (review 36, `src/line/train.st`): the slot table is
`SlotTrain`, its slots cars a pitch apart that ride the line - every scan
each moves by the line's travel (`TrainAdvance`: its belt's measured speed
integrated over the scan), a car couples on at the start as the last moves
half a pitch on and uncouples past the end; the clients are one array of
`SlotClient` and `TrainServe` takes their requests and reports, grants the
waiting ones first come first served (each the nearest free car between its
`MinLead_um` and `MaxLead_um` before its port) and tells each its car's
place (`D_um`, `V_mps`). A client's load is moved into its car by its sync
tracker; `Landed` makes the car occupied, a car that passes the port
without its load is a miss and free again. The text below is the general
form (a remote server, the exchange's arrays, a policy interface).

`SlotServer`: a library class, one per merge line, holding the `MergeLine`
(4.8.1), the `SlotTable`, its view of the requests (one per induction,
`INDUCTION_CAPACITY`, from `Requests`), and the log. Each scan it reads
`Requests` (new ids, state changes), advances the slots by the line's
travel, runs its **schedule policy** on the open requests, and writes every
`Responses` entry:

```
INTERFACE ISlotPolicy              // the application's: the dynamic part
    METHOD Schedule                // (server): read the open requests and the slots; Grant / Wait / Refuse them,
                                   //   size slots, Revoke an uncommitted grant; each call checked by the server
END_INTERFACE
```

- **The server checks every grant**: the window free of every other slot
  plus `MinGap_um` at both ends, reachable in the request's
  `[EarliestIn_ms, LatestIn_ms]` (less the measured round trip), of a length
  the load fits. A policy cannot
  produce an overlapping or unreachable grant; it can only choose among
  safe ones, or wait. Refused calls are counted.
- **A grant may be revoked until it is committed**, then never. Loads on
  the main line (landed, or entered straight) occupy their slots until
  they leave the merge line.
- **Bounded and deterministic** (section 13): at most `INDUCTION_CAPACITY` x
  `SLOT_CAPACITY` window checks per scan; the same requests and slots give
  the same grants; ties by the longer wait, then the lower induction. A costlier policy spreads its search
  over scans.
- **What a policy may weigh**: throughput (the first reachable window),
  fairness (the longest wait; each request's `Latest_ns`, so no metering
  line backs up), the straight induction first or the side ones, priorities
  and destinations from the request (an order's deadline; a longer slot
  after a load the wheels turn sideways, for their switch time), the slot
  length per load (its measured length plus a gap; else `DefaultSlot_um`,
  1.2 m).
- **Reference policies** in the library, plain classes the program may use,
  wrap or replace: `FirstComePolicy` (the default), `PriorityPolicy`.
- **On a stop** of the merge line's zone, every belt stops on its own ramp:
  the server revokes every uncommitted grant; controllers already committed
  stop their loads before the edge if they still can (else they land as
  the line stops with them) and report; open requests stay open, and the
  policy starts again after the restart.

#### 4.8.5 Seeing and testing it

- **The log**: a ring (`SCHEDULE_LOG_CAPACITY`) of requests, grants,
  updates, reports and refused policy calls, with stamps, readable by
  monitor tools; counters per induction (landed, waits: mean and maximum,
  misses, invalid grants) and per line (slot use).
- **In st_sim** (`tools/sort_demo.py`'s plant model): server and
  controllers in one program, and also with the two arrays copied through
  a **simulated cyclic exchange** (an update time, jitter, a torn copy now
  and then, a frozen partner: the remote-PLC case); random arrivals; two policies
  compared on throughput, maximum wait, misses and collisions (zero).
- **A time-space diagram** in the report: `S_line_um` against time, slots
  as bands, each load's track from its gate onto the line, misses marked.
- **AxUnit**: the controller against a scripted `Responses` entry (a grant
  for another id ignored; waits; revoke; a torn entry; a stale `Sample`; a
  missed commit; no new id before `Closed`); the server against scripted
  `Requests` (no overlapping grant whatever the policy calls; revocation
  refused once committed; a stop revokes; a report never lost).

## 5. Loads

### 5.1 The load record

```
TYPE Load : STRUCT
    Id : UDINT;
    State : (Inducted, Identified, Routed, Diverted, InProcess, Done, Lost);
    Carrier : UINT;                // where it is: the current carrier (fast lookup)
    S_um : LINT;                   // ... and how far along it (computed from the travel, 5.2)
    Lateral_m : REAL;              // its centre across (a banner; else the middle)
    RelYaw_rad : REAL;             // its long axis relative to the travel (0, or PI/2 after a transfer)
    Velocity_mps : REAL;           // its carrier's speed
    Error_um : LINT;               // how far S_um may be off now (5.4)
    Pose : Pose;  PoseAt_ns : LINT;                              // the 4-DOF pose, advanced on demand (2.2)
    Length_m, Width_m, Height_m : REAL;  ShapeValid : BOOL;      // eyes, banner, DWS
    Weight_kg : REAL;  WeightValid : BOOL;                       // scale
    Code : UDINT;  CodeValid : BOOL;                             // hand scanner or code reader
    ReadCode : UDINT;                                            // a later read that differed from Code (5.6)
    Attributes : ARRAY[0..ATTRIBUTE_CAPACITY - 1] OF DINT;       // the application's (e.g. steps done)
    Issues : WORD;                 // what went wrong for this load: facts the library records (5.7)
    Destination : UINT;  Rejected : BOOL;  NextOutlet : INT;   // Rejected: set only by the program's policy (5.7)
    // timestamps (review 11), all on the program's clock (ns)
    Created_ns : LINT;             // inducted
    Entered_ns : LINT;             // entered its current carrier
    Confirmed_ns : LINT;           // its position was last corrected (5.3)
    Updated_ns : LINT;             // any field last changed (a property merged, a destination set, an issue)
    Finished_ns : LINT;            // reached its final destination, rejected out, or lost: moved to the archive (5.5)
END_STRUCT;
```

The **extent along the travel** is `Length_m` at `RelYaw_rad` 0 and
`Width_m` at PI/2 (in general `|Length_m x COS| + |Width_m x SIN|`): what an
eye, a pusher or a stopper sees.

### 5.2 Position from the carrier's travel; points by thresholds

A load rides on its carrier. It stores where it was last placed, and the
carrier's travel then:

```
S_um = Origin_um + (carrier.Travel_um - OffsetTravel_um)       // exact: integers
```

Nothing is computed per load per scan (review 6, Q16). A load is looked at
only **when it reaches one of its carrier's points** (3.4). For each point,
the next load due there arrives when the carrier's travel reaches

```
threshold_um = OffsetTravel_um + (point_um - Origin_um)
```

That is **one integer compare per point per scan**, whatever the number of
loads. When it is reached, the point acts:
- an eye matches the edge to the load (5.3);
- a station sends its request (6);
- the decision point asks the program (4.4);
- the outlet hands the load over (5.5).

Then the point moves on to the next load in order. The **4-DOF pose** is
computed only when asked for (`LoadManager.Pose`: the HMI, logging, the
Python view), and cached for the scan.

### 5.3 Corrections: every sensor and station that knows

Anything that **knows** where the load is re-places it: `Origin_um`,
`OffsetTravel_um` and `Error_um := 0`, then its thresholds are recomputed.

| Source | Knows |
|---|---|
| an eye's rising / falling edge | the leading / trailing edge is at the eye: `S_um = eye -/+ extent / 2`; the extent between the edges is measured |
| a banner | its edges along, `Lateral_m` across |
| a stopper | a held load's front is at the gate |
| an indexed carrier | a received load is centred on it |
| a station (process, robot, scale on a stop) | where it positioned, clamped or placed the load |

**Matching** an edge to a load: the load on that carrier whose predicted
position is nearest, within its window (5.4). The carrier's loads are kept
in position order, so it is a binary search near the point.
- Nothing in the window: an **unexpected** load. A new one is created there
  with the issue `Unexpected`, and counted.
- A load that passes a point by more than its window without an edge:
  **lost**. It is finished as lost (moved to the archive, 5.5), counted and alarmed.

### 5.4 Windows, and calibration (review 4 Q8, review 5 Q13)

```
Error_um = base_um + slip x (travel since the last correction)    // base: sensor resolution + scan time x speed
window   = k x Error_um                                           // k: e.g. 3
```

`slip` is a **setting per carrier**, chosen from its real conditions:
surface, friction, distance between sensors, ramps. In **calibration mode**
each correction records the error actually seen against the travel. A
`CalibrationReport` per carrier gives the mean, the maximum and a suggested
`slip`, readable in the watch table and by the Python tool. **A person sets
the value**; the program never changes it by itself.

A pusher, a stopper or a station acts only on a load whose window is
narrower than its own tolerance. Otherwise the load goes straight on and
is counted (S4).

### 5.5 `LoadManager`: a running database and an archive (review 11)

*Since review 31 loads ride inside their carrier (section 15): no global
table; the archive of finished loads is the chute's. The table below is
the first generation's `LoadManager` (kept until plan step 7).*

Loads live in **two places**, because they need two different things:

| | **Running** | **Archive** |
|---|---|---|
| holds | loads in process: on a carrier, at a station, on a robot or AGV | finished loads: delivered (a chute, a sink), rejected out, lost |
| record | the full `Load`: tracking fields, properties, destination | a compact `LoadRecord`: id, code, properties, destination, final carrier, issues, timestamps; **no tracking fields** |
| indexes | handle table, id and code hashes, per-carrier rings, point thresholds | none: a ring, newest last |
| capacity | `LOAD_CAPACITY` (e.g. 256): the loads that can be in the plant at once | `ARCHIVE_CAPACITY` (e.g. 1024): the most recent; the oldest is overwritten (counted) |
| cost per scan | O(points) (5.2) | nothing |
| kept for | as long as the load is in the plant | until overwritten, or exported |

**Finishing a load** (`Finish`, O(1)): when it reaches a carrier with no
outlet (a chute, a sink), is taken out as rejected, or is declared lost, it
is **moved to the archive**:
1. copy its compact record to the archive ring;
2. remove it from its carrier's ring and the id / code indexes;
3. free its slot (the generation advances, so a stale handle is refused).

From then on nothing tracks it, and the running database stays small and
fast.

**The archive is for looking back**, not for control:
- the HMI's "where did parcel 4711 go?";
- the counts per destination;
- the export to a server. The program sends archived records over a
  `TcpLink` (Q24) as they come, and the server keeps the long-term history.
  A PLC is not a database: the ring only bridges an outage of the server.

A search in the archive (`FindArchived(id or code)`) is a linear scan of
the ring. It is meant for an operator's request, not for every scan; with
1024 records it is bounded, and it can be spread over scans if needed.

```
CLASS FINAL LoadManager
    // running: in process
    METHOD PUBLIC Create : Handle        // induct: (carrier, s_um)                                       O(1)
    METHOD PUBLIC Get : Status           // (handle) -> the Load, S_um computed now                        O(1)
    METHOD PUBLIC ById, ByCode : Handle  // by id, by code (QR)                                              O(1) expected
    METHOD PUBLIC Count, At              // the loads on a carrier, in position order                       O(1)
    METHOD PUBLIC Nearest : Handle       // (carrier, s_um, window): binary search                          O(log n)
    METHOD PUBLIC Pose : Status          // (handle) -> x, y, z, yaw: on demand, cached for the scan         O(1)
    METHOD PUBLIC Place : Status         // a correction (5.3); in calibration mode, records the error
    METHOD PUBLIC Merge : Status         // a station's result into the load's properties
    METHOD PUBLIC SetDestination : Status
    METHOD PUBLIC AddIssue : Status      // the library's parts record an issue (5.7); queues the handle once
    METHOD PUBLIC TakeIssue : Status     // the program's reject policy: the next load with new issues      O(1)
    METHOD PUBLIC Reject : Status        // the program's reject policy only (5.7)
    METHOD PUBLIC Advance                // per scan: the points' thresholds -> hand-overs, finishing, lost   O(points)
    METHOD PUBLIC Finish : Status        // to the archive: delivered, rejected out, lost                     O(1)
    // archive: finished
    METHOD PUBLIC Archived : Status      // (i) -> the i-th newest LoadRecord                                O(1)
    METHOD PUBLIC FindArchived : Status  // (id or code) -> its LoadRecord: a scan of the ring, on request   O(archive)
    METHOD PUBLIC TakeExport : Status    // the next record not yet exported (for the server link)           O(1)
END_CLASS
```

| Running structure | Gives |
|---|---|
| one table of `LOAD_CAPACITY` loads; handles = index + generation (today's `ParcelTable`) | a stale handle is refused |

(Built so far, review 29: a load's handle is its **slot together with its
`Id`**. The slot is reused once the load finishes, so whoever keeps a slot
across scans - an `Induct` between a load's edges, a `BannerGate` over a
pass - keeps the `Id` with it (`IdOf`) and checks `IsLoad(index, id)`
before using it again; a slot alone would write to the next load in it.
Where a load is along its carrier, `Origin_um + (travel - OffsetTravel_um)`,
is computed in one private method, `AlongOf`.)
| hash indexes id -> handle, code -> handle (the `axdev-database` table generator) | lookups by id and code |
| per carrier, a ring of handles ordered by `S_um` (`PER_CARRIER_CAPACITY`) | loads enter at the inlet end, leave at the outlet end: order holds without sorting |

- **Queries change nothing** (B8). The commands keep every index in step:
  a running load is on exactly one carrier's ring and in the id and code
  indexes; an archived one is in none of them.
- **Hand-over:** at the outlet point, the load moves to
  `Network.Downstream(carrier, NextOutlet)` and keeps its properties and
  `Error_um`. If that carrier is full, the load stays and the case is
  counted; `InletReady` normally prevents it.

### 5.6 Induction: how loads enter (Q20)

Loads enter at the **induction point** of the first carrier: an `Induct`
part with an eye. A load is created at the eye's rising edge
(`LoadManager.Create`). Its shape is measured by what the line has
(built in 2c.1b):
- an **IR eye** measures one dimension: its length, from the carrier's
  travel between its edges (an eye that sees over a length of the travel,
  `Induct.Spot_um`, has that taken off); its width stays a default
  (`LoadManager.DEFAULT_WIDTH_UM`) and it rides on the centre line;
- a **laser banner** (`BannerGauge`) measures two: the length, the width
  (the widest single scan, within a beam pitch) and where across the
  carrier the load is (`TrackedLoad.Lateral_um`);
- every edge is taken in the middle between the scan that saw it and the
  one before.
The program shows the loads to the simulator (its `trackedLoads` slots),
which checks them against its parcels and plots them in its 3D page's tag
monitor (the plan's 2c.1b). Two ways of working, as in a real warehouse, can be
set per induction point:

| Mode | The worker | The code comes | Matching |
|---|---|---|---|
| **Scan, then place** | scans the label with a handheld scanner, then puts the load on the belt | **before** the load: the scanner sends it unsolicited | the codes wait in a FIFO (today's `CodeQueue`); the next load at the eye takes the oldest code |
| **Place, then pass** | puts the load on the belt | **after**: the load passes an in-line scanner and a scale downstream (`MeasureStation`s) | each station's reply goes to the load it was requested for (6.2) |

**Scan, then place: what can go wrong (S4, S7):**
- a load arrives with **no code waiting**: it is created without a code, with
  the issue `NoCode`;
- a code waits **longer than its time** (scanned, but never placed): it is
  dropped and counted (`StaleCodes`);
- a **second code** is scanned before the first load arrived: both stay in
  order, as in the FIFO today.

**Place, then pass:** the load has no code or weight until it passes the
stations. Routing questions asked before then are answered by the program
when the properties arrive (4.4: ask again next scan), within the
deadline.

**The hand scan is trusted** (Q22), and there is **no verification scan**
(review 12). If a line also has an in-line reader downstream, its read is an
ordinary reading of that load. Where it differs from the hand-scanned code,
the reader records it as `ReadCode` beside `Code`, and what that means is
the reject policy's decision (5.7), like any other reading.

### 5.7 Reject policy: in the program, not in the library (Q25)

The library classes **never decide that a load is rejected**. They record
what happened to it as **issues**, facts with no judgement, and count them:

| Issue | Recorded by | When |
|---|---|---|
| `NoCode` | `Induct` | a load reached the eye with no hand-scanned code waiting |
| `CodeDiffers` | `MeasureStation` (reader) | it read another code than the load already has (`ReadCode`) |
| `NoRead` | `MeasureStation` (reader) | the reader answered no-read |
| `ReadTimeout` | `MeasureStation` | no reply in time |
| `BadWeight` | `MeasureStation` (scale) | unstable, out of range, or no reply in time |
| `JobFailed` | `JobStation` | the job answered a fault, or timed out |
| `Unexpected` | `LoadManager` | an eye saw a load none was expected at |
| `NoDestination` | the program (4.6) | neither the rule table nor the server gave one (4.6) |

**A concrete class in the application decides.** It reads the issues and
sets `Rejected` (`LoadManager.Reject(handle)`), runs every scan (9, step 5),
and is written per plant, like the routing policy:

```
CLASS FINAL LineRejectPolicy                    // the application's: plain code, one place
    METHOD PUBLIC Run                           // every scan: each load with new issues, once
        VAR_TEMP handle : Handle; load : Load; END_VAR
        WHILE loads.TakeIssue(handle => handle) = Status#Ok DO   // bounded: at most ISSUE_QUEUE_CAPACITY
            loads.Get(handle := handle, load => load);
            THIS.Apply(handle := handle, load := load);
        END_WHILE;
    END_METHOD
    METHOD PRIVATE Apply
        VAR_INPUT handle : Handle; load : Load; END_VAR
        // this line: a missing or contradicted code goes to the reject
        IF (load.Issues AND (ISSUE_NO_CODE OR ISSUE_CODE_DIFFERS
                             OR ISSUE_READ_TIMEOUT OR ISSUE_UNEXPECTED)) <> WORD#0 THEN
            loads.Reject(handle := handle);
        END_IF;
        // heavy parcels without a valid weight go to manual handling, not the reject
        IF (load.Issues AND ISSUE_BAD_WEIGHT) <> WORD#0 THEN
            loads.SetDestination(handle := handle, destination := MANUAL_HANDLING);
        END_IF;
    END_METHOD
END_CLASS
```

- **Another line can differ** by changing only its policy class: it may
  trust the hand scan when an in-line read differs, or send a `NoCode` load
  round a recirculation loop to be read again.
- **A rejected load** takes each carrier's configured default (4.4), which
  on a sorter leads towards the reject.
- **What stays in the library** is what protects the machine and the load,
  not what a load means: a load whose position is too uncertain is never
  pushed (5.4); no answer by the deadline gives the carrier's default (4.4);
  a faulted job station stops (S3).

## 6. Stations: an asynchronous request and response

### 6.1 Two classes, one shape (Q18)

```
CLASS FINAL MeasureStation EXTENDS Module            // reads or weighs loads as they pass; several in flight
CLASS FINAL JobStation     EXTENDS Module IMPLEMENTS ICarrier   // does a job on one load at a time, holding it
    VAR PUBLIC
        // configuration
        Placement : Placement;                         // its trigger point on a carrier (2.3)
        Link : IDeviceLink;  Codec : IStationCodec;    // how it talks, and the device's messages (6.4)
        Timeout_ns : LINT;
        // state
        Busy, Done : BOOL;  Result : StationResult;
        Timeouts, Faults, LateReplies, Invalid : UDINT;
        Indicator : BOOL;                              // a busy / fault lamp
    END_VAR
    METHOD PUBLIC Scan                                 // per scan: the cycle (6.2)
END_CLASS

TYPE StationResult : STRUCT
    Ok : BOOL;  Code : UDINT;  Weight_kg : REAL;  Length_m, Width_m, Height_m : REAL;
    Port : INT;                  // a robot / AGV: where it put the load
    Destination : UINT;          // a server's answer (4.6)
    FaultCode : UINT;
END_STRUCT;
```

The same parts serve both: the link, the codec, the pending-request queue
and the timeout. They differ in one thing: a `MeasureStation` never stops a
load, and a `JobStation` holds the load until its job is done.

### 6.2 The cycle

```
MeasureStation (reader, scale): per load, several loads in flight
  a load reaches the trigger point --> Codec.Encode(load) -> Link.Send, tagged with the load's handle
  a reply for a tag                --> Codec.Decode -> StationResult -> merged into that load (6.3)
  a timeout for a tag              --> that load's property invalid; the issue ReadTimeout / BadWeight (5.7)
  an unsolicited reply (no tag)    --> a handheld scanner's code -> the induction FIFO (5.6)

JobStation (process, robot, AGV): one job at a time
Idle --a load held at its port--> Request         (Codec.Encode(load) -> Link.Send)
Request --sent--> Working                         (the load stays held: a stopper's Release waits)
Working --reply: done--> Release                  (result applied: 6.3; the stopper / port releases the load)
Working --reply: fault, or timeout--> Faulted     (the issue JobFailed on the load; Reset needed, S3)
Release --load gone--> Idle
```

- **Never blocking:** each scan the link is polled once (C1, C4).
- **Several in flight** (`MeasureStation`): the link keeps up to
  `PENDING_CAPACITY` requests, each with its tag (the load's handle) and
  deadline. A reply is matched by the protocol's own id (a sequence number,
  a transaction id), or by order for strictly sequential devices.
- **The reply goes to the load it was asked for**, wherever that load is by
  then. A reply after its timeout is discarded and counted (`LateReplies`).

### 6.3 The kinds are configurations

| Class | Kind | Request | Response | Applied to the load |
|---|---|---|---|---|
| `MeasureStation` | In-line reader (QR, barcode, camera) | a trigger, with the load id | code, or no-read | `Code`, `CodeValid`; no-read: issue `NoRead`, timeout: `ReadTimeout` |
| `MeasureStation` | Weight scale | weigh | weight, stable or not | `Weight_kg`, `WeightValid`; unstable or timeout: issue `BadWeight` |
| `MeasureStation` | Handheld scanner at induction | none (unsolicited) | a code | to the induction FIFO; the next load takes it (5.6) |
| `JobStation` | Process (cut, drill, press) | start a job: load id, recipe from `Attributes` | done / fault, measured values | an `Attributes` step marked done; fault: issue `JobFailed` |
| `JobStation` | Robot | pick at port i, place at port j (j decided by the program, 4.4) | done, the place it used | the load moves to that carrier and position (`Place`) |
| `JobStation` | AGV | fetch from a dock, deliver to a dock | done, the dock | on the AGV while travelling (the station is its carrier), then on the dock's carrier |

A **robot or AGV is a carrier** while it holds a load (`ICarrier`: no
travel, `InletReady` when idle). The network links it like any carrier, and
`LoadManager` hands loads to it and back.

### 6.4 Device link and codec (review 5, 6)

```
INTERFACE IDeviceLink              // the transport, shared by every device on it
    METHOD Send : Status           // (bytes, length, tag): Ok, or Busy when PENDING_CAPACITY are out
    METHOD Poll                    // per scan; never blocks
    METHOD TakeReply : Status      // Ok: a reply, with its tag (0: unsolicited); Empty
    METHOD TakeTimeout : Status    // Ok: a request timed out, with its tag
END_INTERFACE

INTERFACE IStationCodec            // one device type's messages
    METHOD Encode : UDINT          // (load) -> the request bytes; their length
    METHOD Decode : Status         // (reply bytes) -> StationResult; Invalid for a malformed reply
END_INTERFACE
```

| Link | Transport | When |
|---|---|---|
| `TcpLink` | TCP (`TcpClient`, `TcpStreamParser`, a framing `IFrameCodec`) | **first** (review 6) |
| `DiscreteLink` | the I/O image: a trigger bit out, result bits / words in, a sequence counter | first |
| `ModbusLink` | Modbus TCP, later Modbus RTU | later |
| `SerialLink` | RS-485 / RS-232 | later (review 6) |
| `MqttLink` | `MqttConnection` | when a device needs it |

**The first codecs (Q20):**
- a **barcode / QR telegram**, shared by the handheld scanner (unsolicited
  codes) and the in-line reader (triggered reads); the simulator's scanner
  is the first test device;
- a **scale telegram** (weight, stable flag).

A malformed reply is `Invalid` and treated as a failed response (S4).

## 7. Network: the programmed topology

### 7.1 In the program (review 2, 5)

*Since review 31 there is no network object (section 15): the topology is
the tracker's `HandOver(fromBelt, toBelt)` calls by name, in flow order, and each
carrier's path; `plant_topology.py` reads those to compare with the layout.
The `Network` class below is the first generation's (kept until plan
step 7).*

The application builds everything in `Configure`, following the layout:
- the paths (3D points);
- the ports and links;
- the placements;
- the induction points;
- the stations' links and codecs.

`Network` stores and checks it:

```
CLASS FINAL Network
    METHOD PUBLIC Add : UINT            // a carrier or a station -> its id
    METHOD PUBLIC Connect : Status      // (fromCarrier, outlet) -> (toCarrier, inlet)
    METHOD PUBLIC Check : Status        // once, after Configure
    METHOD PUBLIC Downstream : UINT     // (carrier, outlet) -> carrier                       O(1)
END_CLASS
```

`Connect` refuses bad calls one by one: a port out of range, a port already
linked, a full table. `Check` then looks at the whole:
- every outlet is linked, or the carrier is a sink;
- every carrier with more than one outlet (or inlet) has a configured
  default (`Decision.Default`) that is a linked outlet (4.4);
- every station stands on a carrier;
- paths join at their links (end point = next start point).

If `Check` is not Ok, nothing runs (S1, S4).

```
METHOD PUBLIC Configure : Status
    // carriers: paths, ports, motors, sensors (each a configuration of one of the two classes)
    infeed.Path.Add(Line(start := P(0.0, 0.0, 0.8), end := P(4.0, 0.0, 0.8)));
    infeed.AddSensor(Eye(use := Occupied, s_um := LINT#3800000));
    induct.Configure(carrier := infeed, eye := 0, mode := InductMode#ScanThenPlace);   // 5.6
    div1.Path.Add(Line(start := P(4.0, 0.0, 0.8), end := P(6.0, 0.0, 0.8)));
    div1.Ports(inlets := 1, outlets := 2);    div1.AddMotor(Pusher(...));
    lift.Path.Add(Lift(start := P(14.0, 0.0, 0.8), end := P(14.0, 0.0, 3.8)));          // an IndexedCarrier
    // stations: placement, link, codec
    handScanner.Link := handTcp;   handScanner.Codec := barcodeCodec;      // unsolicited codes -> induct
    reader.Place(carrier := infeed, s_um := LINT#2000000);   reader.Link := cameraTcp;  reader.Codec := barcodeCodec;
    scale.PlaceAt(P(1.0, 0.0, 0.8));                         scale.Link := scaleTcp;    scale.Codec := scaleCodec;
    // the network
    network.Add(infeed); network.Add(div1); network.Add(chute1); network.Add(div2); network.Add(lift); ...
    network.Connect(fromCarrier := infeed, outlet := 0, toCarrier := div1, inlet := 0);
    network.Connect(fromCarrier := div1, outlet := 1, toCarrier := chute1, inlet := 0);
    network.Connect(fromCarrier := div1, outlet := 0, toCarrier := div2, inlet := 0);
    network.Connect(fromCarrier := div2, outlet := 0, toCarrier := lift, inlet := 0);
    network.Add(reader); network.Add(scale);
    Configure := network.Check();
END_METHOD
```

The routing itself is not here: it is the application's policy code (4.4),
run every scan.

### 7.2 Python: parse, visualise, validate (review 4, 5)

`tools/plant_topology.py` reads the application's `Configure`. It either
parses it or runs it in `st_sim` and records the calls. Then it:
- **draws** the plant from the placements: the carriers' 3D paths, the links
  as arrows, the sensors and stations at their positions, and which
  carriers ask decisions. It overlays the simulator's layout, as an HTML / SVG
  page with a top view and a side view for levels;
- **validates** it:
  - the links against the layout's `connections` and geometry;
  - each placement where the layout has it;
  - the widths where carriers join (4.2, item 4): side ports on the edge,
    each side join's stretch of the edge (width / sin angle) within the path
    and clear of the others, no narrower carrier end to end;
  - merges (4.7, item 6): no side inlet between a junction's decision point
    and the junction, no eye inside a merge zone, the main carrier fast
    enough for its feeders, an induction eye on every source carrier; with
    a lock, a gate eye on every feeder, far enough to stop in; with sync, a
    sync belt long enough and a velocity-mode drive;
  - unlinked ports, defaults to unlinked outlets;
  - each table's use against its `CONSTANT` capacity;
- **reports** the differences. It never writes the program.

**A line on the data-and-functions library** (section 15, reviews 31-34)
has no network object for this tool to read: its tracked belts are plain
structs, its flow is `HandOver` calls in code, and an `Eye` records no belt
(its belt is in its `EyeUpdate` call). `tools/line_topology.py` validates
it instead: it runs `Configure` in st_sim and reads every named
`TrackedBelt` and `Eye` by type, reads the `HandOver` and `EyeUpdate` calls
from the application's source by name, and checks the paths, that every
non-sink belt hands on, the end-to-end joins (gap, turn) and the side joins
(onto the next belt's surface), each eye on one belt; with `--layout` the
belts' ends and eyes against the layout - always saying how many it
compared. `plant_topology.py` stays for the first generation until plan
step 7.

**The application's comparison is a test** (review 29). For the merge demo,
`tools/test_plant_demo.py` `LayoutMatchTest` runs it on `MergeLine` against
`merge_demo.json` and requires no error and no warning, **and the number of
carriers compared** (25): a refactor that made the tool see no carrier (an
interface that extends `ICarrier`, which it did not follow) once left it
comparing nothing, reporting 0 errors. The same test checks each eye the
program names (`EYE_GATE`, ...) at its own layout sensor - the tool checks
that every sensor has an eye, not which number the program uses for it.

## 8. Zones and panel

```
CLASS FINAL Zone
    Members : ARRAY[0..ZONE_CAPACITY - 1] OF IModule
    METHOD PUBLIC Command(start, stop, reset)     // STOP a level that wins (S2); START / RESET on edges
    METHOD PUBLIC Scan(now_ns)                    // permit := Running AND no member jammed / faulted AND safety OK
END_CLASS
```

Today's tested rules carry over unchanged:
- STOP held stops the zone and refuses START;
- a jam, a motor fault, a reach fault, a station fault or the safety circuit
  opening stops the zone, and only a new START runs it again (S3);
- RESET never restarts.

**The control panel** (review 13; built: `ControlPanel`, `src/network/zone.st`):
- **Inputs:** its START, STOP and RESET buttons, as their final state (TRUE =
  pressed; NO / NC is the simulator's or the I/O layer's detail).
- **Outputs:** a run lamp (on while the zone runs), a fault lamp (blinking
  while a member is faulted), and a buzzer (from a fault until RESET is
  pressed).
- **Placement:** where it stands, so the topology view draws it.

**Hold is not stop** (review 27, design guide D5):

| | Hold | Stop |
|---|---|---|
| Causes | a waiting condition: a chute full; the plant not moving (the simulator's heartbeat still, S9); later: a downstream not ready | STOP, the E-stop, the safety circuit, a jam, a drive fault, the link lost (no frames) |
| The zone | stays `Running` | `Running` cleared |
| The carriers | `Act(permit := FALSE)`: nothing moves, so nothing is timed (a jam counts only while `Moving`) | the same |
| Afterwards | resumes by itself when the condition clears | only a new START (S3) |
| The panel | RUN blinks | RUN off; FAULT blinks for a fault |

The program computes the permit as `zone.Running AND NOT <hold reasons>`,
each reason a status field the monitor shows (`MergeLine.ChuteFull`,
`MergeLine.PlantStalled`).

The program passes the buttons to `Zone.Command` and calls
`panel.Update(running, faulted)` after it. `ControlBox` stays for station 1's
operator boxes. A carrier's `Indicator` (a chute full) is copied to its lamp
by the program.

## 9. Scan order

*Since review 31 every step is a call per named carrier (section 15):
`BeltSense(belt_2_a, ...)`, its policy, `BeltAct(...)`, and where loads are tracked `TrackTravel`, `EyeUpdate`, the `HandOver` calls.*

1. Copy the I/O image into the carriers' and stations' fields.
2. Every carrier's `Sense`: travel, speed, sensor edges.
3. `LoadManager.Advance`: the points whose thresholds the travel has
   reached. Edges are matched and corrected, hand-overs made, lost loads
   found; stations' triggers are raised.
4. Every station's `Scan`: send the requests due, poll the link, apply the
   replies and timeouts to their loads.
5. The application's policy code: its reject policy applies to loads with
   new issues (5.7); its routing answers the open decisions it can answer
   now (`Decide`); the rest wait for the next scan, until their deadline
   (4.4).
5b. The merges (4.7, 4.8): each `SlotServer` reads `Requests`, advances
   its slots, runs its schedule policy and writes `Responses`; each
   `InductionController` with a load to add writes its request, reads its
   response, and computes its sync section's speed (or stops the load at
   the commit point); a `MergeLock` grants its turn or releases. A remote
   partner's arrays are copied with the I/O image, in steps 1 and 8.
   (Built so far, the merge demo: step 3 is its `TrackLoads` - the
   inductions, the gates, `Advance` - and the clients' requests; a client
   waiting for a grant withdraws its induction's permits in step 7, a
   hold. No `SlotServer` yet.)
6. Every `Zone`: the permits; the program's hold reasons (8) withdraw them
   without stopping the zone.
7. Every carrier's `Act(permit)`, downstream first: reach switches, then its
   flow cycle (4.2).
8. Copy the outputs into the I/O image.

Every step loops over fixed arrays. The per-scan cost is O(carriers +
stations + points); there is no per-load work except where a load is at a
point.

Built so far (the merge demo, review 29): each carrier is registered once,
in one list (`MergeLine.List`: `Put(carrier, speed, side, drive)` - its
design speed, the network, the zone, its side induction, its drive's index
in the generated tag arrays), held as an `ICarrierScan`; steps 1, 2, 7 and 8
are loops over it. The program's scan around `Run` - the heartbeat both
ways, `Run`, the echo of the simulator's step (its latency), the
performance values - is one method, `MergeLine.Cycle`, called by the PLC
program and by the tests' frames alike, so the tests run what the PLC runs.

## 10. Capacities: `CONSTANT`s

Every size is a `VAR CONSTANT PUBLIC` of the class that uses it. AX does not
allow global constants in class declarations (st-docs
`01_program-structure/4_pou-interface.md`), so each class keeps its own.
The library's `README` lists them all in one table, the one place to look.
No preprocessor (review 5).

| Class | Constants | Start values |
|---|---|---|
| `Network` | `CARRIER_CAPACITY`, `LINK_CAPACITY`, `STATION_CAPACITY` | 256, 512, 32 (built: 256, 512) |
| `ContinuousCarrier`, `IndexedCarrier` | `PORT_CAPACITY`, `SENSOR_CAPACITY`, `MOTOR_CAPACITY` | 4, 8, 2 |
| `PointSchedule` | `POINT_CAPACITY` | 16 |
| `SlotTable` (4.7) | `SLOT_CAPACITY` (windows on a main carrier, free, reserved or occupied) | 32 |
| `SlotServer`, `SlotExchange` (4.8) | `INDUCTION_CAPACITY` (one request each), `LINE_CAPACITY` (carriers of a merge line), `SCHEDULE_LOG_CAPACITY` | 8, 16, 128 |
| `IoDrive` (3.2) | `SPEED_SELECT_CAPACITY` (fixed speeds) | 4 |
| `Induct` | `CODE_QUEUE_CAPACITY` (codes waiting for loads) | 8 |
| `ConveyorPath` | one segment (review 26) | - |
| `LoadManager` | `LOAD_CAPACITY`, `PER_CARRIER_CAPACITY`, `ISSUE_QUEUE_CAPACITY`, `ARCHIVE_CAPACITY` | 256, 32, 32, 1024 |
| `Load` | `ATTRIBUTE_CAPACITY` | 8 |
| each device link | `PENDING_CAPACITY` | 8 |
| `Zone` | `ZONE_CAPACITY` | 32 |

The Python validator reports each table's use against its capacity.

## 11. Safety (S1-S9)

| | How |
|---|---|
| S1 safe defaults | everything starts `Stopped`, outputs off; `Network.Check` not Ok -> nothing runs |
| S2 stop wins | STOP is a level; the safety circuit (relay, E-stop, hardware limiters) open -> no permit. Reach switches are control signals only |
| S3 no unexpected restart | jam, motor / reach / station fault, safety circuit opened, link loss: `Running` cleared, a new START needed; a faulted carrier or station needs Reset. A **hold** (8) is not a stop: it resumes by itself, the zone never stopped |
| S4 fail safe on bad data | a bad topology or placement refused; every failed, malformed or timed-out response, a missing or mismatched code and an unexpected load are recorded as **issues**, and the program's reject policy decides (5.7); no answer by the deadline or a bad answer -> the carrier's configured default, counted; a late answer ignored; a stale scanned code dropped; an uncertain position -> never pushed |
| S5 no stale commands | nothing feeds a carrier that isn't `InletReady`; a late reply is discarded; outputs only while the link and layout are confirmed |
| S6 bounded work | fixed capacities; links never block; loads looked at only at their points; poses on demand; exact integer travel |
| S7 visible | counters per carrier, station and link (`Jams`, `BadRoutes`, `Timeouts`, `LateReplies`, `Lost`, `Unexpected`); `State()` everywhere; calibration reports |
| S9 the link's heartbeat (review 27) | each side of a link that moves the plant sends a counter moving every cycle and watches the other's: the simulator (or a drive) puts the PLC's commands at rest when the PLC's stands still; the PLC holds when the plant's stands still (frames may still arrive) and stops when frames stop (S3). Built: the layout's `LinkWatchdog`, `SimHeartbeat` |
| S8 tested | the carrier's flows and policies, the station's cycle and `LoadManager` in AxUnit on small programmed networks; carriers in lockstep with the simulator's models; the whole plant in `plant_sim`; the topology by the Python validator |

## 12. From today's classes

The older classes stay for their own tests and for `apps/warehouse-line`;
each says so in its first comment line (LEGACY) and names what replaces it,
and `libs/axdev-logistics/README.md` opens with a "which to use" table
(review 29).

| Today | Becomes |
|---|---|
| `EquipmentModule`, `IEquipment` | `Module`, `IModule` (the one base) |
| `BeltDrive`, `Diverter`, `Stopper`, `Chute` | `ContinuousCarrier` configurations, with `Sensor` parts and `IDrive` adapters (`BeltDrive` becomes `FrequencyDrive` / `IoDrive`) |
| `Turntable`, `Elevator`, `PalletTransfer` | `IndexedCarrier` configurations |
| `ConveyorLine` | `Zone` + carriers' jam eyes + a `Merge` configuration |
| `PhotoEye`, `LaserBannerScanner` | `Sensor` (`Eye`, `Banner`) |
| `BarcodeScanner` | `MeasureStation` (reader) |
| `RobotCell` | `JobStation` (robot) |
| `CodeQueue` | kept, inside `Induct` (scan, then place) |
| `BeltTracker` | the carrier's travel |
| `ParcelTracker`, `ParcelRecord`, `ParcelTable` | `LoadManager`, `Load` and its table |
| `RouteBook` | kept: a code -> destination rule table in the program (4.6) |
| `RouteTable` | a `RuleTable` the program owns and calls from its policy code (4.4) |
| `TcpClient`, `MqttConnection` | kept, under `TcpLink` / `MqttLink` |
| `ControlBox`, `Pwm`, `ScanMonitor` | kept as they are |

**New types:**
- the four classes: `ContinuousCarrier`, `IndexedCarrier`, `MeasureStation`,
  `JobStation`;
- the parts: `Sensor`, `TravelCounter`, `PointSchedule`, `Decision`, `Induct`;
- paths: `ConveyorPath`, the `Point3`, `PathSegment` and `Pose` types, `Point3Of` (2.2; built in step 1);
- the network: `Network`, `ICarrier`, `NetworkLink` (7; built in step 1);
- drives: `IDrive` and its adapters (`IoDrive`, `FrequencyDrive`, then `ProfinetDrive`, `PtoDrive`; 3.2);
- the core: `Load`, `LoadRecord` (archived), `Placement`, `LoadManager`, `Network`, `Zone`, `StationResult`;
- the links: `TcpLink`, `DiscreteLink`;
- an optional helper for the program: `RuleTable` (4.4);
- the interfaces: `ICarrier`, `IDrive`, `IDeviceLink`, `IStationCodec`;
- one codec per device type (first: barcode / QR, scale).

That is about 20 small types, each with one job.

**Migration** (review 12, Q26: a simple `ContinuousCarrier` and the
validation workflow first). Each step keeps `apax verify` and `plant_sim`
green:

1. **The validation workflow**, before the classes it validates:
   - `tools/plant_topology.py` parses a `Configure`, draws it over the
     layout, and checks links, placements and capacities (7.2);
   - an st_sim harness that runs a carrier against the simulator's model in
     lockstep (as today's equipment tests), plus AxUnit tests;
   - both wired into `apax verify`.
2. **A simple `ContinuousCarrier`:**
   - belt, chute and diverter;
   - the paths (`ConveyorPath`, built in step 1);
   - `IoDrive` and `FrequencyDrive`;
   - `Sensor` with filtering and timestamps;
   - `Decision` with its guard;
   - a minimal `LoadManager` (running and archive, thresholds, eye
     corrections);
   - `Induct`.

   Tested on a small programmed line, validated by step 1.
3. Stopper and merge (scheduling, 4.5); sensor fault detection.
4. `MeasureStation` with `TcpLink` and the barcode codec; the reject policy
   in the test program.
5. `PlantControl` programmed on the network for `complete_plant.json`,
   validated, run end to end in `plant_sim`.
6. Later, when a plant needs them: `IndexedCarrier`, `JobStation`, `Arc` /
   `Lift`, `ProfinetDrive` / `PtoDrive`, calibration, the archive export.
7. Then remove the old classes.

## 13. Evaluation: structure and runtime (review 11)

### 13.1 Structure

**Size.** About 22 types:
- 4 working classes;
- 7 parts;
- 6 core types;
- 2 links;
- 3 interfaces;
- one codec per device type.

For comparison, `axdev-logistics` has 25 classes and interfaces today (all
the libraries together have 64), and the review-4 draft had about 50.

**Dependencies run one way.** Nothing depends on what is above it, so each
layer can be tested alone:

```
application (Configure, routing policy, reject policy)
   |  uses
Network, Zone, LoadManager                         <- know carriers / stations only through ICarrier, IModule
   |  uses
ContinuousCarrier, IndexedCarrier, MeasureStation, JobStation
   |  hold
parts: Sensor, TravelCounter, PointSchedule, Decision, Induct; ConveyorPath; IDrive adapters; links
   |  use
today's libraries: types, math, schedule, database (tables, hashes), communication (TcpClient)
```

One cycle has to be cut on purpose, and is. Carriers must not know
`LoadManager`, yet a carrier's decision needs the load. So `LoadManager`,
when a threshold fires, **hands** the carrier the load's handle
(`Decision.Ask(handle)`, through `ICarrier`). The carrier never calls back.

**What is essential, and what can wait.** Not everything in this design is
needed for the first plant. Building in this order keeps the first version
small:

| Part | Needed first? | Why / when |
|---|---|---|
| the validation workflow (Python validator, lockstep harness) | **yes, first** | review 12, Q26 |
| `ContinuousCarrier` (belt, chute, diverter), `Decision` with its guard, `Induct` | **yes** | every sorter |
| stopper, merge (scheduling) | next | most lines |
| `LoadManager` running database, thresholds, eye corrections | **yes** | the core |
| archive ring (no export yet) | **yes** | small; frees the running database |
| `MeasureStation` + `TcpLink` + barcode codec | **yes** | identification |
| `Network`, `Zone` | **yes** | topology, start / stop |
| `Line` segments, square beams | **yes** | most belts |
| `Arc` / `Lift` segments, skewed beams | later | curves, elevators, merges at an angle |
| `IndexedCarrier` (turntable, elevator, transfer) | later | when a plant has one |
| `JobStation` (process, robot, AGV) | later | when a plant has one |
| calibration mode | later | fixed `slip` settings first; calibrate on the real plant |
| archive export to a server | later | when the server exists |
| `IoDrive`, `FrequencyDrive` | **yes** | the simulator's belts; `ProfinetDrive`, `PtoDrive` later |

**Where complexity could still creep in, and the guard against it:**
- *The generic carriers grow switches for every special case.* Guard: a
  carrier's `Act` stays about one screen. A new flow becomes a new class
  (section 1), not a new flag.
- *Policy code in the application grows large.* Guard: it is plain code,
  one `IF` block per decision point. The Python view lists every carrier
  that asks decisions, so none is forgotten.
- *Issue and decision handling spread over scans.* Guard: both are bounded
  queues with counters (`Late`, `Defaulted`, overflow), visible in the
  watch table.

### 13.2 Runtime

**Per scan,** with the start capacities (64 carriers, 16 points each, 8
sensors each, 32 stations, 256 running loads):

| Work | Count per scan, worst case | Each | Note |
|---|---|---|---|
| travel update | 64 carriers | an integer add (+ remainder) | `LINT` arithmetic |
| point thresholds | 64 x 16 = 1024 | an integer compare | no per-load work |
| sensor edges | 64 x 8 = 512 | a BOOL edge test | |
| events (a threshold or an edge fired) | a few per scan in practice | a binary search (log2 32 = 5 steps) or an O(1) table step | the only per-load work |
| stations | 32 | one link poll | TCP: today's `TcpClient.Run` per connection |
| decisions, issues | the open ones | the application's code | bounded queues |
| slot servers (4.8) | per merge line: inductions x slots, at most 8 x 32 | a window check: integer compares | bounded by the server; a costlier policy spreads its search over scans |
| induction controllers (4.8) | one per induction | `ConveyorSyncController.Update`: a few `LREAL` operations | only while it has a load to add |
| poses | only when asked | `PoseAt` with the last pose as the hint: a few `SIN` / `COS` | never all loads |
| archive | only on finishing | a copy of one record | nothing per scan |

So the cyclic cost grows with **carriers, points and stations**, not with
the number of loads. Floating-point trigonometry happens only on demand.

**Memory** (estimates, to be checked against the compiled sizes):

| | Size each | Count | Total |
|---|---|---|---|
| `Load` (running) | about 200 bytes | 256 | about 50 KB |
| `LoadRecord` (archive) | about 80 bytes | 1024 | about 80 KB |
| carriers with their parts | about 1-2 KB | 64 | about 100 KB |
| id / code hash indexes, rings | | | about 10 KB |

That is about 250 KB in all, well within an S7-1500's data memory (several
MB on the larger CPUs; check the target CPU's figure). The archive is the
easiest place to trade memory for history.

**Risks to measure, not assume:**
- **Scan time:** measure with `SectionProfiler` on PLCSIM and then on the
  CPU, per step of section 9, before the plant grows. The design bounds the
  loops, but only a measurement gives the numbers.
- **TCP connections:** each `TcpLink` holds an open-user connection, and a
  CPU has a fixed number. Many devices can share one link through a
  gateway or a server; count the connections per plant.
- **Bursts:** many loads reaching points in the same scan (after a restart,
  at a merge). Thresholds handle any number, but each fired event is work;
  the profiler's maximum per scan shows it.
- **A schedule policy's cost** is the application's: the server bounds
  what it offers, but a policy may still do much per scan. Profile
  `Schedule` on its own.
- **A remote slot server**: the round trip's jitter (the PROFINET update
  time and both scans, 4.8.2) limits how precisely a slot is hit; the
  server measures it (`RoundTrip_ms`) and the log shows it.
- **Interface calls** (`ICarrier`, `IDeviceLink`) cost an indirection each:
  small, and they happen only at events and polls.

## 14. Open questions

31. **Q31 the programming style** (review 30): **decided (2026-11-15):
    data and functions with essential objects** (15), taken slice by slice
    (plan, step 2p first); the first slice is measured against branch
    `conveyor-network` to tune the rules.

Answered: Q1-Q10, Q13-Q26 (reviews 4-12). Left for later (review 12):
- Q27 (archive size) and Q28 (target CPU): capacities stay `CONSTANT`s, sized
  when the plant and the CPU are known.

Deferred: Q11 (AGV control), Q12 (direct axis control).

30. **Q30 the travel's source against a simulator** (review 27):
    **decided (2026-11-14, step 2c.0): the drive's position feedback**,
    converted by the program (`TravelFromCounts` with its scale, first
    estimated from the drive train) into the carrier's `TravelStep_um`.
    Measured: 0.1 mm at any simulation speed; the speed over the CPU's time
    drifted metres when the simulation ran slow; the speed over the
    simulator's time was good (under 4 mm) but needs a time field on the
    wire and means nothing on a plant (3.4).

29. **Q29 start:** begin with migration step 1, the validation workflow
    (`tools/plant_topology.py` and the lockstep harness), then step 2?

## 15. Programming style: data and functions, essential objects (review 30: the direction)

**Why.** A PLC program is a loop over data: read the inputs, compute, write
the outputs, keep a little state. A PLC programmer from TIA Portal thinks in
that shape - data blocks and user types for data, FCs for logic, FBs where
something must remember. The network library so far is object-oriented
(`ContinuousCarrier`, `Network` holding interface references, `ICarrierScan`,
`Put` registration, `Plant_TagIndex`): about 15 concepts before a first
line, and AX-specific traps met on the way (a class is no `VAR_INPUT`; an
in/out class stored in an interface may be a copy; st_sim has no
`REF_TO`, so an interface grew drive methods only so a loop could reach
them). Review 30 makes the style below **the direction** (2026-11-15):
the library and the applications are written in it, slice by slice
(plan, "Step 2p").

**The style.**

| What | Is | Example |
|---|---|---|
| state and settings | a `TYPE ... STRUCT` (a user type); each piece of equipment **a named variable** of it, named as in the layout | `belt_2_a : Belt`; the tracker's `track_belt_2_a : TrackedBelt`, `track_belt_2_gate : Eye` |
| logic | a `FUNCTION` taking its data `VAR_IN_OUT` (or `VAR_INPUT`) and returning a result | `BeltSense(belt, now)`, `GapPolicy(feeder, receiverTravel_um)`, `BeltAct(belt, permit, reset)`, `HandOver(fromBelt, toBelt)` |
| a pure calculation | a `FUNCTION` of values only | `TravelFromCounts`, `PoseAt(path, s)`, `EyeEdge` |
| identity | **the name** (review 31); arrays only for anonymous slots | `belt_2_a`; a load by its `Id` |
| the flow | **no network object**: the tracker's `HandOver(fromBelt, toBelt)` calls by name, in flow order; loads ride inside their tracked belt | `HandOver(fromBelt := track_belt_2_e, toBelt := track_belt_2)` |
| the line | its named equipment with their paths and eyes, the hand-overs, and the program's hand-written policy (routing stays programmed, 4.4) | `MergeLine` |
| a class | **only** where it guards a protocol or rule the caller must not break, or holds a resource | the TCP link and frame parser, the slot exchange / `InductionController`, `ScanMetrics` |
| an interface | **only** for real variety behind one call | several drive protocols behind `IDrive` (design 3.2) |

A scan is then a few loops:

```
// control: every belt, by name, its policy - no geometry
BeltSense(belt := belt_2_a, now_ns := now);
GapPolicy(feeder := belt_2_a, receiverTravel_um := belt_2_b.Travel_um);   // a pitch onto belt_2_b
BeltAct(belt := belt_2_a, permit := run AND NOT client_2.Hold, reset := reset);
// the tracker, where loads are followed: travel, eyes, hand-overs by name, in flow order
TrackTravel(belt := track_belt_2_a, travel_um := belt_2_a.Travel_um);
EyeUpdate(eye := track_belt_2_gate, belt := track_belt_2_a, now_ns := now);
HandOver(fromBelt := track_belt_2_a, toBelt := track_belt_2_b);
HandOver(fromBelt := track_belt_2, toBelt := track_infeed, side := TRUE);   // a side merge: where it is
```

More lines than a loop, but each one names what it does to which piece of
the plant: read, monitored and checked by name.

**Rules.**
- One data type per thing; its settings and its state kept apart (named
  and commented as such) so a long struct does not become a bag; the
  program writes settings at `Configure` only (a naming and review rule:
  ST cannot make a field read-only).
- Equipment by name (review 31): a variable per carrier, eye, gate, named
  as in the layout; no array of equipment, no index to look up - except a
  **group one policy runs over**: a merge's feeders are one array (review
  34), as are a slot server's inductions (review 35); their entries named by the program's constants (`FEED_2 : INT :=
  1`), so the policy and the feeders' control are one loop.
- A function's inputs and outputs are its parameters: no hidden globals; a
  function that needs the line takes it `VAR_IN_OUT`.
- Handles: equipment by its name; a load by its `Id` (it rides in its
  carrier: no slot to keep across carriers).
- The line's state in the application's named variables, monitored by name.
- Tested as data: a function with a struct in and out, in AxUnit and in
  lockstep with Python.

**What it costs.** Encapsulation is weaker: any code can write a carrier's
state (as today's public fields already allow). A migration of the network
library (about 2 200 lines and 1 500 of tests), `MergeLine` and
`plant_topology.py` (it reads class instances) - done slice by slice, with
the classes as thin wrappers over the functions meanwhile, so nothing breaks
in between.

**The concepts as data and functions.**

| Concept (sections 3-8) | Data | Functions | A class? |
|---|---|---|---|
| a carrier's path (2.2) | `PathSegment` (one line or one arc) | `LinePath`, `ArcPath`, `PathPoseAt`, `PathLocate` | no |
| a belt's control (4.2, reviews 32, 33) | `Belt`: design speed, jam time, pitch; its entry, exit and jam eyes, its drive's feedback and fault; its run and speed command; its travel; jammed, faulted; its policy's hold | `BeltSense`, `BeltAct`; a policy: `GapPolicy` (a pitch between the loads it hands on), `IndexPolicy` (fill itself a pitch per load) | no |
| a chute's control | `ChuteBin`: its full eye, full time; full | `ChuteControl` | no |
| a merge module (4.7 item 3, review 34: feeders that stop and start) | `Merge`: pitch; its turn's owner, the last turn, the pass; its feeders an `ARRAY OF Belt` (a feeder's `Share`, `Pass`, wait in its `Belt`; its input number its place in the array) | `MergePolicy` over the array (per feeder `MergeFeeder`: hold until its turn, a candidate by its pass; then `MergeDecide`: the lock, the pitch, the turn) | no |
| an eye, as the tracker sees it (3.3) | `Eye`, a named variable per sensor: its place along its belt, filter; its edges on the belt's travel | `EyeUpdate` | no |
| a belt, as the tracker sees it | `TrackedBelt`: its path, width, a sink or not; its travel (the control's); **its loads** | `TrackTravel` | no |
| the flow (7) | none | the tracker's `HandOver(fromBelt, toBelt)`: end to end, at a side (`side`), out of a junction's side (`route`, `atS_um`), into a sink | no |
| a drive (3.2, 3.4) | the belt's run and speed command, its fault (control); its position feedback (tracker): to and from the tags by name | per mode: `TravelFromCounts`, `SpeedFromRpm`, ... | not until a protocol needs a state machine |
| loads (5) | `Load`, inside its tracked belt (its slots: `LOADS_PER_BELT`) | `CreateLoad`, `PlaceLoad`, `SetLoadLength`, `SetLoadWidth`, `NearestLoad`, `LeadingLoad`, `PoseOfLoad` | no |
| an induction, a gate (5.6) | `Induct`, `Banner` (named per sensor) | `InductUpdate`, `GateUpdate` | no |
| a zone, the panel (8) | `Zone`, `Panel` | `ZoneCommand`, `PanelUpdate`; each carrier's permit written by name | no |
| the slot exchange (4.8.2) | `SlotRequest`, `SlotResponse` arrays, one entry per induction (named by the program's constants) | - | the induction client: **yes** (it guards the exchange's rules: its own id, `IdCheck`, a fresh `Sample`, states only forward) |
| the slot server (4.8.1, 4.8.4, reviews 35, 36) | `SlotTrain`: the merge line's slots as a train - cars a `Pitch_um` apart along `Length_um`, each its centre `S_um`, free, granted (to a client) or occupied (its load); the clients one array of `SlotClient` (its port, its request and report, the server's answer) | `TrainAdvance` each scan: every car moved by the line's travel (its measured speed integrated), cars coupled on at the start and off past the end; `TrainServe`: the requests and reports taken, the waiting requests granted first come first served, each the nearest free car within its lead window, every grant's place told | no |
| the sync tracker (4.7 item 4, 4.8.3, review 35) | `SyncTrack`: the gains (`Kp`, `Ki`, `Kd`), the section's limits (speed, acceleration), the ramp's trigger, the integral and the last error | `SyncTrackStep`: the load's and the slot's distances to the port, the slot's speed, the port's angle -> the sync section's speed (the smoothstep ramp fed forward, a PID on the position error, clamped, no wind-up while clamped); written to each belt of the section by name | no |
| a station (6) | its request and result | - | **yes** (a protocol with its device) |
| a device link (6.4) | - | - | **yes**, behind `IDeviceLink` (several transports) |
| the scan's timing | `ScanMetrics` (data) | `MetricsBegin`, `MetricsMark`, `MetricsFinish` | no (built as a class: moves when touched) |

**How it gets there.** Slice by slice, each a step of the plan with every
existing test passing. **Built so far** (plan step 2p.1, 2026-11-15, the
library `src/line`, AxUnit 178): belt control - `Belt` with `BeltSense`,
`GapPolicy` / `IndexPolicy`, `BeltAct`; `ChuteBin`; `Merge` with
`MergePolicy` over its feeders' array - and the load tracker -
`PathSegment` functions, `TrackedBelt`, `Eye`, the loads riding in their
tracked belt, `HandOver`. **Next** (2p.2): the merge demo on it, in its two
parts, its side inductions by slot (the server, a client per induction, the
sync tracker: review 35); then the gates and inductions, the zone and panel as data and
functions. Meanwhile a built class becomes a thin
wrapper over the new functions, so its users keep working; the wrappers go
when nothing uses them (plan step 7). New work - the slot server, routing -
is written in the style from the start. The first slice is measured against
the code before it (branch `conveyor-network`: lines, the concepts to add a
belt, the time to add a belt, no test lost), to tune the rules here, not to
decide the direction again (Q31, decided). The new types and functions live
in the namespace `AxDev.Logistics.Line` (`libs/axdev-logistics/src/line`),
beside the first generation (`src/network`) until plan step 7.
