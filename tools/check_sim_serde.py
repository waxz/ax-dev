#!/usr/bin/env python3
"""
check_sim_serde.py - checks the ST that tools/generate_st_serde.py --sim-config
generates against the conveyor simulator's own runtime packer, without a PLC.

The generated DeserializeFromBytes / SerializeToBytes are EXECUTED, statement
by statement (a small interpreter for exactly the statements the generator
emits), and their bytes are compared with the simulator's ComponentMessage,
in both directions, 5 random rounds each:

  simulator -> PLC  ComponentMessage.serialize(layout) -> generated DeserializeFromBytes
                    (every member set; serialized again: the same bytes)
  PLC -> simulator  generated SerializeToBytes(random values)
                    -> ComponentMessage.deserialize -> the same bytes back

Run it with the simulator's Python (it imports the simulator's modules):

  <python_sim>\\.venv\\Scripts\\python.exe tools/check_sim_serde.py --simulator <python_sim>
      station_1.json logistics_full.json

The PLC tags part (the tag STRUCT, ReadTags / WriteTags) is checked against
the simulator's own tag list (plc_tags.tags_json) and contract: every tag
declared once, with its frame member's type, named by its ST name; ReadTags
/ WriteTags copy exactly that tag's signal (the contract field whose path
is the tag's "<component>/<signal>"), every tag once; ReadTags is executed
on the simulator's bytes and gives every tag its signal's value.

Hand-written STRUCTs (the generator's struct mode, e.g.
src/project/site_1/types.st's Station_1_Input / Station_1_Output) are checked
too with --struct-file: their byte layout - every field's byte, bit and size,
and the total - must be the simulator's frame for the same layout
(--struct-layout, default station_1.json); Station_1_Input is Sim_Input,
Metric_Layout1 is Metric_Layout_1.

  <python_sim>\\.venv\\Scripts\\python.exe tools/check_sim_serde.py --simulator <python_sim>
      station_1.json --struct-file src/project/site_1/types.st

Layout names are relative to the simulator folder. Exit code 0 when every
check passes. This checks the generated code's logic, not that it compiles.
"""
import argparse
import os
import random
import re
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

AX = Path(__file__).resolve().parent.parent

FMT = {"BOOL": "B", "BYTE": "B", "USINT": "B", "SINT": "b", "UINT": "H", "WORD": "H", "INT": "h",
       "UDINT": "I", "DWORD": "I", "DINT": "i", "ULINT": "Q", "LWORD": "Q", "LINT": "q", "REAL": "f",
       "LREAL": "d"}


def simulator_path(given: str | None) -> Path:
    path = Path(given or os.environ.get("CONVEYOR_SIMULATOR", ""))
    if not (path / "st_export.py").exists():
        raise SystemExit("give --simulator <python_sim folder> or set CONVEYOR_SIMULATOR")
    for sub in (path, path / "tools"):
        if str(sub) not in sys.path:
            sys.path.insert(0, str(sub))
    return path


