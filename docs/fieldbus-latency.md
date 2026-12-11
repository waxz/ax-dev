# Fieldbus latency on the PLC side: what we did, what limits it

The gateway side (the card's tiles, the numbers, the experiments and the conclusion) is in world-studio's
`docs/fieldbus.md`, section "Latency: what limits the round trip, what we tried, where it ends". This page is the PLC
program's part. Measured on PLCSIM (a Windows PC); a real CPU will differ.

**Result:** the TCP loop alone (the communication task writes `clock/ack_ns`, `AckFromControl` FALSE) went from about 32 ms
to **2.96 / 4.5 / 6.93 ms** (p50 / p95 / max) with a 1 ms communication task; the PLC's ping-pong from about 30 ms to
4.0 ms (least 2.01 ms). With the control program's acknowledgement (`AckFromControl` TRUE) the round trip is the whole
reaction: 4.0 to 4.7 ms with a 2 ms control task and a short program.

**Conclusion:** the TCP loop is within about 0.5 to 0.9 ms of its limit on PLCSIM. The medians over the task
interval T follow about 0.5 ms + 1.5 x T (T = 10, 5, 2, 1 ms: 14.9, 8.3, 3.6, 2.9 ms); at 1 ms the communication
program's own run time (0.7 ms of the scan) adds about 0.9 ms above the line, because the output leaves at the end of the
scan. Trimming that run time (about 0.3 ms to gain) is the one thing left; a shorter task is not affordable (the
communication scan takes 35 to 65% of PLCSIM's CPU). Details and the experiments: world-studio `docs/fieldbus.md`.

## What the library does now

- **`FastReceive`** (`FieldbusClient`, on by default, `TcpClient.ReceiveEveryScan`): the receive job is started again in
  the scan that took data, so data that arrived is read at the next scan, not two scans later. Ping-pong 30 to 20 ms at
  a 10 ms task.
- **`Flush`** (`IStreamTransport.Flush`, called by `FieldbusClient.Send` after the queued frame): the output frame is
  handed to the send job at the end of the scan that wrote it, not at the start of the next.
- **`Send` guards:** `Send` before `Configure` does nothing (two separate tests: a null transport in one `OR` expression
  can stop the CPU).
- **A changed layout is taken over:** `Configure` / `ConfigureSession` called again with other fingerprints or sizes (a
  program replaced in a running CPU keeps the instance with the old layout) updates them and starts the session again
  with a new layout check (`Ok`; the same layout still answers `Busy`). The demo calls `Configure` every scan.
- **Measuring aids** (read in the debug device): `SendLatencyUs()` / `SendLatencyMaxUs()` (the TCP send job's time),
  `RxWaitScans()` (scans from the receive job being satisfied to its next data), `RxLateHits()` and `PollReceiveTwice`
  (a second receive call at the end of the scan; off). Take them out of a real program.

## The demo's two tasks (`tests/plant-demo/src/config.st`)

```
TASK Main(Interval := T#2ms, Priority := 1);  PROGRAM P1 WITH Main : PlantDemoProgram;    // the control
TASK Comm(Interval := T#1ms, Priority := 1);  PROGRAM P2 WITH Comm : PlantDemoComm;       // ALL traffic with the gateway
```

- Everything that touches `gw` (the `TcpClient` is not task-safe) runs in `PlantDemoComm`: receive, the tags, the
  ping-pong history, the debug fields, `gw.Send`. The control program only reads `Tags` / `gw.State` and writes `Out`'s
  control fields and **`Out.clock.ack_ns` / `scan`** (the image it acted on), so the gateway's round trip is the whole
  reaction.
- **Whose acknowledgement.** `AckFromControl` (a global in `config.st`, FALSE by default) selects who writes
  `clock/ack_ns`: FALSE, the communication task (the newest image it read): the card's round trip is the TCP loop alone,
  about the ping-pong plus 2 ms; TRUE, the control program (the image its last scan acted on): the round trip is the
  whole reaction, which adds the wait for the control scan (half the `Main` interval on average) and its run time. The
  ping-pong does not depend on it.
- **At equal priority the tasks never interrupt each other.** The price: a control *scan* of E ms (its execution, not its
  interval) delays the next communication scan by up to E ms, and when E is a large share of the interval the link
  slows to about the control's pace. Measured on PLCSIM (Comm 1 ms, Main 10 ms, `ControlLoad_us` 6000): round trip
  p50 / p95 / max 31 / 46 / 58 ms (baseline 4.7 / 5.9 / 20), ping-pong median 9 ms (one control period), the PLC's
  output rate 177/s instead of about 970/s. With a 20 ms load and `Main` at 2 ms: round trip 176 ms, scan period 21 ms.
  `ControlLoad_us` (a global in `config.st`, 0 = off, at most 20000) makes the control program busy-wait that many
  microseconds a scan, to reproduce it: read the card's ping-pong, "PLC scan period" (its p95 and max in the tooltip,
  not the median) and the PLC's longest cycle. The `Main` interval must stay above the load.
- **Communication above control** (the demo's default now: `Comm` Priority 2, `Main` Priority 1; in SIMATIC AX a
  HIGHER value is the higher priority, unlike IEC 61131-3, range 1 to 20).
  The higher task interrupts the lower at any instruction, so they share no data directly. The communication task
  publishes a `ControlView` (the input image and the link state) and takes a `ControlResult` (the control's outputs,
  the acknowledgement, its timing); each is a whole struct copied between two increments of a counter (a seqlock). The
  control task, the lower one, repeats a read that a write interrupted (`viewRetries`); the communication task never
  waits for a writer it interrupted, it keeps the last whole result (`resultTorn`). Each task has its own
  `HighResClock`. With equal priorities the same code is correct and the counters stay 0.
  **Measured on PLCSIM** (Comm 1 ms priority 2, Main 10 ms priority 1, `ControlLoad_us` 6000): the link is fully
  protected (output rate 951 to 986/s, scan period 1.01 ms, ping-pong 4.0 ms, as with no load) and the round trip is
  still 33 / 45 / 53 ms (p50 / p95 / max), because the control scan now takes about 18 to 20 ms on the wall clock: the
  card's control cycle reads 20.67 ms for a 10 ms task. The CPU is saturated: the communication task uses 0.33 to 0.65 ms
  of every 1 ms scan (`dbg0`), the control needs 6 ms of CPU in every 10, so the control gets about a third of the CPU,
  its 6 ms take about 18 ms, and it overruns its interval every time. The control task's own clock (and so
  `ControlLoad_us`, `real0`) counts only the time the task itself runs (6.00 ms read, cycle 6.99 ms); the control cycle
  tile is timed by the communication task's clock, which is wall time. To test a long control program, keep the sum of
  the shares under 100%: the communication task's share (its execution / its interval: 33 to 65% here at 1 ms) plus
  the control's (its CPU time / its interval). The wall time of a control scan is about its CPU time / (1 - the
  communication share).
  | control load / `Main` | priorities | control cycle (wall) | output rate | ping-pong | round trip p50 / p95 / max |
  |---|---|---|---|---|---|
  | none, 2 ms | equal | 2 ms | 970/s | 3.9 ms | 4.7 / 5.9 / 20 ms |
  | 6000 us, 10 ms | equal | | 177/s | 9.0 ms | 31 / 46 / 58 ms |
  | 6000 us, 10 ms | Comm above control | 20.67 ms (overruns) | 951 to 986/s | 4.0 ms | 33 / 45 / 53 ms |
  | 2000 us, 4 ms | Comm above control | 7.07 ms (overruns) | 1064 to 1070/s | 4.0 ms | 13.6 / 18.7 to 19.7 / 22.8 to 25.5 ms |

  The 2000 us / 4 ms run needs 50% of the CPU for the control against a communication share of 34 to 65% (`dbg0`
  0.34 to 0.65 ms a scan), so the control scan still overruns its 4 ms interval (a cycle of 7 ms is a mix of 4 and 8 ms)
  and the reaction is about its cycle plus the link. On PLCSIM with a 1 ms communication task the budget left for the
  control is roughly 35 to 45% of the CPU. The equal priority run at the same load as the last row was not made.


## Limits

- The ping-pong is at least **two communication scans** (the CPU hands TCP data over at scan boundaries, both ways):
  1.95 ms at 1 ms, 4 at 2 ms, 20 at 10 ms; on PLCSIM it sometimes settles into three from one start to the next with the same
  code (not understood).
- The TCP loop alone is about **2.5 to 2.9 ms** here as the program is (2.0 to 2.5 ms with the communication scan
  trimmed); we measure 2.96 ms. The whole reaction adds the control's cycle and scan: half its interval plus its
  wall-clock scan time (4.0 to 4.7 ms with a 2 ms control task and a short program). The tail (p95 4.5, max 6.9 ms; up
  to 20 ms in some windows) is the PC's timing.
- Left to gain: trim the communication scan (0.7 ms; about 0.3 ms off), send only when something changed (about 4 times
  less gateway load), a faster image stream from the simulation (about 1 ms between an event and its image).
- The TCP stack may hold frames (Nagle): the gateway's `--ack-frames` answers each output image with a 1-byte frame (type
  14, counted by the library in `OtherFrames`) so the acknowledgement does not wait for the next input image.
