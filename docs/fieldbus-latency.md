# Fieldbus latency on the PLC side: what we did, what limits it

The gateway side (the card's tiles, the numbers, the experiments and the conclusion) is in world-studio's
`docs/fieldbus.md`, section "Latency: what limits the round trip, what we tried, where it ends". This page is the PLC
program's part. Measured on PLCSIM (a Windows PC); a real CPU will differ.

**Result:** the demo's round trip (an event in the simulation to the PLC's output that includes it, the control reaction
included) went from about 32 ms to about 4 to 5 ms (p95 about 5 to 6 ms); the PLC's ping-pong from about 30 ms to 2 to 4 ms.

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
- **Equal priority tasks never interrupt each other**, so `Tags` and `Out` are never seen half written. The price: a
  control *scan* of E ms (its execution, not its interval) delays the next communication scan by up to E ms. The
  ping-pong's p95 and max grow with it. `ControlLoad_us` (a global in `config.st`, 0 = off, at most 20000) makes the
  control program busy-wait that many microseconds a scan, to measure it: read the card's ping-pong, "PLC scan period" and
  the PLC's longest cycle for a few values. A control program that is long needs slicing (`JobScheduler`), or a higher
  priority for the communication task plus a double-buffered hand-over of `Tags` / `Out` (not built; check first that the
  runtime preempts between priorities).

## Limits

- The ping-pong is at least **two communication scans** (the CPU hands TCP data over at scan boundaries, both ways):
  1.95 ms at 1 ms, 4 at 2 ms, 20 at 10 ms; on PLCSIM it sometimes settles into three from one start to the next with the same
  code (not understood).
- The whole reaction is about **3.5 to 4 ms** at best here (read the event, the control scan, the program, the link); we
  are at 4.0 to 4.7 ms. The tail (10 to 20 ms in a window) is the PC's timing.
- The TCP stack may hold frames (Nagle): the gateway's `--ack-frames` answers each output image with a 1-byte frame (type
  14, counted by the library in `OtherFrames`) so the acknowledgement does not wait for the next input image.