class Program:
    """A generated ST file: its STRUCTs and serializer functions, executable."""

    def __init__(self, text: str):
        self.types = {}
        for m in re.finditer(r"^\s*(\w+) : STRUCT\n(.*?)^\s*END_STRUCT;", text, re.M | re.S):
            self.types[m.group(1)] = dict(re.findall(r"^\s*(\w+) : ([^;]+);", m.group(2), re.M))
        self.functions = {}
        for m in re.finditer(r"FUNCTION (\w+) : UDINT\s*\n(.*?)END_FUNCTION", text, re.S):
            struct_name = re.search(r"value : (\w+);", m.group(2)).group(1)
            self.functions[(m.group(1), struct_name)] = m.group(2)
        self.constants = dict(re.findall(r"^\s*(\w+) : \w+ := \w+#(?:16#)?(\w+);", text, re.M))
        # ReadTags / WriteTags per frame STRUCT: [(tag, frame member)] in order
        self.tag_copies = {}
        for m in re.finditer(r"FUNCTION (ReadTags|WriteTags)\s*\n(.*?)END_FUNCTION", text, re.S):
            frame = re.search(r"(?:source|dest) : (\w+);", m.group(2)).group(1)
            if m.group(1) == "ReadTags":
                pairs = re.findall(r"^\s*tags\.(\w+) := source\.([\w.\[\]]+);", m.group(2), re.M)
            else:
                pairs = [(t, f) for f, t in re.findall(r"^\s*dest\.([\w.\[\]]+) := tags\.(\w+);", m.group(2), re.M)]
            self.tag_copies[(m.group(1), frame)] = pairs
        tags = re.search(r"^\s*(\w+_Tags) : STRUCT", text, re.M)
        self.tags_struct = tags.group(1) if tags else None

    def type_of(self, root: str, expr: str) -> str:
        t = root
        for part in expr.split("."):
            name, idx = re.match(r"(\w+)(?:\[(\d+)\])?$", part).groups()
            t = self.types[t][name]
            if idx is not None:
                lo, hi, elem = re.match(r"ARRAY\[(\d+)\.\.(\d+)\] OF (\w+)", t).groups()
                assert int(lo) <= int(idx) <= int(hi), f"{expr}: index outside the declared array"
                t = elem
        return t

    # What a generated function holds besides the statements executed below;
    # anything else fails the check (the interpreter never skips code it
    # does not understand).
    STRUCTURAL = re.compile(r"(|VAR_INPUT|VAR_IN_OUT|VAR_TEMP|END_VAR|RETURN;|END_IF;|//.*|\w+ : [^;]+;"
                            r"|byteIdx := LOWER_BOUND\((source|dest), 1\) \+ TO_DINT\(startOffset\);"
                            r"|(DeserializeFromBytes|SerializeToBytes) := startOffset;\s*//.*)")
    GUARD = re.compile(r"IF UPPER_BOUND\((source|dest), 1\) - LOWER_BOUND\(\1, 1\) \+ DINT#1 < "
                       r"TO_DINT\(startOffset\) \+ DINT#(\d+) THEN")

    @classmethod
    def other(cls, function: str, line: str, size: int, guards: list) -> None:
        """A line that is not an executed statement: the length guard (for
        exactly `size` bytes) or structure; else the check fails."""
        if m := cls.GUARD.fullmatch(line):
            assert int(m[2]) == size, f"{function} guards {m[2]} bytes, the frame is {size}"
            guards.append(line)
        elif not cls.STRUCTURAL.fullmatch(line):
            raise AssertionError(f"{function}: a statement the check does not know: {line}")

    def serialize(self, struct_name: str, values: dict, size: int) -> bytes:
        body = self.functions[("SerializeToBytes", struct_name)]
        dest = bytearray(size)
        guards = []
        for line in body.splitlines():
            line = line.strip()
            if m := re.match(r"dest\[byteIdx \+ DINT#(\d+)\] := BYTE#16#00;", line):
                dest[int(m[1])] = 0
            elif m := re.match(r"dest\[byteIdx \+ DINT#(\d+)\] := SetBit\(value := dest\[byteIdx \+ DINT#(\d+)\], "
                               r"index := USINT#(\d+), bitValue := value\.(.+)\);", line):
                assert m[1] == m[2]
                if values[m[4]]:
                    dest[int(m[1])] |= 1 << int(m[3])
                else:
                    dest[int(m[1])] &= ~(1 << int(m[3])) & 0xFF
            elif m := re.match(r"offset := Serialize\(startOffset \+ UDINT#(\d+), value\.(.+), dest, "
                               r"Endianness#(Little|Big)\);", line):
                fmt = ("<" if m[3] == "Little" else ">") + FMT[self.type_of(struct_name, m[2])]
                struct.pack_into(fmt, dest, int(m[1]), values[m[2]])
            elif m := re.match(r"SerializeToBytes := startOffset \+ UDINT#(\d+);", line):
                assert int(m[1]) == size, f"returns {m[1]}, the frame is {size} bytes"
            else:
                self.other("SerializeToBytes", line, size, guards)
        assert guards, "SerializeToBytes has no buffer-length guard"
        return bytes(dest)

    def deserialize(self, struct_name: str, source: bytes) -> dict:
        body = self.functions[("DeserializeFromBytes", struct_name)]
        values = {}
        guards = []
        for line in body.splitlines():
            line = line.strip()
            if m := re.match(r"value\.(.+) := GetBit\(source\[byteIdx \+ DINT#(\d+)\], USINT#(\d+)\);", line):
                values[m[1]] = bool(source[int(m[2])] >> int(m[3]) & 1)
            elif m := re.match(r"offset := Deserialize\(startOffset \+ UDINT#(\d+), source, value\.(.+), "
                               r"Endianness#(Little|Big)\);", line):
                fmt = ("<" if m[3] == "Little" else ">") + FMT[self.type_of(struct_name, m[2])]
                values[m[2]] = struct.unpack_from(fmt, source, int(m[1]))[0]
            elif m := re.match(r"DeserializeFromBytes := startOffset \+ UDINT#(\d+);", line):
                assert int(m[1]) == len(source)
            else:
                self.other("DeserializeFromBytes", line, len(source), guards)
        assert guards, "DeserializeFromBytes has no buffer-length guard"
        return values

    def every_leaf(self, root: str) -> list:
        """Every scalar the STRUCT holds: (ST expression, type)."""
        out = []
        for name, t in self.types[root].items():
            if m := re.match(r"ARRAY\[(\d+)\.\.(\d+)\] OF (\w+)", t):
                out += [(f"{name}[{i}]", m[3]) for i in range(int(m[1]), int(m[2]) + 1)]
            elif t in self.types:
                out += [(f"{name}.{sub}", st) for sub, st in self.types[t].items()]
            else:
                out.append((name, t))
        return out


