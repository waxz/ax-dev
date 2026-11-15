# axdev-sim-exchange

Library `libs/axdev-sim-exchange`, namespace `AxDev.SimExchange`, version 0.1.0.
Sources: [magic_frame_codec.st](../../libs/axdev-sim-exchange/src/magic_frame_codec.st),
[magic_matcher.st](../../libs/axdev-sim-exchange/src/magic_matcher.st),
[foxglove_reporter.st](../../libs/axdev-sim-exchange/src/foxglove_reporter.st),
[laser_banner.st](../../libs/axdev-sim-exchange/src/laser_banner.st).

## 1. Purpose and scope

The conveyor simulator's wire protocol on top of
[axdev-communication](axdev-communication.md): its frame format
(`MagicFrameCodec`), the report channel to its Foxglove bridge
(`FoxgloveReporter`), and helpers for laser-banner beam bytes.

It is **not**:
- the message contents: `Sim_Input`, `Sim_Output`, their serializers and
  `SimIoContract` (frame types, sizes, fingerprints) are generated per
  application from the layout JSON (`tools/generate_st_serde.py`);
- the layout check or the input/output exchange logic: those live in the
  application (`SimExchangeDemo`, `PlantLine`);
- link supervision or any stopping of machinery.

## 2. Place in the system

Layer: Communication, above `axdev-communication`. Depends on `axdev-types`,
`axdev-communication`, `@ax/system-serde`, `@ax/system-timer` and
`@ax/system-math` (`MIN` in `magic_frame_codec.st`)
([apax.yml](../../libs/axdev-sim-exchange/apax.yml)).

Used by `tests/sim-exchange` (`SimExchangeDemo`: codec, reporter,
`AnyBeamBlocked`) and `apps/warehouse-line` (`PlantLine`: codec).

## 3. Structure

| POU | Responsibility |
|---|---|
| `MagicMatcher` | `Check`: earliest marker `12 34 56 78` in the buffer; `MatchesAt`: marker at an offset. Both index from the lower bound and stay inside the array |
| `MagicFrameCodec` (`IFrameCodec`) | `Pack` a payload into a frame; `TryExtract` one frame from the front of a buffer; header fields `SendNodeId`, `SendFrameType`, `ReceivedNodeId`, `ReceivedFrameType` |
| `FoxgloveReporter` | Sends a `RecordWriter`'s output over an `ITransport`: field list (type `16#0A`) alone once per connection, then values (`16#0B`) |
| `BeamBlocked`, `AnyBeamBlocked` | Beam *i* = bit *i* MOD 8 of byte *i* DIV 8; out-of-range index gives FALSE |

