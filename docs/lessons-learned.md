# Lessons learned

What building the conveyor network and running it against the simulator
(2026-11-12 to 2026-11-14) taught, each as **what happened**, **the rule**
and **where it is applied**. The rules that hold for any project are in
[ax-design-guide.md](ax-design-guide.md) (C7, D5, E6, F7, H6, H7) and
`AGENTS.md`; this file keeps the story behind them. Add to it when a run,
a review or a bug teaches something.

## 1. A PLC running against a simulator

**1.1 Time a plant event only while the plant moves.**
- *Happened:* the FAULT lamp came on with no jam visible. The jam timers ran
  on the PLC's CPU clock; a load under an eye with its belt "running" was a
  jam after 3 s, but the simulator, when paused, stalled or slow, had not
  moved it. Offline (lockstep) runs never faulted.
- *Rule:* a time-based detection (jam, timeout of a move) counts only while
  the plant is known to be moving: the zone permits it, the link is up and
  the peer's heartbeat moves (ax-design-guide C7).
- *Applied:* `SimHeartbeat` and `MergeLine.PlantStalled`; the jam timer
  counts only while `Moving`.

**1.2 A heartbeat both ways on every link to what moves the plant.**
- *Happened:* when the PLC stopped, the simulated belts ran on its last
  command forever; when the simulator stalled, its TCP frames could still
  arrive, so "frames arrive" did not mean "the plant moves".
- *Rule:* each side sends a counter that moves every cycle and watches the
  other's (ax-design-guide E6). The receiver of commands puts them at rest
  when the sender's stands still (a drive's own communication watchdog);
  the controller holds when the plant's stands still.
- *Applied:* the layout's `LinkWatchdog` (the simulator), `SimHeartbeat`
  (the PLC); `test_watchdog.py`, the plant-demo TCP test.

**1.3 Hold and stop are different, and the operator sees which.**
- *Happened:* belts stopped with RUN on and no fault (a full chute) and the
  user saw a fault-free standstill as a bug; other times RUN was off (a
  stop) and the cause was invisible.
- *Rule:* a waiting condition (a full chute, the plant not moving) **holds**:
  the zone stays Running, nothing moves, nothing is timed, it resumes by
  itself, RUN blinks. A fault, the E-stop, the safety relay or a lost link
  **stops**: RUN off, a new START needed (ax-design-guide D5).
- *Applied:* `MergeLine` (`ChuteFull`, `PlantStalled`, the blinking RUN).

**1.4 Non-accumulating belts need a hold in front of every full sink.**
- *Happened:* chute 2 filled every ~25 s; the belts kept running, loads
  waited in front of it under its jam eye and the line faulted.
- *Rule:* a sink that can be full holds what feeds it (here: the whole line,
  until routing spreads the loads).
- *Applied:* `MergeLine.ChuteFull`; the plan's 2c routes loads to both
  chutes.

**1.5 The PLC's measure of travel must follow the plant, not the clock.**
- *Happened:* found in the evaluation: a carrier's travel is integrated from
  its command over the CPU's time; a slow simulation makes tracked loads run
  ahead of the real ones.
- *Measured (2c.0):* over 30 s with the simulation at half speed, the
  command over the CPU's time was 15 m off, the drive's actual speed over
  the CPU's time 14.7 m; the encoder 0.1 mm in every scenario. A speed is
  only as good as the clock it is multiplied by; counts need no clock.
- *Rule:* track from what the plant reports, as a real plant does: the
  position feedback first, else the drive's speed; the CPU's time only for
  timeouts. A drive reports in its mode's units (rpm, counts): the program
  converts them with one function per mode and a scale that is its own
  parameter (estimated from the drive train, then calibrated), so the
  classes see only plant units.
- *Applied:* `AxDev.Math` `drive_feedback.st` (`SpeedFromRpm`,
  `SpeedFromHz`, `TravelFromCounts`, `PositionFromCounts`, the `*Scale*`
  estimates), checked against the simulator's drives
  (`tools/test_drive_feedback.py`);
  `ContinuousCarrier.TravelStep_um`; `tools/travel_measures.py`,
  `tools/test_travel_measures.py`.

