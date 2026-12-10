# The AX ST language server on Ubuntu, and as a Claude Code plugin (Windows and Linux)

The ST language server is the one AX Code runs: the compiler's front end
(parsing, names, types, AX rules), with no build, no licence and no PLC. On
Windows it is `st-ls.exe` from each project's
`.apax/packages/@ax/st-ls-win-x64` ([development-workflow.md](development-workflow.md)
section 5). This page is how to run the same server on Ubuntu, and how it
becomes a Claude Code plugin and MCP server there.

Tested on 2026-12-06 on host `w1`: Ubuntu 26.04, x86-64, Ubuntu's
`dotnet-runtime-10.0` (10.0.15), Python 3.14, st-ls 11.4.57.

## 1. What runs on Linux

| Fact | Where it comes from |
|---|---|
| The server is a .NET 8 program (framework-dependent: the runtime is not bundled) | `bin/st-ls.runtimeconfig.json`: `net8.0`, `Microsoft.NETCore.App 8.0.0` |
| Siemens publishes a Linux build, `@ax/st-ls-linux-x64` (`bin/st-ls`) | `@ax/st-ls`'s `apax.yml`: optional dependencies `st-ls-win-x64` and `st-ls-linux-x64`; apax installs the one for its OS |
| The Windows build is portable IL: no native Windows library | `bin/st-ls.deps.json`: no `native` / `runtimeTargets` entries |
| It runs on .NET 10 when told to roll forward | `dotnet --roll-forward Major st-ls.dll` (tested) |
| `apax-lock.json` here has no resolved Linux entry | the lock was made on Windows: it names `st-ls-linux-x64` but has no download URL or integrity for it |

So there are two ways:

| Way | Needs | Use it for |
|---|---|---|
| **A. Copy from Windows** (`tools/ls_remote.py`) | on Ubuntu: Python 3 and a .NET runtime >= 8; no apax, no registry, no licence | a Linux box or agent sandbox next to a Windows workstation that has the workspace installed |
| **B. apax on Ubuntu** | Node, the apax CLI, a Siemens registry login, .NET 8 runtime | a Linux machine that owns its own installation; apax adds the Linux entries to the lock |

Not a way: WSL calling the Windows `st-ls.exe` through interop. The server
then sees Windows paths while the Linux tools send Linux ones.

## 2. Way A: copy the workspace from Windows

On the Ubuntu machine, once:

```bash
sudo apt install dotnet-runtime-10.0      # or any .NET runtime >= 8
sudo apt install python-is-python3        # only if `python` is missing (the plugin calls `python`)
```

On Windows, in the workspace root (the projects installed with
`apax install`; the host is a name from `~/.ssh/config`, key login):

```powershell
python tools/ls_remote.py push w1                  # to ~/dev/ax_dev on w1
python tools/ls_remote.py push w1 --no-packages    # later: sources only, the packages are there
```

It copies:

- the workspace's files (git: tracked and untracked, not ignored), plus
  every project's `apax-lock.json`; no `.apax`;
- from `~/.apax/packages`, every package a project links to, into
  `~/.apax/packages` on the host:
  - in full: the libraries (`type: lib`), the catalogs, `st-ls`,
    `st-ls-win-x64` and the AxUnit plugin `axunitst-ls-contrib`;
  - the rest as a stub (`apax.yml`, `package.json` only), so every link
    resolves: compilers, targets, hardware, monitor and trace tools, which
    are Windows binaries the language server never reads;
  - for this workspace: 100 packages, 59 in full, 35 MB (the whole cache is
    2.7 GB);
- a manifest of each project's `.apax`. On the host,
  `python3 tools/ls_remote.py apply` (run by `push`) rebuilds each
  `.apax`: the links as symlinks into `~/.apax/packages`, `dependencies.json`
  with its paths moved to the new root.

`tools/st_lsp.py` (`server_launch`) then starts the server there: the
build for the OS if installed (`st-ls-linux-x64/bin/st-ls`), else
`dotnet --roll-forward Major .../st-ls-win-x64/bin/st-ls.dll`. Every tool
runs unchanged:

```bash
cd ~/dev/ax_dev
python3 tools/st_lsp.py check --workspace
python3 tools/st_lsp.py hover libs/axdev-logistics/src/line/train.st 12 9
python3 tools/st_audit.py --project libs/axdev-math
```

Results on `w1`:

| Check | Result |
|---|---|
| `initialize`, one file with an undeclared name | answered in 0.9 s; `Core.UnresolvedName` in 0.7 s; hover `Twice : INT` |
| `st_lsp.py check --workspace` (12 projects, cold) | 0 errors, 7 warnings, 49 s |
| `test_st_lsp.py`, `test_st_ls_router.py`, `test_st_mcp.py`, `test_st_audit.py` | 17 of 17 pass |

