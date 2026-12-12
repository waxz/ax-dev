# Using the ST language-server tools: a guide for programmers and coding agents

The AX ST language server (the one AX Code runs: the compiler's front end, no build, no licence, no PLC) is available
here in four forms. This page says which one to use, how to set it up, what to ask it, and what its answers do and
do not prove. For the setup of the server itself see [development-workflow.md](development-workflow.md) section 5;
for a Linux host see [st-language-server-linux.md](st-language-server-linux.md); for the whole agent workflow see
[tests/plant-demo/docs/agentic-programming.md](../tests/plant-demo/docs/agentic-programming.md).

## 1. Which tool

| You are | Use | Why |
|---|---|---|
| a coding agent in Claude Code | the **plugin** (`.claude/skills/st-lsp/`) and/or the **MCP server** (`tools/st_mcp.py`) | warm server, answers in milliseconds, drafts before writing |
| a coding agent elsewhere (any MCP client) | the **MCP server** | standard MCP over stdio |
| a programmer in a terminal or a script | **`tools/st_lsp.py`** | one command, no setup beyond `apax install` |
| a reviewer or maintainer | **`tools/st_audit.py`** | every diagnostic and every unreferenced declaration of the workspace |
| on a Linux machine without apax | **`tools/ls_remote.py`** to copy the workspace, then any of the above there | no registry, no licence |

All of them need the projects installed (`apax install`, or `python tools/apax_deps.py offline <project>` without the
registry). A project without `.apax/packages/@ax/st-ls-*` has no server to start.

## 2. Setup

Run from the workspace root.

```powershell
# the command line: nothing to set up
python tools/st_lsp.py --project libs/axdev-math check libs/axdev-math --errors

# MCP server for Claude Code (once)
claude mcp add st -- python tools/st_mcp.py

# any other MCP client: "command": "python", "args": ["<workspace>/tools/st_mcp.py"]
```

The **plugin** needs nothing added: Claude Code loads `.claude/skills/st-lsp/` when it starts in the workspace root and
the folder is trusted (`st-lsp@skills-dir` in `/plugin`), or start it with
`claude --plugin-dir .claude/skills/st-lsp`. It runs `tools/st_ls_router.py`, which starts one `st-ls` per project the
first time a file of that project is used (a few seconds), then keeps it warm.

Another workspace than the one holding the tools: set `ST_LS_WORKSPACE=<path>`.

## 3. The MCP tools

Files are relative to the workspace or absolute, `.st` only. Lines and columns are **1-based**, as the editor shows
them. `text` is optional: the file's unsaved content, used in its place (the file on disk is never touched).

| Tool | Arguments | Returns |
|---|---|---|
| `st_check` | `file`, `text?` | errors and warnings (the stricter warnings of `apax verify` count as errors) |
| `st_hover` | `file`, `line`, `column`, `text?` | type, signature, documentation of the name there |
| `st_complete` | `file`, `line`, `column`, `text?`, `limit?` | what may follow there (the members after `x.`) |
| `st_signature` | `file`, `line`, `column`, `text?` | the parameters of the call there |
| `st_definition` | `file`, `line`, `column` | where it is declared |
| `st_references` | `file`, `line`, `column` | every use, the declaration included |
| `st_rename` | `file`, `line`, `column`, `new_name` | the edits a rename would make across files: **a preview, nothing is written** |
| `st_outline` | `file` | the file's declarations |
| `st_symbols` | `query`, `project?`, `limit?` | declarations by name across the projects whose servers run (`project`: start that one's first, e.g. `libs/axdev-logistics`) |

The server publishes diagnostics only when they change, and a clean file publishes none, so silence is ambiguous.
`st_check` handles it: it shows the server a known error first, then the real text, and reports the second result.
It takes about 0.6 s on a warm server; hover, definition and references 2 to 40 ms; completion about 130 ms; rename
about 60 ms.

## 4. How a coding agent should use them

1. **Check a draft before writing it.** Compose the new file text, call `st_check` with `text`, read the diagnostics,
   fix, and only then write the file. A rejected draft costs nothing.
2. **Check after every edit.** `st_check` on the file you changed (and on the files that call it). `0 errors` is the
   gate to running the unit tests.
3. **Ask, do not guess an API.** Before using a Siemens block, a `System.*` function or a workspace library class:
   `st_hover` on a name that already uses it, `st_complete` after `obj.` for the members, `st_signature` inside the
   call for the parameters, `st_symbols` to find where a type lives.
4. **Look before changing a declaration.** `st_references` lists what a change touches; `st_rename` previews the
   edits. Apply them yourself with your own edit tool.
5. **Read the diagnostic, then fix the first error first.** Later errors are often echoes of the first.
6. **After changing a library**, refresh the installed copies the dependents see:
   `python tools/apax_deps.py offline <dependent projects>`. Otherwise `st_check` on a dependent project reads the old
   library. (`apax_deps.py status` lists the stale ones.)
7. **Then run the tests.** The server is the compiler's front end: it does not run code
   (`python tools/st_sim_tests.py <project>`; see [testing.md](testing.md)). Say in the report what ran and what did not.

### Draft pattern

```
st_check(file="libs/axdev-fieldbus/src/fieldbus_client.st", text="<the whole new file text>")
-> {"errors": 1, "diagnostics": [{"at": "libs/.../fieldbus_client.st:212:17", "severity": "error", "message": "..."}]}
```

### What it will not tell you

It does not catch wrong logic, and some mistakes compile silently: ST is case-insensitive, so a local `fault` that
shadows the field `Fault` takes the assignment with no diagnostic. It does not show scan-time cost, the real
Siemens blocks' timing, or the real code generation. `apax build` / `apax test` and the PLC stay the final word.

## 5. Programmers: the command line

```powershell
python tools/st_lsp.py check --workspace                                 # every project
python tools/st_lsp.py --project libs/axdev-math check libs/axdev-math --errors
python tools/st_lsp.py check --draft libs/x/src/a.st=C:/tmp/a_draft.st   # a draft as if it were that file
python tools/st_lsp.py hover      FILE LINE COL
python tools/st_lsp.py complete    FILE LINE COL
python tools/st_lsp.py definition  FILE LINE COL
python tools/st_lsp.py symbols    TcpClient
python tools/st_lsp.py tests                                             # the AxUnit tests it found
```

Each call starts a new server (about 4 s for a check, 14 s for a hover): fine for scripts and `apax verify`, slow for
interactive use; the plugin or MCP server is warm. `check` exits 1 on errors.

In an editor, AX Code runs the same server itself: the Problems view is the same result.

## 6. Reviewers: the audit

```powershell
python tools/st_audit.py                                    # the workspace: a text report (about 1.5 minutes)
python tools/st_audit.py --project libs/axdev-math --project apps/warehouse-line
python tools/st_audit.py --no-references                    # diagnostics only (about 25 s)
python tools/st_audit.py --markdown audit.md --json audit.json
python tools/st_audit.py --strict                           # exit 1 on warnings or unreferenced code too
```

Two passes: every diagnostic of every project (errors to hints), then every type, class, interface, function, program
and method asked for its references. A declaration nothing refers to is sorted as *unreferenced*, *used only by tests*,
*by another project*, *test code*, *interface / override* or *configuration*. Declarations kept on purpose go in
`tools/st_audit.ignore`, one pattern per line, matched against `FILE::CONTAINER.NAME` (`#` starts a comment).
*Unreferenced* is a question for the author, not a deletion order: a library's API that no app uses yet is legitimate.

## 7. A Linux host (no apax, no licence)

```powershell
python tools/ls_remote.py push w1                  # to ~/dev/ax_dev on host w1 (a name from ~/.ssh/config)
python tools/ls_remote.py push w1 --no-packages    # later: the sources only
```

It copies the workspace files, the packages the server reads and each project's `.apax` manifest. The host needs
Python 3 and a .NET runtime of version 8 or newer. Then run any tool there, for example
`ssh w1 'cd ~/dev/ax_dev && python3 tools/st_lsp.py check --workspace'`. Details, and the Claude Code plugin on Linux:
[st-language-server-linux.md](st-language-server-linux.md). Review `git ls-files -co --exclude-standard` first: untracked
files that are not ignored are copied too, and `--git` copies the whole `.git`.

## 8. Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `no language server in .../@ax` | project not installed | `apax install` or `python tools/apax_deps.py offline <project>` |
| a dependent project does not see a library change | it reads its installed copy | `apax_deps.py offline <dependent>` (and let the router restart: it does on the next use) |
| first call takes seconds, later ones milliseconds | the project's server is starting | wait; it stays warm |
| `st_check` reports `no diagnostics from the server in 30 s` | server busy or crashed | call again; the router restarts a gone server |
| positions off by one | 0-based numbers passed | the tools take 1-based line and column |
| answers about another project's file are stale | the file is open in a stale server | the router restarts servers of projects that use a changed library at their next use; call again |
| clean file but the build fails | the front end is not the code generator | run `apax build` (needs the licence) |
| a warning counted as an error | `st_lsp.STRICT`: the warnings `apax verify` counts | fix it, as `apax verify` would fail |

## 9. Files

| File | Role |
|---|---|
| `tools/st_lsp.py` | the command line; also the shared code that starts a server |
| `tools/st_ls_router.py` | one LSP endpoint for the workspace, one `st-ls` per project behind it |
| `tools/st_mcp.py` | the router as MCP tools |
| `tools/st_audit.py` | the audit |
| `tools/ls_remote.py` | copy the workspace to a Linux host |
| `.claude/skills/st-lsp/` | the Claude Code plugin definition |
| `tools/test_st_lsp.py`, `test_st_ls_router.py`, `test_st_mcp.py`, `test_st_audit.py`, `test_ls_remote.py` | their tests (`python tools/<name>.py`) |
