# axdev-profile

`AxDev.Profile`: Performance measured on the PLC. Every call is O(1).

## API

| Item | What |
|---|---|
| `SectionProfiler` | `Begin(id, now_ns)` / `End(id, now_ns)` for up to `CAPACITY` (16) sections: `Last_ns`, `Runs(id)`, `Mean_ns(id)`, `Max_ns(id)`, `Histogram[id * BUCKETS + b]` (< 0.1, 0.25, 0.5, 1, 2, 5, 10 ms, more), `Budget_ns` / `OverBudget`, `Unmatched` |
| `ScanMonitor` | `Update(now_ns)` once per scan: `Period_ns`, `Stats`, `Jitter_ns()`, `Overruns` over `Expected_ns + Tolerance_ns` |
| `Watermark` | `Update(value)`: `Current`, `HighWater`, `Reset()` |

```st
now := clock.NowNs();              // AxDev.Schedule.HighResClock, once per scan
scan.Update(now);
prof.Begin(id := 0, now_ns := now);
// ... the section ...
prof.End(id := 0, now_ns := clock.NowNs());
```

## Use

In a project of the workspace, add it to `apax.yml` (`dependencies:`), then
`apax install` (or `apax deps_offline` at the root):

```yaml
dependencies:
  axdev-profile: ^0.1.0
```

```st
USING AxDev.Profile;
```

## Test

```powershell
python tools/st_sim_tests.py libs/axdev-profile     # in Python, no licence
cd libs/axdev-profile; apax test                    # on the compiler (licence)
```

Conventions (all axdev libraries): no PROGRAM, CONFIGURATION, I/O or
globals; time comes in as `now_ns` (LINT, ns); sizes are a class's `CAPACITY`
constant; per-scan methods are bounded (costs below). See
[docs/architecture-plan.md](../../docs/architecture-plan.md).
