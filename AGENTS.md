# AGENTS.md

Generic guidance for coding agents working in any Siemens SIMATIC AX + Apax project.
For this specific repository's file layout, architecture, and current-state facts,
see [docs/project-notes.md](docs/project-notes.md) — keep that file, not this one,
updated when the project's structure changes. For this project's commands
(checks, apax scripts, dependency repair), see
[docs/development-workflow.md](docs/development-workflow.md); for how its
workspace libraries are installed into and imported by its apps, see
[docs/workspace.md](docs/workspace.md). For the conveyor network code (where each file is, how an application uses
the library), see [docs/network-code-guide.md](docs/network-code-guide.md).
For the size of a PLC <-> simulator frame (4096-byte payloads) and every
place to change to raise it, see [docs/frame-size.md](docs/frame-size.md).
For what running this code against the simulator has taught (and the
rules it produced), see [docs/lessons-learned.md](docs/lessons-learned.md).
For ST language conventions, see
[docs/st-coding-guide.md](docs/st-coding-guide.md); for design rules (architecture,
classes, cyclic execution, errors, testing - with rule IDs for reviews), see
[docs/ax-design-guide.md](docs/ax-design-guide.md); for standard-library usage
idioms, see
[docs/ax-st-standard-library-best-practices.md](docs/ax-st-standard-library-best-practices.md).

## Project Context

This is a Siemens SIMATIC AX application built with Apax. ST (Structured Text)
source lives under `src/`, targeting an S7-1500 style runtime unless the project
says otherwise.

Use the Siemens AX Structured Text Language Reference as the language source of
truth:

- https://docs.industrial-operations-x.siemens.cloud/r/en-us/ax/st-docs/11.3.55/structured-text-language-reference

The AX ST language follows IEC 61131-3:2013, but Siemens documents AX-specific
support and restrictions. Prefer documented AX syntax over generic PLC Structured
Text assumptions.

## Typical Apax Project Files

Not every project has all of these, but when they exist they mean the same thing
across Apax projects:

- `apax.yml`: project metadata, dependencies, build targets, and custom `scripts:`.
- `hc/*.hwl.yml`: hardware configuration input for `apax hwc` commands.
- `watchlist.mon`: monitor variables used by `apax mon` / a project's monitor script.
- `certificate/`: local certificate material used by load/monitor/security scripts.
- `.vscode/launch.json` or `launch.json`: PLC debug launch settings.

Check [docs/project-notes.md](docs/project-notes.md) for which of these this
project actually has, plus any project-specific `apax.yml` scripts.

## Build and Run

Standard Apax CLI commands:

```powershell
apax install
apax build
```

A project's `apax.yml` may also define custom `scripts:` (hardware image load,
security provisioning, monitor attach, combined build+deploy sequences, etc.) — list
them with `apax.yml`'s `scripts:` block or the project notes file before assuming a
command exists.

Before running any command that connects to hardware or loads a PLC, verify the
target IP address, credentials, and certificate paths the project uses (however it
defines them — commonly `apax.yml` `variables:`), and confirm a live PLC or PLCSIM
Advanced instance is actually the intended target. Treat load/deploy commands as
hardware-affecting operations, not routine builds.

## Development Workflow

Work in this order, and go back a step whenever one reports a problem:

1. **Read before writing.** Read the local code and the project notes. Look up
   every library name you use rather than recalling it from generic IEC ST:
   its namespace, signature and members.
2. **Write with the language server.** The ST language server
   (`.apax/packages/@ax/st-ls-*`, the analysis behind the editor's Problems
   view) also runs headless, without a build licence. If the project has a
   command-line client for it, use it:
   - completion and hover to confirm an API;
   - a draft check of the edited file before writing it.
3. **Check the whole project** after each change: the language server's
   diagnostics, plus whatever offline checks the project provides (static
   rules, logic tests run without a PLC). Zero errors before moving on.
