# TCP library, frame protocol and fieldbus client: architecture and evaluation

Status: design and evaluation of what exists (axdev-communication 0.1.0, axdev-sim-exchange, axdev-fieldbus), with a
ranked list of what is still missing for an industrial-grade library. Roadmap item 1 (the transport interface and the
session tests) is built; the rest (section 8) is not.
Measured only in the AX language server and the Python ST simulator (`tools/st_sim_tests.py`) and on a PLCSIM
Advanced session (see `libs/axdev-tcp/AUDIT.md`); no real-CPU timing.

Related: [axdev-communication.md](axdev-communication.md) (the module design), [axdev-sim-exchange.md](axdev-sim-exchange.md),
[../frame-size.md](../frame-size.md) (every size that must change together), the gateway side in robotnode
(`docs/fieldbus.md`: the frame format, the session, the limits).

## 1. The idea in one picture

Three roles, one direction of dependency. Each role is replaceable without touching the others.

```
 APPLICATION      FieldbusClient / your program        what the bytes MEAN for this plant: session, logic
                       |  uses
 DATA MAPPING     generated  Serialize / Deserialize   a layout (tags) <-> a payload of N bytes, + fingerprint
                       |  (payload bytes)
 WIRE PROTOCOL    IFrameCodec implementations          how ONE message is marked in a byte stream
   (examples)     MagicFrameCodec, LengthPrefixCodec,  Pack(payload) -> frame ; TryExtract(stream) -> frame?
                  DelimiterCodec, FixedSizeCodec
                       |  frames
 FRAMING          TcpStreamParser                      stream chunks -> frames; resync, overflow, counters
                       |  stream chunks
 TRANSPORT        TcpClient                            one OUC connection: connect, retry, send, receive
```

The library is the bottom two boxes plus the `IFrameCodec` contract. The protocol and the application are *users* of
it. A new protocol is one class (a codec); a new plant is a new generated layout and an application that calls the
same client.

| Role | Where | Knows about | Must not know about |
|---|---|---|---|
| Transport | `TcpClient` (axdev-tcp) | OUC blocks, connection state, mailboxes, buffer limits | any frame layout |
| Framing | `TcpStreamParser`, `IFrameCodec` | the stream buffer, what a codec answers | what a frame means |
| Wire protocol | `MagicFrameCodec` (axdev-sim-exchange), the three ready-made codecs | its own marker / length rules | the plant, the session |
| Data mapping | generated `Fieldbus.<channel>` (robotnode `st_export.py`) | tag layout, byte offsets, fingerprints | the transport |
| Application | `FieldbusClient`, the program | the session (check, HOLD, cyclic), timing, the plant | OUC, the stream buffer |

## 2. The contracts

### 2.0 The transport seam: `IStreamTransport`
What a byte-stream session needs of its transport, as an interface (it extends `ITransport`): `Run`, `Connected`,
`FeedParser(parser)` (this scan's chunk into the parser's buffer, no extra copy), `QueueSend` (cyclic),
`QueueSendOnce`, `SetClock`, `ConnectedForNs`, `FootprintBytes`. Two implementations: `TcpClient` (a PLC) and
`LoopbackStreamTransport` (a test: the test plays the peer with `Inject`, reads what the session sent from
`LastSent`, `SentOnceCount`, `SentCyclicCount`, and drops the connection with `Up := FALSE`). `FieldbusClient` runs on
the interface: `Configure(...)` (TCP: makes and configures its own `TcpClient`) or `ConfigureSession(transport, ...)`
(any transport).

### 2.1 Transport: `TcpClient`
- One connection, called every scan: `Run()` after `Configure(...)` (once; later calls return `Busy`).
- States: `Connecting`, `RetryWait`, `Connected`, `Dropping`. Failed connects wait `retryDelay`, doubling up to
  `retryDelayMax`; a good connection restores the first delay. Optional `rxTimeout` drops a silent peer.