Known difference: Windows reports one more warning, the AxUnit hint
`AxUnit.NoImplForTarget` for `IEC.TON` in
`libs/axdev-sim-exchange/src/foxglove_reporter.st`. It comes from the AxUnit
plugin, not the compiler front end; the same hint for the other files does
appear on Linux. Not found yet: not the stub packages, not the lock.

Edits: `push` copies one way. Edit on Windows and push again (seconds with
`--no-packages`), or work on the host and bring the files back with git or
`scp`. A file added to a library needs `push` (its `.apax` file list is
rebuilt there).

## 3. Way B: apax on Ubuntu

Not tried here (it needs your registry login):

1. Node (`sudo apt install nodejs`) and the apax CLI from the Siemens
   registry, logged in as you (`apax login`).
2. The .NET 8 runtime (Microsoft's packages, or `dotnet-runtime-10.0` and
   `DOTNET_ROLL_FORWARD=Major` for `bin/st-ls`).
3. `apax install` in each project. It downloads `st-ls-linux-x64` and the
   other Linux builds and adds their entries to `apax-lock.json`; commit the
   lock so Windows and Linux agree.
4. The same tools: `server_launch` picks `st-ls-linux-x64/bin/st-ls`.

## 4. As a Claude Code plugin (Windows and Linux)

The plugin is `.claude/skills/st-lsp/` in the workspace, one folder for
both systems:

```
.claude/skills/st-lsp/
  .claude-plugin/plugin.json     name, description, version
  .lsp.json                      the server: command, args, env, file extensions
```

`.lsp.json`:

```json
{
  "st": {
    "command": "python",
    "args": ["-c", "import os, runpy, sys; p = os.environ['ST_LS_ROUTER']; sys.argv = [p]; runpy.run_path(p, run_name='__main__')"],
    "env": {
      "ST_LS_ROUTER": "${CLAUDE_PROJECT_DIR}/tools/st_ls_router.py",
      "ST_LS_WORKSPACE": "${CLAUDE_PROJECT_DIR}"
    },
    "extensionToLanguage": { ".st": "st" },
    "workspaceFolder": "${CLAUDE_PROJECT_DIR}",
    "startupTimeout": 60000,
    "requestTimeout": 120000,
    "restartOnCrash": true,
    "maxRestarts": 3
  }
}
```

Why it is shaped this way:

- **One server for the workspace.** Claude Code runs one server per
  language; the AX server works per apax project. `tools/st_ls_router.py`
  is that one server: it starts a warm `st-ls` per project on first use,
  routes each file to its project's, and announces files changed on disk
  (a generator, git) before answering; a changed library restarts the
  servers of the projects that use it.
- **Not `apax st-ls`.** apax prints signature notices on stdout, which
  break the protocol: the router starts the server itself
  (`st_lsp.server_command`).
- **The path through `env`.** `${CLAUDE_PROJECT_DIR}` is substituted in
  `env`; the `-c` stub reads it from there, so the same file works on
  Windows and Linux.
- **`python`, not `python3`.** `.lsp.json` has no per-OS command, and
  the command is looked up on PATH. On Windows `python3` is only the Store
  placeholder (it prints "Python was not found"); on Ubuntu `python` comes
  with `python-is-python3`. So the one command is `python`.

What it gives: diagnostics after every `.st` edit, and the `LSP` tool
(definition, references, hover, symbols) without building. The plugin is
the same on both systems; the router's `server_launch` picks the server:
`st-ls.exe` on Windows, `dotnet ... st-ls.dll` on Linux.

**Needs:**

| | Windows | Ubuntu |
|---|---|---|
| `python` on PATH (Python 3) | a python.org install, ahead of `WindowsApps` on PATH | `sudo apt install python-is-python3` |
| the projects installed | `apax install` per project | `ls_remote.py push` (section 2) or `apax install` |
| .NET | none extra (the Windows build) | a runtime >= 8 (`dotnet-runtime-10.0`) |

`ls_remote.py push` checks the host for `dotnet` and `python` and warns.

**Loading:**

- **Automatically:** start Claude Code with the workspace root as its
  folder (CLI, desktop app, or a desktop session over SSH with the host's
  copy as its folder) and accept the workspace trust dialog. A folder under
  `.claude/skills/<name>/` with `.claude-plugin/plugin.json` is loaded in
  place; `/plugin` lists it as `st-lsp@skills-dir`. Only the session's own
  folder is searched, not its parents.
- **For one run** (also headless, where the trust dialog does not apply):
  `claude --plugin-dir .claude/skills/st-lsp`.

