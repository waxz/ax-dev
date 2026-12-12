# tests/sim-exchange (integration test)

Project `tests/sim-exchange` (`axdev-test-sim-exchange`, type app),
namespace `AxDev.Tests.SimExchange`. Sources:
[sim_exchange_demo.st](../../tests/sim-exchange/src/sim_exchange_demo.st),
[config.st](../../tests/sim-exchange/src/config.st),
[sim_io.st](../../tests/sim-exchange/src/sim_io.st) (generated),
monitor list [sim_exchange_demo.mon](../../tests/sim-exchange/monitor/sim_exchange_demo.mon).

## 1. Purpose and scope

An end-to-end test of the PLC side of the conveyor-simulator exchange:
`TcpClient`, `TcpStreamParser`, `MagicFrameCodec`, the layout check, three
simple stations, the output frame and the Foxglove report. It is loaded as its
own PLC program (`CONFIGURATION SimExchangeTest`, `PROGRAM P2 WITH Main`, 10 ms
task) or run in Python (`tools/st_sim.py`).

It is **not** a plant design or a reusable library. `StationLogic` is demo
logic.

## 2. Place in the system

Layer: Integration test. Depends on `axdev-communication`,
`axdev-sim-exchange`, `@ax/simatic-communication`, `@ax/system-serde`,
`@ax/system-bitaccess`, `@ax/system-timer`
([apax.yml](../../tests/sim-exchange/apax.yml)). Peers: the simulator at
`192.168.10.11:5001` (connection id 3) and `plc_foxglove_bridge.py` at
`192.168.10.11:5002` (connection id 4). Both addresses are hard-coded in
`SimExchangeDemo`.

## 3. Structure

| POU | Responsibility |
|---|---|
| `SimExchangeDemo` (PROGRAM) | Connection, receive by frame type, layout check, stations, send, report |
| `StationLogic` | `Run(start, stop, reset, blocked, linkOk)`: `Running`, `Error` (jam after `JAM_TIME` 10 s blocked while running) |
| `SetBelt` | Belt command: `speed` while running, else 0; `directionAngle` 0 |
| sim_io.st (generated, layout `station_1.json`) | `Sim_Input` (18 bytes), `Sim_Output` (122 bytes), `DeserializeFromBytes` / `SerializeToBytes`, `ReadTags` / `WriteTags`, `SimIoContract` |

## 4. Contracts

- One scan: `tcpClient.Run()` first, then receive (at most
  `MAX_FRAMES_PER_SCAN` = 16 frames), stations, send, report.
- An `IO_MAPPING` frame is taken as input only if its length equals
  `contract.SIM_INPUT_SIZE`; otherwise `InputSizeErrorCount`+1.
- A `LAYOUT_CHECK` answer must be 13 bytes; byte 12 = 1 means match.
- The layout check request is 13 bytes: input fingerprint, input size, output
  fingerprint, output size (LE), and `0`.
- Times: `IEC.TON` on the PLC clock (`inputTimer` 1 s, the jam timer). No
  `now_ns` is used.

## 5. Behaviour

1. **Connection:** `tcpClient` configured (period 10 ms) and run every scan.
   While not connected: `checkState := ToSend`, `LayoutChecked` and
   `LayoutOk` FALSE, `inputsThisConnection := 0`, `simIn` cleared (an
   all-clear image).
2. **Receive:** `parser.Append`, then up to 16 `NextFrame()` calls; by
   `codec.ReceivedFrameType`: input image into `simIn` (via `inScratch`),
   layout answer (a mismatch counts `LayoutMismatches`), or
   `OtherFrameCount`.
3. **Link:** `inputTimer(IN := IsConnected AND NOT newInput, PT := 1 s)`;
   a new input counts `inputsThisConnection`; `LinkOk := IsConnected AND
   inputsThisConnection > 0 AND NOT inputTimer.Q`.
4. **Stations:** `StationLogic.Run` per station; stop, `Error` or `NOT
   linkOk` force `Running := FALSE` before start is looked at (S2). Lamps and
   15 belt commands from `Running` / `Error`.
5. **Layout check:** once per connection, queued only while connected and
   `NOT tcpClient.IsSending()`; `Sending` until `SendDoneCount` changes
   (`Sent`) or `SendError` (`ToSend`, retried).
