# axdev-communication

A generic communication library for SIMATIC AX (S7-1500: OUC TCP, MQTT),
namespace `AxDev.Communication`. It knows no wire protocol and no application:
a protocol is plugged in as an `IFrameCodec`, messages go to handlers by type,
and what the payloads mean stays with the user.

| POU | What it does |
|---|---|
| `TcpClient` | One OUC connection (`Connect` / `TcpSend` / `TcpReceive`): connects, retries every 2 s after an error, and after a lost link (`16#80A1`, `16#80C5` on send or receive) drops it with `Disconnect` and connects again: one state, `Connection` (`TcpConnectionState`: Connecting, RetryWait, Connected, Dropping). A send mailbox (`QueueSend`) plus a lower-priority second one (`QueueMetricSend`) sharing the one `TcpSend`, each re-sent every period with its latest content. `IsSending()`: a send is starting or in flight. Receives up to 1024 bytes per scan into `ReceiveBuffer` / `ReceiveLength` |
| `IFrameCodec` | The contract a wire protocol implements: `Pack` a payload into a frame; `TryExtract` one frame from the front of a byte stream (found / bytes to skip / wait) |
| `TcpStreamParser` | Reassembles frames from the received bytes with any `IFrameCodec`: `Append` this scan's bytes, then `NextFrame()` once per frame. `Execute` does both and leaves the last frame. A chunk that doesn't fit is refused (`OverflowCount`), a codec answer failing the size checks drops one byte (`RejectedFrameCount`) |
| `SoloSendState` | ToSend, Sending, Sent: a frame that must go out alone once per connection (a field list, a layout check) |
| `RecordWriter` | A record of named values for a monitor: the field names and types once (`Schema`), the values every time (`Values`), little-endian |
| `ITransport`, `ManualTransport` | A connection's send side as a sender uses it (`Connected`, `IsSending`, `SendsDone`, `SendFailed`, `QueueSend`); `TcpClient` implements it, `ManualTransport` is the test double (connected when told, keeps the last frame, `CompleteSend()`) |
| `MessageRouter`, `IMessageHandler` | A message type (BYTE) to its handler, O(1): `Register` (`Duplicate`, `Invalid`; `Rejected`), `Unregister`, `Dispatch` (`NotFound`: `Unrouted`; a handler's failure: `Failed`) |
| `LinkWatchdog` | The link is OK while connected and messages keep coming: `Update(connected, received, now_ns)`, `Configure(limit_ns)` (1 s), `LinkOk`, `Drops`, `LastSeen_ns` |
| `MqttConnection`, `LatestMessageSink`, `IgnoreSink` | One MQTT connection on Siemens' `MQTTClient`: `Configure(brokerIp, clientId, keepAlive, connectionId, localPort, brokerPort) : Status` once, `Run()` every scan, `Subscribe(topic, sink)` (a full list refuses: `DroppedSubscribeCount`), `QueuePublish`. `LatestMessageSink` buffers the last message (`MessageBuffer`, `MessageReady`; chunks outside the data are clipped: `BadChunkCount`) |
| `CopyBytes` | Copies bytes from one array to another as one block (`System.Data.Operations.CopyArray`), offsets from each lower bound: `WORD` status, nothing copied when it doesn't fit |
| `TcpBlockMove` | Moves bytes forward within one array (the parser's buffer), offsets from the lower bound: the overlapping case `CopyArray` does not document |

## Use

In the application's `apax.yml`:

```yaml
dependencies:
  axdev-communication: ^0.1.0          # a workspace library: resolved to libs/axdev-communication
```

then `apax install`. In ST:

```
USING AxDev.Communication;

    VAR
        client : TcpClient;
        parser : TcpStreamParser;
        codec : MyCodec;                 // your IFrameCodec
        peer : Siemens.Simatic.Communication.IPConfiguration.IPv4 := [BYTE#192, BYTE#168, BYTE#10, BYTE#11];
    END_VAR

    client.Configure(remoteAddress := peer, remotePort := UINT#5001, connectionID := WORD#3, period := T#10MS);
    parser.Configure(frameCodec := codec);
    client.Run();                                        // every scan
    parser.Append(RxTemp := client.ReceiveBuffer, RxCount := client.ReceiveLength);
    WHILE parser.NextFrame() DO                          // bound it per scan in real code
        ;  // parser.ExtractedPayload[0..parser.ExtractedLength - 1], plus the codec's header fields
    END_WHILE;
    codec.Pack(payload := data, payloadLength := length);
    client.QueueSend(dataLength := codec.PackedLength, data := codec.PackedBuffer);
```

Each `connectionID` must be unique in the PLC program.

## Limits

| | Value | Constant |
|---|---|---|
| Largest message sent | 4110 bytes (a 4096-byte payload + 14) | `TcpClient.MAX_SEND_LENGTH` |
| Bytes received per scan | 4110 | `TcpClient.MAX_RECEIVE_LENGTH` |
| Stream buffer | 16384 bytes | `TcpStreamParser.BUFFER_CAPACITY` |
| Largest payload extracted | 4096 bytes | `TcpStreamParser.PAYLOAD_CAPACITY` |

To raise them (they change together with `MagicFrameCodec` and the
simulator): [docs/frame-size.md](../../docs/frame-size.md).
| Record size | 1000 bytes (field list and values each) | `RecordWriter.MAX_LENGTH` |

## Tests

`test/`: `RecordWriter` byte for byte (the expected bytes are what the conveyor
simulator's `plc_records.py` packs), `TcpBlockMove`, `CopyBytes`, the stream
parser's overflow and reject counts, `MessageRouter`, `LinkWatchdog` and
`LatestMessageSink`. In this folder:

```powershell
apax install
apax test
```

`TcpClient` and `MqttConnection` need a PLC (or the Python simulation
`tools/test_st_sim.py`, which drives `TcpClient`'s retry and reconnect).
Classes that send through an `ITransport` are tested with `ManualTransport`,
like `FoxgloveReporter` in `axdev-sim-exchange`; the parser is tested with a
real codec there too.

## Dependencies

`@ax/simatic-communication` (OUC, MQTT, `IPConfiguration`), `@ax/system-serde`,
`@ax/system-strings`, `@ax/system-timer` (`IEC.TON`), `@ax/system-data`
(`CopyArray`), at the versions of the `@ax/simatic-ax` 2510 catalog; and
`axdev-types` (`Status`).
