# axdev-database

`AxDev.Database`: Fixed-capacity in-memory containers, vector based. Every size is a `CAPACITY` constant of the class.

## API

| Item | What | Cost |
|---|---|---|
| Vectors (generated): `ByteVector`, `DintVector`, `WordVector` (`CAPACITY` 100) | FIFO ring buffers, no `Init`: `PushBack(value) : Status` (`Full`, counted in `DroppedInserts`), `PopFront(value =>)` / `PopBack(value =>) : Status` (`Empty`), `GetAt(idx, value =>)` / `SetAt(idx, value) : Status` (`OutOfRange`), `Resize(size) : Status`, `Size`, `MaxSize`, `IsEmpty`, `IsFull`, `Clear`; `HighWater` | O(1) |
| Keyed tables (generated) | `Insert(key, record, handle =>) : Status`, `Find(key) : Handle`, `HandleAt(position)` (key order), `Get`, `Update`, `Remove(handle)`, `RemoveKey(key)`, `IsValid`, `KeyOf(handle, key =>) : Status`, `Clear`; `Count`, `HighWater`, `DroppedInserts`, `StaleAccesses` | Find O(log n); Insert / Remove O(n), n <= CAPACITY; the rest O(1) |
| `UdintTable` | The template's example (record `UdintRecord`), `CAPACITY` 64 | |

A keyed table stores records in slots (`ARRAY[0..CAPACITY-1]`) with a free
list, a generation per slot (a handle kept after its record was removed is
refused, `Status#Invalid`) and the keys sorted for binary search. AX has no
generics, so each record type gets its own class, written by
`tools/generate_st_table.py` from one template:

```powershell
python tools/generate_st_table.py --name ParcelTable --record ParcelRecord --capacity 256 `
    --namespace AxDev.Logistics -o libs/axdev-logistics/src/parcel_table.st
```

Vectors come from the same tool, of any element type (a STRUCT too):

```powershell
python tools/generate_st_table.py --kind vector --name WordVector --record WORD --capacity 100 `
    --namespace AxDev.Database -o libs/axdev-database/src/word_vector.st
```

Change a table's or vector's size by regenerating it with `--capacity`
(never by editing the file: `--check` would then report it stale). The template's tests run on `UdintTable`, a 4-slot table in
`test/` and `DintVector`.

## Use

In a project of the workspace, add it to `apax.yml` (`dependencies:`), then
`apax install` (or `apax deps_offline` at the root):

```yaml
dependencies:
  axdev-database: ^0.1.0
```

```st
USING AxDev.Database;
```

## Test

```powershell
python tools/st_sim_tests.py libs/axdev-database     # in Python, no licence
cd libs/axdev-database; apax test                    # on the compiler (licence)
```

Conventions (all axdev libraries): no PROGRAM, CONFIGURATION, I/O or
globals; time comes in as `now_ns` (LINT, ns); sizes are a class's `CAPACITY`
constant; per-scan methods are bounded (costs below). See
[docs/architecture-plan.md](../../docs/architecture-plan.md).
