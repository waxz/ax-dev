# AX programming and design guide

How to design and write SIMATIC AX Structured Text in this workspace: the
architecture, the programming style (data and functions, essential
objects: section P), cyclic execution, state, errors, data, naming and
testing. These are modern software practices (SOLID, dependency
injection, test-first, explicit state machines, typed errors), adapted to
what a PLC and the AX language allow. Each rule has an ID, used by the code
evaluation ([code-evaluation.md](code-evaluation.md)) and by reviews.

The other guides:

| Guide | Covers |
|---|---|
| [st-coding-guide.md](st-coding-guide.md) | The ST language: syntax, literals, POUs |
| [ax-st-standard-library-best-practices.md](ax-st-standard-library-best-practices.md) | The Siemens libraries |
| [workspace.md](workspace.md) | How the libraries reach the apps |
| [development-workflow.md](development-workflow.md) | The checks |

Language facts here are from the AX ST reference (`st-docs`, installed with
`@ax/st-docs`).

**Levels:**
- **MUST:** a review blocks on it.
- **SHOULD:** deviate only with a reason, written in a comment.
- **MAY:** a good idea.

## Contents

- [A. Architecture](#a-architecture)
- [P. Programming style: data and functions](#p-programming-style-data-and-functions)
- [B. Classes and interfaces](#b-classes-and-interfaces)
- [C. Cyclic execution](#c-cyclic-execution)
- [D. State and behaviour](#d-state-and-behaviour)
- [E. Errors and diagnostics](#e-errors-and-diagnostics)
- [F. Data and memory](#f-data-and-memory)
- [G. Naming and documentation](#g-naming-and-documentation)
- [H. Testing](#h-testing)
- [I. Libraries](#i-libraries)
- [Checklist](#checklist)

---

## A. Architecture

**A1 (MUST) Layers, dependencies pointing down only.**

```
application   apps/*            CONFIGURATION, TASKs, PROGRAMs, the I/O image, plant wiring
domain        axdev-logistics   equipment modules, tracking, routing, alarms - no plant layout
services      axdev-communication, -sim-exchange, -database, -schedule, -profile
foundation    axdev-algorithm, axdev-math, axdev-types
```

A library never uses a library above it or an application. Cycles are
impossible to build anyway; layering also keeps each library testable on
its own.

**A2 (MUST) One library, one purpose, one namespace.** A library is
`AxDev.<Name>`, and its tests are `AxDev.<Name>.Tests`. If you can't say what
a library is for in one sentence, it is two libraries.

**A3 (MUST) No globals, I/O addresses or CONFIGURATION in libraries.**
`VAR_GLOBAL` / `VAR_EXTERNAL`, `%I` / `%Q` and `AT` belong to applications.
A library class that reads a global works only inside one CONFIGURATION and
can't be tested alone. Pass the value in instead (a parameter, `now_ns`,
`VAR_IN_OUT` for the I/O image).

```st
// no - a hidden dependency on one CONFIGURATION's global
METHOD PUBLIC Update
    VAR_EXTERNAL SystemClock_Instance2 : SystemClockV2; END_VAR
// yes - the caller passes what it knows
METHOD PUBLIC Update
    VAR_INPUT now_ns : LINT; END_VAR
```

**A4 (MUST) Hardware abstraction.** Equipment code reads and writes STRUCTs
(the I/O image) or interfaces, never addresses. Only the application maps
the image to PROFINET `%I`/`%Q`, or to the simulator's frames. That one
layer is the difference between the simulator, PLCSIM and the plant.

**A5 (SHOULD) Thin CONFIGURATION and PROGRAMs.**
- A **CONFIGURATION** declares the tasks, binds the programs, and holds the
  globals: the I/O image, and the program's top-level objects when they are
  to be monitored (below). Nothing else.
- A **PROGRAM** reads the clock and the inputs, calls the units and equipment,
  and writes the outputs.

Logic lives in classes, where it can be tested.

**Globals for monitoring (application only).** To give a monitor plain
names, an application may hold its program's top-level objects (the link,
the plant class, the tag image, a status) as `VAR_GLOBAL` in its
CONFIGURATION, and the PROGRAM reach them by `VAR_EXTERNAL`. `apax mon`
then watches `line.zone.Running` instead of `P1.line.zone.Running`. The
rules stay: one program writes them (A6), no class below the program reads
them (A3: the program passes them as parameters), and the monitor list is
checked against the program (`tests/plant-demo/monitor/plant_demo.mon`, see
[network-code-guide.md](network-code-guide.md) section 4).

**A6 (SHOULD) Single writer.** Every variable, queue and table is written by
one task only. Data crosses tasks through a queue (`RingBuffer` / a typed
vector) with one writer and one reader.

## P. Programming style: data and functions

The direction since design review 30 ([conveyor-network.md](design/conveyor-network.md),
section 15): a PLC program is a loop over data, and a PLC programmer knows
that shape (data blocks and user types, FCs). Plain data and functions
keep the concepts few and avoid the class traps of AX (a class is no
`VAR_INPUT`; an in/out class stored in an interface may be a copy; no
`REF_TO`). Section B applies to the classes this section still allows.

**P1 (MUST) State in plain data types, by name.** A thing's settings and
state are a `TYPE ... STRUCT`, kept apart in it; each piece of equipment is
a named variable of it, named as in the layout (`belt_2_a : Belt`),
monitored by name. Arrays only for anonymous, interchangeable slots (the
loads on a carrier, display slots), and for a group of equipment that one
policy runs over (a merge's feeders: review 34), its entries named by
constants; never as a lookup table of the plant (review 31).

**P2 (MUST) Logic in functions.** A `FUNCTION` takes its data as
parameters (`VAR_IN_OUT` for what it updates) and returns its result: no
hidden state, no globals inside. A pure calculation takes values only
(`TravelFromCounts`, `PathPoseAt`). A scan step is a loop calling one.

```st
BeltSense(belt := belt_2_a, now_ns := now);
GapPolicy(feeder := belt_2_a, receiverTravel_um := belt_2_b.Travel_um);
BeltAct(belt := belt_2_a, permit := run);
HandOver(fromBelt := track_belt_2_a, toBelt := track_belt_2_b);
```

**P3 (MUST) One identity: the name.** A carrier, an eye, a gate is its
variable's name, the layout's; nothing is reached by a number that the
order of calls implies (review 29). In a group's array (P1) an entry is
named by a constant the program gives (`merge_out_feeders[FEED_B]`). A load is its `Id`. The flow is written
out by name in the load tracker (`HandOver(fromBelt, toBelt)`), not held in a topology
object; a belt's control knows no flow and no geometry (review 32).

**P4 (SHOULD) A class only where it earns it.** Where it guards a protocol
or a rule the caller must not break (a station's request and response, the
slot exchange, a TCP link) or holds a resource. An interface only where
several implementations stand behind one call (`IDeviceLink`); B1 then
applies.

**P5 (SHOULD) Variants as data.** A kind of equipment is a configuration of
its data, not a type; behaviour that differs by kind is a `CASE` on the
kind, until a variant needs a state machine of its own (then P4).

**P6 (SHOULD) Who writes what.** Settings are written while configuring
(`Configure`, or a generated table); state only by the functions that own
it. ST cannot make a field read-only: the names (`Setting`, `State`) and
review keep this.

**P7 (MAY) Data from the layout.** What is data - a line's geometry, its
eyes, its links - may be generated from the layout; what is decision - the
routing policy - stays written by hand.

## B. Classes and interfaces

*For the classes section P allows (P4).*

**B1 (MUST) Program to an interface at every boundary that tests or other
implementations must replace.** Examples:
- a protocol (`IFrameCodec`);
- time (`IClock`);
- work (`IJob`);
- equipment (`IEquipment`).

The user holds the interface, and the concrete class is chosen once in
`Configure`: dependency injection, done by hand.

```st
METHOD PUBLIC Configure
    VAR_INPUT frameCodec : IFrameCodec; END_VAR
    codec := frameCodec;          // any codec: MagicFrameCodec, a test double, ...
END_METHOD
```

**B2 (SHOULD) Compose; inherit only mechanics.**
- Build behaviour from members (`ControlBox` has an `OnDelay` and a `Pwm`).
- Use `EXTENDS` for one level of shared mechanics, or for an `ABSTRACT` base
  implementing a template method. Where only an element type differs,
  generate the classes instead (the vectors and tables:
  `tools/generate_st_table.py`).
- Mark concrete classes nobody should extend `FINAL`.

**B3 (MUST) Explicit access, and encapsulated state.**
- **Write the access modifier on every `VAR` block and method.** The default
  is `PROTECTED` (st-docs, access modifiers), which surprises readers.
- **Fields are `PRIVATE`.** AX has no properties, so the convention is:
  - `VAR PUBLIC` fields are **outputs and diagnostics**, which callers read
    and never write;
  - settings go through `Configure(...)` or documented setter methods, or
    are public fields marked as settings in their comment.
- **Use `INTERNAL` for helpers that only the library's own namespace uses.**

**B4 (SHOULD) Single responsibility, small classes.** A class has one reason
to change, and is under about 300 lines with methods under about 60. A
"manager" that parses, decides, stores and reports is four classes.

**B5 (SHOULD) Small interfaces.** A few methods each (`IClock` has one). A
user should not depend on methods it doesn't call.

**B6 (MUST) Don't overload and override the same method name.**
- Overloading binds **statically** (by the declared type); overriding binds
  **dynamically** (by the actual instance), as st-docs warns in
  "Static vs dynamic binding".
- Mixing them on one name calls different code through a base reference and
  a subclass reference.

**B7 (SHOULD) No `REF_TO` in library APIs.**
- Pass arrays and STRUCTs as `VAR_IN_OUT` (by reference, checked by the
  compiler).
- Refer to stored records by `Handle` (index plus generation), and to
  behaviour by interface.
- A dangling reference stops a PLC; a stale handle is refused with a status.
- This also keeps the code runnable in `tools/st_sim.py`, which has no
  references.

**B8 (SHOULD) Methods do one thing.** Queries return a value and change
nothing; commands change state and return a `Status`. Avoid a "Get" with
side effects, and an "Update" that silently reconfigures.

## C. Cyclic execution

**C1 (MUST) Bounded work per scan.** Every method called each scan has a
documented worst case that a constant bounds (O(1), O(CAPACITY)).
- `WHILE` / `REPEAT` need a bound in the condition or a guard counter.
- No loop may wait for something to happen: waiting is a state that is
  checked again next scan.

**C2 (MUST) One clock read per scan, passed down.**
- A program reads `IClock.NowNs()` once at the top of its scan and passes
  `now_ns` (LINT, nanoseconds) to everything below.
- Libraries never read a clock (`GetOperatingTime`, a free-running counter)
  themselves.
- All timing in one scan then agrees, and tests set time exactly.

**C3 (SHOULD) Spread slow work over scans.** Reports, housekeeping and
bulk copies run as `IJob`s in a `JobScheduler` with a per-scan budget, or in
a state machine that does a slice per scan.

**C4 (MUST) IEC function blocks are called every scan.** A `TON` / `TOF` /
`TP`, and the OUC blocks (`Connect`, `TcpSend`, ...), only progress while
called. A timer called only in one branch doesn't run. This is the
`TcpClient` retry bug, fixed in 2026-11.
- Call them unconditionally, with the condition as their input.
- Or use the `now_ns`-based `AxDev.Schedule` timing blocks, which need no
  call every scan.

**C5 (MUST) Follow the execute / done / busy / error protocol.**
- Jobs start on a **rising edge** of `execute`.
- `done` / `error` last one call; `busy` is TRUE in between.
- Keep the request (data, length) unchanged while busy.
- Count each completion and failure.
- Document which outputs are pulses.

**C6 (SHOULD) Deterministic order.** Read inputs, compute, write outputs, in a
fixed order every scan. Don't let the order of a list decide which equipment
gets a shared resource; arbitrate explicitly (as `TcpClient` does between its
two send mailboxes).

**C7 (MUST) Time a plant event only while the plant moves.** A time-based
detection (a jam: an eye blocked too long; a move's timeout) counts only
while the plant is known to be moving: the zone permits it, the link is up,
and the peer's heartbeat moves (E6). Against a simulator the plant can stand
still (paused, stalled, slow) while the CPU's clock runs; a real drive can
too. Track positions from what the plant reports (drive speed, encoder),
never from a command integrated over the CPU's time.
(Lessons 1.1, 1.5.)

## D. State and behaviour

**D1 (SHOULD) Explicit state machines.** Behaviour with modes is a state
machine:
- a state **enumeration**;
- **one** `CASE` that handles each state;
- transitions in one place;
- time in state from `now_ns`;
- entry actions done once.

Equipment uses the PackML-like `AxDev.Types.EquipmentState`. No tangle of
BOOL flags whose combinations mean states.

```st
CASE _state OF
    EquipmentState#Starting:
        IF _since(now_ns) > START_TIME THEN THIS.Enter(EquipmentState#Running, now_ns); END_IF;
    EquipmentState#Running:
        ...
END_CASE;
```

**D2 (SHOULD) Separate commands from status.** Commands are inputs or method
calls (`Start()`, `speed := ...`), and status is outputs (`State`,
`Running`, counters). A device's command never doubles as its feedback.

**D3 (MUST) Configure once, run per scan.**
- `Configure(...)` / `Init()` sets a class up. The per-scan method (`Run`,
  `Update`) does nothing, and says so (a status, `IsConfigured`), until
  then.
- Configuration that may change at runtime is applied explicitly, not by
  calling `Configure` again and hoping.

**D4 (SHOULD) Safe defaults.** Everything starts stopped, off and empty.
Outputs fall to safe values on a fault, a lost link or a reset (e.g. belts
stop when the link is lost).

**D5 (SHOULD) Hold is not stop, and the operator sees which.**
- **Hold** - a waiting condition (a full sink, the plant not moving, a
  downstream not ready): the zone stays Running, nothing is commanded to
  move, nothing is timed, and it resumes by itself; the RUN lamp blinks.
- **Stop** - a fault, the E-stop, the safety circuit, a lost link: Running
  off, the RUN lamp off, and only a new START runs it again.

Every reason for each is a named status field the monitor shows
(`ChuteFull`, `PlantStalled`). (Lesson 1.3.)

## E. Errors and diagnostics

**E1 (MUST) Failures are visible.**
- An operation that can fail returns `AxDev.Types.Status` (or a status
  output), and counts the failure.
- Never silently clamp, truncate, overwrite or drop:
  - a full queue rejects and counts (`DroppedInserts`), rather than
    overwriting the oldest;
  - a stale handle returns `Status#Invalid`.

**E2 (SHOULD) Diagnostics for the monitor.** Public counters and last-values
answer the first questions of a commissioning engineer: done / error counts,
the last error status, high-water marks, overruns. Keep them readable by
`apax mon`.

**E3 (SHOULD) Alarms with code and text, defined centrally.**
- Raise them through `AxDev.Logistics.AlarmList`.
- Codes are constants in one place per application (a catalog class or
  named values), never literal numbers spread through the code.

**E4 (MUST) Check bounds and lengths.**
- Index with `LOWER_BOUND` / `UPPER_BOUND`.
- Check lengths and offsets before copying or deserializing, and check a
  received length field against the buffer before trusting it.
- An index outside an array may stop the PLC (st-docs, variable-length
  arrays).

**E5 (SHOULD) Validate configuration.** `Configure` rejects nonsense (a zero
period, a negative radius, a capacity overflow) with a status, rather than
dividing by zero later.

**E6 (MUST) A heartbeat both ways on a link that moves the plant.** Each
side sends a counter that moves every cycle and watches the other's. The
side receiving commands (drives, a simulator) puts them at rest when the
sender's counter stands still for its timeout; the controller holds (D5)
when the plant's stands still, and stops when frames stop arriving. "Frames
arrive" is not "the peer is alive". Test both directions, with the peer
really stopped. (Lesson 1.2.)

## F. Data and memory

**F1 (MUST) Fixed capacity, one constant.** Every container's size is a
`VAR CONSTANT PUBLIC CAPACITY` of its class, and all of its arrays derive
from it.
- AX does not allow a global constant to size an array in a class.
- Keyed tables are generated with `--capacity`
  (`tools/generate_st_table.py`).

**F2 (MUST) Typed literals and explicit conversions.**
- Write `UINT#5`, `LREAL#0.5`, `T#10MS`, `WORD#16#8000`.
- Use `TO_<TYPE>(...)` where types change. Never rely on implicit narrowing.
- Bit strings (`BYTE`/`WORD`/`DWORD`/`LWORD`) are for bits: no arithmetic on
  them (the compiler rejects it).

**F3 (SHOULD) Named values for codes, enumerations for internal states.**
- A value that crosses a boundary (a frame, an HMI, an alarm) is a type with
  named values and a base type (`Status : WORD (Ok := WORD#16#0000, ...)`),
  so its number is fixed.
- A state used only inside the program may be a plain enumeration.

**F4 (SHOULD) STRUCTs for data, classes for behaviour.** STRUCTs hold
messages, records and I/O images. Keep them flat enough for the generated
serializers, and never put behaviour in them.

**F5 (MUST) Generated code is generated.**
- Files marked `<auto-generated>` are rewritten by their generator, never
  edited.
- Each generator has `--check`, so CI and reviews can confirm a file is
  current.

**F6 (SHOULD) Units in the name.** Quantities carry their unit: `_m`, `_mps`,
`_ns`, `_deg`. Time is `LINT` nanoseconds (`now_ns`) or `LTIME`, never a
bare INT of "milliseconds, probably".

**F7 (MUST) One source for a size shared across systems.** A size another
system must match (a frame's payload, a buffer, a protocol constant) is
documented once with every place it lives, and a test reads each copy from
its source and fails when they disagree
([frame-size.md](frame-size.md), `tools/test_frame_limits.py`). A limit
copied by hand goes stale. (Lesson 2.1.)

## G. Naming and documentation

**G1 (SHOULD) Naming.**

| What | Style | Example |
|---|---|---|
| Namespaces, types, classes, interfaces, methods | PascalCase (interfaces start with `I`) | `AxDev.Logistics`, `ParcelTracker`, `IClock`, `PositionOf` |
| Public fields | PascalCase, unit suffix | `Speed_mps`, `DroppedInserts` |
| Private fields | `_camelCase` | `_lastCounts` |
| Parameters, locals | camelCase, unit suffix | `now_ns`, `beltTravel_m` |
| Constants | UPPER_CASE | `CAPACITY`, `HEADER_SIZE` |
| Files | snake_case of the main class | `parcel_tracker.st` |

**G2 (MUST) No names that differ only in case, and no field hiding.**
- AX names are case-insensitive, so `Period_ns` (field) and `period_ns`
  (parameter) are one name. A parameter then hides the field, and the field
  can't be assigned.
- `CAPACITY` (constant) and `Capacity()` (method) collide.
- Inside `AxDev.*`, a relative `Math.X` means `AxDev.Math.X`.
- Use `USING` and unqualified names, or full names.

**G3 (SHOULD) `///` documentation comments on the public API.**
- Every public type, class, method, field and parameter of a library gets a
  `///` comment: what it is, its units, and its cost when per-scan.
- AX Code shows them on hover, and the compiler bundles them into the
  package (st-docs, documentation comments).
- `//` comments are for implementation notes.

**G4 (SHOULD) One concept per file.** A file holds one main class (and its
small helpers), named after it.

**G5 (SHOULD) Every file has its own `USING`s,** and only the ones it uses.

## H. Testing

**H1 (MUST) Every public behaviour has a test.**
- AxUnit tests go in the library's `test/`, one `{TestFixture}` per class
  under test, in `AxDev.<Name>.Tests`.
- A test checks behaviour and edge cases (empty, full, wrap-around, stale,
  invalid), not just the happy path.

**H2 (MUST) Tests are independent and deterministic.**
- **Don't rely on a fixture's fields being fresh, or on them persisting.**
  Either give each test its own fields, or reset them in a `{TestSetup}`
  method (AxUnit runs it before each test).
- **Time** comes from `now_ns` / `ManualClock`, never from the real clock.
- **No test depends on the order tests run in.**

`tools/st_sim.py` creates a fresh fixture for every test, so it **does not
reveal** order dependence: check shared fields by reading the tests.

**H3 (SHOULD) Replace the PLC at the boundary.**
- Code that calls PLC-only blocks (OUC TCP, `GetOperatingTime`) does so
  behind an interface or in a thin adapter.
- Tests use a double, or `@ax/axunit-mocking`.
- AxUnit warns "needs to be mocked during testing" where this is missing.

**H4 (SHOULD) Tests run in Python too.** Keep library code within what
`tools/st_sim.py` runs (no `REF_TO`, no `PROPERTY`), so
`tools/st_sim_tests.py` gives feedback in seconds without a licence.
`apax test` is the final word.

**H5 (MUST) Check before handing over.** `tools/st_lsp.py check` while
writing, `apax verify` before handing over, then `apax build` / `apax test`
in the changed projects.

**H6 (SHOULD) Expect what the definition says.** Derive a test's expected
value from the documented definition (the design, the model's own
documentation: a sign convention, which zone triggers, what a mode does),
not from what seems natural; when a test misread it, fix the test. Drive a
test to the state it checks (wait for it), not to a time that happened to
work. (Lessons 4.2, 4.4.)

**H7 (MUST) Evidence before a conclusion.** A conclusion drawn from a run
(a recording, a log, a monitor) is checked against the data's own
completeness (no gaps in the samples, the counters agree) and a second
signal, and a failure called "not ours" is reproduced with the change
reverted. Report what actually ran. (Lessons 4.1, 4.3, 5.1.)

## I. Libraries

**I1 (MUST) A library is a product.**
- Semantic versioning: patch for fixes, minor for additions, major for
  breaking changes. Users' ranges (`^0.1.0`) follow the version.
- `files: [src, README.md]`.
- A README with purpose, API table, per-scan costs and an example.
- A CHANGELOG once it has users outside this workspace.

**I2 (MUST) Declare what you import.** Every namespace a file `USING`s comes
from a dependency in that project's `apax.yml`. Don't rely on a library
being installed because another one depends on it.

**I3 (SHOULD) Stable public surface.** Keep `PUBLIC` small. A name that is
public is an API; renaming it is a breaking change.

---

## Checklist

For a review, or before handing over a change:

- [ ] **A1 A2 A3:** in the right layer and namespace; no globals or addresses in a library
- [ ] **P1 P2 P3:** state in plain data, by name; logic in functions; no equipment by index
- [ ] **P4 P5:** a class only for a protocol, rule or resource; variants as data
- [ ] **B1 B3 B7:** for the classes P4 allows: interfaces at boundaries; explicit access; state private; no `REF_TO`
- [ ] **C1 C2 C4 C5:** bounded per scan; `now_ns` passed in; FBs called every scan; execute / done protocol
- [ ] **C7:** plant events timed only while the plant moves; tracking from the plant's own measure
- [ ] **D1 D3:** explicit states; configure once, then run
- [ ] **D5:** each waiting condition holds (RUN blinks), each fault or safety cause stops; both visible
- [ ] **E1 E4:** failures return a status and are counted; bounds checked
- [ ] **E6:** a heartbeat both ways on every link that moves the plant
- [ ] **F1 F2 F5:** `CAPACITY`; typed literals; generated files regenerated, not edited
- [ ] **F7:** a size shared with another system: one source, a consistency test
- [ ] **G2 G3:** no case-only name clashes; `///` on the public API
- [ ] **H1 H2:** tests for the behaviour, independent, time injected
- [ ] **H6 H7:** expected values from the definition; conclusions from complete data; "not ours" reproduced
- [ ] **H5:** `tools/st_lsp.py check` clean, `apax verify` green