6. **Outputs:** only when `checkState = Sent AND LayoutChecked AND LayoutOk`
   (evaluation #2) the output frame is packed and queued every scan.
7. **Report:** `bridge.Run()` every scan whatever `ReportToBridge` (#3); the
   reporter and record only while `ReportToBridge`.

## 6. Failure modes and safety

| Event | Behaviour |
|---|---|
| Link lost | `TcpClient` clears its mailboxes (no output frame replayed); `simIn` and `inputsThisConnection` cleared; `LinkOk` FALSE, so every station stops; layout check reset |
| Reconnect | `LinkOk` stays FALSE until an input frame arrives on the new connection; layout check sent again; outputs only after a new matching answer |
| Layout mismatch | `LayoutOk` FALSE: no output frame is ever sent on this connection. The request stays in the mailbox and is re-sent every 10 ms; each mismatch answer counts `LayoutMismatches` |
| Input of another size | Ignored, `InputSizeErrorCount`+1 |
| Input stops, link stays up | After 1 s, `inputTimer.Q`: `LinkOk` FALSE, stations stop |
| Jam | `Error` latched; `RESET` clears it, restart needs `START` |

**Who stops the belts:** this program. `StationLogic` takes `linkOk` as a
stop condition; the libraries only report.

**Gaps against S3/S5 (in the code now):**
- After a reconnect `LinkOk` needs an input frame on the new connection
  (`inputsThisConnection`), and `simIn` was cleared on the loss, so no
  station runs on an old image. But `StationLogic` treats `start` as a
  level: a START held in the first new image starts the station.
- Inputs are used (by size only) before the layout is confirmed; only the
  outputs are gated.
- `reset` and `start` held in the same scan clear `Error` and start the
  station in that scan.

S1: stations start stopped; no output frame before the layout answer. S4:
input size checked; parser and codec as in their documents. S6: 16 frames
per scan.

## 7. Configuration and limits

| Item | Value |
|---|---|
| Simulator / bridge | `192.168.10.11` port 5001 (id 3) / 5002 (id 4), `hardwareID` 64 |
| Send period: simulator / bridge / report | 10 ms / 100 ms / 100 ms |
| `MAX_FRAMES_PER_SCAN`, `INPUT_TIMEOUT`, `JAM_TIME`, `BELT_SPEED` | 16, 1 s, 10 s, 0.5 m/s |
| `outBuffer` | 1024 bytes (`Sim_Output` 122) |
| Generated contract | `CONTRACT_FINGERPRINT 16#CE40E497`; regenerate sim_io.st when the layout changes |

## 8. Verification

AxUnit (`test/`, 6 tests):
- `station_logic_test.st`: `start_stop_and_link` (no start without link,
  link loss stops), `an_error_waits_for_reset`. The jam timer is not tested.
- `sim_io_test.st` U-IO-1..4: serializers byte for byte, tags, a short buffer
  left alone.

Python ([tools/test_st_sim.py](../../tools/test_st_sim.py)
`DemoProgramTest`, against a fake simulator over TCP, `ReportToBridge`
FALSE): the layout check content, `LayoutOk`, station 1 running, the output
frame's lamps and belt speed, then a simulator restart: `LinkLostCount`, a
second accept, `LayoutOk` and `LinkOk` again.

Not covered: a layout mismatch (no outputs, `LayoutMismatches`); the
reconnect case in section 6 (the fake simulator holds START pressed, so the
test passes either way); the reporter in the demo; input size errors; the
jam.

## 9. Open issues

From [code-evaluation.md](../code-evaluation.md): #2 and #3 are fixed in this
program; mismatches are counted here too (`LayoutMismatches`).

Found while writing this document:
- `LinkOk` after a reconnect (section 6): fixed (`inputsThisConnection`,
  `simIn` cleared on link loss).
- The layout request repeats every period while the layouts differ.
- sim_io_test.st's header: fixed, it points to `src/sim_io.st`.
- `LayoutMismatches` is not in
  [sim_exchange_demo.mon](../../tests/sim-exchange/monitor/sim_exchange_demo.mon).