def random_value(st_type: str, rng: random.Random):
    if st_type == "BOOL":
        return rng.random() < 0.5
    if st_type in ("REAL", "LREAL"):
        return struct.unpack("<f", struct.pack("<f", rng.uniform(-1000, 1000)))[0]
    bits = struct.calcsize(FMT[st_type]) * 8
    return rng.randrange(1 << (bits - 1)) if st_type in ("LINT", "DINT", "INT", "SINT") else rng.randrange(1 << bits)


def generate(layout: Path, out: Path, simulator: Path) -> None:
    """The generated ST for a layout - without the frame-size limit: this
    checks the code's logic; a frame too big for the PLC's buffer is
    reported by check_layout as a warning."""
    result = subprocess.run([sys.executable, str(AX / "tools" / "generate_st_serde.py"), "--sim-config", str(layout),
                             "--simulator", str(simulator), "--frames", "Sim_Input,Sim_Output", "--max-payload", "0",
                             "--prefix", "Sim", "-o", str(out)],     # the default names, whatever prefix a layout saves
                            capture_output=True, text=True)
    if result.returncode:
        raise SystemExit(f"generator failed for {layout}:\n{result.stdout}{result.stderr}")


INDEX = re.compile(r"\[\d+\]")


def check_tags(program: "Program", config, struct_name: str, plc: dict) -> list:
    """The tag STRUCT and ReadTags / WriteTags of one frame against the
    simulator's tag list and contract (see the module doc)."""
    import plc_tags
    import st_export

    frame = next(f for f in st_export.contract(config)["frames"] if f["name"] == struct_name)
    path_of = {INDEX.sub("", f["member"]): INDEX.sub("", f["path"]) for f in frame["fields"]}
    expected = [t for t in plc_tags.tags_json(config) if t["frame"] == struct_name]
    if not expected:
        return []
    if program.tags_struct is None:
        return [f"{struct_name}: no tag STRUCT generated"]
    problems = []
    declared = program.types[program.tags_struct]
    function = "ReadTags" if expected[0]["input"] else "WriteTags"
    copies = program.tag_copies.get((function, struct_name), [])
    if sorted(t for t, _m in copies) != sorted(t["stName"] for t in expected):
        problems.append(f"{struct_name}: {function} does not copy every tag exactly once")
    by_name = {t["stName"]: t for t in expected}
    for tag, member in copies:
        t = by_name.get(tag)
        if t is None:
            problems.append(f"{struct_name}: {function} copies {tag}, not a tag of this frame")
            continue
        if path_of.get(member) != t["key"]:
            problems.append(f"{struct_name}: {tag} is copied from {member} ({path_of.get(member)}), "
                            f"the tag is {t['key']}")
        if declared.get(tag) != program.type_of(struct_name, member):
            problems.append(f"{struct_name}: {tag} is declared {declared.get(tag)}, its member is "
                            f"{program.type_of(struct_name, member)}")
        if not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", tag):
            problems.append(f"{struct_name}: {tag} is not an ST identifier")
    if function == "ReadTags":                            # executed: every tag gets its signal's value
        values = {tag: plc[member] for tag, member in copies if member in plc}
        wrong = [tag for tag, member in copies if values.get(tag) != plc.get(member)]
        if wrong:
            problems.append(f"{struct_name}: ReadTags gives {wrong[:5]} other values than the frame")
    return problems


