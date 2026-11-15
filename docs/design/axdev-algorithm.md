# axdev-algorithm: design

Package `axdev-algorithm` 0.1.0, namespace `AxDev.Algorithm`. Source files:
[search.st](../../libs/axdev-algorithm/src/search.st),
[debounce.st](../../libs/axdev-algorithm/src/debounce.st),
[hysteresis.st](../../libs/axdev-algorithm/src/hysteresis.st),
[moving_average.st](../../libs/axdev-algorithm/src/moving_average.st),
[rate_limiter.st](../../libs/axdev-algorithm/src/rate_limiter.st),
[bits.st](../../libs/axdev-algorithm/src/bits.st),
[text.st](../../libs/axdev-algorithm/src/text.st).

## 1. Purpose and scope

Generic algorithms with a bounded cost: binary search on a sorted key array,
signal filters (debounce, hysteresis, moving average, rate limiter), bit
sets in byte arrays, two hashes, and decimal formatting.

Not in scope: anything specific to conveyors or parcels, and any time
source. The sort routines, `Crc16`, `ExponentialFilter`, `EdgeCounter` and
`StateMachineBase` of [architecture-plan.md](../architecture-plan.md) 4.3
do not exist.

## 2. Place in the system

- **Layer:** Foundation.
- **Depends on:** `axdev-types` (`Status`), `@ax/system-math` (`Clamp`),
  `@ax/system-strings` (`CONCAT`); see
  [apax.yml](../../libs/axdev-algorithm/apax.yml).
- **Used by:** `axdev-database` (every generated table calls
  `BinarySearchUdint`), `axdev-logistics` (filters, bit sets for the laser
  banner, hashes) and `apps/warehouse-line`.

## 3. Structure

| Item | File | Kind | Responsibility |
|---|---|---|---|
| `BinarySearchUdint(keys, count, key)` | search.st | FUNCTION : DINT | Position of `key` in sorted `keys[0..count-1]`, or `-(insertion position) - 1` |
| `Debounce` | debounce.st | CLASS | `Update(input, now_ns) : BOOL`: follows the input once stable for `OnDelay_ns` / `OffDelay_ns` |
| `Hysteresis` | hysteresis.st | CLASS | `Configure(lowLimit, highLimit) : Status`, `Update(value) : BOOL`: on at `>= High`, off at `<= Low` |
| `MovingAverage` | moving_average.st | CLASS | `Update(x) : LREAL`: mean of the last `CAPACITY` (16) finite values (others counted in `Rejected`); `Reset()` |
| `RateLimiter` | rate_limiter.st | CLASS | `Configure(rate_per_s) : Status`, `Reset(startValue, now_ns)`, `Update(target, now_ns) : LREAL`: moves at most `MaxRate_per_s` per second |
| `CountBits(bytes, count)` | bits.st | FUNCTION : DINT | Set bits in the first `count` bytes (all when `count < 0`); `clipped` output when `count` exceeds the array |
| `LowestSetBit(bytes)`, `HighestSetBit(bytes)` | bits.st | FUNCTION : DINT | Bit index, or -1 when none is set |
| `Crc32(bytes, length)` | bits.st | FUNCTION : DWORD | CRC-32 (IEEE), bitwise, no table; `clipped` output when `length` is outside the array |
| `Fnv1a32(bytes, length)` | bits.st | FUNCTION : UDINT | FNV-1a 32-bit hash; `clipped` output when `length` is outside the array |
| `AppendUdint(s, value)` | text.st | FUNCTION | Appends the decimal digits of a UDINT to a WSTRING |

All classes are `FINAL`. The array functions take `ARRAY[*]` by
`VAR_IN_OUT` and index from `LOWER_BOUND`, so any array works.

## 4. Contracts

- **Bit numbering.** Bit `i` is bit `i MOD 8` of byte `i DIV 8`, counted from
  the array's lower bound (the laser banner's beam order).
- **Search.** `keys` must be sorted ascending in `0..count-1`; the result is
  `>= 0` exactly when found.
- **Time.** `Debounce` and `RateLimiter` take `now_ns` (LINT, ns) from the
  caller and never read a clock. `Hysteresis` and `MovingAverage` are
  time-free (one value per call).
- **Cost (S6).**

  | Item | Worst case |
  |---|---|
  | `BinarySearchUdint` | O(log n), at most 32 passes |
  | filters' `Update` | O(1) |
  | `CountBits`, `LowestSetBit`, `HighestSetBit` | O(8 × array bytes) |
  | `Crc32` | O(8 × min(length, array size)) |
  | `Fnv1a32` | O(min(length, array size)) |
  | `AppendUdint` | at most 10 digits |

- **Callers:** call each filter's `Update` once per new value (per scan for
  `Debounce`); call `Configure` before the first `Update` if the defaults
  don't fit.

## 5. Behaviour

- **Debounce.** The first call takes the input as the candidate. The output
  changes to the candidate once it has been unchanged for the delay of that
  direction; any change of input restarts the wait. Starts `Output = FALSE`.
- **Hysteresis.** Starts `Output = FALSE`, `Low = 0`, `High = 1`. Between
  the limits the output holds.
- **MovingAverage.** A ring of `CAPACITY` samples and a running sum; `Count`
  grows to `CAPACITY`, then the oldest sample is subtracted. The sum is
  recomputed from the ring once per window (when the write index wraps to
  0). A non-finite value is not stored: `Rejected` counts it and `Value` is
  returned unchanged. `Reset` clears the count and sum (the samples are
  overwritten before reuse).
