# The AX workspace: libraries, apps, and how they connect

This repository is an **Apax workspace**: several Apax projects in one
folder tree that use each other's code by name and version, the way they
would use a Siemens package from the registry. This page explains:
- how the workspace is organised;
- how a library gets **installed** into an app (what `apax install` writes);
- how the app's ST code **imports** it (`USING`);
- what to do to add, change or create a library.

For the day-to-day commands see [development-workflow.md](development-workflow.md);
for the layout of each project, [project-notes.md](project-notes.md). Apax's own
documentation of workspaces: `~/.apax/app/current/docs/07_workspaces.md`.

## Contents

1. [The idea in one picture](#1-the-idea-in-one-picture)
2. [The projects](#2-the-projects)
3. [Declaring a dependency](#3-declaring-a-dependency)
4. [Installing: what apax install does](#4-installing-what-apax-install-does)
5. [Importing in ST: namespaces and USING](#5-importing-in-st-namespaces-and-using)
6. [Compiling: a library is built as part of the app](#6-compiling-a-library-is-built-as-part-of-the-app)
7. [Recipes](#7-recipes)
8. [Rules and pitfalls](#8-rules-and-pitfalls)
9. [Without registry access: the offline install](#9-without-registry-access-the-offline-install)

## 1. The idea in one picture

```
ax_dev/                                 apax.yml  type: workspace   (no code; workspace scripts)
│
├── libs/axdev-logistics/               apax.yml  type: lib, name: axdev-logistics, version: 0.1.0
│   ├── src/*.st          ◄─────────┐               NAMESPACE AxDev.Logistics ...
│   └── test/*.st                   │   (tests stay here: not in `files:`)
│                                   │
└── apps/warehouse-line/            │   apax.yml  type: app
    ├── apax.yml   dependencies:    │     axdev-logistics: ^0.1.0      (1) declare by name + version
    ├── .apax/packages/             │
    │   └── axdev-logistics ────────┘   a junction to libs/axdev-logistics (2) apax install links it
    ├── .apax/dependencies.json         records its files: src/*.st      (3) what the compiler reads
    └── src/programs/machine_program.st
            USING AxDev.Logistics;      ...  box : ControlBox;          (4) the ST imports the namespace
```

1. **Declare.** The app names the library and a version range in its `apax.yml`.
2. **Install.** `apax install` sees that a project of the workspace has that name
   and a matching version, and links it. Nothing is copied or downloaded.
3. **Record.** The install records exactly which of the library's files the app
   gets: what the library's `files:` lists, i.e. `src`, not `test`.
4. **Import.** The app's ST brings the library's namespace into scope with `USING`.

Editing a library's `.st` file changes the app at its next build; there is
nothing to publish or rebuild in between.

## 2. The projects

Apax finds the workspace's projects by looking for `apax.yml` files up to
four folder levels below the root (hidden folders like `.apax` excluded).

| Folder | `type` | `name` | Namespace | Role |
|---|---|---|---|---|
| `.` | `workspace` | `axdev-workspace` | - | Holds the others; the shared scripts (`apax verify`) |
| `libs/axdev-types` | `lib` | `axdev-types` | `AxDev.Types` | Shared data types |
| `libs/axdev-math` | `lib` | `axdev-math` | `AxDev.Math` | Numerics, kinematics |
| `libs/axdev-algorithm` | `lib` | `axdev-algorithm` | `AxDev.Algorithm` | Search, filters, hashes |
| `libs/axdev-schedule` | `lib` | `axdev-schedule` | `AxDev.Schedule` | Clocks, timers, scheduler |
| `libs/axdev-database` | `lib` | `axdev-database` | `AxDev.Database` | Vectors, keyed tables |
| `libs/axdev-profile` | `lib` | `axdev-profile` | `AxDev.Profile` | Timing on the PLC |
| `libs/axdev-tcp` | `lib` | `axdev-tcp` | `AxDev.Communication` | TCP client, framing, codecs, metrics |
| `libs/axdev-communication` | `lib` | `axdev-communication` | `AxDev.Communication` | router, MQTT, record writer (on axdev-tcp) |
| `libs/axdev-sim-exchange` | `lib` | `axdev-sim-exchange` | `AxDev.SimExchange` | The simulator's protocol |
| `libs/axdev-logistics` | `lib` | `axdev-logistics` | `AxDev.Logistics` | Warehouse building blocks |
| `apps/warehouse-line` | `app` | `axdev-warehouse-line` | `AxDev.WarehouseLine` | The PLC application |
| `tests/sim-exchange` | `app` | `axdev-test-sim-exchange` | `AxDev.Tests.SimExchange` | Integration test |
| `tests/plant-demo` | `app` | `axdev-test-plant-demo` | `AxDev.Tests.PlantDemo` | Integration test: the merge demo |

- **A `lib`** has code and tests but no CONFIGURATION. It is used by other
  projects.
- **An `app`** has the CONFIGURATION (tasks, programs); it is what gets loaded
  onto a PLC.
- **Each is a complete Apax project:** its own `apax.yml`, `.apax/` and
  `apax-lock.json`, and `apax install`, `build` and `test` run inside it.

Libraries depend on each other the same way apps depend on them:

```
axdev-types ◄── axdev-math ◄── axdev-profile
     ▲    ▲         ▲
     │    └── axdev-algorithm ◄── axdev-database
     │              ▲                  ▲
     ├── axdev-schedule                │
     │         ▲                       │
     └─────────┴── axdev-logistics ────┘ (+ math, algorithm)

axdev-tcp ◄── axdev-communication ◄── axdev-sim-exchange ◄── axdev-fieldbus (also on axdev-tcp)
```

## 3. Declaring a dependency

A library is used exactly like a registry package: by name and a version
range, in `dependencies:`. From `apps/warehouse-line/apax.yml`:

```yaml
dependencies:
  "@ax/system": ^10.4.16                 # a Siemens package: from the registry
  "@ax/simatic-communication": ^11.0.2
  # The workspace's own libraries (../../libs): resolved locally by version
  axdev-types: ^0.1.0
  axdev-schedule: ^0.1.0
  axdev-logistics: ^0.1.0
  # ...
```

And a library declares its own dependencies the same way
(`libs/axdev-logistics/apax.yml`):

```yaml
name: axdev-logistics
version: 0.1.0
type: lib
dependencies:
  "@ax/system-math": ^10.4.16
  "@ax/system-bitaccess": ^10.4.16
  axdev-types: ^0.1.0
  axdev-math: ^0.1.0
  axdev-algorithm: ^0.1.0
  axdev-schedule: ^0.1.0
  axdev-database: ^0.1.0
files:                                    # what a project using this library gets
  - src
  - README.md
devDependencies:
  "@ax/sdk": ^2510.12.0                   # the compiler, AxUnit: for this project only
```

**How apax decides where a dependency comes from.** If a workspace project
has that `name` and its `version` satisfies the range, the workspace project
is used. Otherwise apax looks for the package in the registry. `^0.1.0`
accepts 0.1.x. A library whose version moves to 0.2.0 no longer satisfies it,
and apax would look in the registry instead (section 8).

**`files:` is what keeps the code base clean.** A project using the library
gets only what `files:` lists. `test/` isn't listed, so a library's AxUnit
tests are compiled and run only in the library's own project (`apax test`
there), never in the apps. That's also why tests can use `AxUnit` without
the app needing it.

**`devDependencies`** (the SDK: compiler, AxUnit) are for the project itself
and are not passed on to the projects that use it.

## 4. Installing: what apax install does

Run in the app's folder (`cd apps/warehouse-line; apax install`). For each
dependency, recursively through the libraries' own dependencies, it writes
four things:

**1. A link in `.apax/packages/`**: a Windows junction, not a copy.

```
apps/warehouse-line/.apax/packages/
    axdev-logistics   -> C:\...\ax_dev\libs\axdev-logistics            (workspace: the library itself)
    axdev-types       -> C:\...\ax_dev\libs\axdev-types
    @ax/system-math   -> C:\Users\<you>\.apax\packages\@ax\system-math\10.4.16\<hash>   (registry: the global cache)
```

**2. An entry in `.apax/dependencies.json`**: the record the compiler and the
language server actually read. They don't scan folders. For a workspace
library it lists the files `files:` selects:

```json
"axdev-logistics": {
  "name": "axdev-logistics",
  "version": "0.1.0",
  "path": "...\\apps\\warehouse-line\\.apax\\packages\\axdev-logistics",
  "workspace": true,
  "dev": false,
  "files": ["apax.yml", "src/alarms.st", "src/belt_tracker.st", "...", "src/parcel_tracker.st", "README.md"]
}
```

**3. An entry in `apax-lock.json`**: workspace libraries under `workspaces`
(with the folder, relative to the app), registry packages under `packages`
(with the download URL and checksum):

```json
"workspaces": {
  "axdev-logistics": {
    "name": "axdev-logistics", "version": "0.1.0",
    "dir": "..\\..\\libs\\axdev-logistics",
    "dependencies": { "axdev-types": "^0.1.0", "...": "..." }
  }
},
"packages": {
  "@ax/system-math": { "version": "10.4.16",
                       "resolved": "https://registry.simatic-ax.siemens.io/@ax/system-math/-/system-math-10.4.16.tgz", "...": "..." }
}
```

**4. Launchers in `.apax/bin`** for the packages' commands (`build`, `test`,
`st-ls`, ...).

The workspace root also has an `apax-lock.json` listing every project's
packages. apax checks package signatures against it when a command runs from
the root (`apax verify`).

**Install every project you work in.** A library has its own `.apax` (with
the SDK) so its tests can be built and run; the app has one with
everything it uses.

## 5. Importing in ST: namespaces and USING

Installing makes the library's **files** part of the app's compilation.
Using its **names** in ST is a namespace question. Every library declares its
code in one namespace, and the app imports it per file:

```st
// libs/axdev-logistics/src/control_box.st
NAMESPACE AxDev.Logistics
    CLASS ControlBox
        ...
    END_CLASS
END_NAMESPACE
```

```st
// apps/warehouse-line/src/programs/machine_program.st
USING AxDev.Schedule;      // HighResClock
USING AxDev.Profile;       // ScanMonitor
USING AxDev.Logistics;     // ControlBox
USING AxDev.WarehouseLine.Io;

NAMESPACE AxDev.WarehouseLine
    PROGRAM Machine
        VAR
            clock : HighResClock;              // AxDev.Schedule.HighResClock
            scan : ScanMonitor;                // AxDev.Profile.ScanMonitor
            station_1_1 : ControlBox;          // AxDev.Logistics.ControlBox
        END_VAR
        ...
```

The rules, from the AX language reference:

- **`USING` is per file.** Every file that uses a library's names needs its own
  `USING`. A `USING` in another file of the same app does not count.
- **Or qualify fully:** `box : AxDev.Logistics.ControlBox;` needs no `USING`.
- **Names are looked up in the enclosing namespaces first, then the `USING`s.**
  Inside `NAMESPACE AxDev.WarehouseLine`, `Math.Lerp` means
  `AxDev.Math.Lerp`, and `Math.Abs` does not reach `System.Math.Abs`. Write
  `USING System.Math;` and `ABS(...)`, or `System.Math.Abs(...)`.
- **Declare what you import.** If a file `USING`s a library, that library
  belongs in the project's `dependencies:`. Don't rely on it being installed
  because another library depends on it.
- **Names are case-insensitive:** `controlbox`, `ControlBox` and `CONTROLBOX`
  are the same name.

The language server shows what a name resolves to:

```powershell
python tools/st_lsp.py hover apps/warehouse-line/src/programs/machine_program.st 20 27
#   CLASS AxDev.Logistics.ControlBox
python tools/st_lsp.py definition apps/warehouse-line/src/programs/machine_program.st 20 27
#   libs/axdev-logistics/src/control_box.st:24:11
```

## 6. Compiling: a library is built as part of the app

The libraries are **source libraries**: they ship `.st` files, not a
compiled `.lib`.
- `apax build` in the app compiles the app's `src/` together with every
  library file listed in its `.apax/dependencies.json`, into one PLC program.
- Library changes therefore need no separate build step. Rebuild the app,
  that's all.
- `apax test` in a library compiles that library's `src/` and `test/` with its
  own dependencies, and runs the AxUnit tests.
- The same model applies in Python: `tools/st_sim_tests.py` loads a project's
  `src`/`test` plus its libraries' `src`, and `tools/st_lsp.py` analyses a
  project with exactly its `.apax` records.

## 7. Recipes

### Use a library in an app (or in another library)

1. **Declare it:** add `axdev-<name>: ^0.1.0` to the project's
   `dependencies:` in its `apax.yml`.
2. **Install:** `apax install` in that project (offline: `apax deps_offline`
   at the root; section 9).
3. **Import:** add `USING AxDev.<Name>;` to each ST file that uses it.
4. **Check:** `python tools/st_lsp.py --project <project> check`, then
   `apax build` there.

### Change a library

- **Edit `src/*.st`:** nothing to install. The apps see it at their next
  build, and AX Code's language server picks it up live.
- **Add or remove a `.st` file:** the installed file lists are out of date.
  `apax deps_status` names each project affected. Re-run `apax install` in
  them (or `apax deps_offline`), then reload the language server
  (AX Code: Developer: Reload Window).
- **Change its dependencies or `files:`:** same as adding a file, re-install.
- **Change its version:** keep it inside the range the users declare (`^0.1.0`
  covers 0.1.x). A breaking change gets 0.2.0 *and* the users' ranges
  updated to `^0.2.0`.
- **Test it:** `python tools/st_sim_tests.py libs/axdev-<name>` (Python) and
  `apax test` in its folder.

### Create a new library

1. **Make the folder:** `libs/axdev-<name>/` with `src/`, `test/` and a
   `README.md`.
2. **Write its `apax.yml`** by copying a small library's (e.g.
   `libs/axdev-math/apax.yml`):

   ```yaml
   name: axdev-<name>               # unique in the workspace
   version: 0.1.0
   type: lib
   targets:
     - "1500"
     - llvm
   catalogs:
     "@ax/simatic-ax": ^2510.12.0
   devDependencies:
     "@ax/sdk": ^2510.12.0
   dependencies:
     axdev-types: ^0.1.0            # only what it uses
   files:
     - src
     - README.md
   ```
3. **Put all its code in `NAMESPACE AxDev.<Name>`**, and its tests in
   `NAMESPACE AxDev.<Name>.Tests` (`{TestFixture}` classes in `test/`).
4. **Install it** (`apax install` in its folder, or `apax deps_offline`),
   then `apax verify`.
5. **Record it** in the table in [project-notes.md](project-notes.md#source-layout).

### Create a new app (or integration test)

Copy `tests/sim-exchange/apax.yml` into `apps/<name>/` (or `tests/<name>/`), set
`name`, `type: app`, its `dependencies:`, and give it a CONFIGURATION in
`src/`. Install, then `apax build` there.

## 8. Rules and pitfalls

| Rule | Why |
|---|---|
| Project names are unique in the workspace | Apax refuses two projects with the same `name` |
| Keep users' version ranges matching the library's version | A range nothing in the workspace satisfies makes apax look in the registry, and fail |
| Don't use `file:` paths for workspace libraries | `file:` dependencies bypass the workspace: their files must be re-listed by hand, an edited `apax.yml` breaks the lock's integrity, and apax 4.3 prints a notice on stdout that breaks AX Code's language server |
| A library has no CONFIGURATION, no I/O, no globals | It must work in any app, and its tests must run alone |
| Re-install after adding or removing a library file | The compiler and language server read the recorded file lists; `apax deps_status` flags stale ones |
| Open one project folder in AX Code | The ST extension uses the opened folder's `.apax`; the workspace root has none ("The dependency file ...\.apax\dependencies.json does not exist") |
| Never edit `.apax/` or `apax-lock.json` by hand | `apax install` (or `tools/apax_deps.py`) writes them consistently |

## 9. Without registry access: the offline install

`apax install` needs a valid registry login (`apax login`), even when every
package is already in the local cache. When it can't run (an expired token:
"Login to AX registry failed"), the workspace can be installed from what is
on the machine:

```powershell
apax deps_offline     # = python tools/apax_deps.py offline
apax deps_status      # every project: "ok"
```

For each project, `tools/apax_deps.py offline` writes what section 4
describes:
- the junctions;
- `.apax/dependencies.json`, with workspace libraries listed by their
  `files:`;
- the command launchers;
- the catalog link;
- an `apax-lock.json` with a `workspaces` section;
- the root `apax-lock.json`.

The Siemens packages come from the reference project `apps/warehouse-line`,
at the versions it locked when it was last installed with `apax install`.
Once the registry is reachable again, `apax install` in each project
replaces all of this.