def check_layout(layout: Path, rng: random.Random, simulator: Path, rounds: int = 5) -> list:
    import frame_map
    from config_parser import load_config
    from mqtt_data_exchange import io_topics
    from mqtt_message_binding import ComponentMessage, custom_component_mapping

    with tempfile.TemporaryDirectory() as tmp:
        out = Path(tmp) / "sim_io.st"
        generate(layout, out, simulator)
        program = Program(out.read_text(encoding="utf-8"))
    config = load_config(str(layout))
    endian = "<" if config.mqttSettings.endianness == "LE" else ">"
    pub, sub = io_topics(config)
    problems = []
    for struct_name, direction, ids in (("Sim_Input", "out", pub["input"]["custom_ids"]),
                                        ("Sim_Output", "in", sub["output"]["custom_ids"])):
        mapping = custom_component_mapping(config, ids, direction=direction)
        msg = ComponentMessage(mapping, endianness=endian)
        size = msg.payload_size
        leaves = program.every_leaf(struct_name)
        clock = re.search(r"Serialize\(startOffset \+ UDINT#(\d+), value\.clock,",
                          program.functions[("SerializeToBytes", struct_name)])
        clock_bytes = set(range(int(clock[1]), int(clock[1]) + 8)) if clock else set()
        for _ in range(rounds):
            # simulator -> PLC: the simulator packs, the generated ST unpacks ...
            frame_map._set_random(config, mapping, rng)
            payload = msg.serialize(config)
            plc = program.deserialize(struct_name, payload)
            missing = [e for e, _t in leaves if e not in plc]
            if missing:
                problems.append(f"{struct_name}: DeserializeFromBytes never sets {missing[:5]}")
                continue
            problems += [p for p in check_tags(program, config, struct_name, plc) if p not in problems]
            # ... and packs it back to the same bytes
            again = program.serialize(struct_name, plc, size)
            if again != payload:
                problems.append(f"{struct_name}: re-serialized bytes differ at "
                                f"{[i for i in range(size) if again[i] != payload[i]][:8]}")
            # PLC -> simulator: the generated ST packs random values, the simulator unpacks
            values = {e: random_value(t, rng) for e, t in leaves}
            data = program.serialize(struct_name, values, size)
            receiver = load_config(str(layout))
            msg.deserialize(data, receiver)
            back = ComponentMessage(mapping, endianness=endian).serialize(receiver)
            # (the clock is the simulator's own time: it packs its clock, not a received one)
            diff = [i for i in range(size) if back[i] != data[i] and i not in clock_bytes]
            if diff:
                problems.append(f"{struct_name}: the simulator decodes the PLC's bytes differently at {diff[:8]}")
        tags = sum(len(c) for (_f, frame), c in program.tag_copies.items() if frame == struct_name)
        print(f"  {layout.name}: {struct_name} {size} bytes, {len(leaves)} ST members, {tags} tags, "
              f"{rounds} rounds each way")
        if size > PLC_MAX_PAYLOAD:
            print(f"  WARNING {layout.name}: {struct_name} is {size} bytes, more than the AX TcpClient's "
                  f"{PLC_MAX_PAYLOAD}: the generator refuses it (--max-payload)")
    return problems


PLC_MAX_PAYLOAD = 4096      # MagicFrameCodec.MAX_PAYLOAD_LENGTH (TcpClient sends 4110 = 4096 + 14): docs/frame-size.md