## 2. The exchange and generated code

**2.1 A limit copied in many places goes stale.**
- *Happened:* every frame was limited to 242 payload bytes, the size of a
  256-byte buffer an older client had; the library had moved to 1024, one
  app still sent through 256 bytes, the simulator and the generators still
  checked 242.
- *Rule:* a size shared across systems has one documented source and a test
  that reads every copy from its source and fails when they disagree
  (ax-design-guide F7).
- *Applied:* [frame-size.md](frame-size.md), `tools/test_frame_limits.py` (in
  `apax verify`); payloads now 4096.

**2.2 A layout's I/O change is a PLC change.**
- *Happened:* adding the watchdog to the layout added three tags: a PLC
  still running the old program fails the layout check and the line does
  not run.
- *Rule:* regenerate the I/O (`st_export.py`), check that the diff is what
  was meant (only comments, or only the new fields), and say that the PLC
  must be rebuilt and loaded; never hand-edit the generated files.
- *Applied:* `plant_io.st` / `plant_tags.json` regenerated each time; the
  layout check in `PlantLink` refuses a mismatch.

**2.3 Units: one convention per side, written on the boundary.**
- *Happened:* the AX library works in um and radians, the simulator in m
  and degrees; nothing on a tag said which.
- *Rule:* names carry their unit (`_um`, `_rad`, ...); every generated tag
  comment carries its unit; the conversion happens in one named place.
- *Applied:* `plc_tags.UNITS`; the units table in
  [network-code-guide.md](network-code-guide.md).

**2.4 New equipment through the registry, not special cases.**
- *Happened:* the virtual `clock` field is special-cased in about eight
  modules; the PLC values and the watchdog, added as device kinds, got their
  frames, tags, ST STRUCTs, mirror and inspector for free.
- *Rule:* add a device kind (`device_kinds.register`) with a mock-PLC
  program; mark it optional where a layout need not have it.

**2.6 A drive's frequency is its command side, not the belt.**
- *Happened:* checking the conversions against the simulator's drive: rpm
  and counts matched the belt at every scan, the output frequency only at
  steady speed. An inverter reports the frequency it outputs (its ramp);
  the motor and the belt follow with their lag.
- *Rule:* track from the counts (or the motor speed); use the frequency for
  what the drive is doing, not where the belt is.
- *Applied:* design 3.4; `tools/test_drive_feedback.py`.

**2.5 What a device reports belongs to the device, not the transport.**
- *Happened:* a belt's drive feedback (actual speed, encoder) could only be
  had through a frame of its own, switched on by a transport setting
  (`mqttSettings.beltFeedback`), so it was not part of the belt's definition
  and no layout used it.
- *Rule:* the exchange (TCP, MQTT, frame types) only carries; what a device
  sends and receives is declared on the device and travels in the I/O
  frames with everything else.
- *Applied:* `Belt.feedback` (per belt, in the input frame, under its tags);
  the old frame type and its settings removed everywhere (no client used it).

## 3. The simulator

**3.1 Every field a window draws must cross the process boundary.**
- *Happened:* "the wheel diverter does not turn as commanded": the physics
  steered the loads, but the window, drawing from its own copy, never got
  the wheels' angle.
- *Rule:* a field the window or the 3D view draws is in the device kind's
  `runtime` (mirrored), and a test checks it in the two-process setup.
- *Applied:* `wheelAngle`; `test_device_check.py`.

**3.2 Measure before optimising; pydantic attribute misses are expensive.**
- *Happened:* the profile showed `hasattr` on pydantic models (a raised and
  caught `AttributeError` per miss) and per-device parcel scans dominating.
- *Rule:* profile on the biggest layout, fix what dominates, compare against
  the old code with the same run.
- *Applied:* `drivetrain.machine_kind` cached per class, parcel positions
  read once per step: 1.4-1.8x.

**3.3 Give the running system a way to be asked.**
- *Happened:* several rounds of screenshots and guesses about what the line
  was doing; one query of the live tags settled it.
