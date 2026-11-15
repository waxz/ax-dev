#!/usr/bin/env python3
"""
sim_demo_twin.py - runs a Python twin of AxDev.Tests.SimExchange.SimExchangeDemo
(tests/sim-exchange/) against the REAL conveyor simulator (headless) and
the REAL Foxglove bridge (in process, no Foxglove server), without a PLC.

The twin follows the ST program scan by scan (10 ms):
  - the frame parsing of TcpStreamParser + MagicFrameCodec (one frame per
    NextFrame, 16 per scan, by frame type)
  - the GENERATED serializers in sim_io.st, executed (check_sim_serde.Program)
  - the layout check, StationLogic (start / stop / reset, 10 s jam), LEDs, belts
  - FoxgloveReporter + RecordWriter: the field list once per connection,
    then values only; the bridge link is dropped and reconnected halfway

Nobody presses buttons in a headless simulator: the twin presses L1 START
itself for its first 0.5 s - the only input not from the wire.

  <python_sim>\\.venv\\Scripts\\python.exe tools/sim_demo_twin.py --simulator <python_sim>

Exit code 0 when every check passes. It checks the program's logic and
wire format against the real peers, not the ST compiler or the PLC's OUC.
"""
import argparse
import ast
import copy
import json
import os
import socket
import struct
import sys
import tempfile
import time
from pathlib import Path

import check_sim_serde as css

AX = Path(__file__).resolve().parent.parent
SIM_IO = AX / "tests" / "sim-exchange" / "src" / "sim_io.st"
MAGIC = bytes((0x12, 0x34, 0x56, 0x78))
IO_MAPPING, LAYOUT_CHECK, RECORD_SCHEMA, RECORD_VALUES = 1, 7, 10, 11
SCAN_S, JAM_SCANS, MAX_FRAMES_PER_SCAN = 0.01, 1000, 16


def pack(payload: bytes, frame_type: int) -> bytes:
    """MagicFrameCodec.Pack: magic, node 0, frame type, LE length, payload, magic."""
    return MAGIC + bytes((0, frame_type)) + struct.pack("<I", len(payload)) + payload + MAGIC


def next_frame(buf: bytearray):
    """TcpStreamParser.NextFrame with MagicFrameCodec.TryExtract: (type, payload) or None."""
    while len(buf) >= 10:
        i = buf.find(MAGIC)
        if i < 0:
            del buf[:len(buf) - 3]
            return None
        if i > 0:
            del buf[:i]
            continue
        n = struct.unpack_from("<i", buf, 6)[0]
        if n < 0 or n > 4096:                     # MagicFrameCodec.MAX_PAYLOAD_LENGTH
            del buf[:1]
            continue
        if len(buf) < n + 14:
            return None
        if buf[10 + n:14 + n] != MAGIC:
            del buf[:1]
            continue
        frame = (buf[5], bytes(buf[10:10 + n]))
        del buf[:n + 14]
        return frame
    return None