4. **Build and test** with `apax build` / `apax test`. These need a valid AX
   licence and are the final word on whether the code compiles and the AxUnit
   tests pass.
5. **Hardware last.** Load and monitor only after the steps above pass, and
   only with the target confirmed (see Build and Run).

Report what was actually run. If `apax build` could not run (no licence, no
registry), say so rather than implying the change is verified.

When the editor shows an error that the file on disk doesn't produce, it is
analysing something else:
- **an unsaved buffer** (revert or save it); or
- **a language server that started before the change** (reload the window).

Check the disk version with the command-line client before changing code.

## Dependency Management

- **Declare dependencies in `apax.yml`.** `apax add` / `apax install` resolve
  them into `apax-lock.json` and `.apax/`.
- **Never edit `.apax/` or `apax-lock.json` by hand** unless the project
  provides tooling for it. Back up what you replace.
- **What `.apax/` holds:**
  - `packages/<name>`: links into the global cache `~/.apax/packages`, or to
    the folder of a local library;
  - `dependencies.json`: every installed package with its `apax.yml` and its
    list of files;
  - `bin/`: the launchers of the packages' commands, such as `build`.

  The AX tools read these records, not the folders. A lost `bin/` or
  `dependencies.json` gives "Could not execute 'apax build' ... contributed
  command".
- **Reusable local libraries belong in an Apax workspace** (root `apax.yml`:
  `type: workspace`; see `~/.apax/app/current/docs/07_workspaces.md`):
  - each library and app is its own project, referenced by version
    (`my-lib: ^0.1.0`) and resolved locally;
  - a library's `files: [src, ...]` keeps its `test/` out of the projects that
    use it;
  - `apax install` / `build` / `test` run in each project folder;
  - open one project folder at a time in AX Code (the ST extension needs that
    folder's `.apax`).
- **Local `file:` dependencies, if a project still uses them,** are source
  libraries edited in place. They have three traps:
  - a `.st` file added to a library is invisible to the build and the
    language server until the file list is refreshed (re-install), and the
    language server is restarted;
  - the lock's integrity of a local library covers its `apax.yml`, so editing
    it makes apax report "Installed dependencies do not match apax.yml or
    local packages are changed" until re-installed;
  - apax 4.3 prints a signature notice on stdout for each local library when
    starting `apax st-ls`, which breaks the editor's language server; see the
    project notes for any workaround in place.
- **Check versions against the pinned set.** Upgrading or adding a registry
  package needs registry access; check that the version exists in the pinned
  catalog/lock before assuming an API.

## Coding Guidelines

- Keep ST code compatible with SIMATIC AX and the dependencies pinned in `apax.yml`.
- Prefer explicit typed literals such as `UINT#0`, `UDINT#1`, `BYTE#16#00`,
  `TIME#120S`, and `T#5S` over bare numbers.
- Preserve the existing POU structure unless there is a clear reason to reorganize:
  - `TYPE`
  - helper `FUNCTION`s
  - `CLASS` implementations
  - `INTERFACE`s
  - `CONFIGURATION`
  - `PROGRAM`
- Use `USING` directives for library namespaces already used by the project, and
  give every file its own complete set — don't assume an import is inherited from a
  sibling file just because both compile into the same project.
- Keep cyclic PLC code deterministic. Avoid blocking operations or unbounded loops
  in any `PROGRAM` bound to a cyclic `TASK`, or in a `METHOD` called every cycle
  (`Run`, `Execute`, `Update`, ...).
- Communication function blocks/classes typically expose per-cycle methods (e.g.
  `CyclicReceive()`/`CyclicSend()`, or `execute`/`busy`/`done`/`error` state-machine
  inputs) that must be called consistently every cycle for their state machine to
  progress — check the specific block/class's documented calling convention.
- Be careful with array bounds and byte offsets. Use `LOWER_BOUND`/`UPPER_BOUND`,
  explicit offsets, and typed conversions rather than hardcoding `0` or a duplicated
  size constant.
- For serialization/deserialization, prefer `System.Serialization` helpers over
  manual byte reinterpretation when possible.
- For string conversion, prefer `System.Strings` helpers over manual byte/char
  manipulation.
- Keep global watch/debug variables readable from monitor tools when changing
  runtime behavior that operators or diagnostics depend on.

## Validation

After ST edits, run the project's checks (steps 2-3 of the Development
Workflow above; this project bundles them as `apax verify`, see
[docs/development-workflow.md](docs/development-workflow.md)), then:

