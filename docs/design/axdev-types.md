# axdev-types: design

Package `axdev-types` 0.1.0, namespace `AxDev.Types`. One source file:
[types.st](../../libs/axdev-types/src/types.st).

## 1. Purpose and scope

The data shared by every axdev library and application: status codes,
record handles, parcel geometry, equipment states, operating modes, alarm
records and the equipment interface. It exists so that every library speaks
the same result codes and the same identifiers.

It is not a place for behaviour. Apart from the two status helpers
(`IsError`, `IsOk`) and `BarcodeLength` it holds no logic, no state and no time. It does not
validate the values carried in its STRUCTs; the code that fills or reads
them does.

## 2. Place in the system

- **Layer:** Foundation, the bottom of the dependency graph
  ([architecture-plan.md](../architecture-plan.md), section 3).
- **Depends on:** nothing but the SDK (`devDependencies: @ax/sdk`); see
  [apax.yml](../../libs/axdev-types/apax.yml).
- **Used by:** `axdev-math`, `axdev-algorithm`, `axdev-schedule`,
  `axdev-database`, `axdev-communication`, `axdev-sim-exchange`,
  `axdev-logistics` and `apps/warehouse-line`. `Status` is the return type
  of every fallible method in the workspace; `Handle` is what the generated
  tables return; `IEquipment` is implemented by
  `AxDev.Logistics.EquipmentModule`; `Severity` drives `AlarmList`;
  `Dimensions` and `Barcode` are fields of the parcel records.

## 3. Structure

| Item | Kind | Responsibility |
|---|---|---|
| `Status` | WORD with named values | Result of an operation. `16#0xxx` success or progress (`Ok`, `Pending`), `16#8xxx` failure (`Full`, `Empty`, `NotFound`, `Duplicate`, `Invalid`, `OutOfRange`, `Timeout`, `Busy`, `Fault`, `NotConfigured`). Default `Fault` (an unset result fails safe) |
| `IsError(value)` | FUNCTION : BOOL | TRUE for `>= 16#8000` |
| `IsOk(value)` | FUNCTION : BOOL | TRUE only for `Ok` (`Pending` is not Ok) |
| `BarcodeLength(code)` | FUNCTION : INT | `code.Length` bounded to 48, the size of `Data` |
| `Handle` | STRUCT | `Index : DINT := -1` (no record), `Generation : UINT := 0`: a reference into an `AxDev.Database` table that becomes stale when the record is removed |
| `Dimensions` | STRUCT | `Length_m`, `Width_m`, `Height_m` (REAL, m) |
| `Pose2D` | STRUCT | `X_m`, `Y_m` (m), `Heading_deg` (degrees) |
| `Barcode` | STRUCT | `Length : USINT`, `Data : ARRAY[0..47] OF BYTE`: binary-safe, fixed size |
| `EquipmentState` | INT enum | `Stopped` (default), `Starting`, `Running`, `Stopping`, `Held`, `Faulted`, `Maintenance` (PackML-like) |
| `OperatingMode` | INT enum | `Manual` (default), `Auto`, `Maintenance` |
| `Severity` | INT enum | `Info` (default), `Warning`, `Fault` |
| `Alarm` | STRUCT | `Code`, `Level`, `Source`, `Text : STRING[80]`, `Active`, `Acknowledged`, `RaisedAt_ns : LINT` |
| `IEquipment` | INTERFACE | `Start`, `Stop`, `Reset : Status`; `State : EquipmentState` |

## 4. Contracts

- **Status classes.** A failure is any value `>= 16#8000`. Callers test with
  `IsError` (or compare with a specific value); they must not treat
  `Pending` as success. Because `Status` is a WORD, it can be sent in a frame
  or shown on an HMI as a number.
- **Handle.** `Index = -1` means "no record". A handle is valid only for the
  table that issued it and only while that table's slot generation equals
  `Generation`; `axdev-types` itself checks nothing. See
  [axdev-database.md](axdev-database.md).