- Send: two mailboxes. `QueueSend` is **cyclic and latest-wins** (re-sent every period; a state channel, not a queue);
  `QueueSendOnce` sends one frame once; `QueueMetricSend` is the lower-priority second mailbox. Mailboxes are cleared
  on connect and on loss: a frame of an old connection is never replayed.
- Receive: `ReceiveBuffer` / `ReceiveLength` hold the chunk of this scan (`ReceiveNewData`).
- Limits: 4110 bytes per send / receive chunk (4096 payload + 14), one connection, one chunk per scan (the OUC
  receive block needs about two scans per exchange: expect a read every 20 ms at a 10 ms task).
- Metrics: counters for every outcome, `ConnectTime`, `UptimeNs`, `SinceReceiveNs`, `ReceivedBytes`, `FootprintBytes()`.

### 2.2 Framing: `IFrameCodec` and `TcpStreamParser`
`IFrameCodec` has two methods and is a **pure oracle** (never writes the buffer):

| Method | Contract |
|---|---|
| `Pack(payload, payloadLength)` | writes `PackedBuffer` / `PackedLength`; on refusal sets `PackedLength := 0` and counts `DroppedPackCount` |
| `TryExtract(Buffer, Start, BufferLength) -> Found, SkipCount, FrameSize, PayloadOffset, PayloadLength` | *not enough bytes*: `Found FALSE, SkipCount 0` (wait). *garbage in front / false header*: `Found FALSE, SkipCount n` (the parser drops n). *a validated frame*: `Found TRUE` with sizes; offsets count from `Start` |

`TcpStreamParser` guarantees, whatever the codec says: no read outside its buffer (it re-checks every answer,
`RejectedFrameCount`); bounded work per call (`MAX_DISCARDS_PER_CALL`); newest data wins on overflow (counted); a
payload copy that fails is dropped, never delivered (`CopyFailures`); `Reset()` on a lost connection. Modes:
`NextFrame` (copies the payload, one frame per call), `DeferCopy` + `CopyRange` (copy only the frame you keep) and
`SkipAhead(frameBytes)` (jump to the newest of a steady stream of equal-size frames after validating both ends).

### 2.3 Wire protocol (the worked example): `MagicFrameCodec`
`12 34 56 78 | node u8 | type u8 | length u32 LE | payload | 12 34 56 78` (14 bytes of overhead, payload at most 4096).
It rejects false markers and impossible lengths, never reads past the array, and sets the header fields
(`ReceivedNodeId`, `ReceivedFrameType`) only for a validated frame. It is byte-for-byte the gateway's codec on the
Python side.

The three ready-made codecs (`frame_codecs.st`) are the templates for everything else: `LengthPrefixCodec`
(`[length][payload]`, 1/2/4 bytes, either byte order), `DelimiterCodec` (`[start?][payload][end]`), `FixedSizeCodec`.

### 2.4 Data mapping: generated `Serialize` / `Deserialize`
Generated by robotnode from the layout, never edited. Per channel: the tag STRUCTs, `SerializeToBytes`,
`DeserializeFromBytes` (inputs and, for HOLD, outputs), and `FieldbusContract` (port, node, image sizes, **layout
fingerprints**, frame types). Properties:
- Bounds-checked: a too-short buffer returns `startOffset` and does nothing. **The return value must be checked**
  (`used = SIZE`); the demos still ignore it (see 7, item 7).
- The fingerprint is a hash of the layout. `LAYOUT_CHECK` compares both sides' fingerprints and sizes before any
  image flows: a changed layout fails loudly (`LayoutMismatches`, verdict 0) and does not silently misread bytes.
- Everything is little-endian, booleans are bits, so one image is dense (25 B in / 17 B out in the demo).

### 2.5 Application: `FieldbusClient`
One class owning a `TcpClient`, a `TcpStreamParser` and a `MagicFrameCodec`; a three-call scan protocol:

