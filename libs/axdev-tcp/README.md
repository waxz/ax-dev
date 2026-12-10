# axdev-tcp

A generic TCP library for SIMATIC AX (S7-1500, OUC), namespace `AxDev.Communication` (the same namespace as
axdev-communication, so existing `USING` lines keep working). No wire protocol, no application: a protocol is plugged
in as an `IFrameCodec`. Design and evaluation: [docs/design/tcp-fieldbus-architecture.md](../../docs/design/tcp-fieldbus-architecture.md);
safety / efficiency audit and metrics: [AUDIT.md](AUDIT.md).

| POU | What it does |
|---|---|
| `TcpClient` | One OUC connection (`Connect` / `TcpSend` / `TcpReceive`): connects, retries every 2 s after an error, and after a lost link (`16#80A1`, `16#80C5` on send or receive) drops it with `Disconnect` and connects again: one state, `Connection` (`TcpConnectionState`: Connecting, RetryWait, Connected, Dropping). A send mailbox (`QueueSend`: cyclic, re-sent every period with its latest content; `QueueSendOnce`: sent once, for requests and commands) plus a lower-priority second one (`QueueMetricSend`) sharing the one `TcpSend`. Optional `Configure` arguments: `rxTimeout` (a silent peer for that long: drop and reconnect, counted in `SilentDropCount`), `retryDelay` / `retryDelayMax` (a failed connect waits `retryDelay`, doubling up to `retryDelayMax`; `RetryDelayNow`). `IsSending()`: a send is starting or in flight. Receives up to 4110 bytes (a whole frame) per scan into `ReceiveBuffer` / `ReceiveLength` |
| `IStreamTransport`, `LoopbackStreamTransport` | What a byte-stream session needs of its transport (`Run`, `Connected`, `FeedParser`, `QueueSend`, `QueueSendOnce`, `SetClock`, ...) as an interface; `TcpClient` implements it, and `LoopbackStreamTransport` is the test double (the test `Inject`s the peer's bytes and reads `LastSent`): a session runs in the simulator with no PLC |
| `LengthPrefixCodec`, `DelimiterCodec`, `FixedSizeCodec` | Ready-made `IFrameCodec`s (`frame_codecs.st`): `[length][payload]` (1, 2 or 4 length bytes, either byte order, optionally counting itself), `[start?][payload][end]` (a line, STX..ETX), and every frame the same size. Configure the public settings and use them: most protocols need no new code. Each counts what it refuses (`DroppedPackCount`) or drops to resync (`Resyncs`) |
| `IFrameCodec` | The contract a wire protocol implements: `Pack` a payload into a frame; `TryExtract` one frame at `Start` in a byte stream (found / bytes to skip / wait; every output counts from `Start`). A new wire protocol is one new codec |
| `TcpStreamParser` | Reassembles frames from the received bytes with any `IFrameCodec`: `Append` this scan's bytes, then `NextFrame()` once per frame. `Execute` does both and leaves the last frame. `Reset()` forgets the buffered bytes (call it when the connection is lost: a torn frame is never joined to the next connection's first bytes; `Resets`), `Buffered()` is the unread byte count. Reads from a moving `Head`: nothing is copied per frame or skip. A chunk that doesn't fit pushes the oldest unread bytes out (`OverflowCount`, `DroppedBytes`), a codec answer failing the size checks drops one byte (`RejectedFrameCount`) |
| `TimingStat`, `ClockDelayEstimator` | Min/max/mean/last of a duration; one-way delay between two clocks, drift-corrected. |
| `CopyBytes` | Copies bytes from one array to another as one block (`System.Data.Operations.CopyArray`), offsets from each lower bound: `WORD` status, nothing copied when it doesn't fit |
| `TcpBlockMove` | Moves bytes forward within one array (the parser's buffer), offsets from the lower bound: the overlapping case `CopyArray` does not document |

## Use

```yaml
dependencies:
  axdev-tcp: ^0.1.0          # a workspace library: resolved to libs/axdev-tcp
```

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

## Writing a codec

A TCP stream has no message boundaries; a protocol marks them its own way. `TcpStreamParser` only asks its codec:
*is there one complete frame at the front of these bytes, and where?* Start from the ready-made codecs; when none
fits (a magic marker with a header, a checksum, a nested length), implement `IFrameCodec` - two methods:

```
USING AxDev.Communication;

CLASS PUBLIC FINAL MyCodec IMPLEMENTS IFrameCodec
    VAR PUBLIC
        PackedBuffer : ARRAY[0..4109] OF BYTE;      // Pack's output ...
        PackedLength : UDINT := UDINT#0;            // ... for TcpClient.QueueSend
        DroppedPackCount : UDINT := UDINT#0;
        ReceivedType : BYTE;                        // header fields you want to read after NextFrame()
    END_VAR

    METHOD PUBLIC Pack
        VAR_IN_OUT  payload : ARRAY[*] OF BYTE;  END_VAR
        VAR_INPUT   payloadLength : UDINT;       END_VAR
        // refuse (count it, PackedLength := 0) what does not fit; else header + payload + trailer into PackedBuffer
    END_METHOD

    METHOD PUBLIC TryExtract                         // a pure oracle: never write Buffer
        VAR_IN_OUT  Buffer : ARRAY[*] OF BYTE;  END_VAR
        VAR_INPUT   Start : INT; BufferLength : INT; END_VAR     // read Buffer[LOWER_BOUND + Start + i]
        VAR_OUTPUT  Found : BOOL; SkipCount : INT; FrameSize : INT; PayloadOffset : INT; PayloadLength : INT; END_VAR
        // 1. too few bytes yet            -> Found FALSE, SkipCount 0 (wait for more)
        // 2. garbage in front / a false   -> Found FALSE, SkipCount n (the parser drops n bytes and asks again;
        //    header                          n >= BufferLength drops everything)
        // 3. a validated frame            -> Found TRUE, FrameSize (bytes to consume), PayloadOffset / PayloadLength
        //    (offsets count from Start); set header fields only now, so a rejected header never clobbers them
    END_METHOD
END_CLASS
```

Rules that keep a codec robust: range-check every length *before* narrowing it (a 4-byte length read as a DINT can be
negative or huge); never trust a length beyond `UPPER_BOUND(Buffer)`; drop at most what is certainly garbage so a
frame split across two segments is waited for, not lost; count refusals. The parser re-checks every answer against
its own capacities and drops one byte for a lie (`RejectedFrameCount`), so a faulty codec cannot overrun it. Tests: a
codec is tested through a real `TcpStreamParser` (see `test/frame_codecs_test.st`).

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

`test/`: the stream parser (overflow, reject counts, metrics, `DeferCopy`, `SkipAhead`), the three codecs, `TcpBlockMove`,
`TimingStat`, `ClockDelayEstimator`. `TcpClient` needs a PLC (or the Python simulation `tools/test_st_sim.py`, which
drives its retry and reconnect). Anything that talks through `IStreamTransport` is tested with `LoopbackStreamTransport`
(see axdev-fieldbus). In this folder: `apax install`, `apax test`.

## Dependencies

`@ax/simatic-communication` (OUC, `IPConfiguration`), `@ax/system-serde`, `@ax/system-strings`, `@ax/system-timer`,
`@ax/system-data`, `@ax/system-math`, at the versions of the `@ax/simatic-ax` 2510 catalog; and `axdev-types` (`Status`).
