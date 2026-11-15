# AX ST Standard Library — Best Practices

How to actually use the SIMATIC AX standard libraries this project depends on
(`apax.yml`'s `dependencies:`/`devDependencies:` — `@ax/system*`,
`@ax/simatic-communication`, `@ax/system-serde`, `@ax/simatic-1500-clocks`, ...),
not the ST language itself. [st-coding-guide.md](st-coding-guide.md) covers language
syntax; [project-notes.md](project-notes.md) covers this project's own architecture.
This file covers idioms for the *library* calls, grounded in how they're actually
used in `src/` today, not the library docs' own generic examples.

## System.Serialization

Two layers, don't confuse them:

- **`Serialize` / `Deserialize`** — one scalar value at a time. Both take/return an
  `UDINT` byte offset, so sequential fields chain naturally:

  ```st
  offset := Serialize(offset, value.sensor_1_2_1, dest);
  offset := Serialize(offset, value.sensor_1_3_1, dest);
  ```

  If you only need one field at a known fixed offset, it's fine to call `Deserialize`
  as a bare statement and ignore the returned offset (see
  `MagicFrameCodec.TryExtract` in
  [magic_frame_codec.st](../libs/axdev-sim-exchange/src/magic_frame_codec.st):
  `Deserialize(4, Buffer, declaredLength);`).
