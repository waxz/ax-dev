# axdev-communication

Library `libs/axdev-communication`, namespace `AxDev.Communication`, version 0.1.0.
Sources: [tcp_client_lib.st](../../libs/axdev-tcp/src/tcp_client_lib.st),
[tcp_stream_parser.st](../../libs/axdev-tcp/src/tcp_stream_parser.st),
[messaging.st](../../libs/axdev-communication/src/messaging.st) (the interfaces),
[manual_transport.st](../../libs/axdev-communication/src/manual_transport.st),
[message_router.st](../../libs/axdev-communication/src/message_router.st),
[link_watchdog.st](../../libs/axdev-communication/src/link_watchdog.st),
[mqtt_client.st](../../libs/axdev-communication/src/mqtt_client.st),
[latest_message_sink.st](../../libs/axdev-communication/src/latest_message_sink.st),
[ignore_sink.st](../../libs/axdev-communication/src/ignore_sink.st),
[record_writer.st](../../libs/axdev-communication/src/record_writer.st).

> Since this document was written the library gained ready-made codecs (`frame_codecs.st`), `TimingStat`,
> `ClockDelayEstimator`, parser metrics / `Reset` / `SkipAhead`, and the client's `QueueSendOnce`, `rxTimeout` and backoff.
> The current architecture, the contracts and the evaluation are in [tcp-fieldbus-architecture.md](tcp-fieldbus-architecture.md).

## 1. Purpose and scope

Generic transport plumbing for S7-1500 programs: one OUC TCP connection with
reconnect (`TcpClient`), frame reassembly from a byte stream with a pluggable
codec (`TcpStreamParser`, `IFrameCodec`), message dispatch by type
(`MessageRouter`), a link-alive check (`LinkWatchdog`), one MQTT connection
(`MqttConnection`) and a record encoder for a monitor (`RecordWriter`).

