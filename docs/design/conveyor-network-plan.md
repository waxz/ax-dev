# Implementation plan: carriers, stations and loads

The plan for building [conveyor-network.md](conveyor-network.md) (the
design, reviews 1-27). Rules for every step:
- it ends with `apax verify` green (and `apax plant_demo` / `plant_sim`,
  which need the simulator), the design document and this plan updated to
  what was built;
- it keeps the code simple for a PLC programmer (review 26): the library
  carries loads and checks; decisions, routes and schedules are the
  program's policy code; nothing is added before a demo needs it;
- `apax build` / `apax test` need a renewed licence; until then the
  language server, st_sim and the Python tests are the checks; loading
  PLCSIM or a PLC is a hardware step, confirmed with the user first;
- it follows what the runs taught ([lessons-learned.md](../lessons-learned.md);
  design guide C7, D5, E6, F7, H6, H7): plant events timed only while the
  plant moves; waiting conditions hold, faults stop, both visible; a change
  to the exchanged I/O named as a PLC rebuild; a running simulator asked
  (`sim_query.py`) before a conclusion is drawn; every new waiting condition
  or fault gets a monitored status field and a test in the simulator's
  physics.

Where the code goes: `libs/axdev-logistics/src/network/` (namespace
`AxDev.Logistics`), beside today's classes, which stay until step 7; the
demos in `libs/axdev-logistics/test/` (the sorting demo) and `tests/plant-demo`
(the merge demo on the simulator's `merge_demo.json`).

## Status

| Step | What | State |
|---|---|---|
| 1 | The validation workflow: paths, the network, `plant_topology.py` | **done** (2026-11-12) |
| 2 | A simple `ContinuousCarrier`, loads, zone and panel; the sorting demo | **done, first version** (2026-11-12; simplified by review 26, 2026-11-13) |
| 2b | The complete workflow: designer, simulator, TCP exchange, the panel runs every belt | **done** (2026-11-13): offline, the TCP link over real sockets, and run on PLCSIM against the simulator (the user's build) |
| 2b.1 | Operations hardening: what the PLCSIM run showed (holds, faults, freezes, monitoring) | **done offline** (2026-11-13/14); its PLC side not yet built and loaded (the licence: see Open issues) |
| 2p | **Data and functions** (design 15, reviews 30-34): belt control (every belt by name, a policy per belt, merges, the side inductions by slot and sync tracker) apart from the load tracker (paths, eyes, loads, hand-overs), measured against the code before | **in progress** (branch `pilot-data-functions`): 2p.1 done (2026-11-15: the library - belt control with a policy per belt and a merge policy, apart from the load tracker; reviews 30-34; AxUnit 178); **2p.2 in progress**: `MergeDemo`'s tracker built from the layout (generated geometry, its hand-overs; validated: 25 belts compared, 0 errors); next its control |
| 2c | Track and route the merge demo's loads, checked against the simulator's physics | **next**: 2c.0 done (2026-11-14: the travel from the drives' position feedback; the conversions per drive mode, checked against the simulator's drives); 2c.1a done offline (2026-11-14: the merge demo's belts report their counts, every carrier's travel from them); 2c.1b done offline (2026-11-14: loads created, measured, carried, shown to and checked by the simulator: along under 15 mm; the simulator's hand-off "scaled", a designer fix); 2c.2a (the gates checked) and 2c.2b (the side inductions ask a slot server; none yet: they hold) done offline (2026-11-14); 2c.2d (a first slot server) **taken into 2p.2** (the side merges as `Merge`s); then 2c.2c (routing), on the new library |
| 3a | Merges by schedule: the inductions merge without a collision | 3a.1 done; 3a.2-3a.5 after 2c |
| 3b | Stopper | not started |
| 4 | Identification stations | not started |
| 5 | The plant (`complete_plant.json`) on the network | not started |
| 6 | When a plant needs them: indexed carriers, job stations, drives | not started |
| 7 | Retire the old classes, and the wrappers left by the move to data and functions | not started |

## Done

### Step 1: the validation workflow (review 12)

Before any carrier logic, the topology a program builds can be run, drawn
and checked; every later step is validated by it.
- `src/network/geometry.st`: `ConveyorPath` (one line or one arc since
  review 26), `Point3Of`; `src/network/network.st`: `Network` (`Add`,
  `Connect`, `Check`, `Downstream`), `ICarrier`.
- `tools/plant_topology.py`: runs an application's `Configure` in st_sim,
  checks it (refused calls, joins at every link, side joins and widths,
  merges, placements, capacities; with `--layout`, every belt's ends and
  every eye against the simulator's layout) and draws it (top and side
  view, a tree of the network and the equipment, a carrier table).
- `tools/plant_geometry.py` (the path in Python, in lockstep with the ST),
  `tools/test_plant_topology.py` (17 tests), the fixture
  `tools/fixtures/topology_demo.st`; `apax plant_topology`.

### Step 2: a simple ContinuousCarrier (reviews 13-19, simplified by 26)

- `src/network/carrier.st`: `CarrierKind`, `EyeUse`, `PortPlace`,
  `CarrierEye` (filter by travel and time, raw-edge travel and time),
  `ContinuousCarrier` (one path, ports placed with `PlaceInlet` /
  `PlaceOutlet` on its edges, `Width_m`, eyes, jam and full, one drive,
  `ActiveOutlet` for a diverter's actuator, `ConfigurationCheck`).
- `src/network/loads.st`: `LoadManager` (a running table and an archive
  ring; loads ride on their carrier's travel and are handed over along the
  links; `Leading` / `Trailing` / `Get` / `SetRoute` for the program's
  policy), `Induct` (a load created at an eye's edge, placed and measured).
- `src/network/zone.st`: `Zone` (STOP wins, a fault stops it, RESET never
  restarts), `ControlPanel` (lamps, blinking fault, buzzer).
- The sorting demo (`test/sort_demo.st`, `tools/sort_demo.py`): a wheel
  diverter as a carrier of its own (review 18), its routing as policy code
  (decide 1.5 m before the wheels, set them 0.3 m before); 20 of 20 loads
  in the right chute, physically and in the archive.

**Simplified in this first version** (what later steps add when a demo needs it):
- every per-scan `LoadManager` method loops over `LOAD_CAPACITY` (64); the
  point thresholds of design 5.2 replace the loops when a plant is big;
- no id / code index; eye corrections only at the induction;
- no `IDrive` adapters: one speed command and feedback per carrier;
- no sensor fault detection (stuck, chatter): step 3b;
- `InletReady` (holding for the carrier downstream): not used; carriers run
  whenever the zone permits.

### Step 2b: the complete workflow, end to end

On one layout reused by the later steps: designed in the simulator's
designer, verified in the simulator, its exchange checked on the AX side
first, then a demo running every belt from the control panel.
- **The layout** `python_sim/merge_demo.json` (25 belts): `belt_5_a`
  straight onto the infeed; `belt_2`, `belt_3` onto its left edge and
  `belt_4` onto its right at 30 degrees (45 until 2026-11-13), each a
  metering belt, a sync section of four 0.3 m belts (1.1547 m/s: 1 m/s
  along the infeed) and a cut belt ending along the infeed's edge; the
  scanner `scan_1`, the 1 m wheels `div_1` (a 0.5 m belt leaving at 30
  degrees covers 1 m of their edge), the branch
  `belt_7` (its start cut along the wheels' edge) to chute 1, and on to
  chute 2; laser banners at the side gates; the panel and the safety relay.
- **The designer** (in the simulator's repository): cut belts, ports set by
  hand, the AX geometry of every element (`ax_geometry.py`, the property
  panel's "AX / PLC geometry", Copy ST), moving a selection to a position,
  belt edges in the 3D view.
- **The exchange**: `tests/plant-demo/src/plant_io.st` and
  `plant_tags.json`, exported from the layout (`st_export.py`), byte for
  byte equal to the simulator (`tools/check_sim_serde.py`).
- **`tests/plant-demo`**: `PlantLink` (TCP, the layout check, the images),
  `PlantFrames` (payload -> tags -> line -> payload), `MergeLine` (27
  carriers, 26 links, one zone with the panel and the relay; every belt's
  run bit and design speed, `belt_2` in Hz), `PlantDemoProgram` (CPU clock).
- **Checked**: AxUnit (4 tests); `tools/test_plant_demo.py`: the loop check
  (every input bit and value alone reaches its own tag; every output tag
  alone its own component) and the panel demo in the simulator's physics
  (START, every belt, loads delivered, STOP, a jam, RESET, the E-stop, a
  lost link); `plant_topology --layout`: every belt's ends and every eye.
  `apax plant_demo` runs them.
- **The TCP link for real** (`TcpLinkTest`, 2026-11-13): `PlantDemoProgram`
  in st_sim, its TCP blocks on real sockets, against the simulator's TCP
  server: connected, the layout check matched both ways, every input frame
  parsed (no size error), output frames applied, START / STOP over the link.
- **On PLCSIM**: PLCSIM Advanced at 192.168.10.20 (the app's `apax.yml`),
  the simulator on this PC at 192.168.10.11:5001 (`PlantLink.SimulatorIp`);
  no certificate or credentials for this exchange. Run by the user on
  2026-11-13 (`apax run play` / `dlplc` in `tests/plant-demo`): the link,
  START and the belts over TCP, watched in the simulator's tag monitors. That
  run is what 2b.1 answers.

### Step 2b.1: operations hardening (2026-11-13/14)

The first runs on PLCSIM against the simulator showed what a running line
needs beyond 2b. Each item below is checked by a test.

**The PLC program (`tests/plant-demo`)**
- **A full chute holds the line** (`MergeLine.ChuteFull`): no belt runs
  while a chute is full, so no load waits under a jam eye with its belt
  running (that faulted the line); the zone stays Running and runs on when
  the bin is emptied. RUN blinks while held (off: stopped).
- **The link's heartbeat both ways** (`SimHeartbeat`, the layout's
  `LinkWatchdog`): the simulator's heartbeat standing still for 0.5 s (paused
  or stalled, frames or not) holds the line the same way
  (`MergeLine.PlantStalled`): no jam is timed on a plant that does not move.
  No frames for 1 s still stops it (`PlantLink`).
- **Monitoring**: the program's objects are CONFIGURATION globals reached by
  `VAR_EXTERNAL`, watched by plain name (`monitor/plant_demo.mon`,
  `apax run monplc`); the TCP test fails on a name in the list the program
  does not have.
- **The geometry** follows the layout at 30 degrees: side inductions and the
  branch, the wheels 1 m long (a 0.5 m belt leaving at 30 degrees covers 1 m
  of their edge), sync sections at 1.1547 m/s; `plant_topology --layout`:
  25 carriers, 0 errors.
- **Frames up to 4096-byte payloads** both ways (was 242, from an old
  256-byte buffer): every size that must change together in
  [frame-size.md](../frame-size.md), checked by `tools/test_frame_limits.py`
  in `apax verify`.
- **Units**: every generated tag comment carries its unit; the units of the
  AX code and the simulator in `docs/network-code-guide.md` (radians only in
  the library's port yaws; degrees on every tag).

**The simulator (python_sim, reused by every later step)**
- **Health**: the HEALTH field and the F3 debug panel (frame and tick times,
  sim / real ratio, stalls, the PLC link's frame age, eyes blocked over
  1.5 s, the FAULT lamp, components in manual); a freeze writes every
  thread's stack to `sim_stall.log`.
- **The PLC link's watchdog**: the PLC's heartbeat standing still for 1 s
  puts every PLC command at rest (belts stop), as a drive's own watchdog.
- **PLC tag monitors**: in the window (F4) and in the 3D page (Tags: values,
  charts over time or as an x/y trajectory, Chart.js); **PLC values**: tags
  the PLC writes only to be shown and plotted.
- **Chutes**: a fill mode (`count` / `keep` / `delete`); a chute counts a
  load before deleting it, so `full` comes on at its capacity.
- **Devices against their commands**: `device_check.py` (39 checks through
  the PLC's own frames: belts in every command format, rollers, curves,
  pushers, wheels, a turntable at 90 and 180 degrees); `tools/mock_soak.py`
  (every demo layout under `plc_mock.py`, real time and flat out: no error,
  no stall). Fixed: the window drew a wheel diverter's wheels straight while
  they steered (their angle was not mirrored).
- **Speed**: physics 1.4-1.8x faster (a drive's kind decided once per class;
  parcel positions read once per step).
- **The 3D view's style** (colours, sizes, per component), kept next to the
  layout.

### Review 26: simpler for a PLC programmer (2026-11-13)

Evaluated against `docs/ax-design-guide.md` and the design: routing is the
program's policy code end to end (`CarrierDecision`, the junction's leads,
the actuator ownership and the look-ahead removed; `Leading`, `Trailing`,
`SetRoute` added); a path is one segment (no lifts, joins, poses);
`ICarrier` 7 methods (was 14); unused API removed. Network code 1 437 lines
(was 1 873); AxUnit 148.

## Next: step 2c, track and route the merge demo

**Why now:** the merge demo runs every belt but tracks no load. Everything
after it needs tracking that is right in the real physics: a merge
schedule's slots are positions of loads on the infeed (3a), stations reply
to the load they asked about (4). So first: every load created at its
induction, carried across the side inlets and the wheels, routed by its
scanned destination, and its tracked position checked against where the
simulator really has it.

**2c.0 The PLC's measure of belt travel: done (2026-11-14), the
encoder.** Before, a carrier's travel was its speed command integrated
over the CPU's time; against the simulator that is wrong whenever the
simulation runs slower than real time or stalls for less than the
heartbeat's 0.5 s. `tools/travel_measures.py` compared the measures on one
belt in the simulator's physics (a drive with ramps and lag, `feedback`
on), each by the library's classes in st_sim, fed through the PLC's frames;
the largest error against the belt's real travel over 30 s:

| measure (scan 10 ms CPU) | real time | start-stop | sim at half speed | 0.4 s stalls, jitter |
|---|---|---|---|---|
| A command x CPU time (before 2c.0) | 298 mm | 298 mm | 15 294 mm | 9 514 mm |
| B drive speed x CPU time | 4 mm | 4 mm | 14 700 mm | 8 738 mm |
| C command x simulated time | 296 mm | 296 mm | 296 mm | 296 mm |
| D drive speed x simulated time | 3.2 mm | 3.2 mm | 0.8 mm | 2.3 mm |
| E/F the position feedback, counts x scale (no clock) | 0.1 mm | 0.1 mm | 0.1 mm | 0.1 mm |

The simulator's time (C, D) fixes the clock but needs a time field on the
wire and means nothing on a plant; the command (A, C) is also wrong on every
ramp. The position feedback needs no clock at all. Done:
- `AxDev.Math` (`drive_feedback.st`): every drive-unit conversion in one
  file, each `raw x scale` with the scale the program's constant:
  `SpeedFromRpm`, `SpeedFromHz`, `TravelFromCounts` (a belt's counter, across
  its wrap), `PositionFromCounts` (an arm, a lift); the scales' first
  estimates from the drive train, all from one formula:
  `Linear|RotaryScalePerRpm`, `...PerHz`, `...PerCount` (AxUnit
  `DriveFeedbackTest`). The older `RpmToSpeed`, `SpeedPerHz`,
  `CountsToDistance`, `EncoderToSpeed` are gone (`BeltTracker` uses the new
  ones); `tools/test_drive_feedback.py` checks each conversion against the
  simulator's drive model (rpm and counts exact to the count, across the
  wrap; Hz is the inverter's ramp, equal at steady speed);
- `ContinuousCarrier` takes plant units only: `TravelStep_um` /
  `TravelStepValid` (position), else `SpeedFeedback_mps` / `FeedbackValid`
  (speed), else the command; the first valid scan sets the reference, no
  jump (AxUnit `the_position_feedback_is_the_travel_whatever_the_clock`);
- `tools/travel_measures.py` converts on the program's side; on the
  simulator's motor encoder behind a 20:1 gearbox, with the scale from
  `LinearScalePerCount_um`, it tracks within 0.02 mm;
- `tools/test_travel_measures.py` (in `apax plant_demo`) keeps the decision.

**2c.1a The merge demo's belts report their counts: done offline
(2026-11-14; a PLC change).** All 25 belts have the same measuring wheel
(the simulator's default `countsPerM` 10 000: 100 um a count), so one scale
serves every belt.
- the layout: `feedback` on for every belt in `merge_demo.json` (one line
  per belt, nothing else changed); `plant_io.st` / `plant_tags.json`
  regenerated (`st_export.py merge_demo.json --tags ...`): the input frame
  52 -> 273 bytes (limit 4096), the belts' `running`, `atSpeed`,
  `reversing`, `fault`, `actualSpeed`, `encoderCount` (belt_2 also
  `outputFrequency`, `motorSpeed`); the inputs before them moved address
  (the belts' bits pack in with the others); contract `BD20C96C`;
- `MergeLine.ReadDrives` (before `SenseAll`, the mirror of `WriteDrives`):
  one line per belt, in the order of the carriers, through `ReadDrive`:
  `TravelStep_um := TravelFromCounts(last, counts, BELT_UM_PER_COUNT)`,
  `TravelStepValid := linkOk AND plantAlive`, `DriveFault := <belt>_fault`;
  the last counts in `_counts` (one array; since 2026-11-14 by `CarrierId`);
  `tests/plant-demo` declares `axdev-math`;
- tests: `tools/test_plant_demo.py` `DriveFeedbackTest`: the PLC on its own
  clock, the simulation at half speed: every carrier's travel within 40 um
  of its belt's over 5 s simulated (10 s of the PLC's time); with the
  position feedback switched off (a mutant), 4.9-5.7 m off. The loop check
  covers the new inputs; the TCP test the monitor list (`plant_demo.mon`:
  the infeed's `Travel_um`, `Speed_mps`, `TravelStepValid`, `DriveFault`
  and its feedback tags);
- **the PLC must be rebuilt and loaded** before it can talk to the new
  layout (the layout check refuses the old program): a hardware step,
  confirmed first, and blocked by the licence (Open issues).

**2c.1b Tracking in `MergeLine`: done offline (2026-11-14; a PLC change).**
- the library: `ConveyorPath.PoseAt` (x, y, heading at S; in lockstep with
  `plant_geometry.pose_at`, 200 random paths) and `ICarrier.PoseAt`; a load
  has a width and a lateral offset (`TrackedLoad.Width_um`, `WidthKnown`,
  `Lateral_um`; `DEFAULT_WIDTH_UM` 0.25 m), `SetWidth`, `PoseOf` (its pose,
  the lateral applied), `Nearest`; the lateral is kept on an end-to-end
  hand-over and reset at a side port; `BannerGauge` (new): a laser banner's
  pass on the carrier's travel - length, width (the widest single scan,
  within a pitch), lateral (the blocked beams' centre); an eye's edge, and a
  banner's, is taken in the middle between the scan that saw it and the
  one before (no more half a scan always late); `Induct.Spot_um`: an eye
  that sees over a length of the travel (the layout's IR eyes: 50 mm) has
  it taken off the length;
- `MergeLine`: an `Induct` per IR eye (`belt_5/2/4/3_induct`: the load, its
  length; its width the default - an IR eye measures one dimension); a
  `BannerGauge` per gate (`belt_2/4/3_gate`: length, width, where across -
  two dimensions), applied to the load nearest the banner when its pass
  began; `loads.Advance`; `ShowLoads`: every scan the loads into the
  layout's 16 `trackedLoads` slots, with the input frame's `simHeartbeat`;
- the simulator (`tracking.py`, the `trackedLoads` device kind) checks
  each load against the
  parcel it is, as the parcels were at the step the PLC's values come from
  (so the exchange's delay is no error): along / across the travel, length,
  width; per slot back to the PLC (`matched`, `alongError`,
  `lateralError`), summed up in `/api/tracking` (`sim_query.py tracking`);
  shown in the 3D page's tag monitor (view "Tracked loads": the slots'
  tags over time - alongError, lateralError - or loadX / loadY as an x/y
  trajectory); the size errors in the slot's properties (an earlier 2D
  table and outlines in the simulator window were removed: clutter);
- `merge_demo.json`: 16 slots; frames 403 in / 536 out (contract
  `55257789`; since 2026-11-14 also the exchange table's 18 performance
  values - the scan's cycle, execution and stage times, the input frames'
  interval - `ScanMetrics` in `AxDev.Schedule`: 606 out, contract
  `E210B17D`);
- measured (`tools/test_plant_demo.py` `TrackingTest`, one induction at a
  time, every measured load, seeded):

| | along | across | length | width |
|---|---|---|---|---|
| | first run (0.6 s blend) | now (friction hand-off, Locate at a side port) |
|---|---|---|
| straight induction (IR only): along, belt_5_a to belt_out | 8 mm | 12 mm |
| ... along / across on the curve and belt_6 | 21 / 61 mm (drift outward) | 12 / 9 mm |
| ... length (IR, its 50 mm spot taken off) | 15 mm | 15 mm |
| side induction (IR + banner): along on belt_2_a | 5 mm | 5 mm |
| ... along after the speed step and the merge | 86 mm (slip), then -21 mm (merge) | 11 mm |
| ... across after the banner / after the merge | < 15 / 213 mm | < 15 / ~80 mm |
| ... banner length / width | 12 / 18 mm | 17 / 18 mm |

- **found and fixed:**
  1. *The simulator's hand-off slip.* Its parcels followed a belt of another
     speed over `transition_momentum_duration` (0.6 s, a blend restarted at
     every hand-off): on the four 0.3 m sync belts they never reached the
     belts' speed (0.973-0.999 m/s along the infeed instead of 1.000) and
     lagged up to 86 mm. Four models measured on the same run: instant +-5
     mm, friction-limited +-11 mm, the `friction` traction model 500-640 mm
     (parcels hold up at the merge), the blend 86 mm; the run time the same.
     Tried first as the simulator's default (`SimulatorConfig.handoff`
     "friction", with the two pieces of physics friction alone was missing -
     see below;
     `Belt.friction` mu 0.5, the coefficient the friction traction model uses): a parcel's velocity follows its belt by
     at most mu g - a speed step slips dv^2 / (2 mu g), 2.4 mm here; a
     machine's push (a transfer, a diverter) still acts at once; "blend"
     keeps the former model. It also ended the parcels' drift outward on the
     curve (61 -> 9 mm). Friction alone then stranded side loads: the
     blend's 0.6 s had coasted every side parcel ~150 mm in from the merge
     edge; with friction they stopped overhanging it and traffic knocked them
     over open edges (120 s, all four inductions: blend 2 parcels off a belt,
     friction 5). Two pieces of physics added: a parcel on two straight belts
     is driven by both by the share of it on each (the side belt keeps
     pushing it in while part of it is there; a diverter's zone excepted:
     else a parcel passing the wheels close to their edge was dragged onto
     the outlet), and side guides along open belt edges (`Belt.guides`; the
     layout's walls are switched off in the physics). Now: side parcels end
     40-120 mm in from the edge, fully on the belt; 3 parcels off a belt in
     120 s (2 at the unscheduled merges - 3a - as with the blend), every
     tracking error under 20 mm. But the merges looked worse than with the
     blend (a parcel stopped at the edge, then pushed in in steps: velocity
     jumps 0.098 m/s per scan against 0.036). **Now the default is
     "scaled"**: the blend's ease, split - the momentum across the new belt
     over the whole `transition_momentum_duration` (merges as smooth as the
     blend: 0.036 m/s, parcels settle 72 mm in, 2 knocked off in 120 s), the
     speed along it over that x |dv along| / |v belt| (the sync section's
     15 % step ~0.08 s: ~6 mm of slip; tracking along up to 12 mm). The
     friction model, the two-belt drive and the guides stay as "friction".
  2. *The 30-degree geometry matches:* the sync belts and the cut belt run
     1.1547 m/s at -30 degrees, 1.0000 m/s along the infeed, as the infeed;
     the metering belt's 1.0 m/s (0.866 along) is the designed step.
  3. *A side hand-over lost the load's place across.* Dropping its lateral
     (50 mm across belt_2, measured by the banner) moved it 25 mm along the
     infeed (the carriers at 30 degrees): `LoadManager.Advance` now keeps it
     where it is in the plant - its centre located on the next carrier
     (`ConveyorPath.Locate`, the inverse of `PoseAt`, in lockstep with
     `plant_geometry.locate`; `ICarrier.Locate`): -21 -> +8 mm.
  4. *A banner at a joint measured short.* The gate sits where the sync
     section speeds up; on the first carrier's travel alone the second half
     of a pass came out 13 % short: `MergeLine` measures a pass on the
     load's own travel (the carrier it is on: `ContinuousCarrier.ScanTravel_um`).
- **where the along error comes from** (`tools/tracking_error_sources.py`:
  each induction alone, every load's error split into its placement, then
  per carrier its drift, the parcel's slip against the belt - the
  simulator's truth - and the rest):
  - the travel (encoder counts) and the clock: no error - 0.0 mm drift on
    every carrier at one speed (the straight induction: belt_5_a to belt_6);
  - the edges (placement): an eye or a banner is seen once per scan, so a
    load is placed up to half a scan's travel off: |max| 7.9 mm at a 20 ms
    scan, 3.9 at 10 ms, ~2 at 5 ms (plus ~2 mm from the simulator's 4 ms
    step); for the straight induction this is its whole error;
  - slip, side inductions only: about -6 / +6 mm across the metering belt's
    joint (cancelling), +9 to +15 mm on the cut belt while the infeed brakes
    the parcel's motion along it, given back at the hand-over (the load is
    located on the infeed, its error across dropped);
  - geometry: the curve +-2 mm.
  Lower: a shorter scan, or an edge latched on the encoder count (a capture
  input, as an encoder module's) - exact to a count.
- left: across the infeed after a side merge the PLC centres the load (no
  sensor measures where it settles: 40-120 mm off centre). The gate eyes
  and the infeed's jam eye are not corrections yet.

**2c.2a The sensor gates checked: done (2026-11-14).** Each induction's IR
eye creates a load (its length; the width a default); the gate after it
measures it again and re-places it: the straight induction's IR eye
(`MergeLine.MeasureAtEyeGate`: one dimension) and the side inductions'
banners (`MeasureAtBanner`, since 2026-11-14 the library's `BannerGate`:
length, width, across; now also the place, on the load's own travel past
the joint). `tools/gate_check.py` (each
induction alone, the PLC scanning every 10 ms; `--size L,W` makes every
parcel one known size):
- the sensors: every eye and banner where the PLC has it (its carrier's path
  at the eye's S) is at the layout's sensor (within 0.1 mm);
- the shape, every parcel 300 x 250 mm: the IR gate 300 (its width the
  default); the banners 299-311 x 240 - a banner's width is good to a beam
  pitch (the edge lies between the last blocked beam and the first clear
  one: 250 mm covers 6.25 pitches of 40 mm, 6 beams, 240); random sizes:
  length within 7.4 mm, width within one pitch; (measured with a 40 mm
  pitch; the layout's banners are 30 mm since 2026-11-14, BANNER_PITCH_UM
  with them, and `SensorConstantsTest` checks the two agree - a banner
  edited in the designer without the PLC read 300 mm parcels ~100 mm wide);
- the place: after the gate within 3 mm (IR) and 6 mm (banners) along;
  across, a banner measures it (belt_2's loads, 50 mm off the centre line,
  to within 10 mm).

**2c.2b The side inductions ask for a slot: done (2026-11-14; the first
version of design 4.8.3).** In the library (`network/induction.st`):
`SlotRequest`, `SlotResponse`, `SlotExchange` (the two arrays of design
4.8.2, 8 inductions) and `InductionController`: when its gate has measured
a load it writes a request (a new id, the load, its length and destination;
every scan, as state, `IdCheck` last) and holds until the server answers
its own id with a fresh `Granted` (`Sample` moving within `MaxAge_ns`);
then `Tracking` (the load goes on; the sync control is 3a.4); `Closed`:
idle. In `MergeLine` a client per side induction (`client_2/4/3`, entries
0-2): while one holds (`Hold`), its cut belt, sync section and metering belt
stop - the load waits just past the gate, the rest of the line runs on, no
fault (a hold, design D5). **No slot server yet, so every side induction
holds after its first load**; `UseScheduler` FALSE runs them unscheduled
(the tracking and panel tests). Tests: AxUnit `InductionTest` (asks after
the gate; only its own, whole, fresh grant lets the load go; Closed frees
it; an index outside the exchange holds); `tools/test_plant_demo.py`
`InductionRequestTest` (in the physics: belt_2's load waits at the gate,
the request names it, belt_5 runs on). Monitored: `client_N.State`,
`Hold`, `Waited_ns`, the exchange's entries. No I/O change.
Next for it: a slot server (below, 2c.2d), so the side inductions run
again with their requests in place.

**Review 29, before 2c.2d: done (2026-11-14).** A code review of the
library and the merge demo, for what can go wrong unnoticed (design review
29): eyes placed by the number the program names (`AddEye(..., eye :=)`),
loads kept by slot and `Id` (`IsLoad`), one place for a load's position,
the carriers in one list (`ICarrierScan`) and one scan sequence for the PLC
and the tests (`MergeLine.Cycle`), the layout comparison as a test
(`LayoutMatchTest`: 25 carriers, each named eye at its sensor), the
warnings that are bugs failing the checks, the generated belt and slot tags
as arrays, the older classes marked LEGACY (the library README's "which to
use"). AxUnit 166.

**2c.2d A first slot server (taken into step 2p.2, 2026-11-15, with the speed tracking of 3a.4: design review 35).** Since 2c.2b every side induction
stops after its first load: on PLCSIM half the line stands, and routing
(2c.2c) needs every induction's loads. So before routing, the simplest
server that keeps the merges safe - the first part of 3a.3:
- `SlotServer` in the library (design 4.8.4, its first version): reads
  `Requests`, writes `Responses` every scan (`Sample` counting, `Seen` at
  once); a request is **granted when its merge point is free**: no load on
  the main line within a window around the induction's port (from the
  load table: `S_line_um` of design 4.8.1 as a plain function of the merge
  line's carriers), and no other grant in flight there; first come, first
  served (`FirstComePolicy`, the default `ISlotPolicy` comes in 3a.3);
  `Closed` once the client reports the load handed over onto the main line
  (the hand-over is the client's `Landed`, from the load table);
- the client goes on at its sync section's plain speed once granted (the
  speed tracking is 3a.4): unscheduled in timing, but never into a merge
  point another load occupies;
- tests: AxUnit (a request granted only with its port free; one grant at a
  time per port; Closed after the hand-over); in the physics, all four
  inductions with requests on: every load delivered, no collision at a
  merge (the simulator reports parcels touching), the waits per induction
  reported;
- then `UseScheduler` defaults to on everywhere (the tests drop it).

**2c.2c Routing by destination, as policy code in `MergeLine` (next).**
What is there for it (checked 2026-11-14): every source sends 50 / 50 to
destinations 1 and 2 (no no-reads configured); the scanner `scan_1` reads
on the infeed at 6.5 m (`scan_1_code`, `scan_1_destination`,
`scan_1_readCount` +1 per read, `scan_1_noRead`); the wheel diverter `div_1`
spans 8.0-9.0 m (`div_1_divert`, `div_1_commandSpeed`, `div_1_commandAngle`;
feedback `active`, `present`, `presentCode`, `diverted`); outlet 1 (belt_7)
leads to chute 1, outlet 0 to chute 2. No I/O change: the PLC program needs
no new tags, so the layout and the generated files stay as they are.
- the scanner (`scan_1`, 6.5 m along the infeed): when its `readCount`
  changes, the load nearest the scanner gets its code and destination
  (`SetDestination`); a no-read: destination 0;
- decide at the read (the scanner is 1.5 m before the wheels; policy
  constants, as the sorting demo): destination 1 -> outlet 1 (`belt_7`,
  chute 1), anything else -> outlet 0 (chute 2, the default and the reject
  way): `loads.SetRoute`; set the wheels 0.3 m before a load reaches them
  (`loads.Leading` on the infeed), hold them while its tail is on them;
  two loads closer than the wheels can switch are counted (a conflict),
  the second takes outlet 0;
- `div_1_divert := wheels.ActiveOutlet = 1`, its speed and angle from the
  layout.

**2c.3 Checked against the simulator's physics** (`tools/test_plant_demo.py`;
the tracking accuracy, one induction at a time, is done with 2c.1b:
`TrackingTest`, the simulator's check, `tools/tracking_error_sources.py` -
left: the deliveries by destination, the scanner's and the wheels' AxUnit,
the all-four report):
- every delivered load in the chute of its destination (the simulator knows
  each parcel's destination and which chute took it), as
  `tools/test_plant_app.py` checks the complete plant;
- **tracking accuracy**: every second, each tracked load's position (its
  carrier and S, turned into x, y by the layout's geometry) against the
  simulator's parcel nearest it: the error stays under 20 mm on belts,
  and every parcel on the line is tracked by exactly one load;
- one induction at a time (the tracking is exact without merges), then all
  four (unscheduled: loads that collide or are knocked off are counted and
  reported, not failed: 3a removes them);
- AxUnit: a load created at an induction eye, handed over onto the infeed
  at its side inlet's S; the scanner's read applied to the right load; the
  wheels' policy (decide, set, hold).

**Done when:** `apax verify` and `apax plant_demo` are green; each
induction alone delivers every load to the chute of its destination with
its tracking error under 20 mm, also with the simulation slowed down (2c.0);
the all-four run is reported. With routing, chute 1 takes its share: the
line holds far less often (today every load goes to chute 2, which fills
every ~25 s and holds the line 10 s).

## Step 2p: data and functions (next: 2p.2, branch `pilot-data-functions`)

Design 15 and reviews 30-34; the rules in `docs/ax-design-guide.md`
section P. Two parts with nothing shared but a belt's travel: **belt
control** (every belt; no geometry, no loads) and **the load tracker**
(only where loads are followed; it alone knows paths, sensor places and
loads).

### 2p.1 The library: done (2026-11-15)

`libs/axdev-logistics/src/line`, namespace `AxDev.Logistics.Line`, beside
the first generation (`src/network`, untouched until step 7):

| File | Data | Functions |
|---|---|---|
| `belt.st` - control | `Belt` (design speed, jam time, pitch; entry, exit and jam eyes, drive feedback and fault; run and speed command; its travel; jammed, faulted; its policy's hold; as a merge feeder its `Share`, `Pass`, wait), `ChuteBin` | `BeltSense` (travel from the drive's feedback, else the command; eye edges; jam), a policy - `GapPolicy` (a pitch between the loads it hands on), `IndexPolicy` (fill itself a pitch per load; held full, released runs out) - or none, `BeltAct` (run / stop); `ChuteControl` |
| `merge.st` - control | `Merge` (pitch; the turn's owner, the last turn, the pass); its feeders **one `ARRAY OF Belt`** | `MergePolicy(merge, feeders, receiverTravel_um, blocked)`: one turn at a time (until the load has left its feeder), a pitch on the receiver between turns, turns in proportion to each feeder's `Share` (stride scheduling; no starvation, no burst), none while `blocked` |
| `path.st` - tracker | `PathSegment` (one line or one arc) | `LinePath`, `ArcPath`, `PathPoseAt`, `PathLocate` (in lockstep with `ConveyorPath`) |
| `track.st` - tracker | `TrackedBelt` (path, width, sink; its travel - the control's; its loads), `Eye` (its place, its edges), `Load` | `TrackTravel(belt, travel_um)`, `EyeUpdate` |
| `loads.st` - tracker | the loads ride in their tracked belt (16 slots, the count written once) | `CreateLoad`, `PlaceLoad`, `SetLoadLength`, `SetLoadWidth`, `SetLoadRoute`, `NearestLoad`, `LeadingLoad`, `PoseOfLoad`; `HandOver(fromBelt, toBelt)` - end to end, onto a side (where it is in the plant), out of a junction's side by route, into a sink; no room: it stays, counted |

Tests: `LineTest` (10) and `MergeTest` (2): the paths in lockstep; travel,
an eye's edge; a jam faults until reset, a standing load is none; a chute
full; the gap (the second load leaves exactly a pitch after the first); the
index (a pitch per load, held full, runs out); loads found, placed, their
pose; every kind of hand-over; the merge 30 s saturated with three feeders
(never two loads going at once, every turn a pitch after the last, even
turns), Share 2.0 twice the turns, none while blocked. AxUnit 178.

How it got there, in a day of reviews with the user: data and functions
(30); by name, no network object (31); control apart from tracking (32); a
control policy per belt (33); a merge with a lock, pitch and fair chance,
its feeders one array (34). AX facts met: `TO` is reserved (`fromBelt` /
`toBelt`); an array bound in a library type is a literal (the slot count
written once, loops bounded by the array); `Chute` is a legacy class
(`ChuteBin`); `LOWER_BOUND` only on `ARRAY[*]` parameters; st_sim does not
take a field of a function's result (`LinePath(...).Length_um`). Stride
scheduling replaced a longest-weighted-wait rule that the test showed gives
1 : 1 turns whatever the shares when the pitch is the bottleneck.

### 2p.2 The merge demo on it (in progress)

**Started (2026-11-15): the tracker, built from the simulator's layout.**
- `tools/line_from_layout.py` generates the tracker's geometry from the
  layout (guide P7): `tests/plant-demo/src/merge_track.st`, never edited -
  `MergeTrack` (every belt, sink and sensor on a belt by its layout name:
  25 belts, 2 chutes, 11 eyes), `ConfigureMergeTrack` (paths as the
  designer's "AX / PLC geometry" states them, widths, the chutes as sinks -
  each from the end of the belt that ends in it -, every eye's place) and
  `UpdateMergeTrackEyes` (each eye with its belt). `apax run
  line_from_layout`.
- `MergeDemo` (`merge_demo.st`), beside `MergeLine` until it passes the same
  tests: its `track`, configured from the generated geometry, and its flow
  - the 26 hand-overs written by hand in flow order (downstream first; the
  side merges `side := TRUE`; the wheels' route 1 out of their side at
  0.5 m onto `belt_7`).
- Validated against the layout (`apax run line_layout_check`): 27 tracked
  belts, 26 hand-overs, 11 eyes read; 25 belts compared with the layout,
  their ends and eyes matching; 0 errors. The validator learnt on the way:
  names compared as ST compares them (not case-sensitive), a named constant
  read as a hand-over's argument, the layout's points with their height,
  and a side hand-over *out of* a junction (the next belt starts on its
  surface) apart from one *into* a belt's side.

**Next in 2p.2:** the control (items 1-4 below), the loads on the tracker
(items 6-7), then `tools/test_plant_demo.py` switched to `MergeDemo`.

`tests/plant-demo`: `MergeLine` rewritten in its two parts; what
`tools/test_plant_demo.py` checks stays (the TCP link, the loop check,
the layout match, tracking along under 20 mm, the gates, the panel).

**Control** - every belt by name:
1. 25 `Belt`s and 2 `ChuteBin`s, named as the layout; the jam eyes
   (`infeed_jam`, `chute_1_eye`, `chute_2_eye`) on their belts; the drive's
   feedback (counts x `BELT_UM_PER_COUNT`) and command to / from the tags
   by name; the belt in Hz (`belt_2`) its own two lines.
2. The side inductions' metering belts (`belt_2_a`, `belt_4_a`,
   `belt_3_a`): `GapPolicy` onto their sync sections, the banner gate their
   exit eye (`AnyBeamBlocked`).
3. **The side inductions by slot** (design 4.7 item 4, 4.8, review 35 -
   not a `Merge`: a load joining the running infeed must land in a free
   slot, at the infeed's speed along it). Each chain: the metering belt
   `belt_N_a` (`GapPolicy` onto the section, the gate banner its exit
   eye), the **sync section** `belt_N_b` .. `belt_N_e` and the mitred
   `belt_N` (speed-controlled, 2.5 m/s max; one speed command for all of
   them while the load is on any), its port on the infeed (2, 3, 4 m).
   - **The server**, in this PLC: the infeed's slots a **train** (review
     36) - **built (2026-11-15)**: `SlotTrain` (cars of 1.2 m along the
     infeed's 8 m), `TrainAdvance` every scan by the infeed's
     `ScanTravel_um` (its measured speed integrated), `TrainServe` over the
     clients' array of `SlotClient` (ports: `belt_5_a`'s at 0 m, the three
     side ports at 2, 3, 4 m), first come first served, each the nearest
     free car in its lead window; AxUnit `TrainTest` (the cars a pitch apart
     over 20 m, the start covered, none past the end; a grant, a wait for
     the next car, a landing, two misses, an occupied car never granted
     again);
   - **a client per induction** (`belt_5_a`, `belt_2`, `belt_4`,
     `belt_3`; the arrays' entries named by constants): a load at its gate
     asks (`EarliestIn_ms` / `LatestIn_ms` from the section's length and
     limits), waits there, tracks once granted, commits at the commit
     point or stops there (`Missed`, the slot given back), `Landed` from
     the tracker's hand-over onto the infeed;
   - **the sync tracker**: the load's distance to the port from the
     tracker, the slot's from the server (extrapolated by half the round
     trip); `SyncTrackStep` (the ramp fed forward, a PID on the position
     error, clamped to the drives' limits, reset per load) -> each sync
     belt's `Speed_mps` by name; on its P-only case in lockstep with
     `ConveyorSyncController`. **Initial parameters from belt_control**
     (github.com/waxz/belt_control, `controller.py` / `ConveyorSyncController.m`
     at `9889cdc`): `Kp` 8.0 (1/s), `Ki` 0, `Kd` 0 - its law is P on the
     position error to the reference; the trigger when the gap to the slot
     crosses `0.75 dv^2 / a_max` (interpolated in the scan), the smoothstep
     ramp over `T = 1.5 dv / a_max` from the load's speed at the trigger;
     `a_max` the sync drives' (`merge_demo.json`: 2.0 m/s^2; belt_control's
     own run 3.0), its reference scan 10 ms. I and D are tuned from there in
     the physics, not before;
   - **verified first in the simulator's mock PLC (2026-11-15)**:
     `python_sim/plc_merge.py` (`plc_mock.py --program merge-train`, the
     default for `merge_demo.json`) runs the train, a client per
     induction and the sync tracker against the physics, seeing only the
     I/O image; `test_plc_merge.py` and a run over TCP: 93 loads in 180 s,
     every induction served (26 / 24 / 22 / 21), **no miss**, each landed
     load within 31 mm of its car's centre (the straight one within 8
     mm), the loads on the infeed at least 0.7 m apart. **What
     it changed in the design, for the AX code:**
     1. the train reaches back **before the line's start** (`Before_um`):
        the straight induction's port is the start, and its load needs a
        car about 2 m before it - without it the straight induction was
        never served;
     2. before its trigger a load **waits at rest** for its car (belt_control
        keeps a moving parcel at its speed - right for its demo, wrong here:
        a load still moving when granted ran ahead of its car and missed);
        the car's lead is planned from rest at the gate;
     3. **the client's workflow** (the user, 2026-11-15; the gate - an IR
        eye or a banner - is over the joint of the metering belt and the
        sync section, so no load is ever held across it):
        a. a load is **admitted across the gate only while the section is
           free** (no load waiting or driven there); it crosses with both
           belts at one speed, and its **detection ends when the gate
           clears**: its length is the travel from its front to its tail;
        b. it **stops wholly on the section and asks** for a car; it waits
           there until granted, then the tracker drives it into its car;
        c. meanwhile the **metering belt holds the next load short of the
           gate** (its stopping distance before it), tracked from the
           induct eye;
        d. a load that **reaches the gate while another waits** (a single
           belt such as `belt_5_a`, or parcels close together) **waits on
           it - no error, and the waiting load's request is not blocked**:
           its detection ends when it has crossed (the user; blocking the
           request on it stalled the straight induction);
        e. a load at rest **too close to the port for the whole ramp**
           (0.75 v^2 / a; a load carried along behind the one ahead on a
           single belt) ramps to the speed it can reach, sqrt(4 a d / 3),
           and its car is granted the ramp's time from the port - it
           arrives slower but on its car (it missed over and over before).
        With every source at 2 s (180 s): 149 loads, no miss, within 26 mm
        of their car's centre, 0.80 m apart on the infeed;
     7. **head to head, asking while it crosses** (the user, 2026-11-18): a
        load's front is aligned with its car's front target (0.2 m ahead of
        the car's centre) - no length needed, so it asks the moment the
        gate sees its front; its length only says when it has left the
        chain. A load that will be too close to the port for the whole ramp
        (0.75 v^2 / a) comes to rest first, then ramps at constant
        acceleration, reaches the port below the line's speed and catches
        up after it; its car is timed to be that catch-up,
        (v - v_port)^2 / (2 a), short of the port when its front arrives.
        It must work with the sync drives at 2, 3 or 4 m/s^2 (the user):
        120 s each - 221 / 234 / 236 loads, no miss, one load to a car,
        within 0.17 / 0.18 / 0.08 m of the target (the left side lags 0.05
        - 0.12 m at 2 - 3 m/s^2: a side offset to commission). Before, a
        straight load at 2 m/s^2 landed 0.3 m behind (its short ramp ended
        slow and stayed slow);
     8. **the next load comes on while the last is driven** (the user,
        2026-11-18): **each belt of a sync section follows the load on
        it** (not one command for the section): from the leading load's
        tail forward its command, behind it the next load's - the
        induction speed while it crosses the gate, stopped short of the
        leading tail if it would close up. The metering belt sends the
        next load as soon as the leading one is driven (its ramp started)
        and its tail is past the section's first belt; a load's place comes
        from the belt under its centre. On the demo: 232 loads in 120 s
        (173 when the next waited for the landing), every car one load, no
        miss, the gate's lengths within 15 mm. In ST: the section's belts
        commanded per belt from the loads' places (a single-belt
        induction keeps one command);
     9. **a scan steps past an exact moment** (the user saw slots appear
        and vanish, the mock PLC at its default 50 ms scan): a load at rest
        waiting for its car started when the car was exactly its ramp's
        time away and gave the car back when it was 50 mm nearer - but at
        2 m/s a car moves about 0.1 m a scan, from "not yet" straight to
        "too close": 433 cars given back in 120 s, 9 loads landed. Now it
        is checked once (as the load comes to rest: too close already -
        given back); after that it starts at the first scan the car is in
        time, the tracker taking up the step. Any condition the ST code
        waits for must be a crossing (">= / <="), never a window narrower
        than a scan's travel. Over TCP at 50 ms: 145 loads, none given
        back, no miss;
     10. **the induction speed; the length measured right** (the user,
        2026-11-18): the metering belt runs slow (a human-assisted
        induction: `InductSpeed_mps`, 1 m/s) and the section with it while
        a load crosses its gate; the next load is admitted only once the
        section, slowing after the last load, is back at that speed; past
        the gate it speeds up. The gate's length: the travel from front to
        tail, half a scan's travel accounted for at each edge, an IR eye's
        spot taken off (its size along the travel, a setting) - within
        14 mm (IR) and 9 mm (banners) of the load's extent along its
        travel; it was 30 - 50 mm long while the section still ran faster
        than the metering belt. The cost: 173 loads in 120 s (205 before),
        the side feeds 28 - 29 each;
     11. **through the gate without stopping; a length check** (the user,
        2026-11-18): a load runs through its gate at the admit speed and is
        never stopped on it; it asks as the gate sees its front - its car
        planned for where it will be once off the gate (a nominal load past
        it, braked) and for the car's approach meanwhile (line speed x the
        crossing and braking time: without it, half the straight feed's
        cars were given back). Once its tail is past, its car is checked
        against the measured length (out of reach: given back, it asks
        again) and the tracker drives it from its speed. **A load longer
        than `MaxLength_um`** (a setting, default a car, 1.2 m) - the gate
        still blocked past it - gets no car: its request withdrawn, the
        feed held with it on the gate (an alarm) until it is taken away. On
        the demo (120 s): 205 loads, no miss, none given back, one load to a
        car;
     12. **alignment and landing offsets, both the program's settings**
        (the user, 2026-11-18): per feed, head aligned (front to the car's
        front target, it asks as the gate sees the front) or center aligned
        (centre to centre, it asks once its length is measured), and a
        **landing offset**, commissioned - the mean of its loads' landing
        errors, measured with the track boxes (the mock's
        `plc_merge.py --commission`). On the demo (120 s, 2 m/s^2): head,
        the left side lagged 0.1 m - with offsets every feed's mean within
        19 mm; center with offsets within 4 mm, every load within 67 mm.
        The offsets depend on the drives: commissioned again when they
        change. In ST: a feed's `Align` and `LandOffset_um`, settings;
     13. **the train and the tracker on the plant's measures** (2026-11-18,
        the user saw loads two to a slot over TCP): every distance from the
        belts' encoders (`BeltSense`'s `ScanTravel_um`) - the cars, the
        loads on the chains - and the tracker's ramp timed by the plant
        (the line's travel over its measured speed), never the CPU's clock.
        With the clock, a simulator at 0.67 of real time moved the cars off
        their parcels: two or three loads to a car, parcels in "free" cars.
        With the encoders, every car is right whatever the ratio (design
        rule C7). The empty space on the line was not the server either:
        no feed waited for a car; the feeds' cycle (admit, stop, ask,
        ramp: about 3.2 s a load) fills 87 % of the cars with five feeds;
     14. **speeds at an angle** (the user, 2026-11-15): a belt or wheel
        diverter meeting a line at an angle runs the line's speed /
        cos(angle), so its speed along the line is the line's - a side
        induction's whole chain (metering belt, sync section, the mitred
        belt), the wheels and the belt after them (30 degrees: 1.1547 x;
        2.309 m/s on a 2 m/s line). `merge_demo.json` had the metering
        belts, `belt_2`, `belt_7` and the wheels off (1.0 / 1.414 m/s);
        corrected, and the simulator's Check Layout reports a mismatch
        (`side_speeds.py`) - and that the metering belts' drives (1.5 m/s)
        could not run a 2 m/s line's 2.309. The AX program takes these
        speeds from the line's (a `Belt`'s `DesignSpeed_mps`), not by hand.
        Held across the joint instead (the first version), the load's
        place was uncertain - the metering belt ramps down over about 0.2 m
        after the gate sees it - and its length came mid-ramp: the landings
        spread over 0.2 m and some missed. With this workflow they are
        within 31 mm of the car's centre, no landing offset needed (the
        0.09 - 0.17 m seen before was that uncertainty, not the transfer);
     4. after a miss the section **comes to rest** before the client asks
        again (asking while moving gave a miss every scan);
     5. a side port may need a **landing offset**, commissioned from the
        track boxes and the simulator's tracking check (the demo's: none);
     6. the ramp is planned at 0.8 of the section's drive acceleration
        (headroom for the PID).
     `SlotTrain` gets `Before_um` and the client these rules when they are
     written in ST;
   - **seen in the simulator** (its track boxes, `python_sim` README): per
     induction two rows of the exchange table - a **Track slot** (the slot
     it asked for or was granted, on the infeed) and a **Sync load** (the
     load its section drives), both with the load's id - drawn in the 3D
     page (Track boxes, B) and the simulator window (B); the sync load is
     checked against its parcel like any tracked load;
   - AxUnit: the server (no overlapping grant whatever the policy asks, a
     stop revokes, closed only after the report), the client against
     scripted responses (a foreign id, wait, revoke, a torn entry, a stale
     `Sample`, a miss), the tracker (meets a moving slot at its speed
     within tolerance; clamps; no wind-up);
   - the physics (`tools/test_plant_demo.py`): all four inductions on,
     every load delivered, no collision at a merge, each induction's
     landing error against its slot reported.

   This is 3a.4 built here, in this PLC, in the new style; the PROFINET
   exchange and the policies compared stay in 3a.
4. The zone (start, stop, reset, safety, link) and the panel as data and
   functions (`Zone`, `Panel`), each belt's permit written by name; holds
   (a chute full, the plant stalled) as now.

**Tracker** - only what the loads need:
5. 27 `TrackedBelt`s (the paths as now, `LinePath` / `ArcPath`; the chutes
   sinks) and the eyes the loads need (`belt_N_induct`, `belt_N_gate`),
   named as the layout; `TrackTravel` from each belt's control.
6. The inductions and gates as functions over named data (`Induct`, the
   banner's `BannerGauge` / gate, the straight induction's IR gate); the
   hand-overs written out in flow order (26 `HandOver` calls; the side
   merges `side := TRUE`; the wheels: route 1 at 0.5 m onto `belt_7`).
7. `ShowLoads`: the tracked loads into the 16 display slots (a loop over
   the named tracked belts' loads).

**Tools:**
8. The validator: `plant_topology.py` reads the first generation's
   `Network` and cannot read this design (plain structs, the flow in
   calls, an `Eye` without its belt) - **done ahead (2026-11-15): a new
   one, `tools/line_topology.py`**: it runs `Configure` in st_sim and reads
   every named `TrackedBelt` and `Eye` by type, reads the `HandOver` and
   `EyeUpdate` calls from the application's source by name, and checks the
   paths, every non-sink belt handing on, end-to-end joins (gap, turn), side
   joins (on the next belt's surface), each eye on one belt; `--layout`
   compares the belts' ends and eyes with the layout and says how many it
   compared; `--html` draws it (the first generation's page: side ports
   located from the geometry). `tools/test_line_topology.py`: 9 tests on
   `tools/fixtures/line_demo/` and broken copies; in `apax st_sim_test`;
   `apax run line_topology`. In 2p.2, `LayoutMatchTest` runs it on
   `MergeLine` against `merge_demo.json` (`--prefix track_`) and keeps its
   count (25 belts compared) and its check of each named eye.
9. The monitor list and `plant_tags.json` users follow the new names.

### 2p.3 Measure and tune

Against branch `conveyor-network` (the code before):

| Measure | How |
|---|---|
| lines | `MergeLine` (hand-written), and the library parts it uses (control, tracker vs carrier, eye, network, loads) |
| concepts to add a belt | the types, functions and calls a programmer touches, listed |
| time to add a belt | add one belt to the demo (geometry, hand-over, drive, tags): steps and minutes |
| nothing lost | AxUnit (178), `tools/test_plant_demo.py` (11, with `LayoutMatchTest`), the topology tests, `apax verify`'s checks |

**Then.** The measures tune the rules (design 15, guide section P) - not
the direction. The branch is merged; routing (2c.2c) is written on the
tracker (`LeadingLoad` before the wheels, `SetLoadRoute`, the diverter's
command); plan step 7 retires `src/network` and the legacy classes.

## Step 3a: merges by schedule (reviews 20-25; design 4.5, 4.7, 4.8)

**Goal:** the merge demo's inductions merge without a collision, by a
schedule in the program; every load tracked from its induction to its
chute (2c).

**3a.1 Static checks (validator only): done** - no eye inside a merge zone,
the main carrier fast enough for its feeders (`v_main >= v_feed x cos`),
an induction eye on every source carrier.

**3a.2 Common parts (ST):**
- the declared drive (review 22, design 3.2): `DriveKind` (`Velocity`,
  `SpeedSelect`), `MaxSpeed_mps`, `Accel_mps2`, `Decel_mps2`, the fixed
  speeds of a speed-select drive; `Act` commands a setpoint, or the nearest
  fixed speed not above it; the validator reads them;
- `EyeUse#Gate`; `ContinuousCarrier.Hold` (set: `Act` stops the drive) and
  `SpeedRequest_mps` (a sync section's command, used while set);
- each load's extent along the travel (design 5.1), and `RelYaw_rad` after
  a side hand-over;
- the merge line's coordinate `S_line_um` across its carriers (design
  4.8.1), as plain functions of the network, not a class;
- AxUnit: hold stops the drive; the line coordinate across a line, an arc
  and a line, both ways, exact in um.

**3a.3 The lock (ST): a common N-to-1 merge** (design 4.7, item 3)
- the program's policy code grants one inlet at a time and holds the others
  at their gate eyes (`Hold`); the library gives what it reads: the merge
  zone free, and the last load `MinGap_um` past it (`Trailing` on the
  outlet carrier);
- the validator: a gate eye on every locked feeder, at least its stopping
  distance from its outlet;
- AxUnit and a lock-merge fixture: one load at a time, the next only after
  the safety distance, the policy's order kept.

**3a.4 Induction by request (ST, design 4.8; built in step 2p.2 in the data-and-functions style, review 35)**
- harden `ConveyorSyncController` first: validate `maxAccel`, clamp the
  command, guard a backwards step, reset per load; lockstep with
  belt_control's Python controller;
- the exchange (design 4.8.2): `SlotRequest`, `SlotResponse` (fixed-size
  fields, `Id` / `IdCheck`), the two arrays shared in this PLC; the
  PROFINET case after the demo;
- `SlotServer`: the slots in `S_line_um` (advanced by each carrier's
  travel; 1.2 m by default, a length per grant), grant checks (free plus
  `MinGap_um`, reachable in the request's window, the load fits), the
  responses rewritten every scan, revocation until committed, the stop
  rule, counters; the schedule itself is the program's `ISlotPolicy`, with
  `FirstComePolicy` as the default;
- `InductionController` per induction, on its sync section: idle until a
  load is at its gate; request; track the granted slot (belt_control's law,
  the angle mapping); commit; landed or missed;
- the validator: each side induction's chain (metering, gate, sync section
  speed-controlled and long enough);
- AxUnit: the controller against a scripted response; the server against
  scripted requests (no overlapping grant, whatever the policy asks).

**3a.5 The merge demo with the inductions scheduled**
- `MergeLine` with one slot server for the infeed, a controller per
  induction, two policies (`FirstComePolicy`, and the demo's own);
- `tools/test_plant_demo.py`: random arrivals on all four feeders in the
  simulator's physics: no collision, every load in its chute, every feeder
  served; throughput, maximum wait and misses side by side; a time-space
  diagram in the report.

**Done when:** `apax verify` and `apax plant_demo` are green, the merge demo
runs with no collision, and the validator passes it.

## Open issues (2026-11-14)

| Issue | Effect | Next |
|---|---|---|
| The work was not in version control (the last commit 2026-06-29) | months of work at risk of one mistake | **done 2026-11-15**: committed on branch `conveyor-network` (5 commits; not pushed); the simulator's tree is shared with another session and not committed yet |
| The AX licence expired (2026-08-30); `apax update-license` is refused ("403, explicit deny") | here (this agent's environment) no `apax build` / `apax test` / `apax mon`: the checks are the language server, st_sim and the Python tests; the user builds with the system time set back (2026-11-14) | `apax login`, then `apax update-license`, when the subscription allows |
| The PLC program on PLCSIM | rebuilt by the user with the code of 2c.1b (2026-11-14; contract `55257789`); a later I/O change needs a rebuild again | build and load after each I/O change (`apax run play` / `dlplc`, confirmed first); never edit `.apax` by hand (apax checks its command shims byte for byte) |
| No lateral measurement after a side merge | the PLC places a merged load exactly along the infeed (`Locate`) but on its centre line across: the parcel, pushed in by the side belt and held by the guides, settles 40-120 mm off it (up to ~300 mm for the 0.2 s it is still sliding in) | a banner on the infeed after the merges, when routing or merging needs it |
| The static check (`st_sim --check`) misses an AX name that differs only in case from another in scope (a method's local vs a class member) | three such collisions in 2c.1b; only the language server caught them | a rule in `st_sim --check` |
| Every load goes to chute 2 (no routing) | chute 2 fills every ~25 s; the line holds 10 s each time (about 40 % of the time) | 2c.2 routes by destination |
| The inductions merge unscheduled | loads collide or wedge at the merges (seen at `belt_3`'s) | 3a |
| The scales are estimates (the simulator's `countsPerM`, or the drive train); no calibration from a measured run | on a real plant, slip and belt thickness make a few per mille of error | a calibration from an eye-to-eye distance, when a real line needs it |
| The `clock` tag is the simulator PC's wall clock, not simulated time | it times nothing the plant does; the travel no longer needs it (2c.0) | none needed |
| `apps/warehouse-line` has no heartbeat and runs the old geometry of its plant | a stalled simulator can still time a jam there | left for now (the user, 2026-11-14): the work is in `tests/plant-demo`; step 5 |
| The simulator: 5 test modules fail in files another session is changing (`test_belt_from_shapes`, `test_io_signals` at rest, `test_machines` PLC control, `test_logistics` pallet loop, `test_sim_runner` first lock wait); `test_tcp_exchange`'s stalled-client check is timing-sensitive (fails now and then, with any hand-off model) | not caused by this work (they fail the same with the original hand-off) | that session |
| A chute's box must reach the end of the belt feeding it | a load can stop on the floor in a gap, never counted | the designer's check could flag it (`ax_geometry.check` checks only outline belts) |

## Order of work

1. **Load what is built** (the user builds and loads: the 2c.1b code is on
   PLCSIM; 2c.2a / 2c.2b change the program, not the I/O): `apax build` /
   `apax test` in `tests/plant-demo`, then `apax run dlplc` on PLCSIM,
   with the simulator on `merge_demo.json`: START, the chute hold with RUN
   blinking, the heartbeat both ways (pause the simulation: the line holds;
   stop the PLC: the simulator stops the belts), monitored with
   `apax run monplc` and the 3D page's tag monitor; the tracked loads in
   its view "Tracked loads" (`sim_query.py tracking` for the summary).
2. **2p.2** (next): the merge demo on the new library - control (every
   belt by name, the metering belts gapping, the side inductions by
   slot - the server, a client per induction, the sync tracker driving each
   sync section's speed (review 35; 3a.4 built here): the side inductions
   run again, what 2c.2d was for) and the tracker (named tracked belts and eyes, the
   hand-overs in flow order); then **2p.3** measures it.
3. **2c.2c**, **2c.3**: routing by destination on the tracked loads,
   checked against the physics with all four inductions.
4. **3a**: the rest of merges by schedule - the lock for a merge module
   (3a.3), the exchange over PROFINET, the policies compared (3a.5).
5. Then 3b, 4, 5 as below.

## Later steps

**Step 3b: stopper.** The release as policy code with the room check
(design 4.5); the hold, gate eye and lock of 3a reused; sensor fault
detection (stuck on / off, chatter).

**Step 4: identification.** `MeasureStation` with `TcpLink` and the barcode /
QR codec (the simulator's scanner first); issues and the reject policy in
the program; the induction FIFO for hand-scanned codes.

**Step 5: the plant on the network.** `PlantControl` re-programmed on
carriers, stations and the network for `complete_plant.json`: the topology
in `Configure` following the layout, routing and reject as policy code;
validated by `plant_topology`, run end to end by `plant_sim`.

**Step 6: when a plant needs them.** `IndexedCarrier` (turntable, elevator,
transfer; a lift path), `JobStation`, `ProfinetDrive` / `PtoDrive`, poses
for a robot, calibration mode, the archive export, the scale codec.

**Step 7: retire the old classes.** `ConveyorLine`, `Diverter`,
`Turntable`, `Elevator`, `PalletTransfer`, `BeltTracker`, `ParcelTracker`
and their tests, once nothing uses them.