```
gw.Configure(...)          once   address, port, node, the contract's fingerprints and sizes
gw.Receive(now_ns)         first  connection, frames, session state, InputPayload / HoldPayload
   ...program: DeserializeFromBytes(gw.InputPayload), logic, SerializeToBytes(gw.OutputPayload)
gw.Send(payloadLength)     last   the request that is due, or the output image (every scan: it is the watchdog)
```

Session: `Disconnected -> Checking (LAYOUT_CHECK until verdict 1) -> Holding (HOLD until the line's outputs arrive) ->
Cyclic`. `LayoutMismatch` repeats the check slowly. `LinkOk` = cyclic and an input frame within `INPUT_TIMEOUT_NS`.
Metrics: counters, `ScanPeriod`, `InputPeriod`, `LoopLatency`, `RequestLatency`, `SimDelay` (see
`libs/axdev-tcp/AUDIT.md`), timing statistics reset on entering cyclic.

## 3. A scan, end to end

`TcpClient.Run` (OUC blocks, one chunk) -> `Parser.Append` (one `BlockMove`) -> [cyclic: `SkipAhead` to the newest
image] -> `NextFrame` loop (bounded, `MAX_FRAMES_PER_SCAN`) -> by frame type: IO (remember the newest position),
verdict, HOLD, text -> one `CopyRange` of the newest image into `InputPayload` -> your program ->
`SerializeToBytes` -> `Pack` -> `QueueSend`.
Work per scan is bounded and allocation-free; a hostile or broken peer can only cost counters.

## 4. Memory and limits (static, no allocation)

| Item | Bytes |
|---|---|
| `TcpClient` | about 25 K (6 buffers of 4110 + state) |
| `TcpStreamParser` | about 20.5 K (16384 stream buffer + 4096 payload) |
| `FieldbusClient` | the two above + 3 x 4096 images + small = about 58 K |

Limits (all in [../frame-size.md](../frame-size.md), checked by `tools/test_frame_limits.py`): payload 4096, stream
buffer 16384, 16 frames per scan, 64 resync steps per `NextFrame`, one connection per client.

## 5. Failure model

| Event | Handled by | Visible as |
|---|---|---|
| Peer down / refused | retry with backoff | `ConnectErrorCount`, `RetryDelayNow`, `State = Disconnected` |
| Connection lost | `Dropping`, mailboxes cleared, parser reset | `LinkLostCount`, `Reconnects` |
| Silent peer (no reset) | `rxTimeout` | `SilentDropCount` |
| Garbage / false marker | codec skip, parser resync | `DroppedBytes`, `RejectedFrameCount` |
| Stream outrun (scan slower than traffic) | newest wins | `OverflowCount`, `PeakUsePercent()` |
| Wrong layout | LAYOUT_CHECK verdict 0 | `LayoutMismatches`, `LastVerdict`, `LastText` |
| Wrong image size | frame dropped | `InputSizeErrors` |
| Peer paused (simulation) | input timeout | `LinkOk` FALSE; outputs forced by the program |
| Peer restarted (clock back) | `Resync()` | `ClockDelayEstimator.Resyncs` |

Security: plain TCP, no authentication, no encryption. Trusted, isolated network only (a tunnel for anything else).
This code is standard (non-safety) PLC code: it must never be the only protection of a person (see the safety
principles in [README.md](README.md)).

## 6. Writing your own protocol

