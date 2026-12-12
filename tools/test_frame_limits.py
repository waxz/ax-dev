"""
tools/test_frame_limits.py - the PLC <-> simulator frame size, everywhere it is set.

A frame is a 10-byte header, the payload and a 4-byte trailer
(docs/frame-size.md). The largest payload is MagicFrameCodec.
MAX_PAYLOAD_LENGTH; every other size on the PLC and in the simulator must
hold it. This reads each one from its source and checks they agree, so
raising the frame size can't miss a buffer. The simulator's copies are
checked too when CONVEYOR_SIMULATOR names its python_sim folder.

    python tools/test_frame_limits.py
"""
import os
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
FRAMING = 14                   # 10 header + 4 trailer
INT_MAX = 32767                # the ST sizes are INT / UINT indices
SIM = os.environ.get("CONVEYOR_SIMULATOR", "")


def constant(rel: str, name: str, root: Path = ROOT) -> int:
    text = (root / rel).read_text(encoding="utf-8")
    m = re.search(rf"\b{name}\s*:\s*\w+\s*:=\s*\w+#(\d+)", text) or re.search(rf"^\s*{name}\s*[:=][^=\n]*?(\d+)",
                                                                            text, re.M)
    if m is None:
        raise AssertionError(f"{name} not found in {rel}")
    return int(m.group(1))


def array_size(rel: str, name: str) -> int:
    text = (ROOT / rel).read_text(encoding="utf-8")
    m = re.search(rf"\b{name}\s*:\s*ARRAY\[0\.\.(\d+)\]\s+OF\s+BYTE", text)
    if m is None:
        raise AssertionError(f"ARRAY {name} not found in {rel}")
    return int(m.group(1)) + 1


CODEC = "libs/axdev-sim-exchange/src/magic_frame_codec.st"
CLIENT = "libs/axdev-tcp/src/tcp_client_lib.st"
PARSER = "libs/axdev-tcp/src/tcp_stream_parser.st"
OUT_BUFFERS = [("apps/warehouse-line/src/programs/plant_line_program.st", "outBuffer"),
               ("libs/axdev-fieldbus/src/fieldbus_client.st", "OutputPayload"),
               ("libs/axdev-fieldbus/src/fieldbus_client.st", "InputPayload"),
               ("tests/sim-exchange/src/sim_exchange_demo.st", "outBuffer")]


class FrameLimitTest(unittest.TestCase):
    def setUp(self):
        self.payload = constant(CODEC, "MAX_PAYLOAD_LENGTH")
        self.frame = self.payload + FRAMING

    def test_the_codec(self):
        self.assertEqual(constant(CODEC, "HEADER_SIZE") + constant(CODEC, "TRAILER_SIZE"), FRAMING)
        self.assertGreaterEqual(constant(CODEC, "MAX_PACKED_LENGTH"), self.frame, "Pack() builds a whole frame")
        self.assertLessEqual(self.frame, INT_MAX, "the codec's frame size is an INT")

    def test_the_client_and_the_parser(self):
        self.assertGreaterEqual(constant(CLIENT, "MAX_SEND_LENGTH"), self.frame, "TcpClient sends a whole frame")
        receive = constant(CLIENT, "MAX_RECEIVE_LENGTH")
        self.assertGreater(receive, 0)
        self.assertGreaterEqual(constant(PARSER, "PAYLOAD_CAPACITY"), self.payload, "the parser extracts a payload")
        buffered = constant(PARSER, "BUFFER_CAPACITY")
        self.assertGreaterEqual(buffered, receive + self.frame - 1,
                                "the stream buffer holds a scan's receive plus a partial frame")
        self.assertLessEqual(buffered, INT_MAX, "BUFFER_CAPACITY is an INT")

    def test_the_applications_output_buffers(self):
        for rel, name in OUT_BUFFERS:
            self.assertGreaterEqual(array_size(rel, name), self.payload, f"{rel} {name}")

    def test_generated_contracts_carry_the_golden_frame_types(self):
        """The checked-in generated plc.st files (robotnode st_export) use the golden file's frame types."""
        import json
        types = json.loads((ROOT / "libs/axdev-fieldbus/test/golden/fieldbus_frames.json").read_text())["types"]
        for rel in ("tests/plant-demo/src/plc.st", "tests/fieldbus-demo/src/plc.st"):
            text = (ROOT / rel).read_text(encoding="utf-8")
            found = {m.group(1): int(m.group(2)) for m in re.finditer(r"FRAME_(\w+) : BYTE := BYTE#(\d+);", text)}
            self.assertEqual(found, types, rel)

    def test_the_generators_check(self):
        self.assertEqual(constant("tools/check_sim_serde.py", "PLC_MAX_PAYLOAD"), self.payload)

    @unittest.skipUnless(SIM and os.path.isdir(SIM), "set CONVEYOR_SIMULATOR to check the simulator's copies")
    def test_the_simulator(self):
        sim = Path(SIM)
        self.assertEqual(constant("mqtt_data_exchange.py", "PLC_MAX_PAYLOAD", sim), self.payload)
        self.assertEqual(constant("ax_export.py", "PLC_MAX_PAYLOAD", sim), self.payload)
        self.assertGreaterEqual(constant("tcp_framed_transport.py", "PAYLOAD_LENGTH", sim), self.payload,
                                "the simulator's parser accepts the PLC's largest payload")
        default = re.search(r"maxPayload:\s*int\s*=\s*(\d+)", (sim / "config_parser.py").read_text(encoding="utf-8"))
        self.assertEqual(int(default.group(1)), self.payload, "AxExport.maxPayload's default")
        # Computed there, so read by importing it: a parser keeping fewer
        # bytes between reads cuts a large frame that arrives in two.
        import importlib.util
        spec = importlib.util.spec_from_file_location("sim_tcp_framed_transport", sim / "tcp_framed_transport.py")
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        self.assertGreaterEqual(module.TCP_StreamParser.BUFFER_LENGTH, self.frame - 1,
                                "the simulator's parser keeps a partial frame between reads")


if __name__ == "__main__":
    unittest.main()