```powershell
apax build
```

`apax build` / `apax test` remain the final word.

If the change touches monitor variables and the project has a `watchlist.mon` (or
equivalent), check whether it needs updating too.

If the change touches load, hardware configuration, certificates, or PLC
connectivity, do not assume the command is safe to run unattended. Confirm target
IP, certificate, username/password, and whether a live PLC or PLCSIM Advanced
instance is connected before running it.

## Lessons That Hold in Any Project

From running PLC code against a plant simulator (the story behind each:
[docs/lessons-learned.md](docs/lessons-learned.md); the rules with IDs in
the design guide):

- **Time a plant event only while the plant moves** (C7). A jam or move
  timeout counted on the CPU's clock fires when a simulator pauses or
  stalls. Count only while the zone permits motion and the peer is alive;
  track positions from what the plant reports (drive speed, encoder), not
  from a command integrated over time.
- **Heartbeat both ways on every link that moves the plant** (E6). Frames
  arriving is not the peer being alive. The receiver of commands puts them
  at rest when the sender's counter stands still; the controller holds
  when the plant's does.
- **Hold is not stop** (D5). Waiting conditions hold (still Running,
  resumes by itself, RUN blinks); faults, E-stop, safety, a lost link stop
  (needs START). Give every reason a monitored status field.
- **One source for a size shared across systems** (F7), with a test that
  reads every copy. Limits copied by hand go stale.
- **A change to the exchanged I/O (a layout, a tag) is a PLC change.**
  Regenerate the generated files, check the diff is what was meant, and say
  the PLC must be rebuilt and loaded before it can talk to the new side.
- **Units on the boundary:** names carry units, generated tag comments
  carry units, conversions happen in one named place (radians vs degrees,
  um vs m).
- **Evidence before conclusions** (H7). Ask the running system for its
  state when it offers a way (a query API, a monitor) instead of guessing
  from screenshots; check recorded data for gaps before reading durations
  from it; reproduce "it was already failing" with the change reverted.
- **Expected values from the definition** (H6): read the model's documented
  conventions (sign of an angle, which zone triggers) before asserting; fix
  a test that misread them rather than the model.
- **Run the static checks, not only the tests.** A name the interpreter
  accepts (an AX reserved word such as `ON`) can still break the real
  compiler; `apax verify` (language server + static rules) catches it.
- **A field a viewer draws must reach the viewer.** When a UI mirrors a
  simulation in another process, every field it draws is in the mirrored
  set, and tested in the two-process setup.

## Agent Behavior

- Read the local code before changing ST syntax or Apax scripts.
- Do not overwrite local certificates, hardware files, or launch settings unless
  explicitly requested.
- Do not change PLC IP addresses, passwords, broker IPs, or certificate paths
  without calling it out.
- Avoid unrelated formatting churn in existing ST files — small formatting changes
  make PLC logic review harder. The same for data files another tool or session
  owns: insert what is needed rather than regenerating the whole file.
- In a working tree another session also edits, change only what the task needs,
  never stash or reset, and verify a failing test is not yours before calling it
  pre-existing.
- When referencing Siemens AX language behavior, cite or check the official Siemens
  AX documentation rather than relying on generic IEC ST examples.
- If something in [docs/project-notes.md](docs/project-notes.md) turns out to be
  stale or wrong relative to the actual source, fix it in the same change rather
  than working around the discrepancy silently.
