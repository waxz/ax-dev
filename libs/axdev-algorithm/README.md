# axdev-algorithm

`AxDev.Algorithm`: Generic algorithms with bounded cost: search, filters, bit sets, hashes, text.

## API

| Item | What | Cost |
|---|---|---|
| `BinarySearchUdint(keys, count, key)` | Position, or -(insertion position) - 1 | O(log n) |
| `Debounce` | `Update(input, now_ns)`: follows the input once stable for `OnDelay_ns` / `OffDelay_ns` | O(1) |
| `Hysteresis` | `Configure(lowLimit, highLimit) : Status` (low <= high), `Update(value)`: on at `High`, off at `Low` | O(1) |
| `MovingAverage` | `Update(x)`: the mean of the last `CAPACITY` (16) values | O(1) |
| `RateLimiter` | `Configure(rate_per_s) : Status` (>= 0), `Update(target, now_ns)`: at most `MaxRate_per_s` | O(1) |
| `CountBits`, `LowestSetBit`, `HighestSetBit` | Bit sets in byte arrays (bit i = bit i MOD 8 of byte i DIV 8: laser banner beams) | O(bytes) |
| `Crc32(bytes, length)`, `Fnv1a32(bytes, length)` | CRC-32 (IEEE), FNV-1a 32 | O(length) |
| `AppendUdint(s, value)` | Decimal digits onto a WSTRING | O(10) |

## Use

In a project of the workspace, add it to `apax.yml` (`dependencies:`), then
`apax install` (or `apax deps_offline` at the root):

```yaml
dependencies:
  axdev-algorithm: ^0.1.0
```

```st
USING AxDev.Algorithm;
```

## Test

```powershell
python tools/st_sim_tests.py libs/axdev-algorithm     # in Python, no licence
cd libs/axdev-algorithm; apax test                    # on the compiler (licence)
```

Conventions (all axdev libraries): no PROGRAM, CONFIGURATION, I/O or
globals; time comes in as `now_ns` (LINT, ns); sizes are a class's `CAPACITY`
constant; per-scan methods are bounded (costs below). See
[docs/architecture-plan.md](../../docs/architecture-plan.md).
