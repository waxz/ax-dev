# TCP client and stream parser: audit (safety, efficiency, performance)

Scope: `tcp_client_lib.st`, `tcp_stream_parser.st`, `frame_codecs.st`, `timing_stat.st`, and `axdev-fieldbus`'s
`FieldbusClient`. Method: code reading, the AX language server (0 errors) and 32 AxUnit tests in the Python ST
simulator. **Not measured:** PLC CPU time and real network latency - the simulator has no cycle clock. The metrics
below exist so these are measured on the PLC (monitor table), not guessed.

## Safety

| Property | State |
|---|---|
| Memory | Static: no dynamic allocation anywhere; every buffer is a fixed array. `TcpClient.FootprintBytes()` (about 24.7 KB), `TcpStreamParser.FootprintBytes()` (about 20.5 KB), `FieldbusClient.FootprintBytes()` (the sum plus the image buffers). |
| Bounds | Every codec reads only inside `UPPER_BOUND(Buffer)`; lengths are range-checked before narrowing; the parser re-checks each codec answer and drops one byte for a lie (`RejectedFrameCount`). |
| Overflow of the stream buffer | Newest data wins; the loss is counted (`OverflowCount`, `DroppedBytes`); a chunk larger than the buffer keeps its tail. |
| Hostile / broken peer | A bad length or header cannot overrun or stall: bounded work per scan (`MAX_DISCARDS_PER_CALL` 64, `MAX_FRAMES_PER_SCAN`). A peer that never ends a line is cut at `MaxPayload`. |
| Counters | 64-bit `LINT` for byte totals (a `UDINT` wraps in hours at 1 MB/s); fault counters are `UDINT` and saturate nowhere (they wrap after 4e9: irrelevant). |
| **Fixed in this pass** | (1) an unchecked `CopyBytes` result in the parser: a failed copy could hand out a stale payload - now dropped and counted (`CopyFailures`); (2) a torn frame survived a lost connection and was joined to the next connection's first bytes - `Reset()`; (3) a silent peer (cable pulled) was never detected - optional `rxTimeout`; (4) a fixed 2 s reconnect hammered a dead peer - optional backoff. |
| **Open (by design, state them)** | Plain TCP: no authentication, no encryption. Use only on a trusted, isolated network (the gateway is for simulation). One connection per client. The mailbox is "latest wins": it is a state channel, not a queue - a protocol that needs every message delivered must not use `QueueSend` for them. Maximum frame 4096 bytes of payload. |

## Efficiency (cost per scan)

- **Parse:** one `BlockMove` into the buffer per received chunk, then frames are found by scanning from a moving read
  position: O(bytes received), no per-frame move. `Compactions` / `CompactedBytes` show how often the slow path
  (a byte loop, only when the read position nears the end) runs. In steady state with the backlog drained it is rare.
- **Copies on receive: 3** - OUC buffer to the parser buffer (`CopyBytes`), parser buffer to `ExtractedPayload`, then the
  application's `DeserializeFromBytes` reads it. The middle copy exists so the payload stays valid after the buffer is
  consumed; removing it would need a payload-offset API (a possible later change, about 4 KB per frame saved).
- **Copies on send: 3** - `Pack` to `PackedBuffer`, `QueueSend` to the mailbox, the mailbox to the send buffer. The
  mailbox copy is what makes "latest wins" safe against a half-sent frame.
- Byte loops (`TcpBlockMove`, `CopyBytes`) cost O(n) in ST: at the 4 KB limit expect tens to a few hundred microseconds
  per copy on an S7-1500, depending on the CPU - **measure with the PLC's cycle monitor**.

## Metrics added

| Where | Field | Meaning |
|---|---|---|
| `TimingStat` | `Last`, `Min`, `Max`, `Mean()`, `Count`, `Rejected` | Constant time and memory; exact `LINT` sum; a negative sample (clock went back) is rejected and counted. Times are ns from any monotonic clock. |
| `TcpClient` | `SetClock(now_ns)` once per scan, then `ConnectTime`, `UptimeNs`, `LongestUptimeNs`, `SinceReceiveNs`, `ReceivedBytes`, `RetryDelayNow`, `SilentDropCount`, `LinkLostCount`, `FootprintBytes()` | connect duration, link age, silence, throughput. |
| `TcpStreamParser` | `BytesAppended`, `PeakBuffered`, `PeakUsePercent()`, `Compactions`, `CompactedBytes`, `CopyFailures`, `Resets`, `FootprintBytes()`, `ResetMetrics()` | the buffer's real use (near 100 % means the parser is outrun), the slow-path rate, memory. |
| `FieldbusClient` | `ScanPeriod`, `InputPeriod` (jitter of the gateway cycle), `LoopLatency` (output sent to next input back), `RequestLatency` (check / HOLD to answer), `ConnectedFor_ns`, `FootprintBytes()`, `ResetMetrics()` | **Latency** is the loop round trip: it includes the gateway's cycle, so it is an upper bound of the network delay. |

What cannot be measured in ST on the client: the run time of `Receive` itself (the clock is read once per scan). Use the
CPU's cycle-time / program-runtime diagnostics for that.

## Recommendations

1. Put `FieldbusClient` metrics in the monitor table; watch `LoopLatency.Max`, `InputPeriod.Max - Min` and
   `Parser.PeakUsePercent()` for a run under load; set `silentTimeout` to a few seconds if the simulation is never paused.
2. If `PeakUsePercent()` stays above 50 %, the scan is slower than the traffic: raise the task rate or shrink the frames.
3. Do not use these classes across an untrusted network without a tunnel (TLS/VPN).
