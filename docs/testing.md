# Testing the simulator exchange

How to test this project's link to the conveyor simulator: the TCP library, the
simulator's frame codec, the generated message types, the demo program and its
reports to the Foxglove bridge. Each test has an ID, steps, the expected result
and what it proves, so a run can be repeated and recorded (section 8).

The simulator side (its own unit tests and tools) is covered by
`docs/testing.md` in the simulator repository (`conveyor-flow-simulator/python_sim`).

## Contents

1. [What is under test](#1-what-is-under-test)
2. [Test levels](#2-test-levels)
3. [Setup](#3-setup)
4. [Level 0: offline checks, no PLC](#4-level-0-offline-checks-no-plc)
5. [Level 1: build and unit tests](#5-level-1-build-and-unit-tests)
6. [Level 2: on the PLC, with the simulator](#6-level-2-on-the-plc-with-the-simulator)
7. [Level 3: faults and recovery](#7-level-3-faults-and-recovery)
8. [Recording a test run](#8-recording-a-test-run)
9. [Troubleshooting](#9-troubleshooting)
10. [What is not covered](#10-what-is-not-covered)

---

## 1. What is under test

| Part | File | Namespace | Role |
|---|---|---|---|
| Generic TCP library | `libs/axdev-tcp/src/tcp_client_lib.st` (library `axdev-tcp`) | `AxDev.Communication` | `TcpClient` (one OUC connection, reconnect after a lost link), `IFrameCodec`, `TcpStreamParser` (`Append` + `NextFrame`, one frame per call), `TcpBlockMove` |
| Record writer | `libs/axdev-communication/src/record_writer.st` (library `axdev-communication`) | `AxDev.Communication` | `RecordWriter`: a record's field list once, its values every time |
| Simulator framing | `libs/axdev-sim-exchange/src/magic_frame_codec.st` (library `axdev-sim-exchange`) | `AxDev.SimExchange` | `MagicFrameCodec`: magic `12 34 56 78`, node id, frame type, LE length, payload, magic |
| Generated messages | `tests/sim-exchange/src/sim_io.st` | `AxDev.Tests.SimExchange.Io` | `Sim_Input` (18 bytes), `Sim_Output` (122 bytes), their serializers, `SimIoContract` (frame types, sizes, fingerprints). Generated from the simulator's `station_1.json` |
| Generator | `tools/generate_st_serde.py --sim-config` | | Writes `sim_io.st` from a layout, using the simulator's `st_export.py` |
| Demo program | `tests/sim-exchange/src/sim_exchange_demo.st` (own CONFIGURATION, `P2`) | `AxDev.Tests.SimExchange` | `SimExchangeDemo`: receive, layout check, three stations, send, report |
| Bridge reporter | `libs/axdev-sim-exchange/src/foxglove_reporter.st` (library `axdev-sim-exchange`) | `AxDev.SimExchange` | `FoxgloveReporter`: field list once per connection, then values, to `plc_foxglove_bridge.py` |

The exchange as the demo runs it:

```
 simulator (main.py)                     PLC: SimExchangeDemo (P2)                    bridge (plc_foxglove_bridge.py)
 TCP server, port 5001                                                                TCP server, port 5002
   input frame, type 1, 18 B  ──────►  TcpClient ► TcpStreamParser ► Sim_Input
   layout check reply, type 7 ──────►    (MagicFrameCodec finds the frames)
                                        stations: START / STOP / RESET, jam
   ◄────── output frame, type 1, 122 B  Sim_Output ► SerializeToBytes ► Pack
   ◄────── layout check, type 7         (once per connection)
                                        FoxgloveReporter + RecordWriter  ──────►  field list, type 10 (once per connection)
                                                                         ──────►  values, type 11 (every 100 ms)
                                                                                  ► JSON on Foxglove: /plc/json/stations
```

The demo's buttons and lamps follow `station_1.json`: per line `n` (1..3),
`button_1_n_1/2/3` are START / STOP / RESET, `led_1_n_1/2/3` are AUTO / MANUAL /
ERROR, and the line's belts are `belt_1_n_1..5`. Line 1's sensor is an IR sensor
(`sensor_1_1_1`, BOOL); lines 2 and 3 have laser banners (`sensor_1_2_1`,
`sensor_1_3_1`, `ARRAY[0..3] OF BYTE`: beam i = bit i MOD 8 of byte i DIV 8,
`AnyBeamBlocked` in the demo). Every button arrives as its final state
(TRUE while pressed): whether it is wired normally open or closed is set and
applied in the simulator, never in the PLC program.

## 2. Test levels

| Level | Needs | Proves | Does not prove |
|---|---|---|---|
| **0. Offline** (section 4) | The simulator repository and its Python environment. No PLC, no AX licence | The generator's output is current; the generated serializers produce exactly the simulator's bytes; the demo's logic and wire formats work against the real simulator and bridge | That the ST compiles, or how the PLC's OUC blocks behave |
| **1. Build and unit** (section 5) | Apax with a valid licence | The ST compiles; library logic matches known byte sequences (golden vectors) | Behaviour on a network |
| **2. PLC integration** (section 6) | PLCSIM Advanced or an S7-1500, the simulator, optionally the bridge and Foxglove | The whole loop on the target: connect, layout check, frames both ways, station logic, reporting | Behaviour under faults |
| **3. Faults** (section 7) | As level 2 | Reconnect after a lost link, wrong layout, bridge restarts, no peer | |

Run them in order. Each level assumes the one before passed.

## 3. Setup

### 3.1 Paths and Python

The offline tools import the simulator's modules, so they run with the
simulator's Python:

```powershell
$env:CONVEYOR_SIMULATOR = "C:\Users\axdev\dev\conveyor-flow-simulator\python_sim"
$simPy = "$env:CONVEYOR_SIMULATOR\.venv\Scripts\python.exe"
```

Every command in this document runs from the root of this AX project. Instead of
the environment variable, each tool also takes `--simulator <python_sim>`.

### 3.2 Network (levels 2 and 3)

| Item | Value | Where it is set |
|---|---|---|
| PLC address | `192.168.10.20` | `apax.yml`, `variables: IP_ADDRESS` |
| Simulator PC address | `192.168.10.11` | `sim_exchange_demo.st`, `simulatorIp` and `bridgeIp` |
| Simulator TCP port | `5001` | the layout's `mqttSettings.tcpPort`, or the simulator's `--exchange-config` |
| Bridge TCP port | `5002` | `plc_foxglove_bridge.py --listen`; the demo's `reporter.Configure(remotePort := ...)` |
| Foxglove WebSocket | `ws://127.0.0.1:8765` on the bridge PC | `plc_foxglove_bridge.py --foxglove` |
| OUC connection ids | `3` simulator, `4` bridge | the demo's `tcpClient.Configure` / `reporter.Configure` |
| Hardware id | `64` | both `Configure` calls (`hardwareID`) |

The simulator PC must accept inbound TCP on 5001 and 5002 (Windows firewall).
The simulator listens on all interfaces when its exchange settings say
`"tcpBindHost": "0.0.0.0"`, as `tcp_exchange_config.json` does.

Changing an IP address, the PLC password or certificate paths is a
hardware-affecting change: see `AGENTS.md`.

## 4. Level 0: offline checks, no PLC

`apax verify` runs the routine ones in one go: the dependency records, the
language server (OFF-04b), the static checks and the Python tests (OFF-05). It
needs neither a licence nor a PLC, takes about 20 s, and stops at the first
failure. The sections below are the individual checks, with their expected
results.

### OFF-01 Generated messages are up to date

Regenerate in memory and compare with the files in the project:

```powershell
python tools/generate_st_serde.py --sim-config "$env:CONVEYOR_SIMULATOR\station_1.json" --frames Sim_Input,Sim_Output --namespace AxDev.Tests.SimExchange.Io -o tests/sim-exchange/src/sim_io.st --check
python tools/generate_st_serde.py apps/warehouse-line/src/io/station_types.st --namespace AxDev.WarehouseLine.Io -o apps/warehouse-line/src/io/types-generated.st --check
```

**Expected:** each prints `... is up to date` and exits 0.
**If not:** the layout or the generator changed since the file was generated.
Run the same command without `--check` and review the diff.

### OFF-02 Generated serializers match the simulator, byte for byte

With `--struct-file apps/warehouse-line/src/io/station_types.st` it also checks the
hand-written STRUCTs (the generator's struct mode): every field's byte, bit
and size, and the total, against the simulator's frame for `station_1.json`
(`Station_1_Input` = `Sim_Input`, `Metric_Layout1` = `Metric_Layout_1`).

Also checks the generated PLC tags: every tag of the layout declared once in
`Sim_Tags` with its frame member's type and an ST name; `ReadTags` / `WriteTags`
copy exactly that tag's signal, every tag once; `ReadTags` executed on the
simulator's bytes gives each tag its signal's value. It prints the tag count per
frame (`13 ST members, 13 tags`; a 24-beam banner kept as an array is 24 members
but one tag).

```powershell
& $simPy tools/check_sim_serde.py station_1.json logistics_full.json logistics_demo.json machines_demo.json --struct-file apps/warehouse-line/src/io/station_types.st
```

For each layout it generates `Sim_Input` / `Sim_Output`, then runs the generated
`DeserializeFromBytes` / `SerializeToBytes` statement by statement against the
simulator's own packer (`ComponentMessage`), 5 random rounds each way:

- simulator → PLC: the simulator packs; the generated code reads every member;
  written again, it gives the same bytes;
- PLC → simulator: the generated code packs random values; the simulator reads
  them and gives the same bytes back (except the clock, which the simulator
  always takes from its own time).

**Expected** (about 10 s):

```
  station_1.json: Sim_Input 18 bytes, 13 ST members, 5 rounds each way
  station_1.json: Sim_Output 122 bytes, 39 ST members, 5 rounds each way
  logistics_full.json: Sim_Input 165 bytes, 131 ST members, 5 rounds each way
  logistics_full.json: Sim_Output 247 bytes, 86 ST members, 5 rounds each way
  ...
ALL OK
```

**A failure** names the frame and the byte offsets that differ, e.g.
`Sim_Input: re-serialized bytes differ at [2, 3, 4, 5]`. A wrong offset in the
generated code is caught this way (checked by corrupting one offset on purpose).

### OFF-03 The demo against the real simulator and bridge

```powershell
& $simPy tools/sim_demo_twin.py
```

Starts the simulator headless on free ports, an in-process bridge, and a Python
twin of `SimExchangeDemo` that follows the ST scan by scan (10 ms): the frame
parsing, the generated serializers from `sim_io.st` (executed), the layout
check, the station logic, `FoxgloveReporter` and `RecordWriter`. The twin
presses L1 START for its first 0.5 s (a headless simulator has no one to press
it), and drops and reopens the bridge connection halfway.

**Expected** (about 25 s; `--seconds` changes the run time):

```
[twin] results
  [ok] simulator: layout check answered, match - True
  [ok] PLC: input frames decoded by the generated ST, none of another size - 1198 frames, 0 wrong size, 0 other
  [ok] simulator: applies the output frames, none rejected - rx_frames 1103, rx_errors 0, rx_size_errors 0
  [ok] simulator: nothing moved before the PLC
  [ok] simulator: L1 started, its 5 belts run at 0.5 - belt_1_1_1 0.50, ...
  [ok] simulator: L2, L3 not started, their belts stopped
  [ok] bridge: field list once per connection (2), then values only - {'RECORD_SCHEMA': 2, 'RECORD_VALUES': 118}, malformed 0, values before a field list 0; field list 247 bytes, values 28 bytes
  [ok] bridge: /plc/json/stations shows L1 running, L2 / L3 stopped, no errors - {...}
  [ok] bridge: every values frame published, before and after the reconnect - 118 messages, 118 values frames
[twin] PASSED: 9 of 9 checks
```

Frame counts vary from run to run; the checks do not depend on them.

**What it does not cover:** the twin is a model of the ST, written alongside it.
It catches wrong wire formats and wrong logic, not an ST statement that behaves
differently on the PLC than the model assumes. Level 2 covers that.

### OFF-04 The simulator side

The simulator's own suites (frame format, bridge, records, layout contract) are
described in the simulator repository's `docs/testing.md`. Run at least:

```powershell
& $simPy -m unittest test_st_export test_plc_records test_foxglove_bridge test_tcp_framed_transport
```

from the simulator folder.

### OFF-04b The language server's diagnostics, without AX Code or a licence

`tools/st_lsp.py` runs the AX ST language server
(`.apax/packages/@ax/st-ls-win-x64/bin/st-ls.exe`, the analysis behind AX
Code's Problems view) as a command-line client. It gives the compiler front
end's own diagnostics in a few seconds, and needs no build licence:

```powershell
python tools/st_lsp.py check --errors
python tools/st_lsp.py check --draft libs/axdev-math/src/x.st=C:/tmp/x_draft.st
python tools/st_lsp.py hover tests/sim-exchange/src/sim_exchange_demo.st 198 29
python tools/st_lsp.py complete src/x.st 40 18 --draft C:/tmp/x_draft.st
python tools/st_lsp.py symbols TcpClient
python tools/test_st_lsp.py
```

**Expected:** `0 error(s)` (exit 0); for a draft, its errors at the editor's
line and column, with the file on disk unchanged; then the signature, the
members, the declaration; and `OK` (3 tests). Line and column are 1-based.
It is the analysis `apax build` starts with, not code generation: Level 1
stays the final word.

### OFF-05 ST logic in Python, without the AX toolchain

`tools/st_sim.py` interprets AX ST in Python, typed as on the PLC (a BYTE
stays 8 bits, REAL is 32-bit, IEC integer division, array bounds checked):
NAMESPACE, TYPE (STRUCT, enums, aliases), CLASS with EXTENDS / IMPLEMENTS /
SUPER, INTERFACE, FUNCTION (overloads), FUNCTION_BLOCK, PROGRAM, CASE,
STRING, TIME. `tools/st_sim_libs.py` provides the AX libraries the code
uses, written from the docs installed under `.apax/packages/@ax/*/docs`:
`IEC.TON/TOF/TP`, `System.Serialization`, `System.BitAccess`,
`System.Strings`, `System.Math`, `RuntimeMeasurement`, and the
`Siemens.Simatic.Communication.OUC` blocks (`Connect`, `TcpSend`,
`TcpReceive`, `Disconnect`) on real sockets. Anything else (REF_TO,
PROPERTY, CONFIGURATION, multi-dimensional arrays) is reported, never
skipped. It checks the logic, not that the code compiles: `apax build` and
`apax test` (Level 1) stay the final word. No licence, PLC or PLCSIM needed.
No open-source interpreter handles AX ST (NAMESPACE, CLASS, the Siemens
libraries). The AX compiler's own `llvm` target (`apax.yml` `targets`) is
the one that runs it unchanged.

Before anything runs, `tools/st_check.py` checks the code the way the AX
compiler does. These are the errors the editor's Problems view shows:
- **Names**, resolved through the enclosing namespaces and the file's
  USINGs. `ABS`, `MIN`, `LIMIT` and `TON` live in `IEC`, so use `USING IEC`
  or `System.Math.Abs`. Only `TO_*`, `SHL`/`SHR`/`ROL`/`ROR` and
  `LOWER_BOUND`/`UPPER_BOUND` are global.
- **Operators.** Bit strings have no `+ - * /`, and `AND`/`OR`/`XOR` take
  only BOOL or bit strings.
- **FOR.** The control variable must be a local integer, and the body must
  not assign it.
- **Calls and constants.** Named parameters must exist, and constants are
  not assigned.
- **PROGRAMs** that no CONFIGURATION runs (a warning).
- **Library files** that `.apax/dependencies.json` does not list. The AX
  tools then do not see them, and every name in them is unresolved.

A name from a library st_sim does not model (MQTT, OpenUser, FastMath) is a
warning, not an error. `--test` and `--run` check first and stop on errors;
`--no-check` overrides.

```powershell
python tools/st_sim.py --check libs apps tests
python tools/test_st_sim.py
python tools/st_sim_tests.py
```

**Expected:** `0 error(s)`, `OK` (22 tests; `MqttBrokerTest` is skipped without an MQTT broker on 127.0.0.1:1883), then `148 of 148 tests passed`
(every project's AxUnit tests: the libraries and the sim-exchange test). `test_st_sim.py` covers the language, the libraries
the checker (including no errors in this project), `TcpClient`
retrying a refused connection every `retryDelay`, and `MqttConnection`
against a real MQTT broker on 127.0.0.1:1883 (publish, receive through
`TopicFilterSink`, disconnect, reconnect; on st_sim's `MQTTClient` model). It also
runs the demo PROGRAM `AxDev.Tests.SimExchange.SimExchangeDemo` (TCP client, stream parser,
codec) cyclically over a real socket against a fake simulator: the layout
check, an input frame with START pressed, the output frame with AUTO and the
belt speed, then a dropped connection and the reconnect.

The demo PROGRAM against the real simulator (the simulator listening on
5001, e.g. `python main.py station_1.json --headless` in the simulator
folder):

```powershell
python tools/st_sim.py --run AxDev.Tests.SimExchange.SimExchangeDemo --cycle-ms 10 --seconds 20 --fast `
    --map 192.168.10.11=127.0.0.1 --set ReportToBridge=FALSE `
    --watch LinkOk,LayoutOk,InputFrameCount,OutputFrameCount `
    tests/sim-exchange/src libs/axdev-communication/src libs/axdev-sim-exchange/src libs/axdev-types/src
```

**Expected:** `LayoutOk=True LinkOk=True` within a second, and about 100
input frames a second with `InputSizeErrorCount=0`. `--map` redirects the
program's IP (or `ip:port`). `--fast` runs `TcpBlockMove` in Python; the
result is the same. A scan takes about 4 ms interpreted.

The equipment modules, routing and lines against the conveyor simulator's
own PLC program (part of `apax verify`):

```powershell
python tools/test_logistics_equipment.py
```

**Expected:** `OK` (7 tests, about 15 s). Each module and its model
(`tools/logistics_models.py`, the simulator's `plc_logic.py` device programs
in integer ns) get the same random feedback for 3000 scans of 10 ms, the line
starting and stopping at random; every output is compared every scan. Two
lines (a main line and a feeder) run through jams, drive faults and merge
holds the same way.

The plant topology (docs/design/conveyor-network-plan.md, step 1; part of
`apax verify`):

```powershell
python tools/test_plant_topology.py
```

**Expected:** `OK` (17 tests, a few seconds). `AxDev.Logistics.ConveyorPath`
and its Python port (`tools/plant_geometry.py`) build the same random path
(one line or one arc, both ways, helices; vertical lines, unequal radii and
second segments refused) and compute the same fields. The validator
(`tools/plant_topology.py`) finds no error in `tools/fixtures/topology_demo.st`,
and reports each fault put into a copy of it: an unlinked outlet, a gap and a
turn at a join, a gap at a side outlet, a refused segment, a carrier never
added, a side join wider than its carrier's edge allows (width / sin angle),
two side joins overlapping, a side port off the edge, a narrower next carrier;
a merge past a junction's decision point, an eye inside a side join, a
main carrier slower than its feeder, a source carrier with no induction eye; the sorting demo's topology is clean too. With
`CONVEYOR_SIMULATOR` set and uv installed, it also compares the fixture with
a layout drawn to match it, then with one belt moved (skipped otherwise).

The sorting demo (part of `apax verify`):

```powershell
python tools/test_sort_demo.py
python tools/sort_demo.py --html sort_demo.html     # the run, with its topology drawn
```

**Expected:** `OK` (2 tests, a few seconds). The demo is started from its
control panel, stopped after 12 s and started again at 15 s, with a load put
on the infeed every 1.4 m of travel; every load must arrive in the chute its
id asks for (even: chute 1, odd: chute 2), both in the plant model and in
the PLC's archive, with nothing moving while stopped and no decision left
unanswered. With STOP held, START is refused and nothing moves.

To draw a topology: `python tools/plant_topology.py --project <folder> --class
<Namespace.Class> --html topology.html` (add `--layout <layout.json>` under
`uv run --project <python_sim>` to compare with the simulator's belts).

The merge demo (`apax plant_demo`, not part of `verify`; plan step 2b): the
layout `merge_demo.json`, designed in the simulator's designer, and
`tests/plant-demo` programmed on it:

```powershell
$env:CONVEYOR_SIMULATOR = "<...>\conveyor-flow-simulator\python_sim"
apax plant_demo
```

**Expected:** `OK` (4 tests, about 40 s), then `25 carrier(s) compared with
their belts` and `0 error(s), 0 warning(s)`:
- **the exchange, one signal at a time** (`LoopCheckTest`): every input bit
  the simulator sets alone (each button, eye, flag and each of the 48 banner
  beams) reaches exactly its own tag through the generated serializers and
  `ReadTags`; every input value arrives whole; every output tag set alone
  (each belt's run bit and speed, `belt_2`'s frequency, the lamps, the
  diverter, the relay's reset) reaches only its own component;
- **the AX TCP client and frame parser over real sockets** (`TcpLinkTest`):
  `PlantDemoProgram` (`PlantLink`: `TcpClient`, `TcpStreamParser`,
  `MagicFrameCodec`, the layout check) in st_sim, whose Siemens TCP blocks
  use real sockets, against the simulator's TCP server
  (192.168.10.11:5001 mapped to this host): connected, the layout check
  matched on both sides, input frames parsed with no size error, output
  frames applied, START / STOP over the link run and stop every belt;
- **the panel runs every belt** (`PanelDemoTest`, in the simulator's
  physics): nothing before START; START runs all 25 belts (`belt_2`'s
  inverter at 40.8 Hz = 1.1547 m/s, 50 Hz being 1.414 m/s) and lights RUN; a
  full chute holds the line and it runs on once emptied; loads delivered (to chute 2:
  no routing yet); STOP stops them; a jam at `infeed_jam` faults the line
  (FAULT blinks, the buzzer sounds, RESET acknowledges and, once clear,
  resets; it never restarts); the E-stop trips the relay; a lost link stops
  the line;
- **`MergeLine` against the layout** (`plant_topology --layout`): every
  carrier's start and end against its belt's (cut belts by their edges,
  `ax_geometry.py`), every eye against the layout's sensor on that belt.

Over TCP: the simulator `python main.py merge_demo.json --exchange-config
tcp_exchange_config.json`, and `tests/plant-demo` (CONFIGURATION
`PlantDemoTest`) on PLCSIM Advanced or a PLC (section 6; its
`PlantLink.SimulatorIp` is the simulator's PC, 192.168.10.11 by default, as
`tests/sim-exchange`). Loading a PLC is a hardware step: confirm the target,
its address, certificate and credentials first.

The line application (`apax plant_sim`, not part of `verify`: it needs the
simulator, `CONVEYOR_SIMULATOR` set to its `python_sim` folder, and `uv`):

```powershell
$env:CONVEYOR_SIMULATOR = "<...>\conveyor-flow-simulator\python_sim"
uv run --project $env:CONVEYOR_SIMULATOR python tools/test_plant_app.py
```

**Expected:** `OK` (1 test, about 80 s). The simulator's own acceptance test
of `complete_plant.json` (its `test_complete_plant.py`) with our ST program
as the PLC: the simulator packs its input frame, `PlantFrames` deserializes
it with the generated serializers, scans `PlantControl` and serializes the
output frame, which the simulator applies; 120 s of plant time in 20 ms
scans. More than 30 parcels each to the chute of its destination (55 with
seed 7), only no-reads rejected, the elevator, tote line and robot
delivering, every transfer working. Over TCP against the running simulator:

```powershell
python main.py complete_plant.json --headless --exchange-config tcp_exchange_config.json   # in python_sim
python tools/st_sim.py --run AxDev.WarehouseLine.PlantLine --cycle-ms 10 --seconds 60 --fast `
    --map 192.168.10.11=127.0.0.1 --set Frames.Plant.AutoStart=TRUE `
    --watch LinkOk,LayoutOk,Frames.InputFrames,Frames.Plant.Line.Running,Frames.Plant.Divert1.Diverted `
    apps/warehouse-line/src libs/axdev-types/src libs/axdev-math/src libs/axdev-algorithm/src `
    libs/axdev-schedule/src libs/axdev-database/src libs/axdev-profile/src libs/axdev-communication/src `
    libs/axdev-sim-exchange/src libs/axdev-logistics/src
```

**Expected:** `LayoutOk=True LinkOk=True` at once, about 100 input frames a
second, `SizeErrors=0`, the line running and the diverters' counts rising.

The scanner (`apax scanner_model`, not part of `verify`):

```powershell
python tools/st_sim_tests.py libs/axdev-logistics libs/axdev-sim-exchange
python tools/test_laser_banner_scanner.py
```

**Expected:** both projects' tests pass, and `OK` (10 tests, about 3
minutes). `test_laser_banner_scanner.py` runs the scanner
class through `st_sim` three ways: every physical case of the Python model
`tools/laser_banner_scanner_sim.py` (axis-aligned and rotated parcels, speed
ramps, masks) against the simulated ground truth; side by side with the
model, scan for scan, on random beams, speeds and banner sizes (8..64
beams); and its rules (Set, Mask, the limits, the stuck-beam error, DWORD and
byte input).

## 5. Level 1: build and unit tests

### BLD-01 Build

The app uses the two libraries in `libs/` through `file:` dependencies in its
`apax.yml`, so install once after they are added or their `apax.yml` changes:

```powershell
apax install
apax build
```

**Expected:** no errors. Warnings that a hardware-backed call "needs to be mocked"
are normal (see `docs/ax-st-standard-library-best-practices.md`).

These constructs were checked against the AX reference
(`.apax/packages/@ax/st-docs`, `system-serde`, `system-strings`) or against code
this project has built before, but not yet by the compiler. If the build stops
on one, this is the fallback:

| Construct | Where | Basis | If the compiler rejects it |
|---|---|---|---|
| `VAR CONSTANT PUBLIC` read through an instance (`contract.FRAME_TYPE_IO_MAPPING`) | `sim_exchange_demo.st`, `foxglove_reporter.st` | the project's earlier `magic_frame_codec.st` did the same; the reference only says local constants are visible in their POU | copy the constants into the program's `VAR CONSTANT` |
| Qualified call `AxDev.Tests.SimExchange.Io.DeserializeFromBytes(...)` next to the global overloads for `Station_1_*` | `sim_exchange_demo.st` | `3_namespaces`, `06_overloading` | call it unqualified with `USING SimDemo.Io` |
| `Deserialize(UDINT#6, Buffer, declaredLength, Endianness#Little)` with a DINT and an explicit byte order | `magic_frame_codec.st` | `system-serde` deserialize | `DeserializeLittle(...)` |
| `Serialize(offset, aString, buffer)` to write length byte + characters | `record_writer.st` | `system-serde` "Serializing STRING" | none needed if it compiles; check BLD-03 |
| `AxDev.SimExchange` classes implementing `AxDev.Communication.IFrameCodec` through `USING` | `magic_frame_codec.st` | `3_namespaces` | qualify: `IMPLEMENTS AxDev.Communication.IFrameCodec` |
| Names are case-insensitive: a parameter must not share a member's name | all new classes | `st-docs` | rename the parameter |

### BLD-02 Every project's unit tests

In each project folder (`libs/axdev-*`, `tests/sim-exchange`):

```powershell
apax test
```

**Expected:** every test in the project's `test/` passes - the same tests
`python tools/st_sim_tests.py` runs in Python (73).

### BLD-03 Unit tests for the exchange

The cases below are AxUnit tests; run `apax install` and `apax test` in each
folder:

| Cases | Folder | File |
|---|---|---|
| U-REC-1..4, `TcpBlockMove` | `libs/axdev-communication` | `test/record_writer_test.st`, `test/tcp_block_move_test.st` |
| U-CODEC-1..12 | `libs/axdev-sim-exchange` | `test/magic_frame_codec_test.st` |
| U-PARSE-1..6 | `libs/axdev-sim-exchange` | `test/stream_parser_test.st` |
| U-IO-1..U-IO-4 | `tests/sim-exchange` | `test/sim_io_test.st` |
| U-BANNER-1..U-BANNER-2 | `libs/axdev-sim-exchange` | `test/laser_banner_test.st` |
| U-SCAN-1..U-SCAN-4 | `libs/axdev-logistics` | `test/laser_banner_scanner_test.st` |

Every expected byte sequence in those files (wire order) was checked against
the simulator: the frames equal its `TcpFrameCodec.pack`, the records its
`plc_records.py`, the `TryExtract` results a model of the ST, and the
`sim_io.st` bytes its `ComponentMessage`. Byte arrays are compared with
`FirstByteDifference`, which returns the index of the first wrong byte (or -1),
so a failure says where.

**`MagicFrameCodec.Pack`**

| Case | Input | Expected `PackedBuffer[0..PackedLength-1]` |
|---|---|---|
| U-CODEC-1 | payload `01 02 03`, length 3, `SendNodeId` 0, `SendFrameType` 1 | `12 34 56 78 00 01 03 00 00 00 01 02 03 12 34 56 78` (17) |
| U-CODEC-2 | empty payload, frame type 7 | `12 34 56 78 00 07 00 00 00 00 12 34 56 78` (14) |
| U-CODEC-3 | payload length 4097 (4097 + 14 > `MAX_PACKED_LENGTH` 4110) | `PackedLength` 0, `DroppedPackCount` + 1 |

**`MagicFrameCodec.TryExtract`** (the buffer starts with the bytes given)

| Case | Buffer | `BufferLength` | Expected |
|---|---|---|---|
| U-CODEC-4 | the 17 bytes of U-CODEC-1 | 17 | `Found` TRUE, `FrameSize` 17, `PayloadOffset` 10, `PayloadLength` 3, `ReceivedFrameType` 1 |
| U-CODEC-5 | the same | 16 | `Found` FALSE, `SkipCount` 0 (incomplete: wait) |
| U-CODEC-6 | the same | 9 | `Found` FALSE, `SkipCount` 0 (shorter than the header) |
| U-CODEC-7 | `AA BB` + the 17 bytes | 19 | `Found` FALSE, `SkipCount` 2 (garbage before the marker) |
| U-CODEC-8 | 12 bytes of `00` | 12 | `Found` FALSE, `SkipCount` 9 (keep the last 3: a split marker) |
| U-CODEC-9 | `12 34 56 78 00 01 FF FF FF FF` + 8 bytes | 18 | `Found` FALSE, `SkipCount` 1 (negative length) |
| U-CODEC-10 | header with length 4097 | 18 | `Found` FALSE, `SkipCount` 1 (longer than `MAX_PAYLOAD_LENGTH` 4096) |
| U-CODEC-11 | U-CODEC-1 with the last byte `00` | 17 | `Found` FALSE, `SkipCount` 1 (trailer mismatch) |
| U-CODEC-12 | header with length 2048, in an `ARRAY[0..99] OF BYTE` | 18 | `Found` FALSE, `SkipCount` 1 (cannot fit the array: no out-of-bounds read) |

**`TcpStreamParser`** (configured with a `MagicFrameCodec`)

| Case | Steps | Expected |
|---|---|---|
| U-PARSE-1 | `Append` the first 8 bytes of U-CODEC-1; `NextFrame()`; `Append` the other 9; `NextFrame()` | FALSE, then TRUE with `ExtractedLength` 3, `ExtractedPayload` `01 02 03` |
| U-PARSE-2 | `Append` U-CODEC-1 + U-CODEC-2 in one call; `NextFrame()` three times | TRUE (`ReceivedFrameType` 1, length 3), TRUE (type 7, length 0), FALSE |
| U-PARSE-3 | `Append` `AA BB CC` + U-CODEC-1; `NextFrame()` | TRUE, payload `01 02 03` |
| U-PARSE-4 | `Execute` with U-CODEC-1 + U-CODEC-2 | `PayloadReady` TRUE, `ExtractedLength` 0 (the last frame wins) |
| U-PARSE-5 | `Append` from an array declared `[5..21]` holding U-CODEC-1 | `NextFrame()` TRUE, payload `01 02 03` (lower bound other than 0) |
| U-PARSE-6 | `Append` 16000 bytes of garbage, then the first 300 bytes of a frame with a 1000-byte payload (384 bytes of room left behind the read position), then its rest | FALSE, FALSE (`RejectedFrameCount` 0: waits, not dropped), then TRUE with `ExtractedLength` 1000 |

**`RecordWriter`** (`Slot` 0 unless stated)

| Case | Calls | Expected |
|---|---|---|
| U-REC-1 | `Begin('t', TRUE)`, `AddBool('ok', TRUE)`, `AddReal('v', REAL#0.5)`, `Finish()` | TRUE; `Schema` = `00 02 00 01 74 01 02 6F 6B 05 01 76` (`SchemaLength` 12); `Values` = `00 02 00 05 00 01 00 00 00 3F` (`ValuesLength` 10) |
| U-REC-2 | the same with `Begin('t', FALSE)` | the same `Values`; `SchemaLength` 0 |
| U-REC-3 | `Slot` 1, `Begin('x', TRUE)`, `AddUdint('n', 258)`, `AddDint('d', -2)`, `AddText('s', 'ab')`, `Finish()` | `Schema` = `01 03 00 01 78 03 01 6E 02 01 64 07 01 73` (14); `Values` = `01 03 00 0B 00 02 01 00 00 FE FF FF FF 02 61 62` (16) |
| U-REC-4 | `Begin('t', FALSE)`, then `AddLreal` 125 times | the 125th does not fit (5 + 125 × 8 > 1000): `Overflow` TRUE, `Finish()` FALSE |

**Generated serializers** (`sim_io.st`)

| Case | Value | Expected |
|---|---|---|
| U-IO-1 | `Sim_Input`: `button_1_1_1` and `button_1_3_3` TRUE, `sensor_1_2_1[0]` `BYTE#16#03` (beams 0 and 1), `clock` `LINT#1000000`, the rest 0 | `SerializeToBytes` returns 18; bytes `01 02 03 00 00 00 00 00 00 00 40 42 0F 00 00 00 00 00`; `DeserializeFromBytes` of them gives the value back |
| U-IO-2 | `Sim_Output`: `led_1_1_1` TRUE, `belt_1_1_1.speed` `REAL#0.5`, the rest 0 | returns 122; bytes 0..11 `01 00 00 00 00 3F 00 00 00 00 00 00`, the rest `00` |
| U-IO-4 | a 10-byte buffer, and `startOffset` 110 in the 122-byte one | `DeserializeFromBytes` / `SerializeToBytes` return `startOffset`, read and write nothing |
| U-IO-3 | `ReadTags` from a `Sim_Input` (`button_1_2_1` TRUE, `sensor_1_3_1` beams 0 and 31: bytes `[0]` `16#01`, `[3]` `16#80`), `WriteTags` of `led_1_2_3` TRUE and `belt_1_3_2_speed` `REAL#0.75` | the tags hold the frame values; `Sim_Output` holds the tag values, everything else FALSE / 0 |

## 6. Level 2: on the PLC, with the simulator

### 6.1 Prepare

1. **Use the test app.** `tests/sim-exchange` is its own PLC program: its
   CONFIGURATION (`src/config.st`) runs `SimExchangeDemo` as `P2` every 10 ms,
   the name the monitor file below uses. Load it instead of
   `apps/warehouse-line` (both would command the simulator).
2. **Check the addresses** in section 3.2 against your network.
3. **Build and load** (hardware-affecting: confirm the target first, `AGENTS.md`):
   in `tests/sim-exchange`: `apax build`, then `apax sld load ...` with the target of
   `apps/warehouse-line/apax.yml` (its `load` script; or your usual load sequence).
4. **Start the simulator** on the simulator PC, with the TCP exchange:

   ```powershell
   cd $env:CONVEYOR_SIMULATOR
   .venv\Scripts\python.exe main.py station_1.json --exchange-config tcp_exchange_config.json
   ```

   Use the same layout `sim_io.st` was generated from (OFF-01). Nothing moves
   until the PLC commands it.
5. **Start the bridge** (for MON tests), same PC:

   ```powershell
   .venv\Scripts\python.exe plc_foxglove_bridge.py station_1.json --listen 0.0.0.0:5002
   ```

   and in Foxglove, Open connection → Foxglove WebSocket → `ws://localhost:8765`.
6. **Start the monitor** with the demo's variables:

   ```powershell
   apax mon --target 192.168.10.20 -i ./monitor/sim_exchange_demo.mon --continuous --certificate ./certificate/reference_x509.crt --username User1 --password <password>
   ```

   (`apax run monplc` uses `watchlist.mon` instead.)

### 6.2 Test cases

| ID | Steps | Expected | Watch |
|---|---|---|---|
| **PLC-01** Connect | PLC in RUN, simulator running | within a few seconds `P2.tcpClient.IsConnected` TRUE; the simulator log shows a client connected; `ConnectErrorCount` stops rising | `P2.tcpClient.*` |
| **PLC-02** Layout check | after PLC-01 | `P2.LayoutChecked` TRUE, `P2.LayoutOk` TRUE; simulator log: `I/O layout check with node 0: OK (input 18 bytes 113B7613, output 122 bytes 586AFCAF)` | `P2.LayoutOk` |
| **PLC-03** Input frames | wait 10 s | `P2.InputFrameCount` rises (the simulator sends about every 10 ms); `P2.InputSizeErrorCount` 0; `P2.LinkOk` TRUE | counters |
| **PLC-04** Output frames | wait 10 s | `P2.OutputFrameCount` and `P2.tcpClient.SendDoneCount` rise; `SendErrorCount` 0; the simulator's exchange statistics show `rx_errors 0`, `rx_size_errors 0` | counters, simulator log |
| **PLC-05** Start a line | in the simulator, press **L1 START** | L1 AUTO lamp on, MANUAL off; belts `belt_1_1_1..5` run at 0.5 m/s; `P2.station1.Running` TRUE; lines 2 and 3 unchanged | `P2.station1`, simulator window |
| **PLC-06** Stop a line | press **L1 STOP** | L1 belts stop, MANUAL lamp on, AUTO off; `P2.station1.Running` FALSE | |
| **PLC-07** Lines are independent | start L2, then L3; stop L2 | only the belts of the started lines run; stopping L2 leaves L3 running | `P2.station2`, `P2.station3` |
| **PLC-08** Inputs reach the PLC | block L2's laser banner (a parcel in it, or the sensor set to manual in the simulator's inspector) | `P2.simIn.sensor_1_2_1` non-zero, one bit per blocked beam; released: 0 | `P2.simIn` |
| **PLC-09** Jam stops a line | L1 running; keep `sensor_1_1_1` blocked (inspector: manual, blocked) for more than 10 s | after 10 s: `P2.station1.Error` TRUE, L1 ERROR lamp on, belts stop; START does nothing | `P2.station1.Error` |
| **PLC-10** Reset after a jam | unblock the sensor, press **L1 RESET**, then **L1 START** | after RESET: ERROR lamp off, `Error` FALSE; after START: the line runs again | |
| **PLC-11** Jam timer resets | L1 running; block the sensor for 8 s, clear it, block it again for 8 s | no error: the 10 s count restarts when the sensor clears | |

### 6.3 Monitoring through the bridge

| ID | Steps | Expected | Watch |
|---|---|---|---|
| **MON-01** Reporter connects | bridge running | `P2.reporter.IsConnected` TRUE; bridge log: `PLC node 0 is sending`, then `Record 'stations' from PLC node 0: 14 fields` once | bridge log |
| **MON-02** Field list once | wait 30 s | the `Record 'stations'` line appears once, not again; `P2.reporter.FieldListDue` FALSE | |
| **MON-03** Values in Foxglove | open the topic `/plc/json/stations` | about 10 messages a second; `link_ok` and `layout_ok` true; `input_frames` / `output_frames` rising; `stations[0..2]` follow the lines' `running` / `error` / `blocked` as PLC-05..PLC-10 change them | Foxglove |
| **MON-04** Nothing malformed | topic `/bridge/stats` | `malformed` 0; `values_without_schema` 0, or 1 after a reconnect (section 7, FLT-04) | Foxglove |
| **MON-05** Sizes | `P2.rec` | `P2.rec.FieldCount` 14, `P2.rec.ValuesLength` 28, `P2.rec.Overflow` FALSE, `P2.reporter.DroppedCount` 0 | monitor |
| **MON-06** Reporting off | set `P2.ReportToBridge` FALSE (monitor or code) | the bridge stops receiving (after 3 s its log says `PLC node 0 quiet`); the stations work as before | |

## 7. Level 3: faults and recovery

| ID | Steps | Expected |
|---|---|---|
| **FLT-01** Simulator restarts | L1 running; close the simulator; wait 5 s; start it again | on close: `P2.tcpClient.LinkLostCount` + 1, `IsConnected` FALSE; within 1 s `P2.LinkOk` FALSE and every line stops (`INPUT_TIMEOUT`). After the restart: connected again, `LayoutOk` TRUE again (a new layout check per connection), lines stay stopped until START |
| **FLT-02** No simulator at start | stop the simulator, then restart the PLC (STOP → RUN) | `ConnectErrorCount` rises about every 2 s (`retryDelay`); no PLC error; when the simulator starts, PLC-01..PLC-04 pass without touching the PLC |
| **FLT-03** Wrong layout | start the simulator with another layout, e.g. `machines_demo.json` | simulator log: `I/O layout MISMATCH`; `P2.LayoutChecked` TRUE, `P2.LayoutOk` FALSE; `P2.InputSizeErrorCount` rises and `InputFrameCount` does not (106-byte frames are not the 18-byte `Sim_Input`); `LinkOk` FALSE; nothing in the simulator moves |
| **FLT-04** Bridge restarts | close the bridge, wait 5 s, start it again | the reporter reconnects; the bridge logs `Record 'stations' ... 14 fields` again (the field list is sent once per connection); `/plc/json/stations` resumes. `values_without_schema` may count 1: `TcpClient` can send the last values queued before the drop once before the field list; the bridge drops that frame |
| **FLT-05** No bridge | stop the bridge for good | the stations work as before; `P2.reporter.IsConnected` FALSE; the reporter keeps retrying; no other counter changes |
| **FLT-06** Cable pulled | pull the PLC's network cable for 10 s, then plug it back | as FLT-01; depending on the OUC timeout the link may only be seen as lost when the cable is back. Record `LastReceiveStatus` / `LastSendStatus` |
| **FLT-07** Field count changes while running | temporarily add `IF station1.Running THEN rec.AddBool('extra', TRUE); END_IF;` before `rec.Finish()`, load, bridge running; start L1, then stop it | on START the record has 15 fields, not the 14 listed: the reporter sends the field list again and the bridge logs `Record 'stations' ... 15 fields`; on STOP the same with 14. `malformed` stays 0. Remove the line afterwards |
| **FLT-08** Load while running | load a changed program while the simulator runs (`apax run dlplc`) | after the restart the PLC connects again (PLC-01, PLC-02) without restarting the simulator |

For FLT-01 and FLT-06, the status words tell why a link dropped: `16#80A1`
(connection broken), `16#80C5` (closed by the partner), `16#80A3` (not
connected). `TcpClient` treats `16#80A1` and `16#80C5` on send or receive as a
lost link.

## 8. Recording a test run

Copy this table for each run.

| Field | Value |
|---|---|
| Date | |
| Tester | |
| AX project commit / working tree | `git rev-parse --short HEAD`, plus "modified" if any |
| Simulator commit | |
| Layout | `station_1.json`, fingerprints `113B7613` / `586AFCAF` |
| Target | PLCSIM Advanced / S7-1500 (type, firmware) |
| Apax / SDK versions | `apax --version`, `apax.yml` catalog |

| ID | Result (pass / fail / skipped) | Notes (counter values, log lines, screenshots) |
|---|---|---|
| OFF-01 | | |
| OFF-02 | | |
| OFF-03 | | |
| OFF-04 | | |
| BLD-01 | | |
| BLD-02 | | |
| PLC-01 … PLC-11 | | |
| MON-01 … MON-06 | | |
| FLT-01 … FLT-08 | | |

## 9. Troubleshooting

| Symptom | Likely cause | Check / fix |
|---|---|---|
| `ConnectErrorCount` rises, never connects | simulator not running, wrong IP or port, firewall | ping the simulator PC from the PLC network; `simulatorIp`, port 5001; Windows firewall inbound rule |
| Connects, `LayoutOk` FALSE | the simulator runs another layout than `sim_io.st` was generated from | OFF-01; start the simulator with the same layout file |
| `InputSizeErrorCount` rises | as above: frames of another size | as above |
| `LayoutChecked` stays FALSE | the check was not answered: an older simulator, or the frame was lost | simulator log for `layout check`; restart the connection |
| `InputFrameCount` rises, belts do not move | lines not started, or `LinkOk` FALSE, or a jam (`Error`) | `P2.station1`; press START; RESET after a jam |
| Belts move the wrong way | `directionAngle` is 0 (along the belt) in the demo | set `belt.directionAngle` in `SetBelt` |
| `LinkLostCount` rises repeatedly | the peer closes the link: two PLC programs connected at once, or the simulator restarts | make sure only `P2` talks to the simulator (6.1, step 1) |
| Bridge: `values_without_schema` keeps rising | values arrive but no field list: the reporter's field list was lost | restart the bridge or the PLC connection; check `P2.reporter.FieldListDue` |
| Bridge: `malformed` rises | a record with another field count or size than its list, or a damaged frame | FLT-07; `P2.rec.Overflow` |
| `P2.rec.Overflow` TRUE | the record exceeds 1000 bytes | fewer or shorter fields; `MAX_LENGTH` |
| `P2.codec.DroppedPackCount` rises | a frame longer than `MAX_PACKED_LENGTH` (4110) | a larger layout: raise every frame size together ([frame-size.md](frame-size.md)) |
| `apax mon` cannot find `P2.*` | another program is loaded, not `tests/sim-exchange` | 6.1, step 1 |

## 10. What is not covered

- **The ST compiler and the PLC runtime** are only exercised by levels 1 to 3;
  levels 0 and the simulator's tests check models of the ST.
- **Scan-time cost** of the exchange and the reporting is not measured. To
  measure it, wrap the code with `AxDev.Profile.SectionProfiler` (`Begin` /
  `End` with `HighResClock.NowNs()`), and watch its `Stats` and `Histogram`.
- **Layouts other than `station_1.json`** for the demo: the generated
  serializers are checked for four layouts (OFF-02), but the demo's logic is
  written for this layout's buttons, lamps and belts.
- **Big-endian layouts**: none of the layouts used here is big-endian.
