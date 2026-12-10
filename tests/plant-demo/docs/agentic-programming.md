# Agentic programming of SIMATIC AX ST: the entry point

How an AI coding agent (Claude Code) writes and checks AX Structured Text in an Apax workspace. This file is the
entry: what the agent reads, which tools give it feedback, the project pattern it follows, and where the details
are. Load the other files from the index (section 7) when a task needs them.

Everything here runs from the command line without a PLC. The language server and the Python test run need no AX
licence. The real compiler (`apax build`, `apax test`) and the PLC stay the final word.

## 1. The loop

```
 read the reference --> write / edit ST --> language server --> unit tests --> static checks --> build / PLC
                              ^                    | errors        | failures      | warnings        (you)
                              +--------------------+---------------+---------------+
```

The agent never reports "done" from reading its own code. A change is finished when each level that can run
without the user has passed, and the report says which levels did **not** run (the build, the PLC).

| Level | Tool | Needs | Answers |
|---|---|---|---|
| 0 | the references (section 2) | nothing | what the language and the libraries allow |
| 1 | AX language server (`tools/st_lsp.py`) | nothing | does the compiler front end accept it |
| 2 | AxUnit tests (`tools/st_sim_tests.py`, `apax test`) | nothing / licence | does the logic do what the tests say |
| 3 | workspace checks (`tools/st_sim.py --check`, `tools/test_*.py`) | nothing | rules, shared vectors, size limits |
| 4 | `apax build` | licence | the real code generation |
| 5 | PLC / PLCSIM and a monitor file | the user | timing, hardware blocks, the network, the plant |

## 2. References: read before writing

| Need | Source |
|---|---|
| The language | Siemens AX ST language reference (link in `AGENTS.md`). AX ST follows IEC 61131-3:2013 with documented AX restrictions: prefer the AX documentation over generic PLC ST habits |
| Conventions in this workspace | `docs/st-coding-guide.md` |
| Design rules (architecture, classes, cyclic execution, errors, testing; rule IDs) | `docs/ax-design-guide.md` |
| Standard library idioms | `docs/ax-st-standard-library-best-practices.md` |
| What running on a PLC taught | `docs/lessons-learned.md` |
| Commands, dependency repair | `docs/development-workflow.md`, `docs/workspace.md` |
| The layout and facts of the repository | `docs/project-notes.md` |

Rules from the references that cause most compile errors: ST is **case-insensitive** (a local or parameter must not
differ from a field only by case), `at` / `type` and other keywords are reserved, no implicit narrowing between
integer types, typed literals (`REAL#1.0`, `UDINT#0`), a class cannot be declared in `VAR_TEMP`, a class lists every
interface it implements, private methods are called as `THIS.Method()`.

## 3. The language server

`tools/st_lsp.py` starts the language server AX Code uses and speaks LSP to it, so the agent gets the compiler's
diagnostics and can ask questions without an editor.

```powershell
python tools/st_lsp.py --project libs/axdev-math check libs/axdev-math --errors   # one project
python tools/st_lsp.py check --workspace                                           # all projects
python tools/st_lsp.py check --draft libs/x/src/a.st=C:/tmp/a_draft.st             # a draft, before saving
python tools/st_lsp.py hover      FILE LINE COL     # type or signature at a position (1-based)
python tools/st_lsp.py complete   FILE LINE COL     # members after "obj."
python tools/st_lsp.py definition FILE LINE COL     # where a name is declared
python tools/st_lsp.py symbols    NAME              # find a POU by name
python tools/st_lsp.py tests                        # the AxUnit tests it found
```

How the agent uses it:

- **Check after every edit** of the touched project; `0 error(s)` is the gate to the next level. Fix the first error
  first, later ones are often echoes.
- **Ask, do not guess.** Before using an API it does not know (a Siemens block, `System.Serialization`, a workspace
  library class) it uses `hover`, `complete`, `definition` or `symbols`. A wrong guess at a Siemens signature is the
  commonest reason AX ST does not compile.
- **Drafts** (`--draft`) try a risky rewrite without saving it.
- **Library changes**: a project sees the *installed* copy of a workspace library. After changing a library run
  `python tools/apax_deps.py offline <dependent projects>` (or `apax install`), then check the dependents;
  `apax_deps.py status` shows which are stale.
- It is necessary, **not sufficient**: it cannot see wrong logic, and some mistakes compile silently (for example a
  local that shadows a field by case). That is what the tests are for.

