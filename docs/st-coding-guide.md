# SIMATIC AX Structured Text (ST) Coding Guide

Reference for writing `.st` code in this project. AX targets IEC 61131-3:2013 but
**does not implement the full standard** — Siemens documents AX-specific support
and restrictions, and this guide follows the documented AX behavior over generic
PLC-ST assumptions.

Canonical source: [SIMATIC AX Structured Text Language Reference (v11.3.55)](https://docs.industrial-operations-x.siemens.cloud/r/en-us/ax/st-docs/11.3.55/structured-text-language-reference).
When in doubt, check that doc rather than generic IEC 61131-3 material — see [AGENTS.md](../AGENTS.md).
For how to use the *standard library* well (not the language itself), see
[ax-st-standard-library-best-practices.md](ax-st-standard-library-best-practices.md).

## 1. File & Program Structure

A `.st` file typically contains, top to bottom:

```st
USING Siemens.Simatic.Communication.OUC;
USING System;
USING System.Serialization;

NAMESPACE AxDev.Communication

    TYPE
        ...
    END_TYPE

    FUNCTION HelperFunction : DINT
        ...
    END_FUNCTION

    CLASS SomeClass
        ...
    END_CLASS

END_NAMESPACE

CONFIGURATION PLC_1
    ...
END_CONFIGURATION

PROGRAM MainProgram
    ...
END_PROGRAM
```

- `USING` directives go at the top of the file, one namespace per line, before any
  `NAMESPACE` block.
- Library/namespace-scoped code (types, functions, classes, interfaces) lives inside
  `NAMESPACE ... END_NAMESPACE`. `CONFIGURATION` and `PROGRAM` are declared at file
  scope, outside any namespace.
- Preferred POU order within a namespace: `TYPE` → helper `FUNCTION`s → `CLASS`
  implementations, matching [AGENTS.md](../AGENTS.md).

### CONFIGURATION / TASK / PROGRAM

```st
CONFIGURATION PLC_1
    TASK Main_machine(Interval := T#10ms, Priority := 1);
    PROGRAM P1 WITH Main_machine : Machine;

    VAR_GLOBAL
        MI_staion_1 : AxDev.WarehouseLine.Io.Station_1_Input;
    END_VAR
END_CONFIGURATION
```

- `TASK` declares a cyclic task with `Interval` (a `TIME` literal) and `Priority`.
- `PROGRAM <name> WITH <task> : <program_type>;` binds a program instance to a task.
- Global variables shared across programs go in `VAR_GLOBAL` inside `CONFIGURATION`.

## 2. Namespaces

```st
NAMESPACE AxDev.Schedule
    ...
END_NAMESPACE
```

- One tree, `AxDev`: `AxDev.<Library>` (`AxDev.Types`, `AxDev.Math`, ...),
  `AxDev.WarehouseLine` (the application), `AxDev.Tests.<Name>` (integration
  tests), `<namespace>.Tests` (unit tests). Namespaces can nest and can be
  reopened across files.
- Reference members fully qualified (`AxDev.Schedule.Pwm`) or bring a namespace
  into scope with `USING <namespace>;` - in every file that needs it.
- Names are case-insensitive, and a name is looked up in the enclosing
  namespaces first: inside `AxDev.*`, `Math.Abs` means `AxDev.Math.Abs`, not
  `System.Math.Abs`. Write `USING System.Math;` and `ABS(...)`, or qualify fully.

## 3. POUs (Program Organization Units)

| POU | Use for |
|---|---|
| `FUNCTION` | Stateless, single-return helper logic (no internal state across calls) |
| `CLASS` | Stateful objects with methods, access modifiers, inheritance — preferred in this project over `FUNCTION_BLOCK` for anything with behavior |
| `FUNCTION_BLOCK` | Classic IEC instance blocks (used mainly for platform-provided blocks like `IEC.TON`) |
| `INTERFACE` | Contracts implemented by classes (e.g. `ITopicReceiveSink`) |
| `PROGRAM` | Cyclic entry point bound to a `TASK` |
| `CONFIGURATION` | Hardware/task/program wiring, global variables |

### FUNCTION

```st
FUNCTION TcpBlockMove
    VAR_IN_OUT
        source : ARRAY[*] OF BYTE;
        dest : ARRAY[*] OF BYTE;
    END_VAR
    VAR_INPUT
        srcOffset : UDINT;
        dstOffset : UDINT;
        count : UDINT;
    END_VAR
    VAR_TEMP
        I : UDINT;
    END_VAR

    IF count = UDINT#0 THEN
        RETURN;
    END_IF;
    ...
END_FUNCTION
```

A `FUNCTION` with a return value declares its type after the name
(`FUNCTION Name : DINT`) and assigns the return by writing to the function's own
name (see `TcpBlockMove` above has no return; `GetNanoS` below does):

```st
FUNCTION GetNanoS : LINT
    GetNanoS := TO_LINT(GetOperatingTime());
END_FUNCTION
```

### CLASS

```st
CLASS TcpClient
    VAR CONSTANT
        MAX_SEND_LENGTH : UINT := UINT#4110;
    END_VAR

    VAR PUBLIC
        IsConnected : BOOL := FALSE;
    END_VAR

    VAR PRIVATE
        config : ConnectionConfiguration;
        sendTimer : IEC.TON;
    END_VAR

    METHOD PUBLIC Configure
        VAR_INPUT
            remotePort : UINT;
        END_VAR
        ...
    END_METHOD

    METHOD PUBLIC Run
        ...
    END_METHOD
END_CLASS
```

- Access modifiers on `VAR` blocks and `METHOD`s: `PUBLIC`, `PROTECTED`, `PRIVATE`,
  `INTERNAL` (default is `PRIVATE`-equivalent scoping — always be explicit).
- Use `EXTENDS BaseClass` for inheritance, `SUPER()` to call the base implementation,
  and `THIS` to disambiguate member access (used throughout `libs/axdev-database/src/vector.st`).
- A method with a return type is declared `METHOD PUBLIC Elapse : LINT` and assigns
  its result the same way as a function, by writing to the method's own name.
- `VAR_EXTERNAL` references a `VAR_GLOBAL` declared in a `CONFIGURATION`. Use it
  in PROGRAMs only (the I/O image); a library class that reads globals works
  only inside one CONFIGURATION and can't be tested alone - pass values in
  instead (`now_ns`, the I/O as parameters).

### INTERFACE

```st
INTERFACE IClock
    METHOD Name : INT
        VAR_INPUT
        END_VAR
    END_METHOD
END_INTERFACE
```

Implement with `CLASS Foo IMPLEMENTS IClock`.

## 4. Variable Sections

Declared inside `VAR ... END_VAR` blocks, scoped by keyword:

| Section | Meaning |
|---|---|
| `VAR` / `VAR PUBLIC` / `VAR PROTECTED` / `VAR PRIVATE` | Class/instance fields with access modifier |
| `VAR CONSTANT` | Compile-time constants |
| `VAR_INPUT` | Call-by-value input parameters |
| `VAR_OUTPUT` | Output parameters (assigned by the callee) |
| `VAR_IN_OUT` | Call-by-reference parameters (no copy; required for variable-length arrays) |
| `VAR_TEMP` | Scratch variables, reset every call/cycle, not persisted |
| `VAR_EXTERNAL` | Read-only reference to a `VAR_GLOBAL` |
| `VAR_GLOBAL` | Declared inside `CONFIGURATION`; visible to bound programs |
| `RETAIN` / `NON_RETAIN` | Modifiers controlling retentive memory behavior on a `VAR` block |

Multiple `VAR_TEMP` (and other) blocks may appear in one POU; keep related
declarations grouped rather than relying on that.

## 5. Elementary Data Types

| Type | Size | Notes |
|---|---|---|
| `BOOL` | 1 bit | default `FALSE` |
| `BYTE` / `WORD` / `DWORD` / `LWORD` | 8/16/32/64 bit | unsigned bit strings |
| `SINT` / `INT` / `DINT` / `LINT` | 8/16/32/64 bit | signed integers |
| `USINT` / `UINT` / `UDINT` / `ULINT` | 8/16/32/64 bit | unsigned integers |
| `REAL` / `LREAL` | 32/64 bit | floating point |
| `TIME` / `LTIME` | 64 bit | duration, ms / ns resolution |
| `DATE` / `LDATE` | 64 bit | calendar date |
| `TIME_OF_DAY` (`TOD`) / `LTIME_OF_DAY` (`LTOD`) | 64 bit | time of day |
| `DATE_AND_TIME` (`DT`) / `LDATE_AND_TIME` (`LDT`) | 64 bit | timestamp |
| `CHAR` / `WCHAR` | 8/16 bit | single character |
| `STRING` / `WSTRING` | variable | `STRING` up to 254 chars, `WSTRING` up to 16328 wide chars |

An unsuffixed decimal literal (e.g. `10`) is implicitly typed `INT`; an unsuffixed
float literal defaults to `LREAL`. **Prefer explicit typed literals** to avoid
implicit-conversion surprises — this is required by [AGENTS.md](../AGENTS.md).

## 6. Literals

### Numbers

```st
-1              // untyped decimal (INT)
16#FF           // untyped hex
8#377           // untyped octal
2#1111_1111     // untyped binary

UINT#0          // typed decimal
BYTE#16#FF      // typed hex
INT#8#17        // typed octal
SINT#2#101      // typed binary

REAL#-1.2E+34   // typed float
LREAL#12.34
```

### Date & Time

```st
TIME#2.2d0ms    T#2.2d0ms          // duration
DATE#2007-01-09  D#2007-01-09      // date
TIME_OF_DAY#13:10:02.01  TOD#13:10:02.01
DATE_AND_TIME#2007-01-09-09:43:00  DT#2007-01-09-09:43:00
```

`L`-prefixed variants (`LTIME#`, `LDATE#`, `LTOD#`, `LDT#`) target the 64-bit `L*`
types with finer (nanosecond) resolution.

### Strings

```st
myString : STRING := 'hello';
myWString : WSTRING := "hello";
```

Use `System.Strings` helpers for conversions per [AGENTS.md](../AGENTS.md) rather
than manual byte manipulation.

## 7. Arrays

### Fixed-size

```st
ReceiveBuffer : ARRAY [0..MAX_RECEIVE_LENGTH - UINT#1] OF BYTE;
matrix : ARRAY[0..3, 0..3] OF REAL;   // multi-dimensional
```

### Variable-length (`ARRAY[*]`)

Only legal in `VAR_INPUT` / `VAR_OUTPUT` / `VAR_IN_OUT` of methods/functions
(and `VAR_IN_OUT` of function blocks). Always passed by reference, no implicit copy:

```st
FUNCTION TcpBlockMove
    VAR_IN_OUT
        source : ARRAY[*] OF BYTE;
        dest : ARRAY[*] OF BYTE;
    END_VAR
    VAR_TEMP
        srcIdx : DINT;
    END_VAR

    srcIdx := LOWER_BOUND(source, 1) + TO_DINT(srcOffset);
    ...
END_FUNCTION
```

- `LOWER_BOUND(arr, dim)` / `UPPER_BOUND(arr, dim)` return `DINT` bounds for a given
  1-based dimension number — always use these instead of hardcoding `0` when working
  with `ARRAY[*]`, since the caller's actual bounds are not guaranteed.
  See `TcpBlockMove` in
  [libs/axdev-communication/src/tcp_client_lib.st](../libs/axdev-communication/src/tcp_client_lib.st) and
  `TcpStreamParser` in
  [libs/axdev-communication/src/tcp_stream_parser.st](../libs/axdev-communication/src/tcp_stream_parser.st) for
  real usage.
- Variable-length arrays cannot be assigned wholesale or given initializers.

## 8. Structured & Named Types

```st
TYPE
    ConnectionConfiguration : STRUCT
        HardwareID : UINT;
        ConnectionID : WORD;
        RemoteAddress : Siemens.Simatic.Communication.IPConfiguration.IPv4;
        RemotePort : UINT;
    END_STRUCT;
END_TYPE
```

- `STRUCT` types group fields; add relative addressing (`AT %...`) only when
  interoperating with fixed memory layouts — prefer plain structs otherwise.
- `ENUM` types get a default value of their first member unless stated otherwise.
- Reference types (`REF_TO`) hold a reference to another variable; must be
  initialized before dereferencing.

## 9. Operators, Calls & Expressions

- Standard arithmetic/comparison/logical operators apply (`+ - * / MOD`,
  `= <> < > <= >=`, `AND OR XOR NOT`), plus bit ops via functions (`SHL`, `SHR`,
  `AND`/`OR` on bit-string types as seen in `tcp_client_lib.st`).
- **Formal call** (named parameters, preferred for anything with more than 1-2
  params — matches this project's style):

  ```st
  connect(
      execute := ConnectExecute,
      connectionID := config.ConnectionID,
      done => ConnectDone,
      error => ConnectError,
      status => ConnectStatus
  );
  ```
  `:=` binds an input, `=>` binds an output.
- **Informal call** (positional) is allowed but avoid it for calls with several
  parameters — it hurts readability and this codebase consistently uses formal calls
  for FB/method invocations with outputs.
- `NAME_OF(x)` yields the identifier name of `x` as a string, useful for logging.

## 10. Statements

```st
IF cond THEN ... ELSIF cond2 THEN ... ELSE ... END_IF;

CASE selector OF
    0: ...
    1, 2: ...
    3..5: ...
    ELSE
        ...
END_CASE;

FOR I := UDINT#0 TO count - UDINT#1 DO
    ...
END_FOR;

FOR i := 0 TO 10 BY 2 DO ... END_FOR;

WHILE BufferLength >= HEADER_SIZE DO
    ...
END_WHILE;

REPEAT
    ...
UNTIL cond
END_REPEAT;
```

- `CASE` list elements (single values, comma-separated values, `low..high` ranges)
  must not overlap or repeat.
- `EXIT;` breaks the innermost loop, `CONTINUE;` skips to the next iteration,
  `RETURN;` exits the current POU early (used for early-out guard clauses, e.g. the
  `IF count = UDINT#0 THEN RETURN; END_IF;` pattern in `TcpBlockMove`).
- Every statement ends with `;`, including the last one before an `END_*` keyword.

## 11. Comments & Documentation

```st
// single-line comment
(* block comment *)
```

Use `//` for inline notes (this project's convention throughout `src/`). Reserve
comments for the *why* — a bit-layout note, a protocol constant, a known limitation
— not a restatement of the code.

## 12. Pragmas & Preprocessor

```st
{inline}
METHOD PUBLIC Fast ... END_METHOD

{mc7plus:force-inline}
{S7.extern}
```

Conditional compilation:

```st
{::ifdef SOME_SYMBOL}
    ...
{::elseif OTHER_SYMBOL}
    ...
{::else}
    ...
{::endif}
```

Also available: `{::ifndef SYMBOL}`. Use sparingly — prefer normal branching in ST
over conditional compilation unless the difference is target/platform-specific.

## 13. Project-Specific Conventions

These are conventions observed in this codebase, not language requirements — follow
them for consistency:

- **Cyclic-safe code**: no blocking calls or unbounded loops inside `PROGRAM` bodies
  or methods called every cycle (`Run`, `Execute`, `Update`). State machines built
  from `execute`/`busy`/`done`/`error` flags on communication blocks (see
  `TcpClient.Run` in
  [libs/axdev-communication/src/tcp_client_lib.st](../libs/axdev-communication/src/tcp_client_lib.st)) are
  the standard pattern for driving multi-cycle operations.
- **Typed literals everywhere**: `UINT#0`, `UDINT#1`, `BYTE#16#00`, `WORD#16#7000`,
  `T#1S` rather than bare numbers, to avoid implicit-conversion ambiguity.
  See [AGENTS.md](../AGENTS.md).
- **Guard clauses over deep nesting**: `IF NOT IsConfigured THEN RETURN; END_IF;`
  at the top of a method rather than wrapping the whole body in `IF IsConfigured
  THEN ... END_IF;`.
- **Manual byte parsing lives behind small helpers** (`TcpBlockMove`, `Deserialize`,
  a `MagicMatcher` class) rather than inline loops repeated at each call site — see
  `TcpStreamParser` in
  [libs/axdev-communication/src/tcp_stream_parser.st](../libs/axdev-communication/src/tcp_stream_parser.st).
- Prefer `System.Serialization` helpers for byte↔integer conversions and
  `System.Strings` helpers for string conversion instead of manual bit shifting,
  per [AGENTS.md](../AGENTS.md).
- Keep `TYPE` → `FUNCTION`s → `CLASS`es ordering within a namespace file; don't
  interleave unrelated POU kinds.
- **Separate the wire protocol from the transport.** `TcpClient`/`TcpStreamParser`
  ([tcp_client_lib.st](../libs/axdev-communication/src/tcp_client_lib.st),
  [tcp_stream_parser.st](../libs/axdev-communication/src/tcp_stream_parser.st)) have
  no framing knowledge of their own; a protocol supplies `Pack`/`TryExtract` through
  an `IFrameCodec` implementation (see `MagicFrameCodec` in
  [libs/axdev-sim-exchange/src/magic_frame_codec.st](../libs/axdev-sim-exchange/src/magic_frame_codec.st))
  wired in once via `TcpStreamParser.Configure(frameCodec := ...)`. Not every TCP
  peer frames messages the same way — a different protocol is a new `IFrameCodec`,
  not a change to the transport. Same `INTERFACE`/`IMPLEMENTS` mechanism as
  `ITopicReceiveSink`.
- **A library file must compile standalone.** Don't let a class in a "lib" file
  depend on a symbol only its *consuming* `CONFIGURATION`/`PROGRAM` file defines
  (`MagicMatcher` used to live in `tcp_client.st`, the program that used it, not the
  library it belonged next to), or on a same-named helper from an unrelated sibling
  library (`TcpStreamParser.Execute` used to call the `BlockMove` in
  `mqtt_client_lib.st` instead of its own file's `TcpBlockMove` — see the next bullet
  for why that mixup also mattered). Every file needs its own complete `USING` block
  for anything it calls directly; imports aren't inherited between files just because
  they compile into the same project.
- **Guard unsigned countdown loops against a zero count.**
  `FOR I := UDINT#0 TO count - UDINT#1 DO` underflows when `count = UDINT#0` —
  unsigned wraparound, not a negative range that quietly skips the loop — producing
  a ~4-billion-iteration loop that faults on real array bounds. `TcpBlockMove` guards
  with `IF count = UDINT#0 THEN RETURN; END_IF;`; the generic `BlockMove` in
  `mqtt_client_lib.st` doesn't, which is exactly why `TcpStreamParser` uses its own
  file's `TcpBlockMove` instead.
- **One source of truth for a protocol constant — and prove the logic actually reads
  it.** An earlier `MagicMatcher` declared `_marker_bytes` with decimal literals
  (`BYTE#12`, not hex `16#12`) that `Check()` never read — it compared against a
  separately hardcoded `TO_BYTE(16#..)` literal instead, so the wrong, unused field
  sat there undetected. Don't retype a magic constant a second time; reference the
  one declaration.
- **A dynamic-bound `ARRAY[*]` parameter can report its own real capacity.** Use
  `UPPER_BOUND(Buffer, 1) - LOWER_BOUND(Buffer, 1) + 1` to compute a buffer's actual
  size from the array itself (see `MagicFrameCodec.TryExtract` in
  [libs/axdev-sim-exchange/src/magic_frame_codec.st](../libs/axdev-sim-exchange/src/magic_frame_codec.st))
  rather than hardcoding or duplicating a size constant owned by a different class —
  it stays correct even if the caller's buffer turns out to be a different size.
- **Never trust a plugged-in component's output blindly**, even behind a clean
  `INTERFACE`. `TcpStreamParser` re-validates `FrameSize`/`PayloadLength` against
  its *own* buffer bounds after every `IFrameCodec.TryExtract()` call before using
  them for buffer arithmetic — a misbehaving codec flushes the buffer instead of
  corrupting it.
- **`VAR_IN_OUT` is only for parameters the callee writes through** (or a dynamic
  `ARRAY[*]`, which requires it regardless). A `VAR_INPUT` (call-by-value) variable
  can't be forwarded as another call's `VAR_IN_OUT` argument — it isn't a valid
  assignment target and fails to compile. If a value is only read by the callee,
  declare it `VAR_INPUT`, even where a similar parameter elsewhere is `VAR_IN_OUT`.
- **Match an established wire-format convention exactly when generating code for
  it**, not whatever a struct's field declaration order happens to produce.
  `tools/generate_st_serde.py` used to pack `BOOL` fields into bits strictly in
  declaration order, interleaved with byte-sized fields — a bit field declared
  between two non-bool fields got its own separately-padded byte. It now groups all
  `BOOL` fields first (padded once to a byte boundary), then the remaining
  byte-sized fields — matching the bit-then-byte layout the simulator side already
  uses (`custom_component_mapping()` / `paddng_component()` in
  `mqtt_message_binding.py`). Two independent implementations of "the same wire
  format" need to agree on layout rules, not just on which types exist.

## 14. Further Reading

- [Structured Text Language Reference — table of contents](https://docs.industrial-operations-x.siemens.cloud/r/en-us/ax/st-docs/11.3.55/structured-text-language-reference)
- [Program structure](https://docs.industrial-operations-x.siemens.cloud/r/en-us/ax/st-docs/11.3.55/program-structure)
- [Types and Variables](https://docs.industrial-operations-x.siemens.cloud/r/en-us/ax/st-docs/11.3.55/types-and-variables)
- [OOP overview](https://docs.industrial-operations-x.siemens.cloud/r/en-us/ax/st-docs/11.3.55/oop-overview)
- [Statements](https://docs.industrial-operations-x.siemens.cloud/r/en-us/ax/st-docs/11.3.55/statements)
- [Pragmas](https://docs.industrial-operations-x.siemens.cloud/r/en-us/ax/st-docs/11.3.55/pragmas)
- [Preprocessor directives](https://docs.industrial-operations-x.siemens.cloud/r/en-us/ax/st-docs/11.3.55/preprocessor-directives)
- [Syntax reference (formal grammar)](https://docs.industrial-operations-x.siemens.cloud/r/en-us/ax/st-docs/11.3.55/syntax-reference)
- [apax-cheat-sheet](https://github.com/simatic-ax/apax-cheat-sheet)