class RecordWriter:
    """libs/axdev-communication/src/record_writer.st, statement by statement."""
    MAX_LENGTH = 1000

    def Begin(self, topic, withFieldList):
        self.FieldCount, self.Overflow, self.withSchema = 0, False, withFieldList
        self.Values, self.Schema = bytearray(self.MAX_LENGTH), bytearray(self.MAX_LENGTH)
        self.ValuesLength, self.SchemaLength = 5, 0
        if self.withSchema:
            self.SchemaLength = 3
            self.SchemaText(topic)

    def Finish(self):
        self.Values[0] = 0
        struct.pack_into("<H", self.Values, 1, self.FieldCount)
        struct.pack_into("<H", self.Values, 3, self.ValuesLength - 5)
        if self.withSchema:
            self.Schema[0] = 0
            struct.pack_into("<H", self.Schema, 1, self.FieldCount)
        else:
            self.SchemaLength = 0
        return not self.Overflow

    def AddBool(self, name, value):
        self.Field(name, 1)
        if self.Room(1):
            self.Values[self.ValuesLength] = 1 if value else 0
            self.ValuesLength += 1

    def AddUdint(self, name, value):
        self._add(name, 3, "<I", value)

    def AddReal(self, name, value):
        self._add(name, 5, "<f", value)

    def _add(self, name, code, fmt, value):
        self.Field(name, code)
        size = struct.calcsize(fmt)
        if self.Room(size):
            struct.pack_into(fmt, self.Values, self.ValuesLength, value)
            self.ValuesLength += size

    def Field(self, name, code):
        self.FieldCount += 1
        if self.withSchema:
            if self.SchemaLength + 1 > self.MAX_LENGTH:
                self.Overflow = True
                return
            self.Schema[self.SchemaLength] = code
            self.SchemaLength += 1
            self.SchemaText(name)

    def SchemaText(self, text):                       # Serialize(STRING): length byte + characters
        b = text.encode("latin-1")
        if self.SchemaLength + 1 + len(b) > self.MAX_LENGTH:
            self.Overflow = True
            return
        self.Schema[self.SchemaLength] = len(b)
        self.Schema[self.SchemaLength + 1:self.SchemaLength + 1 + len(b)] = b
        self.SchemaLength += 1 + len(b)

    def Room(self, count):
        ok = self.ValuesLength + count <= self.MAX_LENGTH
        if not ok:
            self.Overflow = True
        return ok


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--simulator", help="the simulator's python_sim folder (default: CONVEYOR_SIMULATOR)")
    parser.add_argument("--layout", default="station_1.json",
                        help="the layout sim_io.st was generated from (relative to the simulator folder)")
    parser.add_argument("--seconds", type=float, default=12.0, help="how long the twin runs (default 12)")
    args = parser.parse_args(argv)
    sim = css.simulator_path(args.simulator)
    import plc_foxglove_bridge as pfb
    import verify_exchange as ve
    from config_parser import load_config
    ve.HERE = str(sim)

    program = css.Program(SIM_IO.read_text(encoding="utf-8"))
    c = program.constants
    in_size, out_size = int(c["SIM_INPUT_SIZE"]), int(c["SIM_OUTPUT_SIZE"])
    check_request = struct.pack("<IHIHB", int(c["SIM_INPUT_FINGERPRINT"], 16), in_size,
                                int(c["SIM_OUTPUT_FINGERPRINT"], 16), out_size, 0)

    tmp = tempfile.mkdtemp(prefix="sim_demo_twin_")
    exchange = os.path.join(tmp, "exchange.json")
    tcp_port, view_port, bridge_port = ve.free_port(), ve.free_port(), ve.free_port()
    with open(exchange, "w", encoding="utf-8") as f:
        json.dump({"transport": "tcp", "enabled": True, "tcpBindHost": "127.0.0.1", "tcpServerHost": "127.0.0.1",
                   "tcpPort": tcp_port, "endianness": "LE"}, f)
    env = dict(os.environ, SDL_VIDEODRIVER="dummy", PYTHONUNBUFFERED="1",
               CONVEYOR_SIM_SETTINGS=os.path.join(tmp, "settings.json"))
    print(f"[twin] {args.layout}: simulator on 127.0.0.1:{tcp_port}, bridge on 127.0.0.1:{bridge_port}")
    simulator = ve.Process([sys.executable, "main.py", args.layout, "--headless", "--exchange-config", exchange,
                            "--view3d", "serve", "--view3d-port", str(view_port)], env)
    bridge = None
    results = []

    def check(name, ok, detail=""):
        results.append(bool(ok))
        print(f"  [{'ok' if ok else 'FAIL'}] {name}" + (f" - {detail}" if detail else ""))

    try:
        time.sleep(8.0)                                   # the simulator is up and listening
        before = ve.live_state(view_port)
        bridge = pfb.PlcFoxgloveBridge(copy.deepcopy(load_config(str(sim / args.layout))),
                                       listen=("127.0.0.1", bridge_port), start_foxglove=False)
        published = []
        publish = bridge._publish_json
        bridge._publish_json = lambda t, n, m: (published.append((t, m)), publish(t, n, m))
        bridge.start()
        time.sleep(0.5)

        sock = socket.create_connection(("127.0.0.1", tcp_port))
        sock.setblocking(False)
        bsock = socket.create_connection(("127.0.0.1", bridge_port))
        buf = bytearray()
        sim_in = {e: (False if t == "BOOL" else 0) for e, t in program.every_leaf("Sim_Input")}
        running, error, jam = [False] * 3, [False] * 3, [0] * 3
        layout_ok = None
        n_in = n_size = n_other = n_out = 0
        rec, state, list_count = RecordWriter(), 0, 0
        lists = values_sent = 0
        reconnected = False
        sock.sendall(pack(check_request, LAYOUT_CHECK))   # the layout check, once per connection
        t0 = next_report = time.time()
        scan = 0
        while time.time() - t0 < args.seconds:
            scan += 1
            try:
                buf += sock.recv(4110)                    # TcpClient.MAX_RECEIVE_LENGTH per scan
            except BlockingIOError:
                pass
            for _ in range(MAX_FRAMES_PER_SCAN):
                frame = next_frame(buf)
                if frame is None:
                    break
                ftype, payload = frame
                if ftype == IO_MAPPING:
                    if len(payload) == in_size:
                        sim_in = program.deserialize("Sim_Input", payload)
                        n_in += 1
                    else:
                        n_size += 1
                elif ftype == LAYOUT_CHECK:
                    layout_ok = len(payload) == 13 and payload[12] == 1
                else:
                    n_other += 1
            link_ok = n_in > 0
            blocked = [bool(sim_in["sensor_1_1_1"]), sim_in["sensor_1_2_1"] != 0, sim_in["sensor_1_3_1"] != 0]
            for k in range(3):                            # StationLogic.Run
                n = k + 1
                jam[k] = jam[k] + 1 if running[k] and blocked[k] else 0
                if jam[k] >= JAM_SCANS:
                    error[k] = True
                elif sim_in[f"button_1_{n}_3"]:
                    error[k] = False
                if sim_in[f"button_1_{n}_2"] or error[k] or not link_ok:
                    running[k] = False
                elif sim_in[f"button_1_{n}_1"] or (k == 0 and scan < 50):   # the injected L1 START
                    running[k] = True
            out = {}
            for k in range(3):
                n = k + 1
                out[f"led_1_{n}_1"], out[f"led_1_{n}_2"], out[f"led_1_{n}_3"] = running[k], not running[k], error[k]
                for b in range(1, 6):
                    out[f"belt_1_{n}_{b}.speed"] = 0.5 if running[k] else 0.0
                    out[f"belt_1_{n}_{b}.directionAngle"] = 0.0
            sock.sendall(pack(program.serialize("Sim_Output", out, out_size), IO_MAPPING))
            n_out += 1

            if time.time() >= next_report:                # FoxgloveReporter.Due, every 100 ms
                next_report += 0.1
                if not reconnected and time.time() - t0 > args.seconds / 2:
                    bsock.close()                         # the bridge link drops and comes back
                    time.sleep(0.2)
                    bsock = socket.create_connection(("127.0.0.1", bridge_port))
                    state, reconnected = 0, True          # Run(): not connected -> field list due
                rec.Begin("stations", withFieldList=(state == 0))
                rec.AddBool("link_ok", link_ok)
                rec.AddBool("layout_ok", bool(layout_ok))
                rec.AddUdint("input_frames", n_in)
                rec.AddUdint("output_frames", n_out)
                rec.AddReal("belt_speed", 0.5)
                for k in range(3):
                    rec.AddBool(f"stations.{k}.running", running[k])
                    rec.AddBool(f"stations.{k}.error", error[k])
                    rec.AddBool(f"stations.{k}.blocked", blocked[k])
                if rec.Finish():                          # FoxgloveReporter.Send
                    if state == 0:
                        list_count = struct.unpack_from("<H", rec.Schema, 1)[0]
                        list_bytes = rec.SchemaLength
                        bsock.sendall(pack(bytes(rec.Schema[:rec.SchemaLength]), RECORD_SCHEMA))
                        lists += 1
                        state = 2                         # (1 while the send is in flight: instant here)
                    elif struct.unpack_from("<H", rec.Values, 1)[0] != list_count:
                        state = 0
                    else:
                        bsock.sendall(pack(bytes(rec.Values[:rec.ValuesLength]), RECORD_VALUES))
                        values_sent += 1
            time.sleep(SCAN_S)
        time.sleep(1.0)
        after = ve.live_state(view_port)
        sock.close()
        bsock.close()
        time.sleep(1.0)

        print("[twin] results")
        check("simulator: layout check answered, match", layout_ok is True, f"{layout_ok}")
        check("PLC: input frames decoded by the generated ST, none of another size", n_in > 0 and n_size == 0,
              f"{n_in} frames, {n_size} wrong size, {n_other} other")
        timing = simulator.last(r"exchange=(\{.*\})")
        stats = ast.literal_eval(timing.group(1)) if timing else {}
        check("simulator: applies the output frames, none rejected",
              stats.get("rx_frames", 0) > 0 and stats.get("rx_errors", 1) == 0 and stats.get("rx_size_errors", 1) == 0,
              f"rx_frames {stats.get('rx_frames')}, rx_errors {stats.get('rx_errors')}, "
              f"rx_size_errors {stats.get('rx_size_errors')}")
        speed = lambda st, b: abs(st.get("belts", {}).get(b, [0])[0])      # noqa: E731
        st1 = [f"belt_1_1_{i}" for i in range(1, 6)]
        others = [f"belt_1_{s}_{i}" for s in (2, 3) for i in range(1, 6)]
        check("simulator: nothing moved before the PLC", all(speed(before, b) < 0.01 for b in st1 + others))
        check("simulator: L1 started, its 5 belts run at 0.5", all(abs(speed(after, b) - 0.5) < 0.01 for b in st1),
              ", ".join(f"{b} {speed(after, b):.2f}" for b in st1))
        check("simulator: L2, L3 not started, their belts stopped", all(speed(after, b) < 0.01 for b in others))
        bstats = bridge.stats()
        frames = {}
        for (_node, kind), n in bridge.counts.items():
            frames[kind] = frames.get(kind, 0) + n
        check("bridge: field list once per connection (2), then values only",
              frames.get("RECORD_SCHEMA") == lists == 2 and frames.get("RECORD_VALUES") == values_sent > 0
              and bstats["malformed"] == 0 and bstats["values_without_schema"] == 0,
              f"{frames}, malformed {bstats['malformed']}, values before a field list "
              f"{bstats['values_without_schema']}; field list {list_bytes} bytes, values {rec.ValuesLength} bytes")
        topic, last = published[-1] if published else ("", {})
        check("bridge: /plc/json/stations shows L1 running, L2 / L3 stopped, no errors",
              topic == "stations" and [s["running"] for s in last.get("stations", [])] == [True, False, False]
              and not any(s["error"] for s in last["stations"]) and last.get("layout_ok") is True,
              json.dumps(last)[:300])
        check("bridge: every values frame published, before and after the reconnect",
              len(published) == values_sent, f"{len(published)} messages, {values_sent} values frames")
    finally:
        if bridge is not None:
            bridge.stop()
        simulator.stop()
    passed = bool(results) and all(results)
    print(f"[twin] {'PASSED' if passed else 'FAILED'}: {sum(results)} of {len(results)} checks")
    if not passed:
        print("--- last lines of the simulator ---")
        print("\n".join(line for line in simulator.lines[-15:] if "TIMING" not in line))
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main())