It is **not**:
- a wire protocol (the simulator's framing is in `axdev-sim-exchange`);
- an interpreter of payloads (that is the application's);
- a safety function. It reports link state (`IsConnected`, `LinkOk`); it never
  stops machinery. **The application must act on a lost link** (stop outputs,
  require a new START).

## 2. Place in the system

Layer: Communication. Depends on `axdev-types` (`Status`),
`@ax/simatic-communication` (OUC, MQTT, `IPConfiguration`), `@ax/system-serde`,
`@ax/system-strings`, `@ax/system-timer` (`IEC.TON`), `@ax/system-data`
(`CopyArray`) — see [apax.yml](../../libs/axdev-communication/apax.yml).

Used by `axdev-sim-exchange` (`MagicFrameCodec` implements `IFrameCodec`;
`FoxgloveReporter` sends through `ITransport`), `tests/sim-exchange`
(`SimExchangeDemo`) and `apps/warehouse-line` (`PlantLine`: `TcpClient`,
`TcpStreamParser`, `LinkWatchdog`, `SoloSendState`). Nothing in the workspace
uses `MqttConnection`, `MessageRouter` or `QueueMetricSend` today.

## 3. Structure

| POU | File | Responsibility |
|---|---|---|
| `TcpConnectionState` (enum) | tcp_client_lib.st | `Connecting`, `RetryWait`, `Connected`, `Dropping` |
| `SoloSendState` (enum) | tcp_client_lib.st | `ToSend`, `Sending`, `Sent`: a frame that must go out alone once per connection (used by callers) |
| `CopyBytes` (function) | tcp_client_lib.st | Block copy between two arrays via `CopyArray`, offsets from each lower bound; returns `CopyArray`'s `WORD` status, nothing copied on error |
| `TcpBlockMove` (function) | tcp_client_lib.st | Forward byte move within one array (overlap-safe when `dstOffset <= srcOffset`). **No bounds check**: callers guarantee the range |
| `TcpClient` | tcp_client_lib.st | One OUC connection: `Connect`, `TcpSend`, `TcpReceive`, `Disconnect`; two send mailboxes, each with its own buffer; `Configure : Status`; implements `ITransport` |
| `IFrameCodec` | tcp_client_lib.st | `Pack` (payload to frame, into the codec's own `PackedBuffer`) and `TryExtract` (one frame at the front of a buffer: found / skip / wait) |
| `TcpStreamParser` | tcp_stream_parser.st | 16384-byte stream buffer read from `Head` (no copy per frame); `Append`, `NextFrame` (one frame per call, at most `MAX_DISCARDS_PER_CALL` drops), `Execute` (both, keeps the last frame) |
| `ITransport`, `ManualTransport` | messaging.st, manual_transport.st | The send side a sender needs; `ManualTransport` is the test double |
| `IMessageHandler`, `MessageRouter` | messaging.st, message_router.st | 256-entry table, message type (`BYTE`) to handler |
| `LinkWatchdog` | link_watchdog.st | `LinkOk` = connected AND a message since connecting AND the last one no older than `Timeout_ns` |
| `MqttConnection` | mqtt_client.st | Wraps `Ip4AddressConnection` + `MQTTClient` + `TopicFilterSink` |
| `LatestMessageSink`, `IgnoreSink` | latest_message_sink.st, ignore_sink.st | `ITopicReceiveSink`s: buffer the latest message / discard |
| `RecordWriter` | record_writer.st | Field list (`Schema`) once, values (`Values`) every pass, little-endian |

## 4. Contracts

**Call order (per scan).** `Configure` once (`Ok`; a later call returns
`Busy` and changes nothing; bad settings return `Invalid`), then
every scan: `TcpClient.Run()`, `TcpStreamParser.Append(client.ReceiveBuffer,
client.ReceiveLength)`, `NextFrame()` in a loop **the caller bounds**, then
`QueueSend`. `ReceiveBuffer` / `ReceiveLength` are valid only for the scan in
which `Run` produced them (`ReceiveLength` is 0 on scans without new data).

**`TcpClient.QueueSend(dataLength, data)`** — raw, already-framed bytes.
- Refused and counted in `DroppedSendCount` (mailbox unchanged) when
  `dataLength > MAX_SEND_LENGTH` (4110), when `dataLength` exceeds `data`'s
  size, or when `CopyBytes` reports an error.
- Otherwise copied into the private `primaryBuffer`; accepted while a send is
  busy; the latest call wins.
- **The mailbox is not consumed by a send.** `sendQueued` stays TRUE, so the
  latest frame is re-sent every `period` until replaced or until the
  connection changes. Callers that must not repeat a command must keep
  queuing fresh data or rely on the mailbox clear (below).
- `QueueMetricSend` is the same with `metricSendBuffer`, `metricPeriod` and
  `DroppedMetricSendCount`. The primary always wins when both are due.

**`ITransport`** (`TcpClient`, `ManualTransport`): `Connected`, `IsSending`
(`SendBusy OR SendExecute`), `SendsDone` (= `PrimarySendsDone`, primary
sends only; `SendDoneCount` still counts both mailboxes), `SendFailed`
(= `SendError`, one-scan pulse), `QueueSend`. A "solo" frame is queued only
while `IsSending()` is FALSE; the next increase of `SendsDone` is then that
frame, whatever the metric mailbox does.

**`IFrameCodec.TryExtract`** must not modify `Buffer`. `Found=FALSE,
SkipCount=0` = wait; `SkipCount>0` = drop that many bytes; `Found=TRUE` gives
`FrameSize`, `PayloadOffset`, `PayloadLength`. The parser re-checks these.

**`IMessageHandler.Handle`** gets `payload[0..length-1]`; `MessageRouter`
does not check `length` against `payload` — the handler must.

**Time.** `LinkWatchdog.Update(connected, received, now_ns)` takes `now_ns`
(LINT ns) from the caller (C2). `TcpClient` and `MqttConnection` use
`IEC.TON` timers on the PLC clock, not `now_ns`.

**Capacities.**

| Constant | Value |
|---|---|
| `TcpClient.MAX_SEND_LENGTH` / `MAX_RECEIVE_LENGTH` | 4110 / 4110 bytes (a 4096-byte payload + 14) |
| `TcpStreamParser.BUFFER_CAPACITY` / `PAYLOAD_CAPACITY` | 16384 / 4096 bytes |

These follow the largest payload, `MagicFrameCodec.MAX_PAYLOAD_LENGTH`; to
raise them all together see [frame-size.md](../frame-size.md).
| `ManualTransport.CAPACITY` | 1024 (longer frames clipped silently: a test double) |
| `MqttConnection.MAX_PUBLISH_LENGTH` / `SUBSCRIBE_CAPACITY` | 256 bytes / 8 topics (MQTTClient's slots) |
| `LatestMessageSink.BUFFLENGTH` | 4096 bytes |
| `RecordWriter.MAX_LENGTH` | 1000 bytes each for `Schema` and `Values` |

`connectionID` must be unique on the PLC, across TCP and MQTT.

## 5. Behaviour

**`TcpClient.Run`** — one state, `Connection`:

```
Connecting --ConnectDone--> Connected      (ClearMailboxes)
Connecting --ConnectError--> RetryWait --retryTimer (2 s)--> Connecting
Connected --send/receive status 16#80A1 or 16#80C5--> Dropping   (LinkLostCount, ClearMailboxes)
Dropping --DisconnectDone or DisconnectError--> Connecting
```

- **C4:** after `Configure`, every OUC block (`connect`, `send`, `receive`,
  `disconnect`) and both send timers are called on every scan, with the state
  as their input. `retryTimer` is called every scan, also before
  `Configure`.
- **C5:** `connect.execute` = `Connecting AND NOT connect.busy` (a rising edge
  per attempt, `ConnectAttemptCount`); `disconnect.execute` = `Dropping AND NOT
  disconnect.busy`; `send.execute` (`SendExecute`) is held FALSE while
  `send.busy` or on the scan after a TRUE, so each send has a rising edge.
  `sendBuffer` / `sendLength` are written only when no send is busy, so the
  request stays unchanged while busy. `TcpReceive` runs with `enable :=
  IsConnected`, `adhocMode := TRUE`. Done/error are counted
  (`*DoneCount`, `*ErrorCount`); the last status other than `16#7000` is
  latched (`LastConnectStatus`, `LastSendStatus`, `LastReceiveStatus`).
- **Send arbitration:** not connected, busy, or just sent: nothing. Else the
  primary if queued and `sendTimer.Q` (copy `primaryBuffer` into
  `sendBuffer`); else the metric if queued and `metricSendTimer.Q`. The sending
  channel's timer restarts.

**`TcpStreamParser`** — the unread bytes are `Buffer[Head..Head+BufferLength-1]`.
`Append` copies the chunk behind them; only when it would not fit there are
the unread bytes moved to the front (`TcpBlockMove`), once. `NextFrame` asks
the codec (`TryExtract` with `Start := Head`) in a `WHILE BufferLength > 0`
loop: skips and rejects move `Head` and loop; a valid frame is copied to
`ExtractedPayload`, `Head` moves past it, and it returns TRUE. Nothing is
copied per frame or per skip. Every iteration drops at least one byte, and
the loop stops after `MAX_DISCARDS_PER_CALL` (64) iterations; the rest waits
for the next call (#18).

**`LinkWatchdog.Update`** — not connected clears `_seen`; a message sets it
and `LastSeen_ns`. `LinkOk` falling counts `Drops`.

**`MqttConnection.Run(ForceDisconnect, ForceReconnect)`** — before
`Configure`, only sets `StatusText`. Then: edges on the two inputs call
`mqtt.Disconnect()` / `mqtt.Connect()`; the first `Run` calls `Connect()`.
`mqtt.CyclicReceive()` and `mqtt.CyclicSend()` are called on every scan
(C4). `IsConnected` is derived from `mqtt.GetStatus()` each scan. On a
drop (connected last scan, not now) a waiting or busy publish is dropped
(`DroppedPublishCount`) and `Reconnects` is counted. Topics are not
subscribed again: Siemens' `MQTTClient` keeps its 8 subscription slots and
subscribes them again itself on every manual or automatic reconnect
(mqtt/mqttclient/subscribe.md), so a second `Subscribe` would only fill the
slots. `Subscribe` hands a topic to `MQTTClient` at once when configured
(Siemens allows it before `Connect`); topics listed earlier are handed over
by `Configure`; `Subscribed` is TRUE once none is pending. While connected
a queued publish is passed to `mqtt.Publish` (QoS `NoAck`); a publish
error counts `PublishErrorCount`. Reconnection is left to
`connection.AutoReconnect := TRUE`.

**`RecordWriter`** — `Begin`, `Add*` (same fields, same order every pass),
`Finish` (writes headers; FALSE when anything overflowed).

## 6. Failure modes and safety

| Event | What the code does | Safe state / who acts |
|---|---|---|
| **Lost link** (peer closes, restarts, cable; status `16#80A1` / `16#80C5` on send or receive) | `Connected` to `Dropping`; `IsConnected := FALSE` that scan; `LinkLostCount`+1; **both mailboxes cleared**; `Disconnect`, then `Connecting` | The library only reports. The application must stop its outputs on `NOT IsConnected` or `NOT LinkOk` |
| **Silent peer** (no FIN/RST, no data) | `TcpClient` stays `Connected`: it has no receive timeout | Only `LinkWatchdog` (no message within `Timeout_ns`) detects this. The application must use it |
| **Reconnect** | `ConnectDone` clears both mailboxes again, so nothing queued before the connection is sent on it (S5). Tested in tools/test_st_sim.py `TcpClientMailboxTest` | `LinkWatchdog` requires a new message after a reconnect before `LinkOk` (S5) |
| **Refused / failed connect** | `ConnectErrorCount`+1, `LastConnectStatus`; `RetryWait` 2 s, then retried forever. No local connect timeout: relies on `Connect` reporting an error | `IsConnected` stays FALSE |
| Other send / receive errors | Counted, status latched; connection kept. A failed send leaves the mailbox queued, so it is retried next period | — |
| **Oversized or inconsistent send** (beyond 4110 bytes or the caller's array, or a `CopyBytes` error) | `QueueSend` / `QueueMetricSend` refuse and count (`DroppedSendCount`, `DroppedMetricSendCount`); the previous mailbox content stays. Tested in `TcpClientMailboxTest` | Caller sees the counter only: no `Status` return |
| **Bad settings** (`remotePort` 0, `connectionID` 0, a period `<= 0`) | `Configure` returns `Invalid`, nothing set; the client stays idle (`IsConfigured` FALSE) | Caller must check the `Status` |
| **Bad receive chunk** (`RxCount` < 0 or beyond `RxTemp`) | `Append` refuses it, `BadChunkCount`+1, nothing read | — |
| **Oversized chunk** (does not fit behind the unread bytes in the 16384-byte buffer) | The oldest unread bytes are dropped to make room (a chunk larger than the buffer keeps its last 16384 bytes); `OverflowCount`+1, `DroppedBytes` counts them. The newest data wins | The stream has a cut at the front; the codec resynchronises on it |
| **Codec reports bad sizes** (`FrameSize` <= 0 or > buffered, payload negative, > `PAYLOAD_CAPACITY` (4096), or outside the frame) | `RejectedFrameCount`+1, one byte dropped, search continues. Nothing extracted | S4 kept against any codec |
| Router: unknown type / handler failure | `Unrouted` / `Failed` counted, `NotFound` / handler's `Status` returned | — |
| Time going backwards (`LinkWatchdog`) | `now_ns - LastSeen_ns` negative counts as fresh: `LinkOk` stays TRUE | Caller's clock must be monotonic |
| RecordWriter overflow | `Overflow`, `Finish` FALSE; caller must not send | — |

**S-principles.**
- S1: `TcpClient` starts `Connecting` but does nothing until `Configure`;
  mailboxes empty; `LinkWatchdog.LinkOk` FALSE until a message.
- S4: lengths checked against the caller's array in `QueueSend`,
  `QueueMetricSend`, `Append`; codec answers re-checked; `CopyBytes` status
  checked in `QueueSend` / `QueueMetricSend` (not in `Run`'s copies into
  `sendBuffer` or `NextFrame`'s payload copy, where the lengths are already
  bounded).
- S5: mailboxes cleared on connect and on link loss; `LinkWatchdog` needs a
  message per connection. Within one connection the last frame is repeated
  every period (see section 4).
- S6: per-scan work bounded by constants; one `NextFrame` call drops at
  most `MAX_DISCARDS_PER_CALL` times (#18); the caller bounds the number of
  `NextFrame` calls.
- S7: every refusal has a public counter; last OUC statuses latched.

**Deliberately not done:** no stopping of outputs, no message timeout in
`TcpClient`, no checksum in the parser (integrity is the codec's), no
`Status` return from `QueueSend`.

**MQTT: weaker than TCP; tested against a real broker in st_sim.**
- On a connection drop `MQTTClient` subscribes its slots again itself;
  `MqttConnection` only counts the drop (`Reconnects`).
- `MqttBrokerTest` (tools/test_st_sim.py) runs `MqttConnection`,
  `TopicFilterSink` and `LatestMessageSink` against the broker on
  127.0.0.1:1883 (skipped without one), on st_sim's model of
  `MQTTClient` (MQTT 3.1.1, QoS 0): publish and receive, a publish refused
  while disconnected, Disconnect holding, and the subscription working
  after a reconnect with the topic in one slot only. The model follows the
  Siemens documentation; the PLC's own client is only tested by
  `apax build` plus a run on the PLC.
- A publish waiting or busy when the connection drops is dropped and
  counted in `DroppedPublishCount` (`PublishBusy` cleared), never sent on
  the next connection (S5).
- `QueuePublish` refuses (counted) while disconnected, when a publish is
  already waiting or busy, when `dataLength` exceeds 256 or `data`'s size,
  and when `CopyBytes` reports an error.
- Publish errors count `PublishErrorCount` and set `LastErrorCode`.
- `Run` sets `Subscribed := TRUE` after a pending subscribe even if it
  returned an error.
- `LatestMessageSink`: `MessageReady` starts FALSE; `MessageLen` counts only
  the bytes stored; `LastMsgId` is a UDINT count of messages begun.
- `MqttConnection` has no transport seam, so it has no AxUnit test (#24),
  and it is not exercised in the Python simulation.

## 7. Configuration and limits

| Setting | Where | Default | Validated |
|---|---|---|---|
| `remoteAddress`, `remotePort`, `connectionID`, `hardwareID` | `TcpClient.Configure` | –, –, 1, 64 | Port 0 or id 0: `Invalid`; second call: `Busy` |
| `period` / `metricPeriod` | `TcpClient.Configure` | 1 s / 2 s | `<= 0`: `Invalid` |
| `retryDelay` | `TcpClient` private | 2 s | Not configurable |
| `limit_ns` | `LinkWatchdog.Configure` | 1 s | `<= 0` refused (`Invalid`) |
| `brokerIp`, `clientId`, `keepAlive`, `connectionId`, `localPort`, `brokerPort` | `MqttConnection.Configure` | –, –, 120 s, 1, 2001, 1883 | Zero id or port: `Invalid`; second call: `Busy` |

Capacities: section 4.

## 8. Verification

AxUnit (`test/`, run by `apax test`; in Python by `apax verify`):
- `messaging_test.st`: `router_dispatches_by_type`, `watchdog_needs_messages`
  (timeout, disconnect, a new connection needs a message), `CopyBytesTest`,
  `LatestMessageSinkTest` (`nothing_is_ready_before_a_message`; bad offsets
  clipped and counted), `TcpClientConfigureTest` (port 0 and id 0
  `Invalid`, then `Ok`, then `Busy`).
- `stream_parser_test.st`: `a_chunk_that_does_not_fit_pushes_the_oldest_out`,
  `a_chunk_larger_than_the_buffer_keeps_its_tail`,
  `a_backlog_survives_the_move_to_the_front`, `bad_codec_sizes_are_counted`.
- `tcp_block_move_test.st`, `record_writer_test.st` (byte for byte, overflow).
- The parser with a real codec: `axdev-sim-exchange`'s `stream_parser_test.st`.

Python, against real sockets ([tools/test_st_sim.py](../../tools/test_st_sim.py)):
- `TcpClientRetryTest`: a refused connect is retried.
- `TcpClientMailboxTest`: primary frames keep going out after a metric
  frame (separate primary buffer), `QueueSend` refusal of a length beyond
  the array, **no replay after a lost link and reconnect**.
- `DemoProgramTest`: the demo end to end, including a simulator restart.

Not covered: the parser's `BadChunkCount` and `MAX_DISCARDS_PER_CALL`
limit; `QueueMetricSend`'s refusals; a send or receive
error other than link loss; `Disconnect` failing; the silent-peer case with
`TcpClient`; `MqttConnection` entirely; `IgnoreSink`. Nothing has run on a
real PLC or under `apax build` / `apax test` (licence, see
[code-evaluation.md](../code-evaluation.md)).

## 9. Open issues

From [code-evaluation.md](../code-evaluation.md):
- **#10 (fixed):** MQTT leaves re-subscribing to `MQTTClient` (it does it
  on every reconnect), counts publish errors
  (`PublishErrorCount`), drops a busy publish on disconnect; `MessageLen`
  counts stored bytes; the `NewMessage` stub is gone.
- **#18 (fixed):** `NextFrame` is capped at `MAX_DISCARDS_PER_CALL` (64)
  drops per call.
- **#19 (mostly fixed):** tcp_client_lib.st, messaging.st and
  record_writer.st carry `///`; mqtt_client.st has few.
- **#20 (fixed)** names: `TcpStreamParser`; `TcpClient`'s OUC blocks are
  `connectJob`, `disconnectJob`, `sendJob`, `receiveJob`; typed literals in
  the parser.
- **#21 (fixed)** `BUFFER_CAPACITY` / `PAYLOAD_CAPACITY` (sizes, not last
  indexes); `MqttConnection.SUBSCRIBE_CAPACITY`.
- **#22 (fixed)** one class per file.
- **#24** tests missing for `QueueMetricSend` and `MqttConnection`.

Found while writing this document, not in the evaluation (the code items are
fixed since):
- `MqttConnection.QueuePublish` now checks the caller's array and the copy
  status, and refuses while disconnected.
- `TcpClient.Configure` returns a `Status` (`Invalid`, `Busy`).
- `ITransport.SendsDone` counts primary sends only (`PrimarySendsDone`).
- The evaluation's "Themes" 2 and 3 still describe the mailbox replay and the
  unchecked lengths as present; the Priority 1 status note (#4, #5) records
  them fixed, which matches the code.
- The "123A" typo in tcp_client_lib.st's header is gone.