- **Units.** Geometry is in metres and degrees, named with the unit suffix
  (F6). Time in `Alarm.RaisedAt_ns` is `now_ns` (LINT, ns), the workspace's
  time base.
- **Barcode.** `Length` is the number of valid bytes in `Data`. The type does
  not enforce `Length <= 48`; a reader bounds it with `BarcodeLength(code)`
  (0..48), a writer must not exceed it.
- **IEquipment.** The interface fixes only the signatures. The behavioural
  promises (stop wins, no restart on `Reset`) belong to the implementer,
  today `EquipmentModule` in `axdev-logistics`.
- **Capacities:** `Barcode.Data` 48 bytes; `Alarm.Text` 80 characters.
  Neither is a named `CAPACITY` constant.

## 5. Behaviour

No per-scan behaviour. The only code is the three pure functions `IsError`,
`IsOk` and `BarcodeLength`, O(1), with no state.

## 6. Failure modes and safety

| Input | What happens |
|---|---|
| A `Status` value that is not one of the named ones (e.g. a WORD from a frame) | `IsError` still classifies it by the top bit; `IsOk` is FALSE for anything but `16#0000` |
| `Barcode.Length > 48` | Not refused by the type. `BarcodeLength` returns 48 (tested); a reader that loops to `Length` itself instead would index past `Data` |
| An uninitialised `Handle` | `Index = -1`: refused by every table's `IsValid` |
| An `EquipmentState` / `OperatingMode` / `Severity` out of range | Not checked; these are INT enums |

**Safe state (S1).** The defaults are the safe ones:
`EquipmentState#Stopped`, `OperatingMode#Manual`, `Severity#Info`,
`Alarm.Active = FALSE`, `Handle.Index = -1`. The `defaults` and
`handle_starts_empty` tests check these. `Status` defaults to `Fault`, so
a method that forgets to assign its result on some path reports a failure,
not success (tested in `an_unset_status_is_a_failure`).

**Principles kept.** S1 (defaults) and S7 (a common, numeric failure code,
classifiable by `IsError`). S4 is only partly a matter of this module: it
gives `Handle` the generation that lets tables refuse stale access, and
`BarcodeLength` to read `Barcode`'s length safely, but the STRUCT itself
carries an unchecked length.

**Deliberately not done.** No validation helpers for the STRUCTs, no alarm
text catalogue (codes and texts are defined by `AlarmList` users), no
`ParcelId` / `DestinationId` / `EquipmentId` aliases (planned in
[architecture-plan.md](../architecture-plan.md) 4.1, not present).

## 7. Configuration and limits

No settings. Fixed sizes: `Barcode.Data` `ARRAY[0..47] OF BYTE`,
`Alarm.Text` `STRING[80]`. Changing either changes every record that
contains them (parcel records, alarm lists) and any generated serializer of
those records.

## 8. Verification

[types_test.st](../../libs/axdev-types/test/types_test.st), fixture
`TypesTest`, five tests:
- `handle_starts_empty`: `Index = -1`, `Generation = 0`;
- `status_classes`: `IsError` / `IsOk` on `Full`, `NotConfigured`, `Ok`,
  `Pending`;
- `defaults`: `EquipmentState#Stopped`, an inactive `Info` alarm;
- `barcode_length_is_bounded`: `Length` 200 gives 48, 12 gives 12;
- `an_unset_status_is_a_failure`: an unset `Status` is `Fault` and
  `IsError`.

Run in Python with `tools/st_sim_tests.py libs/axdev-types`; `apax test`
needs a licence and was not part of this document's checks.

Not covered: `IsError` on an unnamed WORD value.

## 9. Open issues

- **Barcode length:** partly fixed. `BarcodeLength` bounds it for readers;
  there is still no named constant (48 is hard-coded in the function) and no
  library caller uses `BarcodeLength` yet.
- **Documentation (evaluation #19):** fixed in types.st: the public types
  and functions carry `///` comments.
- **Planned but absent:** the identifier aliases and `IDiagnostics` from the
  architecture plan 4.1. Nothing uses them today.
