# axdev-communication

Message plumbing for SIMATIC AX (S7-1500) on top of [axdev-tcp](../axdev-tcp/README.md): routing by message type,
link watchdog, MQTT, a record writer. Namespace `AxDev.Communication` (shared with axdev-tcp). It knows no wire
protocol and no application. The TCP transport, the framing (`IFrameCodec`, `TcpStreamParser`, ready-made codecs),
`CopyBytes` and the metrics are in **axdev-tcp**, which this library depends on.

| POU | What it does |
|---|---|
| `SoloSendState` | ToSend, Sending, Sent: a frame that must go out alone once per connection (a field list, a layout check) |
| `RecordWriter` | A record of named values for a monitor: the field names and types once (`Schema`), the values every time (`Values`), little-endian |
| `ITransport`, `ManualTransport` | A connection's send side as a sender uses it (`Connected`, `IsSending`, `SendsDone`, `SendFailed`, `QueueSend`); `TcpClient` implements it, `ManualTransport` is the test double (connected when told, keeps the last frame, `CompleteSend()`) |
| `MessageRouter`, `IMessageHandler` | A message type (BYTE) to its handler, O(1): `Register` (`Duplicate`, `Invalid`; `Rejected`), `Unregister`, `Dispatch` (`NotFound`: `Unrouted`; a handler's failure: `Failed`) |
| `LinkWatchdog` | The link is OK while connected and messages keep coming: `Update(connected, received, now_ns)`, `Configure(limit_ns)` (1 s), `LinkOk`, `Drops`, `LastSeen_ns` |
| `MqttConnection`, `LatestMessageSink`, `IgnoreSink` | One MQTT connection on Siemens' `MQTTClient`: `Configure(brokerIp, clientId, keepAlive, connectionId, localPort, brokerPort) : Status` once, `Run()` every scan, `Subscribe(topic, sink)` (a full list refuses: `DroppedSubscribeCount`), `QueuePublish`. `LatestMessageSink` buffers the last message (`MessageBuffer`, `MessageReady`; chunks outside the data are clipped: `BadChunkCount`) |

## Use

```yaml
dependencies:
  axdev-communication: ^0.1.0          # brings axdev-tcp with it
```

A project that only needs TCP and framing depends on `axdev-tcp` alone. See that README for `TcpClient`, codecs and limits.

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
`axdev-types` (`Status`) and `axdev-tcp`.

