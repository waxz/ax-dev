# axdev-sim-exchange

The conveyor simulator's wire protocol for SIMATIC AX, namespace
`AxDev.SimExchange`, on top of [axdev-communication](../axdev-communication).
Use it in any AX application that talks to the simulator (`main.py`) or to its
Foxglove bridge (`plc_foxglove_bridge.py`).

| POU | What it does |
|---|---|
| `MagicFrameCodec` | The simulator's framing, an `IFrameCodec`: magic `12 34 56 78`, node id (`SendNodeId` / `ReceivedNodeId`), frame type (`SendFrameType` / `ReceivedFrameType`), little-endian length, payload, magic. Byte for byte the simulator's `TcpFrameCodec`. Rejects false markers, impossible lengths and frames larger than the receive array |
| `MagicMatcher` | Finds / matches the magic marker (used by the codec) |
| `BeamBlocked`, `AnyBeamBlocked` | A laser banner's beams as the generated frames hold them, one `ARRAY OF BYTE` for any number of beams: `BeamBlocked(index, beams)` is beam *i* (bit *i* MOD 8 of byte *i* DIV 8), `AnyBeamBlocked(beams)` is anything under the banner |
| `FoxgloveReporter` | Sends a `RecordWriter`'s record to the bridge over its own connection: the field list once per connection (frame type 10), then the values every period (type 11); the bridge publishes them as JSON on `/plc/json/<topic>` |

## What is not here

The message types depend on the layout, so each application generates its own
from the simulator's layout JSON: `Sim_Input`, `Sim_Output`, their serializers
and `SimIoContract` (frame types, sizes, layout fingerprints). In this
repository's app:

```powershell
python tools/generate_st_serde.py --sim-config <python_sim>\station_1.json --frames Sim_Input,Sim_Output --namespace AxDev.Tests.SimExchange.Io -o tests/sim-exchange/src/sim_io.st
```

The integration test `tests/sim-exchange/src/sim_exchange_demo.st` shows the whole
exchange: receive by frame type, layout check, send, report.

## Use

```yaml
dependencies:
  axdev-communication: ^0.1.0
  axdev-sim-exchange: ^0.1.0
```

```
USING AxDev.Communication;
USING AxDev.SimExchange;

    VAR
        client : TcpClient;
        parser : TcpStreamParser;
        codec : MagicFrameCodec;
        reporter : FoxgloveReporter;
        rec : RecordWriter;
    END_VAR

    parser.Configure(frameCodec := codec);
    ...
    IF parser.NextFrame() AND codec.ReceivedFrameType = BYTE#1 THEN   // IO_MAPPING
        ;  // DeserializeFromBytes(...) from parser.ExtractedPayload
    END_IF;

    reporter.Run();
    IF reporter.Due THEN
        rec.Begin(topic := 'stations', withFieldList := reporter.FieldListDue);
        rec.AddBool('link_ok', linkOk);
        IF rec.Finish() THEN
            reporter.Send(fieldList := rec.Schema, fieldListLength := rec.SchemaLength,
                          values := rec.Values, valuesLength := rec.ValuesLength);
        END_IF;
    END_IF;
```

Use the frame-type constants of the generated `SimIoContract` rather than
numbers: it has every type the simulator knows. The codec's own `FRAME_TYPE_*`
constants cover only three of them (IO_MAPPING, METRIC_LAYOUT_1, LAYOUT_CHECK).
A belt's drive feedback is the belt's own (`feedback` in the layout), in the
input frame.

## Tests

`test/`: `MagicFrameCodec` (`Pack`, and `TryExtract` on whole, partial, garbled
and impossible frames) and `TcpStreamParser` with it (split reads, two frames
in one read, garbage, `Execute`, a receive array not starting at 0). Every
expected frame is what the simulator's `TcpFrameCodec.pack` produces. In this
folder:

```powershell
apax install
apax test
```

## Limits

A frame is at most `MAX_PACKED_LENGTH` (4110) bytes to send and a payload at
most `MAX_PAYLOAD_LENGTH` (4096) bytes to receive ([docs/frame-size.md](../../docs/frame-size.md):
every size that changes with it). `axdev-communication`'s
limits apply as well.

## Publishing

Both libraries are workspace libraries, referenced by version. A workspace
library can be published as it is: Apax publishes its workspace dependencies'
versions (publish `axdev-communication` first).
