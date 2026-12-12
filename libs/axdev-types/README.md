# axdev-types

`AxDev.Types`: Shared data types for every axdev library and application. Definitions only.

## API

| Item | What |
|---|---|
| `Status` | WORD named values: `Ok`, `Pending` (16#0xxx); `Full`, `Empty`, `NotFound`, `Duplicate`, `Invalid`, `OutOfRange`, `Timeout`, `Busy`, `Fault`, `NotConfigured` (16#8xxx). `IsError(s)`, `IsOk(s)` |
| `Handle` | `Index` (-1: none), `Generation`: a record in an AxDev.Database table, stale after its record is removed |
| `Dimensions`, `Pose2D`, `Barcode` | Parcel geometry (m, degrees); a barcode (length + 48 bytes) |
| `EquipmentState` | `Stopped`, `Starting`, `Running`, `Stopping`, `Held`, `Faulted`, `Maintenance` |
| `OperatingMode`, `Severity` | `Manual`, `Auto`, `Maintenance`; `Info`, `Warning`, `Fault` |
| `Alarm` | `Code`, `Level`, `Source`, `Text` (STRING[80]), `Active`, `Acknowledged`, `RaisedAt_ns` |
| `IEquipment` | `Start`, `Stop`, `Reset` : Status; `State` : EquipmentState |

## Use

In a project of the workspace, add it to `apax.yml` (`dependencies:`), then
`apax install` (or `apax deps_offline` at the root):

```yaml
dependencies:
  axdev-types: ^0.1.0
```

```st
USING AxDev.Types;
```

## Test

```powershell
python tools/st_sim_tests.py libs/axdev-types     # in Python, no licence
cd libs/axdev-types; apax test                    # on the compiler (licence)
```

Conventions (all axdev libraries): no PROGRAM, CONFIGURATION, I/O or
globals; time comes in as `now_ns` (LINT, ns); sizes are a class's `CAPACITY`
constant; per-scan methods are bounded (costs below). See
[docs/architecture-plan.md](../../docs/architecture-plan.md).