**Check it** with one short headless run from the workspace root:

```bash
claude -p --plugin-dir .claude/skills/st-lsp --allowedTools LSP --debug-file lsp.log   "Use the LSP tool (operation hover) on file libs/axdev-logistics/src/line/train.st at line 99, character 21. Reply with the hover text."
```

Tested 2026-12-06, the same answer on both: `STRUCT AxDev.Logistics.Line.SlotTrain`
and its doc comment.

| Where | Claude Code | Log |
|---|---|---|
| Windows 11 | 2.1.302 | server started, hover answered, diagnostics received, clean shutdown |
| Ubuntu 26.04 (`w1`) | 2.1.335 (the copy the desktop app installs for SSH sessions) | `LSP server instance started: plugin:st-lsp:st`; hover in 2.7 s (a cold project) |

The automatic loading (trust dialog, `@skills-dir`) was not exercised by
these headless runs; check `/plugin` in the first interactive session.

## 5. A desktop session connected to the host

With the Claude desktop app on the Windows PC and a session connected to
the Linux host over SSH, Claude Code runs on the host: it reads and edits
the host's copy, and the plugin starts the router, and through it the
server, on the host. Everything in sections 2 and 4 applies there; nothing
runs the server on the PC.

Set up once, from the PC:

```powershell
python tools/ls_remote.py push w1 --git
```

`--git` also copies the repository (`.git`, ~4 MB): the host's copy is on
the same branch and commit with the same uncommitted changes
(`core.autocrlf input` there, so files checked out with CRLF on Windows
compare clean). The manifest file is kept out of `git status`
(`.git/info/exclude`).

In the session, open the folder `~/dev/ax_dev` (the workspace root, so
`${CLAUDE_PROJECT_DIR}` is it). What works there:

| Works on the host | Not there |
|---|---|
| the plugin: diagnostics after each `.st` edit, the LSP tool | `apax build` / `apax test` / `apax verify` (no apax): run their Python steps directly |
| `tools/st_lsp.py`, `st_mcp.py`, `st_audit.py` | the simulator, PLCSIM, a PLC |
| `tools/st_sim_tests.py`, `test_frame_limits.py` and the other Python checks | |

From then on the host's copy is a repository of its own: `push` refuses to
overwrite it (`--force` does, losing the work there). Sync with git, the
host's work to the PC and back:

```powershell
# the host's commits, on the PC
git fetch w1:dev/ax_dev pilot-data-functions
git merge FETCH_HEAD

# the PC's commits, to the host: to a branch there, merged there
git push w1:dev/ax_dev HEAD:refs/heads/from-pc
```

```bash
# in the session (on the host)
git merge from-pc
```

Commit before syncing: git moves commits, not uncommitted edits. After a
new `.st` file in a library, or a changed library `apax.yml`, run
`python3 tools/ls_remote.py apply` on the host (its `.apax` file lists),
then restart the session's language server.

## 6. As an MCP server

For any MCP client (Claude Code included), from the workspace root:

```bash
claude mcp add st -- python3 tools/st_mcp.py
```

Tools: `st_check` (a file, or a draft before it is written), `st_hover`,
`st_complete`, `st_signature`, `st_definition`, `st_references`,
`st_rename` (a preview), `st_outline`, `st_symbols`; positions 1-based.
It runs the same router (`test_st_mcp.py` passes on `w1`).

## 7. Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `no language server in .../.apax/packages/@ax` | the project's `.apax` is missing | `ls_remote.py push` (way A) or `apax install` (way B) |
| `You must install or update .NET to run this application` | no runtime >= 8, or no roll forward | install `dotnet-runtime-10.0`; `server_launch` passes `--roll-forward Major` |
| the plugin never starts: `Executable not found in $PATH: "python"` (`--debug-file` log, `/plugin` Errors) | no `python` | Ubuntu: `sudo apt install python-is-python3`; Windows: a python.org install ahead of `WindowsApps` on PATH |
| `Invalid LSP server config for ".lsp.json"` | a key `.lsp.json` does not allow | the whole file is skipped: remove the key |
| `/plugin` does not list `st-lsp@skills-dir` | the session's folder is not the workspace root, or it is not trusted | open the root; accept the trust dialog (or `--plugin-dir`) |
| a new `.st` file is not analysed | its project's `.apax` file list is old | push again (way A) / re-install (way B), then restart the server |
| a result differs from Windows | the host's copy is older | push again, or sync with git (section 5) |
| `push` refuses: "is a git repository" | the host's copy was pushed with `--git` | sync with git (section 5); `--force` overwrites the work there |

`apax build` / `apax test` remain the final word, on Windows: this is the
analysis, not the compiler's code generation.