- **`SerializeToBytes` / `DeserializeFromBytes`** — a whole `STRUCT` at once,
  generated per-type. **Don't hand-write these** — `src/types-generated.st` is
  produced by `tools/generate_st_serde.py` from `apps/warehouse-line/src/io/station_types.st`; see
  [project-notes.md → Codegen](project-notes.md#codegen) for the regenerate command
  and the bit-packing rule it follows. Hand-editing the generated file is exactly
  the kind of drift this repo has already been bitten by once (see
  [st-coding-guide.md §13](st-coding-guide.md#13-project-specific-conventions)).
- A `STRUCT`'s `BOOL` fields serialize as individual bits packed into a byte, not one
  byte each — see the next section for the manual equivalent, and the generated
  `DeserializeFromBytes`/`SerializeToBytes` for what the codegen emits around each
  bit (`GetBit`/`SetBit`, one `byteIdx` reused across consecutive bits in the same
  byte).

## System.BitAccess

`GetBit(byteValue, index)` / `SetBit(value := byteValue, index := i, bitValue :=
bool)` read/write one bit of a `BYTE`/`WORD`/etc. value. Use these instead of manual
shift-and-mask (`SHR`/`SHL`/`AND`) whenever you're addressing a *single* bit — see
`laser_banner_scanner.st`'s per-beam decode loop
(`_BEAM_BUFFER[i] := System.BitAccess.GetBit(input, i);`) and the generated
serialization helpers in `src/types-generated.st`. Reach for `SHR`/`SHL`/`AND`
directly only when you're genuinely doing multi-bit arithmetic (see
`TcpClient.QueueSend` in
[tcp_client_lib.st](../libs/axdev-communication/src/tcp_client_lib.st) building a 4-byte
little-endian length field), not single-bit access.

## System.Strings

Prefer these over manual byte/char loops for `STRING`/`WSTRING` work — `CONCAT`,
`ToWString`, and friends. This project's only current call sites are commented out
(`mqtt_test.st`'s dead status-message-building block), so treat them as available,
documented API rather than a battle-tested local idiom — check the official AX
docs for the current signature before relying on one.

## IEC Timers (`IEC.TON` / `TOF` / `TP`)

Declared as a field (`sendTimer : IEC.TON;`), called every cycle with named
parameters, read via `.Q` (elapsed) and `.ET` (elapsed time):

```st
sendTimer(IN := IsConnected AND sendQueued AND NOT sendTimer.Q, PT := sendPeriod);
SendExecute := IsConnected AND sendQueued AND sendTimer.Q AND NOT send.busy;
```

**Self-resetting oscillator idiom**: `IN := <condition> AND NOT timer.Q` re-arms the
timer automatically the cycle after it fires, instead of needing a separate
"acknowledge and reset" step. Used independently in two places —
`TcpClient`'s `sendTimer`/`retryTimer`
([tcp_client_lib.st](../libs/axdev-communication/src/tcp_client_lib.st)) and
`MqttDemoProgram`'s `outputPublishTimer`
(the former MQTT demo) — so treat it as the default
"do X every N ms while some condition holds" pattern rather than reinventing edge
tracking with extra `BOOL` flags.

A timer instance is per-purpose, not shared — `TcpClient` keeps `sendTimer` and
`retryTimer` as two separate `IEC.TON` fields even though both gate periodic
behavior, because they run on independent conditions and periods.

## Siemens.Simatic.Communication.OUC (`Connect` / `TcpSend` / `TcpReceive`)

Same `execute`/`busy`/`done`/`error`/`status` shape as `IEC.TON`, called every cycle
regardless of whether anything changed (see
[AGENTS.md](../AGENTS.md)'s cyclic-code guidance) — the block's own `busy` output is
what tells you whether your last `execute := TRUE` is still in flight:

```st
connect(
    execute := ConnectExecute,
    connectionID := config.ConnectionID,
    connectionConfiguration := config,
    done => ConnectDone,
    busy => ConnectBusy,
    error => ConnectError,
    status => ConnectStatus
);
```

- **`WORD#16#7000` is the "no error" status value.** Only latch a "last status" field
  when the current status differs from it, so the latched value reflects the most
  recent *real* problem instead of being overwritten by "OK" every single cycle:

  ```st
  IF ConnectStatus <> WORD#16#7000 THEN
      LastConnectStatus := ConnectStatus;
  END_IF;
  ```

  See `TcpClient.Run` in
  [tcp_client_lib.st](../libs/axdev-communication/src/tcp_client_lib.st) for the full pattern
  applied to `Connect`, `TcpSend`, and `TcpReceive` alike.
- **`ConnectionID` must be unique per connection block instance across the whole
  project** — including across transports (TCP and MQTT share the same ID space
  here). See [project-notes.md](project-notes.md#communication-architecture).
- `TcpReceive`'s `adhocMode := TRUE` plus a fixed-size `data`/`length` buffer is how
  this project reads a raw byte stream without OUC itself knowing about message
  boundaries — framing on top of that raw stream is `TcpStreamParser`'s job, not
  something OUC does for you (see
  [project-notes.md](project-notes.md#communication-architecture) for the
  `IFrameCodec` split).

## Siemens.Simatic.Communication.MQTT

`MqttConnection` ([mqtt_client.st](../libs/axdev-communication/src/mqtt_client.st))
wraps `Ip4AddressConnection` + `MQTTClient` + `TopicFilterSink` into one
`Configure()`/`Run()` pair — a good reference shape for wrapping any OUC/MQTT block
group behind a simpler class API:

- `mqtt.CyclicReceive()` and `mqtt.CyclicSend()` **must both run every cycle** for
  the client's internal state machine to progress — call them unconditionally in
  `Run()`, not just when you think there's something to send/receive (this is the
  concrete case behind the generic "communication blocks need per-cycle calls"
  guidance in [AGENTS.md](../AGENTS.md)). `CyclicReceive()` goes first (so a status
  change is visible the same cycle), `CyclicSend()` last.
- Drive behavior off `mqtt.GetStatus()` (a `CommunicationStatus` enum: `NotActive`,
  `Configured`, `Connecting`, `Connected`, `Disconnecting`, `Disconnected`), not off
  a locally-tracked "am I connected" flag that could drift from the block's real
  state — `IsConnected := (currentStatus = CommunicationStatus#Connected);` derives
  it fresh every cycle instead of latching it.
- `QueuePublish()` (queue now) is separate from the actual `mqtt.Publish()` call
  (issued from `Run()` once connected) — the same "queue a request, execute it from
  the cyclic state machine" split `TcpClient.QueueSend()`/`TcpClient.Run()` uses.
  Check `PublishBusy` before queuing again; a dropped/overwritten queue entry is
  silently lost otherwise.
- `QualityOfService#NoAck` is what this project currently publishes with — confirm
  the QoS your own message actually needs before assuming that default.
- Implement `ITopicReceiveSink` (see `LatestMessageSink`) to decouple "how a
  received MQTT payload gets buffered" from "what struct it eventually deserializes
  into" — the sink doesn't know or care about `Station_1_Input`; `Run()`'s caller
  deserializes `MessageBuffer` after checking `MessageReady`.

## System.Data.Operations

`CopyArray(srcArray, srcIndex, destIndex, count, destArray) : WORD` copies a
block between two arrays of one element type. Its indexes are array indexes,
not offsets: add `LOWER_BOUND` (axdev-communication's `CopyBytes` does).

- **Call it positionally.** With named arguments (`srcArray := ...`) the
  language server reports the call ambiguous (`Core.AmbiguousDeclaration`;
  AX 2510, system-data 10.4.16), even fully qualified. The package's own
  example is positional.
- **Its status says what didn't fit** (`16#8383` source too short, `16#8483`
  destination too short, ...), and nothing is copied then.
- **Don't use it within one array** (a buffer sliding down onto itself): the
  overlapping case isn't documented. A forward loop is safe for that.

## Siemens.Simatic.S71500.Clocks

`GetOperatingTime()` returns a millisecond counter that **wraps at ~24 days**
(0..2147483647 ms) — don't use it directly for anything that needs to survive a
rollover without special-casing it; see `AxDev.Schedule.OperatingTimeClock` in
[operating_time_clock.st](../libs/axdev-schedule/src/operating_time_clock.st), and prefer `HighResClock` for timing. 1 ms resolution, and the value is affected by the
PLC's operating mode (e.g. STOP), which matters for anything computing elapsed real
time across a mode change.

**Needs mocking under `axunitst`.** `apax build` warns "needs to be mocked during
testing... default values will be used if you are not testing directly on a plc"
for any call to a hardware-backed function like this one — that warning is a
reliable way to discover which library calls need test doubles before you write
tests that exercise them, not something to silence.

## System.Math / System.FastMath

`System.Math.Max/Min/FMod/Abs` and the `System.FastMath` equivalents (see
`math_test.st`) coexist as separate packages with matching-looking signatures — the
naming implies `FastMath` trades some precision/edge-case handling for speed, but
this project hasn't exercised that tradeoff enough to document it as verified fact.
Confirm the actual contract in the Siemens AX docs before swapping an existing
`Math` call for `FastMath`, rather than assuming they're interchangeable.

## AxUnit (`axunitst`)

The project's test framework (`test/*.st`, and `@ax/axunitst-analyzer.stc-plugin` in
the toolchain):

```st
USING AxUnit.Assert;

NAMESPACE Siemens.AX.Quickstart
    {TestFixture}
    CLASS SomeTest
        {test}
        METHOD PUBLIC test_something
            Equal(actual := computed, expected := 42);
            GreaterOrEqual(elapsed_ns, 10);
        END_METHOD
    END_CLASS
END_NAMESPACE
```

- `{TestFixture}` on the class, `{test}` on each test method — both required for the
  analyzer to discover it.
- Assertions (`Equal`, `NotEqual`, `Greater`, `GreaterOrEqual`, ...) accept either
  named (`actual :=`, `expected :=`) or positional arguments — this project mixes
  both; prefer named for anything beyond a trivial `Equal(a, b)`.
- One fixture class per concern, matching the existing `array_test.st`/
  `clock_test.st`/`math_test.st`/`type_test.st`/`vector_test.st` split — don't grow
  one fixture to cover unrelated POUs.
- Hardware-backed calls (see the Clocks section above) fall back to defaults under
  test rather than failing outright — a passing test involving one of these doesn't
  by itself prove the real hardware path works; watch the `apax build` "needs to be
  mocked" warnings for the calls actually reachable from your test.