- *Rule:* a running simulator answers queries: its state, every tag, their
  history (`sim_query.py`, the query API); health is shown (HEALTH, F3) and
  freezes leave stacks (`sim_stall.log`).

**3.4 A sink must reach the belt that feeds it.**
- *Happened:* a test chute 0.2 m past the belt's end: a load stopped on the
  floor in the gap, never counted.
- *Rule:* a chute's box overlaps its belt's end; a designer check could flag
  it (open).

**3.5 A model's smoothing is not physics.**
- *Happened:* the simulator eased a parcel onto a new belt's speed over a
  fixed 0.6 s, restarted at every joint; on short belts it never caught up
  (86 mm behind) and drifted outward on curves (61 mm). It looked smooth
  and was wrong for anything that measures.
- *Rule:* model the cause (here Coulomb friction: the speed follows by at
  most mu g, a step slips dv^2 / 2 mu g); compare candidate models on one
  measured run before choosing; keep the old one selectable.
- *Applied:* `handoff` "friction", `Belt.friction` (simulator).
- *Then:* removing the smoothing exposed what it had hidden - the line had
  no guide rails, and a parcel lying on two belts was driven by one. The
  realistic friction alone lost more parcels (5 vs 2 in 120 s). Model the
  missing pieces too (the share-weighted drive, side guides), and measure
  the outcome that matters (parcels reaching the end), not only the error
  that started it.
- *And then:* the user saw the merges move worse than before. The fix kept
  what was right about the old model (the smooth momentum at a merge) and
  changed only what was wrong (the speed change taking as long as a
  merge): split the one blend into its two parts. Measure the look too
  (velocity jumps per scan), and ask what the old model did well before
  replacing it.

## 4. Testing and evidence

**4.1 Check the evidence before the conclusion.**
- *Happened:* a tag history showed holds of 60-89 s; they were gaps in the
  recording (sampling stopped while no page polled), and the chute's count
  after one (5, not 0) gave it away.
- *Rule:* before reading durations from samples, check the samples are
  continuous; cross-check with a second signal (ax-design-guide H7).
- *Applied:* the tag monitor records 10 minutes after the last query and
  breaks chart lines at gaps.

**4.2 Read the model's definition before asserting on it.**
- *Happened:* first device checks "failed" on the test's own layout: a curved
  belt runs counter-clockwise only with `directionAngle` > 0; a pusher fires
  as soon as a load enters a zone wider than its branch; a chute box with a
  gap.
