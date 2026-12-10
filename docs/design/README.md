# Module design documents

One design document per module of the workspace: what it is for, how it
is built, the contracts it keeps, and how it behaves when something goes
wrong. They complement:
- the READMEs (how to use a library);
- [ax-design-guide.md](../ax-design-guide.md) (the rules, A1..I3);
- [architecture-plan.md](../architecture-plan.md) (the overall plan);
- [code-evaluation.md](../code-evaluation.md) (the code measured against the
  rules).

| Module | Layer | Document |
|---|---|---|
| `axdev-types` | Foundation | [axdev-types.md](axdev-types.md) |
| `axdev-math` | Foundation | [axdev-math.md](axdev-math.md) |
| `axdev-algorithm` | Foundation | [axdev-algorithm.md](axdev-algorithm.md) |
| `axdev-schedule` | Services | [axdev-schedule.md](axdev-schedule.md) |
| `axdev-database` | Services | [axdev-database.md](axdev-database.md) |
| `axdev-profile` | Services | [axdev-profile.md](axdev-profile.md) |
| `axdev-tcp` | TCP, framing, metrics | [tcp-fieldbus-architecture.md](tcp-fieldbus-architecture.md) |
| `axdev-communication` | Communication | [axdev-communication.md](axdev-communication.md) |
| `axdev-sim-exchange` | Communication | [axdev-sim-exchange.md](axdev-sim-exchange.md) |
| TCP library + frame protocol + `axdev-fieldbus` (the three roles together, evaluation, roadmap) | Communication | [tcp-fieldbus-architecture.md](tcp-fieldbus-architecture.md) |
| `axdev-logistics` | Domain | [axdev-logistics.md](axdev-logistics.md) |
| `apps/warehouse-line` | Application | [warehouse-line.md](warehouse-line.md) |
| `tests/sim-exchange` | Integration test | [sim-exchange-test.md](sim-exchange-test.md) |
| `ConveyorLine`, `ScanMonitor` | Design report, reviewed: `ScanMonitor` kept, `ConveyorLine` to be redesigned | [review-conveyor-line-scan-monitor.md](review-conveyor-line-scan-monitor.md) |
| The plant as a network of carriers and stations (`ContinuousCarrier`, `IndexedCarrier`, `MeasureStation`, `JobStation`, `Decision`, `LoadManager`, `Network`, `Zone`) | Design, draft for review (8 review rounds) | [conveyor-network.md](conveyor-network.md) |

## Safety principles (every module)

**Where safety lives.**
- The safety functions belong to the safety circuits, not to this software:
  E-stop, guard doors, light curtains, safe torque off. They are an F-CPU
  program or safety relays, designed and validated to the applicable standard
  (e.g. ISO 13849 / IEC 62061).
- This software is **standard (non-safety) PLC code**. It only reads the
  safety circuits' status, and must never be the only thing between a person
  and a hazard.
- What this code does provide are **software interlocks and safe operating
  behaviour**: the machine stops on faults, doesn't restart unexpectedly,
  doesn't act on wrong or stale data, and reports what happened.

The rules below make that concrete. Each document says how its module keeps
them, where they apply.

| # | Principle | In practice |
|---|---|---|
| S1 | **Safe default state** | Everything starts stopped, off and empty. Outputs default to off or 0 speed. Before configuration, a module does nothing (D4) |
| S2 | **Stop wins** | A stop condition is a level, not an edge: while STOP, the E-stop status, a lost link or a fault is present, nothing starts. Stop has priority over start in every decision |
| S3 | **No unexpected restart** | After a stop, a fault or a lost link, motion needs a deliberate START (or a documented, explicit reset). Clearing a fault never starts anything by itself |
| S4 | **Fail safe on bad data** | Wrong sizes, lengths, layouts or settings are refused (with a `Status`) and counted, never used. Nothing is ever read or written outside an array (E1, E4, E5) |
| S5 | **No stale commands** | Data from an old connection, an old frame or an earlier configuration is never acted on: mailboxes cleared on link changes, inputs only after the peer is confirmed |
| S6 | **Bounded and deterministic** | Every per-scan call has a bounded, documented cost; one clock read per scan, passed down; no blocking (C1, C2) |
| S7 | **Visible** | Every refusal, fault and stop reason is counted or latched in public diagnostics: alarm code, fault code, counters (E2, E3) |
| S8 | **Tested where it matters** | Each safety-relevant behaviour (stop priority, refusal of bad input, no replay) has a test that fails if it breaks |

## The template

Each document has these sections:
1. **Purpose and scope**: what the module is for, and what it is not.
2. **Place in the system**: its layer, what it depends on, what uses it.
3. **Structure**: its classes, interfaces, functions and types, and the
   responsibility of each.
4. **Contracts**:
   - its interfaces and their promises;
   - units and time (`now_ns`);
   - capacities;
   - what callers must do (call order, once per scan).
5. **Behaviour**: per-scan behaviour, state machines, timing.
6. **Failure modes and safety**:
   - what can go wrong (bad input, bad settings, overflow, lost link, wrong
     data, time going backwards);
   - what the module does then;
   - the safe state;
   - the S-principles it keeps;
   - what it deliberately does *not* do.
7. **Configuration and limits**: settings, their valid ranges, and the
   `CAPACITY` constants.
8. **Verification**: the tests that cover it, and what isn't covered.
9. **Open issues**: known gaps (with the evaluation's item numbers).
