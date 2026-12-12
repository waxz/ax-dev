# The PLC <-> simulator frame size

How big one message between the PLC and the conveyor simulator can be,
every place that size is set, and how to raise it. The checks in
`tools/test_frame_limits.py` (part of `apax verify`) read all of these
sizes from their sources and fail when they disagree.

## The frame

Every message on the TCP link is one frame (`MagicFrameCodec` on the PLC,
`tcp_framed_transport.py` in the simulator):

```
| magic 4 | node id 1 | frame type 1 | length 4 | payload ... | magic 4 |
 \______________ header 10 bytes _____________/               trailer 4
```

The payload is a layout's I/O image (`Plant_Input`, `Plant_Output`), a
metrics report, or a layout check. A frame is **payload + 14 bytes**. The
length field is 4 bytes, so the format itself has no practical limit; the
buffers do.

## Today: payloads up to 4096 bytes, both ways

| Size | Value | Where | Rule |
|---|---|---|---|
| Largest payload | **4096** | `MagicFrameCodec.MAX_PAYLOAD_LENGTH` (`libs/axdev-sim-exchange/src/magic_frame_codec.st`) | the limit everything else follows (P) |
| Largest frame packed | 4110 | `MagicFrameCodec.MAX_PACKED_LENGTH` | >= P + 14 |
| Largest frame sent | 4110 | `TcpClient.MAX_SEND_LENGTH` (`libs/axdev-communication/src/tcp_client_lib.st`) | >= P + 14 |
| Bytes received per scan | 4110 | `TcpClient.MAX_RECEIVE_LENGTH` | > 0; a whole frame per scan keeps up with a fast sender |
| Largest payload extracted | 4096 | `TcpStreamParser.PAYLOAD_CAPACITY` (`libs/axdev-communication/src/tcp_stream_parser.st`) | >= P |
| Stream buffer | 16384 | `TcpStreamParser.BUFFER_CAPACITY` | >= a scan's receive + a partial frame (receive + P + 13), and <= 32767 (an INT) |
| An application's output payload buffer | 4096 | `outBuffer` in `apps/warehouse-line/src/programs/plant_line_program.st`, `_outBuffer` in `tests/plant-demo/src/plant_link.st`, `outBuffer` in `tests/sim-exchange/src/sim_exchange_demo.st` | >= that application's output frame (P to be safe) |
| The generators' check | 4096 | `PLC_MAX_PAYLOAD` in `tools/check_sim_serde.py`; the default of `tools/generate_st_serde.py --max-payload` (the simulator's) | = P |
| The simulator's check | 4096 | `PLC_MAX_PAYLOAD` in `python_sim/mqtt_data_exchange.py` and `python_sim/ax_export.py`; `AxExport.maxPayload`'s default in `python_sim/config_parser.py` (and the `maxPayload` saved in a layout's `axExport`) | = P |
| The simulator's receive | 4096 | `TcpStreamParser.PAYLOAD_LENGTH` in `python_sim/tcp_framed_transport.py` | >= P |

A frame bigger than P is refused when the code is generated
(`st_export.py`, `generate_st_serde.py`: "frame(s) larger than the PLC's
... payload") and warned about when the simulator starts, so it never
reaches the PLC to fail there.

History: 242 (an early client's 256-byte buffer), then 1010 (a 1024-byte
`TcpClient`), now 4096.

## To raise it

Pick the new largest payload P (say 8192). Then:

1. **The codec** (`magic_frame_codec.st`): `MAX_PAYLOAD_LENGTH := P`,
   `MAX_PACKED_LENGTH := P + 14`. Its frame size is an INT: P + 14 must
   stay <= 32767.
2. **The client** (`tcp_client_lib.st`): `MAX_SEND_LENGTH := P + 14`;
   `MAX_RECEIVE_LENGTH` to P + 14 as well (a whole frame per scan).
3. **The parser** (`tcp_stream_parser.st`): `PAYLOAD_CAPACITY := P`;
   `BUFFER_CAPACITY` at least `MAX_RECEIVE_LENGTH + P + 13`, rounded up
   (e.g. 4 x the frame), at most 32767 (it is an INT; beyond that the
   parser's indices must become DINT).
4. **Each application's output buffer**: `ARRAY[0..P - 1] OF BYTE` (it
   holds the payload before `Pack`).
5. **The generators** (`tools/check_sim_serde.py`): `PLC_MAX_PAYLOAD := P`.
6. **The simulator**: `PLC_MAX_PAYLOAD` in `mqtt_data_exchange.py` and
   `ax_export.py`, `AxExport.maxPayload`'s default in `config_parser.py`,
   `TcpStreamParser.PAYLOAD_LENGTH` in `tcp_framed_transport.py` (>= P; its
   `BUFFER_LENGTH` follows: a frame minus one byte), and
   the `maxPayload` saved in your layouts (`"axExport": {"maxPayload": ...}`,
   or the AX export dialog's "Max frame").
7. **The tests that pin today's sizes**: `stream_parser_test.st`
   (`a_chunk_that_does_not_fit_pushes_the_oldest_out`: a chunk of
   `BUFFER_CAPACITY` bytes; `a_chunk_larger_than_the_buffer_keeps_its_tail`) and
   `magic_frame_codec_test.st` (U-CODEC-3: P + 1 does not pack; U-CODEC-10:
   a declared length of P + 1 is refused), and `test_st_export.py`
   (`PLC_MAX_PAYLOAD`).
8. **Check**: `CONVEYOR_SIMULATOR=<python_sim> python tools/test_frame_limits.py`,
   then `apax verify`, then `apax build` / `apax test` (the licence), and
   load the program: a PLC still running the old program refuses the larger
   frames (its layout check fails), so build and load before the simulator
   sends them.

## What it costs

- **PLC memory, per connection:** `TcpClient` keeps 3 send buffers and 1
  receive buffer (4 x (P + 14)), the parser its stream buffer and a
  payload, the codec one packed frame, the application one output payload.
  At P = 4096 that is about 46 KB: little for an S7-1500 (several MB of
  work memory), worth checking on an S7-1200.
- **Scan time:** turning the payload into tags and back grows with its
  size; a few KB is well under a millisecond on an S7-1500. Watch the
  scan time when frames reach many KB.
- **The network:** the simulator sends every 10 ms; a 4 KB frame is about
  400 KB/s each way. Fine on a local Ethernet.
- **The CPU's TCP blocks** (`TcpSend` / `TcpReceive`) take up to 64 KB per
  job on an S7-1500 (8 KB on an S7-1200): the hard ceiling.

Frames today are far below the limit: the merge demo 50 and 116 bytes,
`logistics_full.json` 247.
