# Development workflow

How ST code is written, checked, built and run in this workspace, and how its
Apax dependencies are kept in order. [AGENTS.md](../AGENTS.md) has the generic
rules; this file has this workspace's commands. [testing.md](testing.md) has
the test plan with expected results; [project-notes.md](project-notes.md) has
the layout; [architecture-plan.md](architecture-plan.md) the design.

## Contents

1. [The workspace](#1-the-workspace)
2. [The loop](#2-the-loop)
3. [Tools and scripts](#3-tools-and-scripts)
4. [Setting up](#4-setting-up)
5. [Writing ST with the language server](#5-writing-st-with-the-language-server)
6. [Checking a change](#6-checking-a-change)
7. [Dependency management](#7-dependency-management)
8. [AX Code](#8-ax-code)
9. [Generated code](#9-generated-code)
10. [Troubleshooting](#10-troubleshooting)

## 1. The workspace

How the workspace works - declaring, installing and importing libraries - is
explained in [workspace.md](workspace.md). In short: an Apax workspace
(`apax.yml` at the root: `type: workspace`) of separate
projects, each with its own `apax.yml`, `.apax/` and `apax-lock.json`:

```
libs/axdev-*        reusable source libraries   AxDev.Types, .Math, .Algorithm, .Schedule,
                                                 .Database, .Profile, .Communication,
                                                 .SimExchange, .Logistics
apps/warehouse-line the control application     AxDev.WarehouseLine
tests/sim-exchange  integration test (an app)   AxDev.Tests.SimExchange
tests/plant-demo    the merge demo (an app)     AxDev.Tests.PlantDemo
tools/, docs/       Python tools, documentation
```

**Projects reference the workspace's libraries by version** (`axdev-types:
^0.1.0`), and Apax resolves them to `libs/`. A library's `apax.yml` lists
`files: [src, README.md]`, so its `test/` is compiled and run only in its
own project (`apax test` there), never in a project that uses it.

**`apax install` / `build` / `test` run in a project folder.** The workspace's
scripts (`apax verify`, ...) run from anywhere in it.

**One namespace tree, `AxDev`:**
- the libraries are `AxDev.<Library>`;
- the application is `AxDev.WarehouseLine`;
- integration tests are `AxDev.Tests.<Name>`;
- unit tests are `<namespace>.Tests`.

**Every container size is a `CAPACITY` constant of its class** (in AX, a
global constant can't size an array in a class). Generated tables carry
their own, so extending one means changing one number, or regenerating with
`--capacity`.

## 2. The loop

```
 write ST ──► check the draft ──► save ──► apax verify ──► apax build / apax test ──► PLCSIM / PLC
   ▲  (st_lsp complete / hover)     (st_lsp check --draft)   (no licence, no PLC)     (licence, per project)   (apax dlplc)
   └──────────────── fix what any step reports ◄────────────────────────────────────────────┘
```

1. **Write** with the language server answering questions: the members of a
   class, and what a library function is called and where it lives (section 5).
2. **Check the draft** before saving: `tools/st_lsp.py check --draft`. It gives
   the same diagnostics as AX Code's Problems view.
3. **`apax verify`:**
   - the install records;
   - every project through the language server;
   - the ST rules st_sim checks;
   - every project's AxUnit tests in Python.

   It takes about a minute and needs neither a licence nor a PLC.
4. **`apax build` / `apax test`**, in each changed project and its users: the
   real compiler and AxUnit. They need a valid AX licence and remain the final
   word.
5. **On the PLC:** `apax dlplc` and `apax monplc` in `apps/warehouse-line`, and
   the Level 2/3 tests in [testing.md](testing.md). Loading changes a PLC;
   confirm the target first (see [AGENTS.md](../AGENTS.md)).

## 3. Tools and scripts

| Tool | What it is for |
|---|---|
| AX Code + its ST extension | Editing, the Problems view, debugging; open **one project folder** (section 8) |
| `tools/st_lsp.py` | The same ST language server from the command line: `check` (`--workspace`, `--draft`), `hover`, `complete`, `definition`, `symbols`, `tests`; `--project DIR` picks the project |
| `tools/st_ls_router.py` | One ST language server for the workspace, for an editor or agent that runs one per language: a warm `st-ls.exe` per project, each file routed to its project's; the Claude Code plugin in `.claude/skills/st-lsp/` runs it (`tools/test_st_ls_router.py`) |
| `tools/ls_remote.py` | The workspace on a Linux host over SSH for the language server, without apax or a registry: `push <host>` copies the files, the packages it reads (libraries in full, tools as stubs) and each project's `.apax` links; the server runs there with `dotnet --roll-forward Major` ([st-language-server-linux.md](st-language-server-linux.md)) |
| `tools/st_mcp.py` | The language server as MCP tools for agents: check a draft, hover, complete, signature, definition, references, rename preview, outline, symbols (`tools/test_st_mcp.py`) |
| `tools/st_audit.py` | An audit through the language server (warm, via the router): every diagnostic of every project (errors to hints), then every type, class, function, program and method asked for its references - the ones nothing uses sorted into unreferenced, used only by tests, by another project (name search), interface / override, test code, configuration; `--project`, `--no-references`, `--json`, `--markdown`; exit 1 on errors (`--strict`: warnings and unreferenced code too); API kept on purpose in `tools/st_audit.ignore`; ~35 s for the workspace (`tools/test_st_audit.py`) |
| `tools/st_sim.py --check` (`st_check.py`) | AX rules checked statically: names and namespaces, operator types, FOR variables, reserved words used as names, a variable named like a field or method of its class (names are case-insensitive), overloaded and duplicate tests |
| `tools/st_sim_tests.py` | Every project's AxUnit tests, run in Python by st_sim (`st_sim_libs.py` models the Siemens libraries) |
| `tools/test_logistics_equipment.py` | The logistics equipment modules in lockstep with the conveyor simulator's PLC program (`tools/logistics_models.py`) |
| `tools/plant_topology.py` | Runs an application's `Configure` in st_sim, then draws (HTML / SVG: top view with start / end coordinates and the pointer's position, side view, a carrier table, and a tree viewer of the network in flow order and of the application's equipment; clicking a carrier highlights it in both) and checks the plant topology it programmed: `Network.Check`, refused calls, path joins at links, capacities, and with `--layout` the carriers against the simulator's belts (`--map field=belt[+belt]`); exit code 1 on an error (design: conveyor-network.md, plan step 1) |
| `tools/plant_geometry.py` | `AxDev.Logistics.ConveyorPath` in Python (the same formulas and rounding): drawing, and the lockstep check |
| `tools/sort_demo.py` | The sorting demo (`AxDev.Logistics.Demo.SortDemo`) in st_sim against a plant model: panel start / stop, even load ids to chute 1, odd to chute 2; checks every load physically and in the PLC's archive (`--html` for a report with the topology) |
| `tools/test_sort_demo.py` | The demo end to end, and STOP held refusing START |
| `tools/test_plant_topology.py` | `ConveyorPath` in lockstep with `plant_geometry.py`; the validator on `tools/fixtures/topology_demo.st` and broken copies; the layout comparison (with `CONVEYOR_SIMULATOR` and uv) |
| `tools/line_topology.py` | The validator of a line on the data-and-functions library (`src/line`, design 15): runs `Configure` in st_sim and reads every named `TrackedBelt` and `Eye`; reads the application's `HandOver` and `EyeUpdate` calls from its source (the flow and the eyes' belts); checks the paths, every non-sink belt handing on, end-to-end joins (gap, turn), side joins on the next belt's surface, each eye on one belt; with `--layout` (`--prefix track_`) the belts' ends and eyes against the layout, saying how many it compared; `--html out.html` draws the line (tree, top view, report) with `plant_topology.py`'s page; exit code 1 on an error. `plant_topology.py` stays for the first generation (`src/network`) |
| `tools/test_line_topology.py` | It on `tools/fixtures/line_demo/` (5 belts, 4 hand-overs, 2 eyes read) and broken copies: a belt handing nothing on, a gap at a join, a side join written end to end, a side join off the surface, an eye with no belt, an unknown name, an eye off its belt; a layout comparison of nothing an error; the drawing (every belt, link and side inlet) |
| `tools/test_plant_demo.py` | The merge demo (`tests/plant-demo`) on `merge_demo.json`, with the simulator's frames: the loop check (every input bit / value alone reaches its own tag, every output tag alone its own component) and the panel demo in the simulator's physics (`apax plant_demo`) |
| `tools/travel_measures.py` | Plan step 2c.0: the measures of a belt's travel (command or drive speed over the CPU's or the simulator's time, the encoder) against the simulated belt's real travel, at real time, start-stop, half speed and with stalls; prints the table |
| `tools/test_drive_feedback.py` | `AxDev.Math`'s drive feedback conversions (st_sim) against the simulator's drive model: rpm, Hz, a motor encoder and a measuring wheel (across the counter's wrap), the rotary and per-Hz scales against `drivetrain.Train` (`apax plant_demo`) |
| `tools/gate_check.py` | The merge demo's sensor gates against the simulator's truth, each induction alone: every eye and banner where the PLC has it against the layout's sensor; the shape each gate measures (`--size L,W`: every parcel one known size); the position error before and after each gate's correction |
| `tools/tracking_error_sources.py` | Where the merge demo's tracking error comes from, per induction alone and per PLC scan time: each load's placement error, then per carrier its drift, the parcel's slip against the belt (the simulator's truth) and the rest (geometry) |
| `tools/test_travel_measures.py` | Keeps 2c.0's decision: the carrier's travel from the position feedback (the program's `TravelFromCounts`) within 1 mm at any simulation speed, the CPU-clock measures drifting, `LinearScalePerCount_um` on a motor encoder behind a gearbox (`apax plant_demo`) |
| `tools/test_plant_app.py` | The line application (`PlantFrames` / `PlantControl`) on `complete_plant.json` in the simulator's physics, with its real frames: the simulator's own acceptance test of the plant (`apax plant_sim`) |
| `tools/st_sim.py --run` | A PROGRAM run cyclically in Python, against the simulator over real TCP |
| `tools/apax_deps.py` | `status`: check every project's install records; `offline`: install projects without the registry; `records`: rebuild a project's `.apax` from its lock |
| `tools/generate_st_table.py` | A typed keyed table class (AxDev.Database) for a STRUCT, or with `--kind vector` a FIFO vector of any type, with its `CAPACITY` |
| `tools/generate_st_serde.py` | Message STRUCTs and serializers (from ST STRUCTs, or the simulator's layout) |

The workspace's scripts (`apax.yml` at the root):

| Script | Runs |
|---|---|
| `apax verify` | `deps_status`, `st_check`, `st_sim_check`, `st_sim_test`, in that order; stops at the first failure |
| `apax deps_status` | `tools/apax_deps.py status`: every project's records agree with its apax.yml and the libraries' files |
| `apax deps_offline` | `tools/apax_deps.py offline`: install every project from the package cache |
| `apax st_check` | `tools/st_lsp.py check --workspace`: every project through the language server; the warnings that are bugs here count as errors (`st_lsp.STRICT`: a class copied where a reference was meant, a field hidden by a parameter) |
| `apax st_sim_check` | `tools/st_sim.py --check libs apps tests` |
| `apax st_sim_test` | `tools/test_st_sim.py` (the interpreter), then `tools/st_sim_tests.py` (every project's tests), `tools/test_logistics_equipment.py`, `tools/test_plant_topology.py`, `tools/test_line_topology.py`, `tools/test_sort_demo.py`, `tools/test_frame_limits.py` (every frame size agrees: [frame-size.md](frame-size.md)) |
| `apax plant_topology` | `tools/plant_topology.py` on the sorting demo and on the fixture topology (`tools/fixtures/topology_demo.st`) |
| `apax sort_demo` | `tools/sort_demo.py`: the sorting demo against its plant model |

The hardware scripts (`dlplc`, `monplc`, `build_hwcn`, ...) are in
`apps/warehouse-line/apax.yml`: see
[project-notes.md](project-notes.md#this-projects-apax-scripts).

## 4. Setting up

With registry access (`apax login`) and a licence, the normal way, in each
project:

```powershell
cd apps\warehouse-line; apax install; cd ..\..
cd libs\axdev-logistics; apax install; cd ..\..     # ... every project you work on
apax verify
```

Without registry access (an expired token: "Login to AX registry failed"),
the workspace can be installed from what is already on the machine:

```powershell
apax deps_offline     # every project: .apax links, records, launchers, lock - from the package cache
apax deps_status      # expected: "11 project(s): consistent"
```

`deps_offline` takes each Siemens package from the reference project
`apps/warehouse-line`, which must have been installed once with
`apax install`, and links the workspace's libraries from `libs/`. Run
`apax install` in each project once the registry is reachable again; it
replaces all of it.

**Licence:**
- `apax build` and `apax test` need a valid AX licence (`~/.apax/ax.lic`;
  a local licence lasts 30 days). Renew it with
  `apax update-license --detailed-info`.
- Every step of `apax verify` works without one, because the language
  server and st_sim need no licence.

## 5. Writing ST with the language server

The ST language server is the one AX Code runs: `st-ls.exe` from the
project's `.apax/packages/@ax/st-ls-win-x64` (AX Code's ST extension starts
it as `apax st-ls`; the tools here start the `.exe` directly, because apax's
signature notices on stdout break the protocol; on Ubuntu, the same server
through `dotnet`: [st-language-server-linux.md](st-language-server-linux.md)). It is the compiler's front
end - parsing, names, types, AX rules - with no build and no licence. Started
once, it answers in milliseconds (a project's first start takes a few
seconds):

| On a warm server | Time |
|---|---|
| diagnostics of an edited draft | ~0.6 s |
| hover, definition, references, signature help | 2-40 ms |
| completion | ~130 ms |
| rename (the edits, across files) | ~60 ms |

Three ways to use it, warm in the first two:

- **Claude Code plugin** (`.claude/skills/st-lsp/`, loaded in place when
  Claude Code starts in the workspace root and it is trusted - `st-lsp@skills-dir`
  in `/plugin` - or with `claude --plugin-dir .claude/skills/st-lsp`; Windows
  and Linux: [st-language-server-linux.md](st-language-server-linux.md)): diagnostics after every `.st` edit, and
  the LSP tool (definition, references, hover, symbols). It runs
  `tools/st_ls_router.py`, which starts one server per project on first use
  and routes each file to its project's server.
- **MCP server** for any agent: `claude mcp add st -- python tools/st_mcp.py`
  (from the workspace). Tools `st_check` (a file, or a draft before it is
  written), `st_hover`, `st_complete`, `st_signature`, `st_definition`,
  `st_references`, `st_rename` (a preview), `st_outline`, `st_symbols`;
  positions 1-based.
- **The command line** below (`tools/st_lsp.py`): a new server per call
  (4 s for a check, ~14 s for a hover), fine for scripts and `apax verify`.

The server analyses a document when it changes and publishes diagnostics
only when they change: a clean file publishes nothing. `st_check` handles
that (it is shown a known error first). Files changed on disk behind the
server's back (a generator, git) are announced to it by the router before
it answers; a changed library restarts the servers of the projects that use
it. What it does not check: code generation and target limits, the
hardware, the tests - `apax build` / `apax test` stay the final word.

Look things up rather than guess. LINE and COL are 1-based, as the editor
shows them, and the project is found from the file:

```powershell
# what a name is: its signature and namespace
python tools/st_lsp.py hover tests/sim-exchange/src/sim_exchange_demo.st 198 29
#   AxDev.SimExchange.AnyBeamBlocked(beams : ARRAY [*] OF BYTE) : BOOL

# where it is declared
python tools/st_lsp.py definition tests/sim-exchange/src/sim_exchange_demo.st 198 29

# what can be written here: the members after "tcpClient.", the functions after
# "System.Math.". Write the half-finished line into a draft copy of the file,
# then ask at the cursor:
python tools/st_lsp.py complete libs/axdev-logistics/src/x.st 40 15 --draft C:/tmp/x_draft.st

# declarations by name, in a project and the libraries it uses
python tools/st_lsp.py --project apps/warehouse-line symbols ParcelTracker
```

Then check the draft before writing it to the file. It is checked as if it
were that file; nothing is written, and exit code 1 means errors:

```powershell
python tools/st_lsp.py check --draft libs/axdev-logistics/src/belt_tracker.st=C:/tmp/draft.st --errors
```

Rules the server enforces that are easy to get wrong (see
[st-coding-guide.md](st-coding-guide.md)):

- **Every file has its own `USING`s.** `ABS`, `MIN`, `MAX`, `LIMIT`, `SQRT`
  live in `IEC` / `System.Math` (`USING System.Math;`, or `System.Math.Abs`).
  Only `TO_*`, `SHL`/`SHR`/`ROL`/`ROR` and `LOWER_BOUND`/`UPPER_BOUND` are
  global.
- **Names are case-insensitive.** A parameter `period_ns` hides the field
  `Period_ns`, and a constant `CAPACITY` collides with a method `Capacity`.
  Within `AxDev.*`, `Math.X` means `AxDev.Math.X`, not `System.Math.X`.
- **Bit strings have no arithmetic.** `BYTE`/`WORD`/`DWORD`/`LWORD` have no
  `+ - * /`: use shifts and masks, or convert first.
- **FOR variables are local.** A FOR control variable must be an elementary
  local (`VAR_TEMP` of the method), not a class member.
- **Reserved words.** `AT` is a keyword, so a method can't be called `At`.
- **Libraries read no clock and no globals.** Time comes in as `now_ns`, from
  one `IClock.NowNs()` per scan at the top of a program, so tests set it.

## 6. Checking a change

| Change | Run | Expected |
|---|---|---|
| Any ST, as you write | `python tools/st_lsp.py check --errors` (the project of the current folder) or `--project DIR` | `0 error(s)` |
| A library | `python tools/st_sim_tests.py libs/axdev-<name>`; then `apax test` in it | every test passes |
| The scanner's measurement | `python tools/test_laser_banner_scanner.py` | `OK` (about 2.5 minutes) |
| The simulator exchange, end to end | `python tools/st_sim.py --run AxDev.Tests.SimExchange.SimExchangeDemo ...` against the simulator ([testing.md](testing.md) OFF-05) | `LayoutOk=True LinkOk=True` |
| Before handing over | `apax verify`, then `apax build` / `apax test` in the changed projects | all pass |

## 7. Dependency management

### What the projects depend on

| Kind | Examples | Where it lives | Installed by |
|---|---|---|---|
| Registry packages | `@ax/sdk`, `@ax/system-*`, `@ax/simatic-communication` | `~/.apax/packages/<name>/<version>/<hash>`, linked from `<project>/.apax/packages/<name>` | `apax install` (or `apax deps_offline`) |
| The catalog (version set) | `@ax/simatic-ax` (`catalogs:`) | `<project>/.apax/catalogs/<name>/<version>` | `apax install` |
| Workspace libraries | `axdev-types: ^0.1.0`, ... | `libs/<name>`, linked from `<project>/.apax/packages/<name>` | `apax install` (or `apax deps_offline`) |

The records that tie these together, per project:
- `apax-lock.json`: the resolved versions, with workspace libraries under
  `workspaces`;
- `.apax/dependencies.json`: every installed package with its `apax.yml`
  and **its list of files** (for a workspace library, what its `files:`
  lists);
- `.apax/bin`: the command launchers.

Plus one `apax-lock.json` at the workspace root: every project's packages.
apax run from the root (`apax verify`) checks every project's package
signatures against it, and refuses without one ("No apax-lock.json found").

The AX tools (build, the language server) read these records; they don't
scan folders.

### What to do when

| You changed | Then | Why |
|---|---|---|
| Added or removed a `.st` file in `libs/<lib>/src` | `apax deps_offline` (or `apax install` in the projects using it), then reload the language server | The tools only see the files the records list. `apax deps_status` names every stale list |
| Added a workspace library to a project's `apax.yml` | `apax install` there (or `apax deps_offline`) | It links the library and records it |
| Added a new library project | Its `apax.yml` (copy one in `libs/`), then `apax deps_offline` or `apax install` | Workspace members are found by their `apax.yml` |
| Added or upgraded a registry package | `apax add <pkg>` / edit `apax.yml`, then `apax install` | Needs the registry |
| Lost or broken `.apax` records ("Please add a package that includes a 'build' contributed command") | `python tools/apax_deps.py records <project>` (from its lock), or `apax deps_offline` | It rebuilds them |
| Not sure | `apax deps_status` | It lists each problem with the command that fixes it |

`offline` and `records` first copy what they replace to
`<project>/.apax/.tmp/backup-<time>/`.

Never edit `.apax/` or `apax-lock.json` by hand. `tools/apax_deps.py` writes
them the way apax does; its docstring has the layout.

## 8. AX Code

**Open one project folder:** File > Open Folder > `apps/warehouse-line`, or a
`libs/axdev-*` folder to work on that library and its tests.
- **Don't open the workspace root.** The ST extension looks for `.apax` in the
  opened folder; the root has none, so the log shows "The dependency file
  ...\ax_dev\.apax\dependencies.json does not exist" and no language server
  starts. The extension supports one folder per window.
- **The libraries stay reachable.** From the app's folder they are linked
  under `.apax/packages/axdev-*` (the same files as `libs/`), and Go to
  Definition jumps into them.

When the Problems view disagrees with the files on disk:

| Cause | Fix |
|---|---|
| **An unsaved editor buffer:** the view analyses the editor's copy | File: Revert File, or save it |
| **A server that started before the change:** new library files, refreshed records, a moved project | Developer: Reload Window. The server reads the records when it starts; an old one even fails to load its own DLLs after its folder moved ("Could not load file or assembly 'YamlDotNet'") |
| **To compare:** see what the server says about the files on disk | `python tools/st_lsp.py check` |

**History.** With the old `file:` dependencies, apax printed a signature notice
on stdout when starting `apax st-ls`, which broke the language server. A
workaround, `apax.cmd`, filtered it. Workspace libraries aren't `file:`
dependencies, so the notice is gone and so is the workaround.

## 9. Generated code

Never edit generated files by hand; regenerate them:

```powershell
# the simulator exchange's messages, from the simulator's layout
python tools/generate_st_serde.py --sim-config <python_sim>\station_1.json `
    --frames Sim_Input,Sim_Output --namespace AxDev.Tests.SimExchange.Io -o tests/sim-exchange/src/sim_io.st

# the plant's tag image and frames (the line application), from complete_plant.json;
# --save-contract records the exchange in apps/warehouse-line/contract
python tools/generate_st_serde.py --sim-config <python_sim>\complete_plant.json `
    --frames Sim_Input,Sim_Output --namespace AxDev.WarehouseLine.Plant.Io `
    --save-contract apps/warehouse-line/contract/complete_plant.contract.json `
    -o apps/warehouse-line/src/plant/plant_io.st

# the application's I/O serializers, from its STRUCTs
python tools/generate_st_serde.py apps/warehouse-line/src/io/station_types.st `
    --namespace AxDev.WarehouseLine.Io -o apps/warehouse-line/src/io/types-generated.st

# a keyed table (CAPACITY: its size)
python tools/generate_st_table.py --name ParcelTable --record ParcelRecord --capacity 256 `
    --namespace AxDev.Logistics -o libs/axdev-logistics/src/parcel_table.st
```

Each has `--check` (exit 1 if out of date). The simulator's designer writes
the first with File > Export to SIMATIC AX. See
[project-notes.md](project-notes.md#codegen).

## 10. Troubleshooting

| Message | Cause | Fix |
|---|---|---|
| AX Code: `The dependency file ...\.apax\dependencies.json does not exist` | The workspace root is open | Open a project folder (section 8) |
| AX Code: `Could not load file or assembly 'YamlDotNet'` | A language server from before its project folder moved | Developer: Reload Window |
| `Login to AX registry failed. Most likely because of an invalid user token.` | The registry token expired | `apax login`; meanwhile `apax deps_offline` |
| `Could not execute 'apax build' command. Please add a package that includes a 'build' contributed command` | The project's `.apax/bin` or records are lost | `apax deps_offline` (or `records`) |
| `Installed dependencies do not match apax.yml` | The project's lock is behind its `apax.yml` | `apax install` there (or `apax deps_offline`) |
| `'X' does not exist or is invalid in current context`, X from a library | The library's file isn't in the records, a missing `USING`, or a missing dependency in the project's `apax.yml` | `apax deps_status`; the USINGs; the `apax.yml` |
| `'X' does not exist ...`, X an IEC function (`ABS`, `MIN`, ...) | No `USING` for its namespace | `USING System.Math;` in that file |
| `The operation is not defined for WORD as left operand and WORD as right operand` | Arithmetic on a bit string | Shifts and masks, or convert first |
| `Parameter 'x' hides field 'X'` / `'X' is not a valid assignment target` | Names are case-insensitive | Rename the parameter |
| `'X' is already in use in the current context` | Two members whose names differ only in case | Rename one |
| `apax build` refuses with a licence error | `~/.apax/ax.lic` expired | `apax update-license --detailed-info`; meanwhile `apax verify` |