def frame_for_struct(name: str) -> str:
    """The simulator frame a hand-written STRUCT stands for."""
    m = re.fullmatch(r"(?:\w+_)?(Input|Output)", name)
    if m:
        return f"Sim_{m.group(1)}"
    m = re.fullmatch(r"Metric_Layout_?(\d+)", name)
    return f"Metric_Layout_{m.group(1)}" if m else name


def check_struct_file(st_file: Path, layout: Path) -> list:
    """The struct mode's byte layout (generate_st_serde.build_mapping) of
    every STRUCT in `st_file` against the simulator's frame: every field's
    byte, bit and size, and the total. A laser banner's bytes (the
    generator's ARRAY OF BYTE) count as one span, so a hand-written DWORD for
    a 32-beam banner - the same bytes - matches it."""
    sys.path.insert(0, str(AX / "tools"))
    import ax_export                    # the simulator's ST generator: its frames, as it packs them
    import generate_st_serde as gen     # the struct mode
    import st_export
    from config_parser import load_config

    contract = st_export.contract(load_config(str(layout)))
    frames = {f["name"]: ax_export.pack_bit_arrays(f, contract["endianness"]) for f in contract["frames"]}
    problems = []
    for struct in gen.parse_structs(st_file):
        frame = frames.get(frame_for_struct(struct.name))
        if frame is None:
            problems.append(f"{struct.name}: no frame {frame_for_struct(struct.name)} in {layout.name}")
            continue
        mapping, total = gen.build_mapping(struct)
        st = [(m.element.display_name, m.byte_offset, m.bit_offset, m.byte_size)
              for m in mapping if isinstance(m, gen.FieldMapping)]
        sim = []
        for f in frame["fields"]:
            size = 1 if f["type"] == "bit" else ax_export.CONTRACT_BYTE_SIZES[f["type"]]
            base = f["member"].split("[")[0]
            last = sim[-1] if sim else None
            if (f["type"] == "byte" and "[" in f["member"] and last is not None and last[0] == base
                    and last[2] is None and last[1] + last[3] == f["byte"]):
                sim[-1] = (base, last[1], None, last[3] + size)          # one span: the banner's bytes
            else:
                sim.append((base if f["type"] == "byte" and "[" in f["member"] else f["member"], f["byte"],
                            f["bit"], size))
        if total != frame["size"]:
            problems.append(f"{struct.name}: {total} bytes, the simulator's {frame['name']} is {frame['size']}")
        if len(st) != len(sim):
            problems.append(f"{struct.name}: {len(st)} fields, {frame['name']} has {len(sim)}")
        for a, b in zip(st, sim):
            if a[1:] != b[1:]:
                problems.append(f"{struct.name}.{a[0]} at byte {a[1]} bit {a[2]} ({a[3]} B), the simulator's "
                                f"{b[0]} at byte {b[1]} bit {b[2]} ({b[3]} B)")
                break
        print(f"  {st_file.name}: {struct.name} {total} bytes, {len(st)} fields vs {layout.name} {frame['name']}")
    return problems


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("layouts", nargs="+", help="layout JSON files (relative to the simulator folder)")
    parser.add_argument("--simulator", help="the simulator's python_sim folder (default: CONVEYOR_SIMULATOR)")
    parser.add_argument("--struct-file", action="append", default=[],
                        help="hand-written STRUCTs to check against the simulator's frames (repeatable)")
    parser.add_argument("--struct-layout", default="station_1.json",
                        help="the layout --struct-file's STRUCTs stand for (default station_1.json)")
    args = parser.parse_args(argv)
    sim = simulator_path(args.simulator)
    rng = random.Random(3)
    problems = []
    for name in args.layouts:
        layout = Path(name) if Path(name).is_absolute() else sim / name
        problems += [f"{layout.name}: {p}" for p in check_layout(layout, rng, sim)]
    struct_layout = Path(args.struct_layout) if Path(args.struct_layout).is_absolute() else sim / args.struct_layout
    for st_file in args.struct_file:
        path = Path(st_file) if Path(st_file).is_absolute() else AX / st_file
        problems += [f"{path.name}: {p}" for p in check_struct_file(path, struct_layout)]
    print("\n".join(problems) if problems else "ALL OK")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