1. **Choose the framing.** Does one of the ready-made codecs fit? Configure it and stop here.
2. **Otherwise implement `IFrameCodec`** (template and rules in `libs/axdev-tcp/README.md`, "Writing a
   codec"). Test it through a real `TcpStreamParser`: split chunks, garbage in front, a bad length, an over-long
   frame, a frame that does not fit (`test/frame_codecs_test.st` is the pattern).
3. **Define the payload layout** (a tag list) and generate or hand-write bounds-checked `Serialize` / `Deserialize`
   returning the end offset; add a **fingerprint** of the layout and a check exchange at connect.
4. **Write the session** as a small state machine over `TcpClient` + parser (copy `FieldbusClient`'s shape: configure
   once, receive first, send last, one cyclic image, requests via `QueueSendOnce`).
5. **Put metrics in from day one** (`TimingStat`, the counters above) and a monitor file.

## 7. Evaluation

Ratings: strong / adequate / weak. Evidence in the code and tests; "not measured on a real CPU" applies to all
timing statements.

### What is strong
- **Layering and the codec seam.** The transport knows no frame layout, the parser knows no frame meaning, and a
  protocol is one class. Four codecs already prove the seam (strong).
- **Memory and bounded work.** Static buffers, no dynamic allocation, bounded loops per scan, explicit capacities
  (strong).
- **Defensive parsing.** Every codec answer is re-checked by the parser; copy results are checked; hostile input
  costs counters only. 38 unit tests cover the parser, the codecs, the metrics (strong).
- **Layout safety.** Fingerprint check before any image flows; generated, bounds-checked serializers (strong).
- **Observability.** Counters for every outcome, timing statistics, memory footprint, a monitor file (strong).
- **I/O-mapping semantics.** Latest-frame-only reading, cyclic latest-wins output, requests sent once (strong).

### Gaps, in order of importance

| # | Gap | Why it matters | Rating |
|---|---|---|---|
| 1 | ~~`FieldbusClient` owns a concrete `TcpClient`; the session had no automated test.~~ **Closed:** it runs on `IStreamTransport`; 21 session tests run in the simulator on a `LoopbackStreamTransport` (connect, check contents, verdicts 0/1/2, HOLD, cyclic, newest image only, split chunks, garbage, wrong size, text, unknown type, loss and reconnect, input timeout, request repeat, a torn frame, configuration). Mutation-checked: changing a frame type, removing the parser reset or the skip counter each fails a test. | | closed |
| 2 | ~~`ITransport` is not the seam.~~ **Closed:** `IStreamTransport` (section 2.0). | | closed |
| 3 | ~~Frame-type constants in four places, no shared test vectors.~~ **Closed for the framing:** one golden file (`robotnode/tests/golden/fieldbus_frames.json`) is checked by robotnode's pytest and generates the ST test `libs/axdev-fieldbus/test/golden_frames_test.st` (`tools/gen_golden_frames.py`): 7 pack cases and 6 stream cases (split inside the magic, garbage, impossible length, bad trailer, two frames) must match byte for byte on both sides, plus the frame types against `FieldbusClient`. Still open: the generated `FieldbusContract`'s frame types are not in the golden file, and the layout-check answer is not golden. | | mostly closed |
| 4 | ~~Generated serializer results are ignored.~~ **Closed:** `FieldbusClient.CheckSerialized(used, expected)` counts `SerdeErrors`; both demos call it for every decode and the encode. | | closed |
| 5 | ~~No disable / close.~~ **Closed for stop and start:** `FieldbusClient.Enable` closes the connection (`TcpClient` goes to `Closed`: no attempts, mailboxes cleared, not counted as a lost link) and `TRUE` opens it again at once, through `IStreamTransport.SetEnabled`. Still open: re-pointing at another address at runtime (`Configure` is once-only), and the real `TcpClient` close path is tested in `tools/test_st_sim.py` (`TcpClientCloseAndSilenceTest`: real sockets through the OUC model, with the silent-peer timeout). | | mostly closed |
| 6 | ~~No structured fault code.~~ **Closed:** `Fault : FieldbusFault` (None, NotConfigured, Disabled, NoConnection, CheckPending, LayoutMismatch, NoSimulation, HoldPending, InputTimeout), `FaultSince_ns`, `FaultChanges`; one cell says why `LinkOk` is FALSE. | | closed |
| 7 | ~~`axdev-communication` hosts TCP and messaging together.~~ **Closed for the TCP library:** `libs/axdev-tcp` now holds `TcpClient`, the interfaces, framing, codecs, `CopyBytes`, the metrics and the loopback double; `axdev-communication` keeps messaging (router, MQTT, record writer) and depends on it. Same namespace, so no `USING` changes. Still open: `tcp_client_lib.st` mixes `TcpClient`, `IFrameCodec`, `CopyBytes`, `TcpBlockMove` in one file. Original gap: **`tcp_client_lib.st` mixes four things** (`TcpClient`, `IFrameCodec`, `CopyBytes`, `TcpBlockMove`) in 700 lines; `axdev-communication` also hosts messaging (MQTT, router, record writer), so the "TCP library" is not a separate package. | Harder to read, version and reuse; an app that wants only TCP pulls MQTT and messaging. | adequate |
| 8 | **`axdev-fieldbus` depends on the whole `axdev-sim-exchange`** (Foxglove reporter, laser-banner helpers) only for `MagicFrameCodec`. | The protocol belongs in its own small library (or in axdev-fieldbus). | adequate |
| 9 | Receive throughput bound by the OUC receive block (one chunk per about 2 scans). | Fine for I/O images at 20 ms; a hard limit if an edge must be seen in one 4 ms step. Mitigated by reading the newest image. | known limit |
| 10 | No TLS, no authentication. | Acceptable on an isolated test network only. | known limit |

## 8. Roadmap to industrial grade

Ordered by value for effort; each item is independent.

1. ~~**A stream-transport interface**~~ **Done** (gaps 1, 2): `IStreamTransport`, `LoopbackStreamTransport`,
   `FieldbusClient.ConfigureSession`, 21 session tests. Not yet covered: a HOLD that never answers (the request repeats
   every second, tested for the check only), a simulation restart (`Resync`), `silentTimeout` (it lives in `TcpClient`,
   not in the session), and `Close`.
2. ~~**Golden frames** shared by both languages~~ **Done** (gap 3, see the table). Next: add the generated
   `FieldbusContract` constants and the gateway's layout-check answer to the golden file.
3. ~~**`FaultCode` and `Enable`**~~ **Done** (gaps 5, 6): `Fault`, `Enable`, `IStreamTransport.SetEnabled`, `TcpClient.Closed`.
4. ~~**Check generated results**~~ **Done** (gap 4): `CheckSerialized` and `SerdeErrors`.
5. **Split packages**: ~~`axdev-tcp`~~ **done** (TcpClient, framing, codecs, metrics; `axdev-communication` and `axdev-fieldbus` depend on it). Still open and optional: a separate `axdev-messaging` (the rest of `axdev-communication` is already that) and `axdev-fieldbus-protocol` (MagicFrameCodec, frame types, now in `axdev-sim-exchange`) (gap 8).
6. **Hardware qualification**: run the metrics on a real S7-1500 under load, record cycle-time cost of the parser and
   copies per frame size, and commit the numbers next to the limits.

## 9. How this is tested

| Layer | Test | Where |
|---|---|---|
| Parser, codecs, metrics, clock-delay estimator | AxUnit, 38 tests (as of this writing), run without a licence by `tools/st_sim_tests.py` | `libs/axdev-communication/test` |
| `MagicFrameCodec`, laser-banner helpers, Foxglove reporter | 21 tests in the library | `libs/axdev-sim-exchange/test` |
| Wire format shared with the gateway | 15 pytest cases in robotnode and 14 generated AxUnit tests from the same golden JSON | `robotnode/tests/test_fieldbus_golden.py`, `libs/axdev-fieldbus/test/golden_frames_test.st` |
| `FieldbusClient` session | AxUnit, 27 session tests (incl. unanswered HOLD, Resync) (plus the golden tests) on a `LoopbackStreamTransport` | `libs/axdev-fieldbus/test` |
| `TcpClient` (OUC blocks, retry, mailboxes) | **only on a PLC** (monitor files: `tests/plant-demo/monitor/tcp_test.mon`, `tests/fieldbus-demo/monitor/fieldbus_demo.mon`) | needs a fake of the OUC blocks (not built) |
| End to end | gateway + PLCSIM Advanced, `tests/fieldbus-demo`, `tests/plant-demo` | `apax run play` / the demo READMEs |
