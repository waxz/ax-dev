# axdev-fieldbus

The PLC's side of robotnode's fieldbus gateway for SIMATIC AX, namespace `AxDev.FieldbusLink`, on top of
[axdev-communication](../axdev-communication) (`TcpClient`, `TcpStreamParser`) and
[axdev-sim-exchange](../axdev-sim-exchange) (`MagicFrameCodec`). The protocol is documented in robotnode's
`docs/fieldbus.md` (frames, the session, the image packing).

| POU | What it does |
|---|---|
| `FieldbusClient` | One class for the whole session: connect (and reconnect), `LAYOUT_CHECK` until the verdict is 1, `HOLD` for the first output image, then the input image in and the whole output image out every scan |
| `FieldbusState` | `Disconnected`, `Checking`, `LayoutMismatch`, `Holding`, `Cyclic` |

## What is not here

What is inside an image depends on the channel, so it is generated, per application, from robotnode's channel:

```
python -m robotnode.fieldbus.st_export PROJECT --channel plc -o src/plc.st
```

(the studio's Fieldbus tab: PLC code, Download). `plc.st` is `NAMESPACE Fieldbus.<channel>`: the `Inputs` and
`Outputs` STRUCTs, `DeserializeFromBytes` (inputs, and outputs for HOLD), `SerializeToBytes` and `FieldbusContract`
(port, node, fingerprints, sizes). **Call them by their full name** (`Fieldbus.plc.DeserializeFromBytes(...)`) or
add `USING Fieldbus.plc;`: they are not in scope otherwise (`'SerializeToBytes' does not exist or is invalid in
current context`). `FieldbusClient` never looks inside an image.

## Use

```yaml
dependencies:
  axdev-fieldbus: ^0.1.0
  axdev-communication: ^0.1.0
  axdev-sim-exchange: ^0.1.0
```

Each scan, in this order:

```
gw.Receive(now_ns := now);                                   // connection, frames, session
IF gw.NewInput THEN                                          // the input image of this scan
    Fieldbus.plc.DeserializeFromBytes(startOffset := UDINT#0, source := gw.InputPayload, value := inputs);
END_IF;
IF gw.HoldNew THEN                                           // once per connection: the line as it is
    Fieldbus.plc.DeserializeFromBytes(startOffset := UDINT#0, source := gw.HoldPayload, value := outputs);
END_IF;
// ... the logic: change only what it decides (outputs.x.y := ...)
length := Fieldbus.plc.SerializeToBytes(startOffset := UDINT#0, value := outputs, dest := gw.OutputPayload);
gw.Send(payloadLength := length);                            // requests until cyclic, then the image every scan
```

`gw.Configure(...)` once, with the address, the node and the generated `FieldbusContract`'s values. A complete
program: `tests/fieldbus-demo`.

## Behaviour worth knowing

- **Outputs only after the layout matched**: the gateway takes an image only from a connection whose check gave
  verdict 1. Verdict 0 (`LayoutMismatch`): regenerate `plc.st`; the check is repeated every 5 s. Verdict 2: the
  simulation is not running yet; asked again every second.
- **Send every scan** once cyclic, even unchanged: it is the gateway's watchdog (default 0.5 s); silent, the line
  goes to its safe state (belts stopped).
- **Reconnect** starts the session again (check, HOLD); the outputs of the old connection are not sent. After a
  reconnect HOLD gives a stopped line: your logic starts it again on purpose.
- **The simulation restarted** (its `clock/t_ns` went back): call `gw.Resync()` to ask HOLD again.
- `gw.LinkOk`: cyclic and input frames arriving (no input for 1 s: FALSE). Counters and `LastText` (the gateway's
  last refusal text) are public for a monitor.
- Limits: images up to 4096 bytes (docs/frame-size.md).
- A parser reset on every lost connection (`TcpStreamParser.Reset`), requests (check, HOLD) sent once
  (`TcpClient.QueueSendOnce`), reconnect waits that back off 1 s to 8 s, and an optional `silentTimeout` in
  `Configure` (drop and reconnect when the gateway sends nothing for that long; keep it long: the gateway is silent
  while the simulation is paused).

## Latest frame only

The exchange is an I/O image, not a message queue: `LatestOnly` (default TRUE) copies only the newest input frame of
a scan into `InputPayload`; older ones are skipped without a copy (`SkippedInputFrames`; `InputFrames` counts the
images delivered, one per scan). Set `LatestOnly := FALSE` to copy every frame (the last still wins).

## Fault, enable, serializer checks

- `Fault` (FieldbusFault) says why `LinkOk` is FALSE in one value: NotConfigured, Disabled, NoConnection, CheckPending,
  LayoutMismatch, NoSimulation, HoldPending, InputTimeout (None when the link is up); `FaultSince_ns`, `FaultChanges`.
- `Enable := FALSE` closes the connection and keeps it closed (no reconnect attempts); `TRUE` opens it again.
- `CheckSerialized(used, expected)` after every generated `DeserializeFromBytes` / `SerializeToBytes`: the result must
  be the contract's size; otherwise `SerdeErrors` counts it.

## Transport and tests

`FieldbusClient` runs on an `IStreamTransport` (axdev-communication): `Configure(...)` makes a `TcpClient` for you;
`ConfigureSession(transport := ..., ...)` takes any transport, e.g. a `LoopbackStreamTransport` in a test, where the
test plays the gateway (`test/fieldbus_session_test.st`: 21 tests, no PLC, run by `python tools/st_sim_tests.py
libs/axdev-fieldbus`). Architecture and evaluation: `docs/design/tcp-fieldbus-architecture.md`.

## Wire format conformance

The framing is checked against robotnode's golden frames (`test/golden/fieldbus_frames.json`, a copy of
`robotnode/tests/golden/fieldbus_frames.json`). `test/golden_frames_test.st` is generated from it:
`python tools/gen_golden_frames.py --json <robotnode>/tests/golden/fieldbus_frames.json` takes a new copy and regenerates;
`python tools/gen_golden_frames.py --check` fails when the generated test is stale. Change the frame format in one
place and both sides' tests fail until the other follows.