- *Rule:* derive the expected value from the documented definition (the
  model's docstring, the design), and fix the test, not the model, when the
  test misread it (ax-design-guide H6).

**4.3 A failure that is not yours: prove it.**
- *Happened:* several simulator tests failed in files another session was
  changing.
- *Rule:* rerun with your change reverted (here: the old functions
  monkeypatched back, no stash in a shared tree) before calling a failure
  pre-existing.

**4.4 Test the rule, not the timing.**
- *Happened:* a panel test's jam step passed by luck until the hold changed
  the timing; a chute test asserted at a fixed second.
- *Rule:* drive a test to the state it checks (wait for the chute to fill,
  keep an eye forced clear until RESET), not to a time that happened to
  work.

**4.5 Compare with what the PLC could see.**
- *Happened:* the carriers' travel against the simulated belts' was 4-6 mm
  off, in proportion to speed: the PLC reads the frame taken before the
  simulation's last step, so it is always one frame behind.
- *Rule:* in a closed-loop test, compare the PLC's value with the plant's
  value when the frame was taken; then check the test catches the fault it
  is for (here: with the feedback switched off, metres off).
- *Applied:* `tools/test_plant_demo.py` `DriveFeedbackTest`.

**4.6 Measure a sensor as the plant has it.**
- *Happened:* the first tracking run had every IR-measured load 55 mm too
  long and 10 mm behind: the layout's IR eyes see over 50 mm of the travel
  (their width), and an edge was taken at the scan that saw it, up to a
  whole scan late.
- *Rule:* a sensor's own geometry (a spot, a beam pitch) is a parameter the
  program holds; an edge happened between two scans: take the middle.
- *Applied:* `Induct.Spot_um`, `CarrierEye` and `BannerGauge` edges.

**4.7 One cause at a time, then all together.**
- *Happened:* all four inductions at once gave errors of metres (loads
  colliding at the merges); one at a time showed three separate causes -
  the eye geometry, a lateral reset on every hand-over (a bug), and the
  simulator's hand-off slip - each fixed or measured on its own.
- *Rule:* check one path through the plant alone first; break an error
  down by where it arises (per carrier); compare models by measurement
  (the hand-off: four models, one table).
- *Applied:* `TrackingTest` (one induction at a time); the plan's 2c.1b.

**4.8 A check that compares nothing passes.**
- *Happened:* a refactor (carriers held as an interface extending
  `ICarrier`) made `plant_topology.py` find no named carrier: it compared 0
  carriers with the layout and reported 0 errors. No test ran it on the
  real line. The language server's draft-check test had edited a line that
  no longer existed: it checked an unchanged file and passed.
- *Rule:* a check asserts how much it checked (the carriers compared, the
  line it changed), and the comparison of a program with its layout runs as
  a test, not only as a tool someone remembers to start.
- *Applied:* `LayoutMatchTest` (25 carriers compared, each named eye at its
  sensor); `test_st_lsp.py` fails when its anchor line moves; design review
  29.

**4.9 Numbers that mean something by order are checked.**
- *Happened:* `MergeLine` read `Eyes[EYE_GATE]` where `EYE_GATE = 1` held
  only because the gate's `AddEye` call came second; a load kept by its
  table slot would, after the load finished, name the next load in it.
- *Rule:* a number that names something is given, not implied by order,
  and checked (refused twice, a gap fails `Check`); a slot kept across scans
  is kept with the load's `Id` (`IsLoad`).
- *Applied:* `AddEye(..., eye := ...)`, `LoadManager.IsLoad` / `IdOf`
  (`HandlesTest`); design 4.2 item 5, 5.5.

## 5. Tools and environment

**5.1 Report what ran.** The AX licence expired (`apax build`, `apax test`,
`apax mon` refused); the checks were the language server, st_sim and the
Python tests, and every report said so.

**5.2 The language server and the static check are both needed.** AX
names are case-insensitive: a method's local `step_um` hides a member
`Step_um`, a parameter `gauge` collides with a method `Gauge`; three times in
2c.1b, caught only by the language server. `on` is a
reserved word in AX: st_sim ran the test, the language server refused it,
`apax verify`'s static check flags it - run `apax verify`, not only the
tests. Again in 2c.0: st_sim ran a test calling `ABS`, the language server
refused it (AX: `Abs` from `System.Math`, with its `USING`). The checks
treat the warnings that are bugs here as errors (review 29): a class copied
where a reference was meant (`Core.PartialAssignmentBetweenClasses`: an
in/out carrier stored in an interface would be a copy), a field hidden by a
parameter (`Core.DuplicateName`, `Check.HidesField`: `Speed_mps :=
speed_mps` assigns the field to itself).

**5.3 Shared working trees.** Another session edits the simulator: change
only what the task needs; do not regenerate a layout file (the builder
added default fields to every belt) when inserting two entries does; keep
generated diffs to what was meant.

**5.4 Windows.** A file can be locked for a moment (retry once); write edit
scripts to files rather than through shell heredocs (quoting and `\n`
mangle).

**5.5 Geometry at full precision.** Positions computed from exact anchors
(a merge point) at full precision; rounding to 6 decimals first left merge
points 1 um off and eyes ambiguous on a joint. The joint rule is explicit:
an eye exactly at a belt's end belongs to that belt.

## ST is case-insensitive: a local or parameter must not differ from a field only by case

`Fault` (field) and `fault` (a local in the method that sets it): the assignment went to the local, the field never changed, and the language server said nothing. A parameter `enabled` against a field `Enabled` was at least refused (`not a valid assignment target`). Name locals and parameters differently from every field of the class (`newFault`, `IsEnabled`); the session tests (`libs/axdev-fieldbus/test`) caught it.