Frame layout (matches the simulator's `TcpFrameCodec`):

| Offset | Content |
|---|---|
| 0..3 | magic `12 34 56 78` |
| 4 | node id |
| 5 | frame type |
| 6..9 | payload length, little-endian UDINT |
| 10.. | payload |
| 10+len..13+len | trailing magic |

## 4. Contracts

**`MagicFrameCodec.Pack(payload, payloadLength)`** — output in
`PackedBuffer[0..PackedLength-1]`, header bytes from `SendNodeId` /
`SendFrameType` as set **before** the call. On refusal `PackedLength := 0`
and `DroppedPackCount`+1: when `payloadLength > MAX_PACKED_LENGTH - 14`
(4096), when it exceeds `payload`'s size, or when `CopyBytes` fails. A caller
passing `PackedLength` 0 to `TcpClient.QueueSend` queues an empty frame; the
callers in this workspace do not check `PackedLength` before queuing except
`FoxgloveReporter`.

**`MagicFrameCodec.TryExtract`** — never writes `Buffer`; reads only
`MIN(BufferLength, array size)` bytes. `ReceivedNodeId` / `ReceivedFrameType`
are set only for an accepted frame, so read them right after `NextFrame()`
returns TRUE.

**`FoxgloveReporter`** — `Configure(transport, sendPeriod)` once (`Ok`;
`Busy` if already configured; `Invalid` for NULL). Every scan: `Run()`; when
`Due`, build the record with `withFieldList := FieldListDue` and call `Send`.
The record's field count must sit at offset 1 (UINT LE) of both arrays, as
`RecordWriter` writes it.

**Capacities:** `MAX_PACKED_LENGTH` 4110 (= `TcpClient.MAX_SEND_LENGTH`);
`MAX_PAYLOAD_LENGTH` 4096 received ([frame-size.md](../frame-size.md)) (fits `TcpStreamParser.PAYLOAD_LENGTH`
+ 1). No time input: `FoxgloveReporter` uses an `IEC.TON`.

## 5. Behaviour

**`TryExtract`**, in order:
1. fewer than 10 bytes: wait;
2. no marker: skip all but the last 3 bytes (a marker may be split);
3. marker at index > 0: skip up to it;
4. declared length < 0 or > 4096 (`MAX_PAYLOAD_LENGTH`): skip 1;
5. frame larger than the buffer array: skip 1;
6. incomplete: wait;
7. trailing marker missing: skip 1;
8. otherwise found: `FrameSize = 14 + length`, `PayloadOffset = 10`.

Each call is O(buffer) (`MagicMatcher.Check` scans).

**`FoxgloveReporter.Run`** — not connected: state `ToSend`. In `Sending`: a
change of `SendsDone()` since queuing gives `Sent`; `SendFailed()` gives
`ToSend`. `FieldListDue = (state = ToSend)`. `Due` pulses once per
`period` while connected.

**`FoxgloveReporter.Send`** — `ToSend`: only if `fieldListLength > 0` and
`NOT IsSending()`, pack the list, queue it, remember `SendsDone()`, go to
`Sending` (the values of that pass are not sent). `Sending`: nothing. `Sent`:
if the values' field count differs from the list's, back to `ToSend`; else
pack and queue the values.

## 6. Failure modes and safety

| Event | Behaviour |
|---|---|
| Garbage, false marker, impossible length, wrong trailer | Skipped (steps 2-7 in section 5); header fields not overwritten. The parser counts nothing for codec skips |
| Frame larger than the receive array | Header skipped one byte at a time, never read past the array (U-CODEC-12) |
| `Pack` too long / beyond the payload array / copy error | `PackedLength := 0`, `DroppedPackCount`+1 (S4, S7) |
| Lost link (reporter) | Next `Run` sees `Connected()` FALSE: field list sent again on the next connection; nothing else. The transport clears its mailbox |
| Field list send fails | `SendFailed()` sends the list again |
| Record layout changes | Field-count mismatch re-sends the list; a change of names or types with the same count is **not** detected |
| Reporter's frame too long | `DroppedCount`+1, not sent |

**Integrity:** a frame is accepted on its header, plausible length and
trailing marker; there is no checksum. After the stream parser refuses a chunk
(a gap in the stream), a header from before the gap is accepted if the bytes
at its declared end happen to be a marker, and its payload is then a mix of
two frames. Applications should check the payload size per frame type (the
demo and `PlantLine` do).

**Safety relevance:** the codec only decides frame boundaries (S4). The
reporter is monitoring only: its frames carry no commands, and losing them
is harmless. Which frame type is a command, and what to do on link loss, is
the application's.

**S-principles kept:** S4 (every length checked, both directions), S6 (bounded
by the buffer), S7 (`DroppedPackCount`, `DroppedCount`), S5 for the field list
(once per connection).

**Not done:** no node-id filtering (`ReceivedNodeId` is reported, never
checked); `FoxgloveReporter.Send` does not check that `fieldList` / `values`
hold at least 3 bytes before `Deserialize` reads the field count.

## 7. Configuration and limits

| Setting | Default | Notes |
|---|---|---|
| `SendNodeId`, `SendFrameType` (public fields) | `16#00`, `FRAME_TYPE_IO_MAPPING` | Set before each `Pack` |
| `FoxgloveReporter.Configure.sendPeriod` | 100 ms | Not validated |
| `FRAME_TYPE_*` | IO_MAPPING 1, METRIC_LAYOUT_1 2, LAYOUT_CHECK 7 | Applications should use the generated `SimIoContract` constants |
| `FRAME_TYPE_RECORD_SCHEMA` / `_VALUES` | 10 / 11 | Reporter |

## 8. Verification

AxUnit (`test/`):
- `magic_frame_codec_test.st` U-CODEC-1..13: pack, empty payload, too long,
  longer than the payload array (`pack_longer_than_the_payload_is_dropped`:
  10 of 3 bytes refused), whole / partial / short frames, garbage, no marker, bad lengths, wrong
  trailer, never past the array, a non-zero lower bound. Expected bytes are
  the simulator's.
- `stream_parser_test.st` U-PARSE-1..5: `TcpStreamParser` with this codec
  (split reads, two frames per read with their types, garbage, `Execute`, a
  non-zero lower bound).
- `foxglove_reporter_test.st`: field list alone, then values, re-list on a
  count change and on a new connection (`ManualTransport`); `configure_once`.
- `laser_banner_test.st` U-BANNER-1..2.

Not covered: `SendFailed` in `FoxgloveReporter`; the gap case in
section 6.

## 9. Open issues

From [code-evaluation.md](../code-evaluation.md):
- **#17 (fixed):** `@ax/system-math` is declared in apax.yml.
- **#19 (partly fixed):** magic_frame_codec.st and foxglove_reporter.st
  carry `///`; laser_banner.st has little.
- **#22 (fixed)** one class per file (`MagicMatcher` in magic_matcher.st).

Found while writing this document: no checksum (section 6); a field rename
with the same count is not re-listed; `ReceivedNodeId` is never checked.