- **RateLimiter.** The first `Update` only starts the clock: `Value` stays
  where it is (0, or the value given to `Reset`). Later calls move `Value`
  towards `target` by at most `MaxRate_per_s × (now_ns - last) × 1e-9`;
  a call with `now_ns <= last` moves nothing and restarts from `now_ns`.
  `Reset(startValue, now_ns)` sets `Value` and the clock, for a known start
  such as the actual speed.

## 6. Failure modes and safety

| Item | Bad input | What happens |
|---|---|---|
| `BinarySearchUdint` | `count` > array size | Clamped to the array (tested): no read outside it |
| `BinarySearchUdint` | `count <= 0` | -1 (not found, insert at 0) |
| `BinarySearchUdint` | unsorted keys | A wrong answer, still bounded and in range |
| `CountBits` | `count` > array size | Clamped to the array, `clipped = TRUE` (tested); `count = 0` gives 0 |
| `Crc32`, `Fnv1a32` | `length` > array size | Clamped: the hash of the bytes the array holds, `clipped = TRUE` (tested) |
| `Crc32`, `Fnv1a32` | `length <= 0` | The hash of no bytes (`Crc32` 0, `Fnv1a32` the offset basis); a negative length also sets `clipped` |
| `Hysteresis.Configure` | `low > high`, or a NaN | `Invalid`, settings unchanged (`NOT (low <= high)` catches NaN) |
| `Hysteresis.Update` | NaN | Output unchanged |
| `Hysteresis` | `Low` / `High` written directly (marked settings) | Not checked: `Update` tests `>= High` first, so `Low > High` gives a fixed answer, never an oscillation |
| `RateLimiter.Update` | `MaxRate_per_s` below 0 or NaN written directly | The value holds (it never moves away from the target); tested |
| `RateLimiter.Configure` | negative rate or NaN | `Invalid`, setting unchanged |
| `RateLimiter.Update` | first call | Starts the clock only; `Value` does not move (tested) |
| `RateLimiter.Update` | `now_ns` going backwards (or unchanged) | `Value` does not move; the clock restarts from `now_ns` (tested) |
| `RateLimiter` | `MaxRate_per_s = 0` | `Value` frozen |
| `Debounce` | `now_ns` going backwards | The stable time is negative, so the output holds until time passes the candidate's start again |
| `Debounce` | negative or zero delay (public fields) | The output follows the input at once |
| `MovingAverage.Update` | NaN or infinity | Ignored, counted in `Rejected`; `Value` unchanged (tested in `NonFiniteTest`) |
| `MovingAverage` | long runs | The running sum is recomputed once per window, so rounding error does not build up |
| `AppendUdint` | result longer than the WSTRING | Truncated by `CONCAT`; no status |

**Safe state (S1).** Outputs start FALSE / 0; a new `Debounce` needs the
full on-delay before reporting TRUE. `RateLimiter` never jumps: it ramps
from 0, or from the value given to `Reset` (callers that ramp a running
drive should `Reset` it to the actual speed first).

**Principles kept.** S4: no function reads or writes outside an array, for
any `count` / `length` (the search clamps, the bit functions use the array
bounds). S6: every loop is bounded by the array or by 32 / 10 passes.
S7: the configure methods return `Invalid`, the bit and hash functions
report a clamped length in `clipped`, and `MovingAverage` counts refused
values.

**Deliberately not done.** No `Status` from the hashes and bit functions
(they return a value used in expressions; `clipped` is an output instead),
no counters in the other filters.

## 7. Configuration and limits

| Setting | Default | Valid | Set by |
|---|---|---|---|
| `Debounce.OnDelay_ns`, `OffDelay_ns` | 20 ms | `>= 0` (not checked) | public field |
| `Hysteresis.Low`, `High` | 0, 1 | `Low <= High` | `Configure` (fields also writable) |
| `RateLimiter.MaxRate_per_s` | 1.0 | `>= 0` | `Configure` (field also writable) |
| `MovingAverage.CAPACITY` | 16 | > 0, constant | source |

## 8. Verification

[algorithm_test.st](../../libs/axdev-algorithm/test/algorithm_test.st) has eleven
tests:
- `TextAndBitsTest`: `append_udint` (0 and the UDINT maximum), `bit_sets`
  (including an all-zero array), `hashes` (the CRC-32 check value of "The
  quick brown fox ...", FNV-1a of 0 and 43 bytes),
  `lengths_past_the_array_are_reported` (`clipped` from `Crc32`, `Fnv1a32`
  with a negative length, and `CountBits`);
- `SearchTest.binary_search`: found, absent, `count` 0, 99 (clamped) and -5;
- `FiltersTest`: `debounce` (a 10 ms blip ignored), `hysteresis` (including
  the refused `Configure`), `moving_average`, `rate_limiter`,
  `rate_limiter_configure` (refused negative rate), `rate_limiter_never_jumps`
  (no first jump, time going back moves nothing, `Reset`).

[tools/test_st_sim.py](../../tools/test_st_sim.py) `NonFiniteTest` feeds NaN
and infinity to `MovingAverage` (refused and counted).

Not covered: time going backwards in `Debounce`, `MovingAverage.Reset`,
`AppendUdint` truncation.

## 9. Open issues

- **#12:** fixed: `Crc32` / `Fnv1a32` / `CountBits` report a clamped length
  in `clipped`.
- **#15:** fixed: `RateLimiter` no longer jumps on the first step, ignores a
  negative dt, and has `Reset`.
- **#22 (fixed):** one class per file (the filters were in filters.st).
- **#23 (fixed):** settings stay public fields, marked `setting` / `setting
  (Configure)`; `Configure` validates, and a bad value written directly is
  harmless (`RateLimiter` holds).
- **#19 (fixed):** the public items carry `///` comments.
- `MovingAverage` NaN poisoning and sum drift: fixed (`Rejected`, sum
  recomputed once per window).