## 4. Unit tests

AxUnit tests live in `test/*.st` (`{TestFixture}` class, `{Test}` methods, `AxUnit.Assert.Equal`). Two ways to run:

```powershell
apax test                                              # in a project: the real compiler and runner (licence)
python tools/st_sim_tests.py [projects]                # the same files in Python, no licence; each project with
                                                       # its src, test and the src of the libraries it depends on
python tools/test_st_sim.py                            # the Python interpreter's own tests
```

How the agent works with them:

1. **Test first for behaviour with a contract**: write the test from the specification, see it fail, then write the
   code. Take expected values from outside the code under test (a standard, a captured frame, a golden file).
2. **Test against a double, not the hardware**: put an interface (`I...`) between the logic and the hardware or
   network block, and give the tests a test double that injects input and records output.
3. **One instance per test.** A fixture field shared between tests makes them order-dependent (the workspace lint
   `Check.SharedFixture` flags it). Give each test its own rig object.
4. **Mutate to trust the tests**: after a feature, break the code on purpose (a constant, a removed reset, a skipped
   counter) and confirm a test fails. A test that cannot fail proves nothing.
5. **Run the neighbours**: after a library change run the whole workspace (`python tools/st_sim_tests.py`), and
   report the total; name failures that existed before instead of hiding them.
6. **Know the limits**: the Python run models the Siemens blocks. It does not show real block timing, scan cost,
   CPU memory, the network, or code generation.

## 5. The project pattern

What the agent follows in this workspace (details in `docs/workspace.md`, `docs/architecture-plan.md`):

- **Layout**: `libs/` reusable libraries (source libraries, namespace per library), `apps/` applications, `tests/`
  integration and demo programs, `tools/` the Python tools, `docs/` design and guides.
- **Layering**: transport / framing / protocol / data mapping / application each in its own class behind an
  interface; the application owns no hardware block directly, so it is testable with a double.
- **Generated code**: a tool generates it (for example robotnode's `st_export.py` makes `plc.st`); never edit it by
  hand, regenerate it. Share test vectors with the other side of a protocol (a golden file) so both sides fail
  together when the wire format changes.
- **Cyclic programs**: call the library every scan, no blocking loops (bound every `WHILE`), state machines with a
  fault code that says why something is not running.
- **Observability**: counters and timing statistics in the library, a monitor file (`monitor/*.mon`) listing them.
  A feature that adds a counter adds its row.
- **Errors**: return a status or count it; never fail silently. Counters for everything that is dropped.
- **Documentation**: a README per library, a design note per non-trivial subsystem, the lesson learned in
  `docs/lessons-learned.md` when a mistake cost time.

## 6. Working rules for the agent

- Read the reference before using an unfamiliar construct; use the language server to confirm.
- Small steps: edit, check, test, repeat. No stack of unchecked edits.
- Edit only what the task needs. Generated files are regenerated, not edited.
- Anything that loads to a target (`apax load`, `apax run load`, `apax run play`) changes real hardware or a
  simulator: ask the user to run it; do not run it. Do not use licence workarounds.
- Do not push or commit unless asked. Stage only the files you changed.
- Report honestly: what ran, the counts, what did not run, what is only modelled.
- When handing over, give the exact commands and say which monitor rows to paste back and what they should show.

## 7. Index

| File | Content |
|---|---|
| `docs/st-tools-guide.md` | How to use the language-server tools (plugin, MCP, command line, audit, Linux host) |
| [tcp-fieldbus-case-study.md](tcp-fieldbus-case-study.md) | A worked example: the TCP library and fieldbus client built with this loop (tests, mutations, what the PLC showed) |
| `AGENTS.md` | Generic rules for agents in any AX project; links to the language reference |
| `docs/st-coding-guide.md`, `docs/ax-design-guide.md`, `docs/ax-st-standard-library-best-practices.md` | ST conventions, design rules, library idioms |
| `docs/development-workflow.md`, `docs/workspace.md`, `docs/testing.md` | Commands, workspace and dependencies, test levels |
| `docs/lessons-learned.md` | Rules learned from running on the PLC |
| `docs/design/tcp-fieldbus-architecture.md` | The TCP / fieldbus design, evaluation and roadmap |
| `tools/st_lsp.py`, `tools/st_sim_tests.py`, `tools/apax_deps.py` | The tools (each has its usage in its docstring) |
