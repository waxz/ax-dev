#!/usr/bin/env python3
"""
test_plant_demo.py - the merge demo (tests/plant-demo) against the conveyor
simulator's merge_demo.json, without a PLC (plan step 2b.3 and 2b.4).

The ST runs in st_sim: PlantFrames (the generated serializers and tags) and
MergeLine (the network classes). The frames are the simulator's own: its
packer makes the input frame, the ST unpacks it, scans, packs its output
frame, the simulator applies it. Only the TCP link is left out (PlantLink is
TcpClient + the framing, which have their own tests).

  LoopCheckTest   the exchange, one signal at a time: every input bit set
                  alone in the simulator reaches exactly its own tag (each
                  banner beam its own bit), every input value arrives whole;
                  every output tag set alone in the ST reaches its component
                  in the simulator, and nothing else changes
  TcpLinkTest     the AX TCP client and frame parser for real: PlantDemoProgram
                  (PlantLink: TcpClient, TcpStreamParser, MagicFrameCodec, the
                  layout check) run by st_sim on real sockets against the
                  simulator's TCP server (as on PLCSIM, 192.168.10.11:5001
                  mapped to this host): connected, the layout check matched
                  both ways, input frames parsed with none refused, output
                  frames applied; the panel's START / STOP over the link
  PanelDemoTest   in the simulator's physics: before START nothing runs;
                  START runs all 25 belts (belt_2 in Hz); loads delivered;
                  STOP stops them; a jam faults the line (FAULT blinks, the
                  buzzer sounds) until it is clear and RESET; the E-stop trips
                  the safety relay and stops everything, RESET and START run
                  again; a lost link stops the line

Run with the simulator's Python (it needs pymunk):

    $env:CONVEYOR_SIMULATOR = "<...>/conveyor-flow-simulator/python_sim"
    uv run --project $env:CONVEYOR_SIMULATOR python tools/test_plant_demo.py
"""
import os
import struct
import sys
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
SIM = os.environ.get("CONVEYOR_SIMULATOR", "")
sys.path.insert(0, str(HERE))
import st_sim  # noqa: E402
from check_sim_serde import PLC_MAX_PAYLOAD  # noqa: E402  (the frame's payload limit)

if SIM:
    sys.path.insert(0, SIM)
    sys.path.insert(0, os.path.join(SIM, "tools"))

SOURCES = [str(ROOT / "tests" / "plant-demo" / "src")] + \
          [str(p / "src") for p in sorted((ROOT / "libs").iterdir()) if (p / "src").is_dir()]
LAYOUT = "merge_demo.json"
MONITOR = ROOT / "tests" / "plant-demo" / "monitor" / "plant_demo.mon"
SCAN_S = 0.02
BELTS = 25
# merge_demo.json's line speed (m/s; the belts at 30 degrees: / cos 30). What a scan samples
# moves this far per scan, so the tracking limits set at 1 m/s grow with it.
LINE_MPS = 2.0


def simulator_ready() -> str:
    if not SIM or not os.path.isfile(os.path.join(SIM, "physics.py")):
        return "set CONVEYOR_SIMULATOR to the simulator's python_sim folder"
    if not os.path.isfile(os.path.join(SIM, LAYOUT)):
        return f"{LAYOUT} is not in the simulator's folder"
    try:
        import pymunk  # noqa: F401
    except ImportError:
        return "run with the simulator's Python: uv run --project %CONVEYOR_SIMULATOR% python ..."
    return ""


_program = None


def program():
    global _program
    if _program is None:
        _program = st_sim.load(SOURCES)
    return _program


class Bench:
    """The layout, its two messages, and PlantFrames in st_sim."""

    def __init__(self, with_physics=False):
        from config_parser import load_config
        from mqtt_data_exchange import io_topics
        from mqtt_message_binding import ComponentMessage, custom_component_mapping
        self.c = load_config(os.path.join(SIM, LAYOUT))
        endian = "<" if str(self.c.mqttSettings.endianness).upper() == "LE" else ">"
        pub, sub = io_topics(self.c)
        self.in_map = custom_component_mapping(self.c, pub["input"]["custom_ids"], direction="out")
        self.out_map = custom_component_mapping(self.c, sub["output"]["custom_ids"], direction="in")
        self.in_msg = ComponentMessage(self.in_map, endianness=endian)
        self.out_msg = ComponentMessage(self.out_map, endianness=endian)
        self.frames = program().new("AxDev.Tests.PlantDemo.PlantFrames")
        self.out = st_sim.array("BYTE", [0] * PLC_MAX_PAYLOAD)          # as the program's own buffer
        self.e = None
        if with_physics:
            from physics import PhysicsEngine
            self.e = PhysicsEngine(self.c)

    def take(self):
        payload = self.in_msg.serialize(self.c)
        return self.frames.call("TakeInput", payload=st_sim.array("BYTE", list(payload)), length=len(payload))

    def give(self):
        n = self.frames.call("MakeOutput", buffer=self.out)
        self.out_msg.deserialize(bytes(self.out.values[:n]), self.c)
        return n

    def scan(self, link_ok=True):
        status = self.take()
        assert status == 0, "input frame refused"
        if self.e is not None:
            # the layout's clock signal is the simulator PC's wall clock; this test steps the
            # physics faster (or slower) than real time, so the line gets the simulated time
            self.frames["Tags"]["clock"] = int(round(self.e.sim_time * 1e9))
        self.frames.call("Scan", linkOk=link_ok)
        self.give()

    def tags(self):
        return self.frames["Tags"]


def get_tag(tags, path):
    """A tag in the PLC tags STRUCT by its stPath: a variable, or an array element's field."""
    return st_sim.path_value(tags, path)


def set_tag(tags, path, value):
    parent, _dot, field = path.rpartition(".")
    (st_sim.path_value(tags, parent) if parent else tags)[field] = value


def _component(config, cid):
    from mqtt_message_binding import find_component_by_id
    return find_component_by_id(cid, config)


def _paths(mapping):
    from mqtt_message_binding import ByteType, parse_path
    for byte_type, path in mapping:
        cid, field, index = parse_path(path)
        if cid.startswith("padding") or cid == "clock":
            continue
        yield byte_type, path, cid, field, index


@unittest.skipIf(simulator_ready(), simulator_ready())
class LoopCheckTest(unittest.TestCase):
    def setUp(self):
        import plc_tags
        self.b = Bench()
        self.assertEqual(self.b.frames.call("Configure"), 0)              # Status#Ok
        self.tag_of = {t["key"]: t for t in plc_tags.tags_json(self.b.c)}

    def _clear_inputs(self):
        from frame_map import _write_bit
        from mqtt_message_binding import ByteType
        for byte_type, _path, cid, field, index in _paths(self.b.in_map):
            comp = _component(self.b.c, cid)
            if byte_type == ByteType.BIT:
                setattr(comp, field, _write_bit(getattr(comp, field), index, False))
            else:
                current = getattr(comp, field)
                setattr(comp, field, 0.0 if isinstance(current, float) else 0)

    def _tag_value(self, tags, key, index):
        t = self.tag_of[key]
        v = st_sim.path_value(tags, t["stPath"])           # a variable, or an array element's field
        if isinstance(v, st_sim.Array):            # a banner's beams: bit index of the bytes
            return bool(v.values[index // 8] >> (index % 8) & 1)
        return v

    def test_every_input_alone_reaches_its_own_tag(self):
        from frame_map import _write_bit
        from mqtt_message_binding import ByteType
        bits = [(p, cid, f, i) for bt, p, cid, f, i in _paths(self.b.in_map) if bt == ByteType.BIT]
        self.assertGreaterEqual(len(bits), 60)                         # 15 eyes / buttons / flags, 48 beams
        for path, cid, field, index in bits:
            self._clear_inputs()
            comp = _component(self.b.c, cid)
            setattr(comp, field, _write_bit(getattr(comp, field), index, True))
            self.assertEqual(self.b.take(), 0)
            tags = self.b.tags()
            on = []
            for other, ocid, ofield, oindex in bits:
                key = f"{ocid}/{ofield}"
                if key in self.tag_of and self._tag_value(tags, key, oindex or 0):
                    on.append(other)
            self.assertEqual(on, [path], f"{path} set alone")
        values = [(bt, p, cid, f) for bt, p, cid, f, _i in _paths(self.b.in_map) if bt != ByteType.BIT]
        for k, (byte_type, path, cid, field) in enumerate(values):
            self._clear_inputs()
            comp = _component(self.b.c, cid)
            value = struct.unpack("<f", struct.pack("<f", 1.25 + k))[0] if byte_type == ByteType.FLOAT else 3 + k
            setattr(comp, field, value)
            self.assertEqual(self.b.take(), 0)
            self.assertEqual(get_tag(self.b.tags(), self.tag_of[f"{cid}/{field}"]["stPath"]), value, path)

    def test_every_output_tag_alone_reaches_its_component(self):
        from mqtt_message_binding import ByteType
        outs = list(_paths(self.b.out_map))
        self.assertGreaterEqual(len(outs), 2 * BELTS)
        tags = self.b.tags()

        def snapshot():
            return {p: getattr(_component(self.b.c, cid), f) for _bt, p, cid, f, _i in outs}
        for k, (byte_type, path, cid, field, _index) in enumerate(outs):
            st_name = self.tag_of[f"{cid}/{field}"]["stPath"]
            for _bt, _p, ocid, ofield, _oi in outs:                    # every output tag at rest
                name = self.tag_of[f"{ocid}/{ofield}"]["stPath"]
                now = get_tag(tags, name)
                set_tag(tags, name, False if isinstance(now, bool) else (0.0 if isinstance(now, float) else 0))
            self.b.give()
            before = snapshot()
            if byte_type == ByteType.BIT:
                value = True
            elif byte_type == ByteType.FLOAT:
                value = 0.5 + k
            else:
                value = 2
            set_tag(tags, st_name, value)
            self.b.give()
            after = snapshot()
            changed = [p for p in after if after[p] != before[p]]
            self.assertEqual(changed, [path], f"{st_name} set alone")
            self.assertEqual(getattr(_component(self.b.c, cid), field), value, st_name)


BANNERS = {"gate_2": "belt_2_gate", "gate_4": "belt_4_gate", "gate_3": "belt_3_gate"}   # MergeLine's BannerGates


def banner_pitch_mm(config, sensor_id):
    sensor = next(s for s in config.sensors if s.id == sensor_id)
    return sensor.beamDistance * 1000.0


@unittest.skipIf(simulator_ready(), simulator_ready())
class SensorConstantsTest(unittest.TestCase):
    """Sizes the PLC program keeps as constants and the layout as sensor
    settings: one value in two places (design rule F7), so a test reads
    both. A banner's beam count and pitch: the PLC turns blocked beams into
    a width and a place across with them - a different pitch in the layout
    is a wrong width (by the ratio), not an error anyone sees."""

    def test_each_banner_gauge_has_its_layout_banners_beams_and_pitch(self):
        b = Bench()
        self.assertEqual(b.frames.call("Configure"), 0)
        line = b.frames["Line"]
        for gauge, sensor_id in BANNERS.items():
            sensor = next(s for s in b.c.sensors if s.id == sensor_id)
            self.assertEqual(sensor.sensorType, "laser_banner", sensor_id)
            with self.subTest(gauge=gauge, sensor=sensor_id):
                banner = line[gauge]["Gauge"]
                self.assertEqual(int(banner["BeamCount"]), sensor.laserCount,
                                 f"{gauge}.Gauge.BeamCount (BANNER_BEAMS) vs {sensor_id}.laserCount")
                self.assertEqual(int(banner["Pitch_um"]), round(sensor.beamDistance * 1e6),
                                 f"{gauge}.Gauge.Pitch_um (BANNER_PITCH_UM) vs {sensor_id}.beamDistance")


# each eye MergeLine names by a constant, and the layout's sensor it is (the role, not just a place)
EYE_ROLES = (("belt_5_a", "EYE_INDUCT", "belt_5_induct"), ("belt_5_a", "EYE_GATE", "belt_5_gate"),
             ("belt_2_a", "EYE_INDUCT", "belt_2_induct"), ("belt_2_a", "EYE_GATE", "belt_2_gate"),
             ("belt_4_a", "EYE_INDUCT", "belt_4_induct"), ("belt_4_a", "EYE_GATE", "belt_4_gate"),
             ("belt_3_a", "EYE_INDUCT", "belt_3_induct"), ("belt_3_a", "EYE_GATE", "belt_3_gate"),
             ("infeed", "EYE_JAM", "infeed_jam"), ("belt_6", "EYE_JAM", "chute_2_eye"),
             ("belt_7", "EYE_JAM", "chute_1_eye"))


@unittest.skipIf(simulator_ready(), simulator_ready())
class LayoutMatchTest(unittest.TestCase):
    """MergeLine's hand-written topology is the layout's (tools/plant_topology.py, the check the
    design asks of a programmed topology): every carrier's path at its belt, every sensor an eye
    at the same place, every link; and each eye MergeLine names (EYE_GATE, ...) at its own sensor.
    A refactor once made the tool compare no carrier at all, without an error: hence the count."""

    @classmethod
    def setUpClass(cls):
        import plant_topology as topo
        cls.topo = topo
        cls.program, cls.top = topo.run(SOURCES, "AxDev.Tests.PlantDemo.MergeLine")
        topo.check_paths(cls.top, cls.program, 0.005, 2.0)
        topo.check_layout(cls.top, os.path.join(SIM, LAYOUT), {}, 0.02, 2.0)

    def test_the_line_is_the_layout(self):
        self.assertEqual(self.top.configure_status, "Ok")
        problems = [f.text for f in self.top.findings if f.level in ("error", "warning")]
        self.assertEqual(problems, [])
        compared = [f.text for f in self.top.findings if "carrier(s) compared" in f.text]
        self.assertTrue(compared and compared[0].startswith("--layout: 25 carrier(s)"), compared)

    def test_each_named_eye_is_its_sensor(self):
        import ax_geometry
        from config_parser import load_config
        along = {d["id"]: d["s"] for d in ax_geometry.layout_geometry(load_config(os.path.join(SIM, LAYOUT)))["devices"]}
        carriers = {c.name: c for c in self.top.carriers.values()}
        for carrier, constant, sensor in EYE_ROLES:
            k = self.topo._const(self.program, "AxDev.Tests.PlantDemo.MergeLine", constant)
            with self.subTest(carrier=carrier, eye=constant):
                self.assertAlmostEqual(carriers[carrier].eyes[k][0] / 1e6, along[sensor], delta=0.01,
                                       msg=f"{carrier}.Eyes[{constant}] is not at {sensor}")


@unittest.skipIf(simulator_ready(), simulator_ready())
class TcpLinkTest(unittest.TestCase):
    """PlantLink end to end over TCP: the simulator's TCP server in this process, PlantDemoProgram in
    st_sim (a separate process, real sockets), the simulator's address mapped to this host."""

    def test_the_link_and_the_parser(self):
        import json
        import re
        import socket
        import subprocess
        import tempfile
        import threading
        import devices
        from config_parser import load_config
        from metrics_store import MetricsStore
        from mqtt_data_exchange import MQTTSyncEngine, apply_exchange_config
        from physics import PhysicsEngine
        from sim_runner import SimulationRunner

        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            port = s.getsockname()[1]
        tmp = tempfile.mkdtemp()
        exchange = os.path.join(tmp, "exchange.json")
        with open(exchange, "w", encoding="utf-8") as f:
            json.dump({"transport": "tcp", "enabled": True, "tcpBindHost": "127.0.0.1",
                       "tcpServerHost": "127.0.0.1", "tcpPort": port, "endianness": "LE"}, f)
        c = load_config(os.path.join(SIM, LAYOUT))
        apply_exchange_config(c, exchange)
        lock = threading.Lock()
        engine = MQTTSyncEngine(c, lock=lock, metrics_store=MetricsStore())
        runner = SimulationRunner(PhysicsEngine(c, lock=lock), engine, tick_s=0.002)
        runner.start()
        self.addCleanup(engine.stop)
        self.addCleanup(runner.stop)

        # The monitor list (apax monplc) is watched too: every name in it must resolve.
        monitored = [n.strip() for n in MONITOR.read_text(encoding="utf-8").splitlines() if n.strip()]
        watch = ",".join(["link.LinkOk", "link.LayoutChecked", "link.LayoutOk", "link.InputFrames",
                          "link.InputSizeErrors", "link.LayoutMismatches", "link.OtherFrames",
                          "link.OutputFrames", "line.zone.Running", "Configured"] + monitored)
        proc = subprocess.Popen(
            [sys.executable, "-u", str(HERE / "st_sim.py"), "--run", "AxDev.Tests.PlantDemo.PlantDemoProgram",
             "--fast", "--seconds", "40", "--map", f"192.168.10.11:5001=127.0.0.1:{port}", "--watch", watch]
            + SOURCES, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, encoding="utf-8")
        lines = []
        threading.Thread(target=lambda: [lines.append(x.rstrip()) for x in proc.stdout], daemon=True).start()

        def stop_plc():
            if proc.poll() is None:
                proc.terminate()
                proc.wait(timeout=10)
        self.addCleanup(stop_plc)

        def wait_for(pred, timeout):
            end = time.monotonic() + timeout
            while time.monotonic() < end:
                if pred():
                    return True
                time.sleep(0.1)
            return pred()

        def last(name):
            for line in reversed(list(lines)):
                m = re.search(rf"{re.escape(name)}=(\S+)", line)
                if m:
                    return m.group(1)
            return None

        buttons = {b.id: b for b in c.buttons}

        def press(button_id):
            with lock:
                devices.press(buttons[button_id])
            time.sleep(0.5)
            with lock:
                devices.release(buttons[button_id])

        self.assertTrue(wait_for(lambda: engine.stats().get("clients") == 1, 20), "\n".join(lines[-20:]))
        self.assertTrue(wait_for(lambda: str(last("link.LinkOk")).upper() == "TRUE", 20), "\n".join(lines[-20:]))
        self.assertTrue(engine.layout_match, "the simulator matched the PLC's layout check")
        self.assertEqual(str(last("link.LayoutOk")).upper(), "TRUE")
        self.assertEqual(last("Configured"), "0")                    # Status#Ok
        unresolved = [n for n in monitored if last(n) in (None, "?")]
        self.assertEqual(unresolved, [], f"names in {MONITOR.name} the program does not have")
        with lock:
            self.assertFalse(any(b.run for b in c.belts), "nothing runs before START")   # belt_2 keeps its speed: it is commanded in Hz
        press("panel_start")
        self.assertTrue(wait_for(lambda: all(b.run for b in c.belts), 10), "START over the link runs every belt")
        with lock:
            self.assertAlmostEqual(next(b for b in c.belts if b.id == "belt_2").frequency, 46.19, places=1)
            self.assertTrue(next(l for l in c.leds if l.id == "panel_run").isOn)
        # the heartbeat both ways: the PLC sees the simulator's move, the simulator the PLC's
        self.assertEqual(str(last("heartbeat.PeerAlive")).upper(), "TRUE")
        watchdog = c.watchdogs[0]
        self.assertTrue(wait_for(lambda: watchdog.plcAlive, 5), "the simulator sees the PLC's heartbeat")
        self.assertFalse(watchdog.tripped)
        press("panel_stop")
        self.assertTrue(wait_for(lambda: not any(b.run for b in c.belts), 10), "STOP over the link")
        # the program's performance, in the layout's exchange table (typed values): it reaches the simulator
        with lock:
            values = {v.id: v.value for v in c.plcValues}
            latency_ms, latency_max_ms = watchdog.latencyMs, watchdog.latencyMaxMs
        self.assertGreater(values["scan_count"], 10, values)               # st_sim scans slower than 10 ms
        self.assertIsInstance(values["scan_count"], int, "a UDINT value arrives as an integer")
        self.assertGreater(values["scan_cycle_ms"], 0.0, values)
        self.assertGreaterEqual(values["scan_cycle_max_ms"], values["scan_cycle_ms"])
        self.assertGreater(values["link_frames"], 0, values)
        self.assertGreater(values["link_interval_ms"], 0.0, values)
        # the loop's latency: the PLC echoes the simulator's step its outputs answer (simulated ms)
        self.assertGreater(latency_ms, 0.0, "the PLC echoes the simulator's heartbeat")
        self.assertLess(latency_ms, 4000.0, "its answer is to a recent step")
        self.assertGreaterEqual(latency_max_ms, latency_ms)
        # frames flow both ways (counted until 100 each: how many fit in a given time depends on how fast
        # st_sim runs the program, not on the link)
        wait_for(lambda: int(last("link.InputFrames")) > 100 and int(last("link.OutputFrames")) > 100, 10)
        frames_in, frames_out = int(last("link.InputFrames")), int(last("link.OutputFrames"))
        print(f"\nTCP link: input frames {frames_in}, output frames {frames_out}, "
              f"size errors {last('link.InputSizeErrors')}, layout mismatches {last('link.LayoutMismatches')}, "
              f"other frames {last('link.OtherFrames')}; simulator {engine.stats()}")
        self.assertGreater(frames_in, 100)
        self.assertGreater(frames_out, 100)
        self.assertEqual(last("link.InputSizeErrors"), "0")
        self.assertEqual(last("link.LayoutMismatches"), "0")
        # the PLC gone (its program stopped) after START: the simulator's watchdog trips, the belts stop
        press("panel_start")
        self.assertTrue(wait_for(lambda: all(b.run for b in c.belts), 10))
        stop_plc()
        self.assertTrue(wait_for(lambda: watchdog.tripped, 5), "the PLC's heartbeat stood still: tripped")
        with lock:
            self.assertFalse(any(b.run for b in c.belts), "its commands at rest")
            self.assertFalse(watchdog.plcAlive)


@unittest.skipIf(simulator_ready(), simulator_ready())
@unittest.skipIf(simulator_ready(), simulator_ready())
class DriveFeedbackTest(unittest.TestCase):
    """Plan 2c.1a: every belt reports its encoder count; MergeLine's carriers
    take their travel from it (ReadDrives), so it follows the simulated
    belts whatever the PLC's clock: here the PLC scans on its own time
    (SCAN_S) while the simulation runs at half speed. The PLC sees the plant
    one frame late, so each carrier is compared with its belt's travel when
    the frame was taken."""

    def test_every_carriers_travel_follows_its_belt(self):
        import devices
        b = Bench(with_physics=True)
        c, e = b.c, b.e
        self.assertEqual(b.frames.call("Configure"), 0)
        b.frames["Line"]["UseScheduler"] = False                # the side inductions unscheduled (no slot server)
        line = b.frames["Line"]
        belts = [x.id for x in c.belts]
        self.assertTrue(all(x.feedback for x in c.belts), "every belt reports its drive (merge_demo.json)")
        start_button = next(x for x in c.buttons if x.id == "panel_start")
        h = c.physicsDt
        truth = {x.id: 0.0 for x in c.belts}
        seen = dict(truth)                                                    # the truth when the frame was taken
        state = {"cpu_ns": 0, "owed": 0.0}

        def scan(rate=0.5, link_ok=True):
            assert b.take() == 0
            seen.update(truth)                                                # (the PLC sees the plant one frame late)
            b.frames["Tags"]["clock"] = state["cpu_ns"]                     # the PLC's own clock
            b.frames.call("Scan", linkOk=link_ok)
            b.give()
            state["cpu_ns"] += int(SCAN_S * 1e9)
            state["owed"] += rate * SCAN_S                                    # the simulation: slower
            while state["owed"] >= h - 1e-12:
                e.run_for(h)
                for x in c.belts:
                    truth[x.id] += x.actualSpeed * h
                state["owed"] -= h

        def errors_um(base):
            return {k: abs((line[k]["Travel_um"] - base[k][0]) - (seen[k] - base[k][1]) * 1e6) for k in belts}

        for _ in range(20):
            scan()
        devices.press(start_button)
        for _ in range(20):
            scan()
        devices.release(start_button)
        base = {k: (line[k]["Travel_um"], seen[k]) for k in belts}
        sim0, cpu0 = e.sim_time, state["cpu_ns"]
        worst = {k: 0.0 for k in belts}
        for i in range(int(10.0 / SCAN_S)):                                   # 10 s of the PLC's time, 5 s simulated
            scan()
            if i % 25 == 0:
                for k, err in errors_um(base).items():
                    worst[k] = max(worst[k], err)
        moved = {k: seen[k] - base[k][1] for k in belts}
        self.assertTrue(all(m > 1.0 for m in moved.values()), moved)
        self.assertLess(max(worst.values()), 300.0, f"within 3 counts (100 um each): {worst}")
        self.assertFalse(line["zone"]["Faulted"])
        print(f"\ndrive feedback: {len(belts)} belts, {min(moved.values()):.2f}-{max(moved.values()):.2f} m "
              f"each in {e.sim_time - sim0:.1f} s simulated ({(state['cpu_ns'] - cpu0) * 1e-9:.0f} s of the "
              f"PLC's time), worst {max(worst.values()):.0f} um")


CARRIERS = ("belt_5_a", "belt_2_a", "belt_2_b", "belt_2_c", "belt_2_d", "belt_2_e", "belt_2", "belt_4_a",
            "belt_4_b", "belt_4_c", "belt_4_d", "belt_4_e", "belt_4", "belt_3_a", "belt_3_b", "belt_3_c",
            "belt_3_d", "belt_3_e", "belt_3", "infeed", "wheels", "belt_out", "curve", "belt_6", "belt_7",
            "chute1", "chute2")


def run_tracking(source_id, seconds):
    """The merge demo in the physics with one induction feeding (the others'
    sources off), the line started. Per carrier, the simulator's errors of
    every measured load (its trailing edge seen: LengthKnown) as the slots
    report them, in mm: {carrier: [(along, lateral, its lateral measured
    by a banner), ...]}; and the
    simulator's tracking report, the line, the engine."""
    import random
    import devices
    random.seed(20261114)                       # the sources' parcel sizes: the same run every time
    b = Bench(with_physics=True)
    c, e = b.c, b.e
    for s in c.sources:
        if s.id != source_id:
            s.interval = 1e9
    assert b.frames.call("Configure") == 0
    b.frames["Line"]["UseScheduler"] = False                # loads must cross the merges: no slot server yet
    line = b.frames["Line"]
    names = {int(line[n].call("CarrierId")): n for n in CARRIERS}
    table = line["loads"]["_loads"]
    start = next(x for x in c.buttons if x.id == "panel_start")
    errors = {}

    def step():
        b.scan()
        e.run_for(SCAN_S)

    for _ in range(25):
        step()
    devices.press(start)
    for _ in range(15):
        step()
    devices.release(start)
    for _ in range(int(seconds / SCAN_S)):
        step()
        measured = {int(table[i]["Id"]): (names.get(int(table[i]["Carrier"])), bool(table[i]["WidthKnown"]))
                    for i in range(len(table)) if table[i]["Active"] and table[i]["LengthKnown"]}
        for s in c.trackedLoads:
            if s.active and s.matched and int(s.loadId) in measured:
                carrier, across_known = measured[int(s.loadId)]
                errors.setdefault(carrier, []).append((s.alongError * 1000.0, s.lateralError * 1000.0,
                                                       across_known))
    return errors, e.logistics.tracking.report(), line, e


def worst(errors, carriers, k=0, measured_across=False):
    return max(abs(x[k]) for n in carriers for x in errors.get(n, []) if x[2] or not measured_across)


def shape_errors(report, line, field, known):
    """The simulator's latest length / width error (mm) of each load the PLC
    has measured: not one still waiting for its eye or banner (its shape a
    default until then)."""
    table = line["loads"]["_loads"]
    waiting = {int(table[i]["Id"]) for i in range(len(table)) if table[i]["Active"] and not table[i][known]}
    return [abs(r[field]) for r in report["recentLoads"] if r["loadId"] not in waiting]


@unittest.skipIf(simulator_ready(), simulator_ready())
class TrackingTest(unittest.TestCase):
    """Plan 2c.1b: loads created at the IR eyes, measured by the banners,
    carried on the carriers' travel, shown to the simulator, which checks
    each against the parcel it is (tracking.py, as the PLC saw it)."""

    def test_the_straight_induction_is_tracked(self):
        errors, report, line, e = run_tracking("src_belt_5", 30.0)
        straight = ("belt_5_a", "infeed", "wheels", "belt_out")
        bend = ("curve", "belt_6")
        after = straight[1:] + bend
        self.assertTrue(all(errors.get(n) for n in after), sorted(errors))
        per = {n: round(worst(errors, (n,)), 1) for n in straight + bend}
        self.assertLess(worst(errors, straight + bend), 20.0 * LINE_MPS,
                        f"along the travel, every measured load: {per}")
        # across on the curve: at 1 m/s the loads stay centred (within 20 mm); at 2 m/s on its 1 m
        # radius the sideways pull (v^2 / r = 4 m/s^2, near what friction holds) slides them out to the
        # outer guide - the plant, not the tracker: the PLC cannot see it. Within the belt (half its
        # width, 250 mm) is what the tracker can promise there.
        self.assertLess(worst(errors, bend, 1), 20.0 if LINE_MPS <= 1.0 else 250.0,
                        "across, on the curve and after it")
        lengths = shape_errors(report, line, "length", "LengthKnown")
        self.assertLess(max(lengths), 25.0 * LINE_MPS, "the IR eye's length (its 50 mm spot taken off)")
        delivered = e.delivered.get("chute_2", 0)
        self.assertGreaterEqual(delivered, 3)
        self.assertLessEqual(abs(int(line["loads"]["Finished"]) - delivered), 1, "every parcel a load, to its chute")
        print(f"\nstraight induction: {report['loads']} loads, along max {worst(errors, straight):.1f} mm "
              f"(curve, belt_6 {worst(errors, bend):.1f} mm), "
              f"length max {max(lengths):.1f} mm; across on the curve / belt_6 "
              f"{worst(errors, ('curve', 'belt_6'), 1):.0f} mm")

    def test_a_side_induction_is_measured_by_its_banner(self):
        errors, report, line, e = run_tracking("src_belt_2", 30.0)
        chain = ("belt_2_b", "belt_2_c", "belt_2_d", "belt_2_e", "belt_2")
        self.assertGreaterEqual(int(line["Gauged"]), 3)
        self.assertEqual(int(line["GaugeMisses"]), 0)
        widths = shape_errors(report, line, "width", "WidthKnown")
        lengths = shape_errors(report, line, "length", "LengthKnown")
        pitch = banner_pitch_mm(e.config, "belt_2_gate")
        self.assertLess(max(widths), pitch + 5.0, f"the banner's width: within a pitch ({pitch:g} mm)")
        self.assertLess(max(lengths), 25.0 * LINE_MPS, "the banner's length")
        # across: where the banner saw it - to half a beam pitch (its centre: (first + last beam) / 2)
        self.assertLess(worst(errors, chain, 1, measured_across=True), 25.0, "across: where the banner saw it")
        self.assertLess(worst(errors, ("belt_2_a",)), 20.0, "along, before the speed change")
        # The side chain runs at one speed (the line's / cos 30); the simulator's parcels take each
        # hand-off by friction (2 mm of slip); onto the infeed at 30 degrees the PLC hands the load
        # over where it is in the plant (LoadManager.Advance: Locate at a side port). The limit grows
        # with the line's speed (what a scan samples moves further).
        slip = worst(errors, chain + ("infeed", "wheels", "belt_out", "curve", "belt_6"))
        self.assertLess(slip, 20.0 * LINE_MPS, "along, after the merge")
        print(f"\nside induction: {int(line['Gauged'])} banner passes, width max {max(widths):.1f} mm, "
              f"length max {max(lengths):.1f} mm; along on belt_2_a {worst(errors, ('belt_2_a',)):.1f} mm, "
              f"after the speed change and the merge {slip:.1f} mm")


@unittest.skipIf(simulator_ready(), simulator_ready())
class InductionRequestTest(unittest.TestCase):
    """Plan 2c.2: a side induction asks the slot server for a slot once its
    banner has measured a load, and holds until granted (design 4.8). No
    server yet: the induction's belts stop with the load waiting past its
    gate; the rest of the line runs on, nothing faults."""

    def test_no_server_the_side_induction_holds_past_its_gate(self):
        import devices
        b = Bench(with_physics=True)
        c, e = b.c, b.e
        for s in c.sources:
            if s.id not in ("src_belt_2", "src_belt_5"):
                s.interval = 1e9
        self.assertEqual(b.frames.call("Configure"), 0)
        line = b.frames["Line"]
        self.assertTrue(line["UseScheduler"], "on by default")
        start = next(x for x in c.buttons if x.id == "panel_start")
        belts = {x.id: x for x in c.belts}
        chain = ("belt_2_a", "belt_2_b", "belt_2_c", "belt_2_d", "belt_2_e", "belt_2")

        def run(seconds):
            end = e.sim_time + seconds
            while e.sim_time < end:
                b.scan()
                e.run_for(SCAN_S)

        run(0.5)
        devices.press(start)
        run(0.3)
        devices.release(start)
        client = line["client_2"]
        end = e.sim_time + 15.0
        while e.sim_time < end and not client["Hold"]:
            run(SCAN_S)
        self.assertTrue(client["Hold"], "the client asked once the banner had measured its load")
        request = line["exchange"]["Requests"][0]
        self.assertEqual(int(request["Id"]), int(client["RequestId"]))
        self.assertEqual(int(request["IdCheck"]), int(request["Id"]))
        self.assertEqual(int(request["Load"]), int(client["LoadId"]))
        run(3.0)                                                           # no answer comes
        self.assertTrue(client["Hold"])
        self.assertTrue(all(abs(belts[k].actualSpeed) < 0.01 for k in chain), "the induction stopped")
        self.assertTrue(all(not belts[k].run for k in chain))
        self.assertGreater(belts["belt_5_a"].actualSpeed, 0.9, "the rest of the line runs on")
        self.assertGreater(belts["infeed"].actualSpeed, 0.9)
        self.assertTrue(line["zone"]["Running"])
        self.assertFalse(line["zone"]["Faulted"], "a hold, not a fault")
        # the load waits just past the gate (the banner at the end of belt_2_a), before the merge
        gate = next(s for s in c.sensors if s.id == "belt_2_gate")
        waiting = [p for p in e.parcels if p.barcode // 100000 == 12]
        x0 = [round(p.body.position.x, 3) for p in waiting]
        run(1.0)
        self.assertEqual([round(p.body.position.x, 3) for p in waiting], x0, "nothing of belt_2 moves")
        past = [p for p in waiting if p.body.position.x > gate.x]
        self.assertEqual(len(past), 1, "one load past the gate")
        self.assertLess(past[0].body.position.y, gate.y)                    # downstream (the belt runs -y)
        self.assertGreater(past[0].body.position.y, 0.25 + 0.15, "not into the merge")
        print(f"\ninduction request: client_2 waits {client['Waited_ns'] / 1e9:.1f} s for load "
              f"#{int(client['LoadId'])} at ({past[0].body.position.x:.2f}, {past[0].body.position.y:.2f}); "
              f"{int(client['Requests'])} request(s); belt_5 delivered {dict(e.delivered)}")


class PanelDemoTest(unittest.TestCase):
    def test_the_panel_runs_every_belt(self):
        import devices
        b = Bench(with_physics=True)
        c, e = b.c, b.e
        # the layout's chutes delete their loads (never full); this test fills chute 2 to see the
        # PLC hold the line (design D5): its own copy counts them, full at its capacity of 12
        for sink in c.sinks:
            if sink.id == "chute_2":
                sink.fillMode = "count"
        self.assertEqual(b.frames.call("Configure"), 0)
        b.frames["Line"]["UseScheduler"] = False                # the side inductions unscheduled (no slot server)
        buttons = {x.id: x for x in c.buttons}
        lamps = {x.id: x for x in c.leds}
        relay = c.safety[0]
        line = b.frames["Line"]

        def run(seconds, link_ok=True):
            end = e.sim_time + seconds
            while e.sim_time < end:
                b.scan(link_ok)
                e.run_for(SCAN_S)

        def press(button_id, hold=0.2):
            devices.press(buttons[button_id])
            run(hold)
            devices.release(buttons[button_id])
            run(0.1)

        def latch(button_id, on):
            if bool(buttons[button_id].pressed) != on:
                devices.press(buttons[button_id])

        def moving():
            return [x.id for x in c.belts if abs(x.actualSpeed) > 0.5]

        def stopped():
            return all(abs(x.actualSpeed) < 0.01 for x in c.belts)

        def delivered():
            return sum(e.delivered.values())

        def run_until(pred, seconds):
            end = e.sim_time + seconds
            while e.sim_time < end and not pred():
                run(SCAN_S)
            return pred()

        started = time.monotonic()
        run(1.0)
        self.assertTrue(stopped(), "nothing runs before START")
        self.assertFalse(lamps["panel_run"].isOn)
        # START: every belt runs at its design speed, the RUN lamp is on
        press("panel_start")
        run(3.0)
        self.assertEqual(sorted(moving()), sorted(x.id for x in c.belts), "every belt runs")
        self.assertTrue(lamps["panel_run"].isOn)
        belt_2 = next(x for x in c.belts if x.id == "belt_2")
        self.assertAlmostEqual(belt_2.frequency, 46.19, places=1)             # 2.3094 m/s in Hz (50 Hz = 2.5 m/s)
        self.assertAlmostEqual(belt_2.actualSpeed, 2.3094, places=2)
        # loads delivered (no routing yet: the wheels stay straight on, every load to chute 2)
        run(35.0)
        self.assertGreaterEqual(e.delivered.get("chute_2", 0), 4, dict(e.delivered))
        self.assertEqual(e.delivered.get("chute_1", 0), 0)
        # a full chute holds the line (no load pushed into it, no jam at its eye); emptied, it runs on
        chute_2 = next(s for s in c.sinks if s.id == "chute_2")
        self.assertTrue(run_until(lambda: chute_2.full, 30.0), "chute 2 fills (capacity 12)")
        run(1.0)
        self.assertTrue(line["ChuteFull"])
        self.assertTrue(stopped(), "held while chute 2 is full")
        self.assertFalse(line["zone"]["Faulted"])
        self.assertTrue(line["zone"]["Running"], "held, not stopped: no START needed")
        seen = set()                                                          # held: RUN blinks (stopped: off)
        for _ in range(60):
            run(SCAN_S)
            seen.add(lamps["panel_run"].isOn)
        self.assertEqual(seen, {True, False}, "RUN blinks while held by a full chute")
        self.assertEqual(lamps["panel_fault"].mode, 0)
        self.assertTrue(run_until(lambda: not chute_2.full, 20.0), "chute 2 empties")
        run(3.0)
        self.assertEqual(len(moving()), BELTS, "runs on by itself")
        chute_2.fillMode = "delete"                                           # the layout's: never full again
        self.assertFalse(line["zone"]["Faulted"])
        # STOP: everything stops, nothing more is delivered
        press("panel_stop")
        run(2.0)
        self.assertTrue(stopped())
        self.assertFalse(lamps["panel_run"].isOn)
        n = delivered()
        run(2.0)
        self.assertEqual(delivered(), n)
        # a jam: the infeed's jam eye blocked while running, longer than 3 s
        press("panel_start")
        run(1.0)
        jam = next(s for s in c.sensors if s.id == "infeed_jam")
        jam.control, jam.sensor_states = "manual", True
        run(4.0)
        self.assertTrue(line["zone"]["Faulted"])
        self.assertTrue(stopped())
        self.assertEqual(lamps["panel_fault"].mode, 2)                       # blinking
        self.assertTrue(lamps["panel_buzzer"].isOn)
        press("panel_reset")                                                  # still blocked: stays faulted
        self.assertTrue(line["zone"]["Faulted"])
        self.assertFalse(lamps["panel_buzzer"].isOn)                          # ... the buzzer acknowledged
        jam.sensor_states = False                                             # the operator clears the jam
        run(0.5)
        press("panel_reset")
        run(0.5)
        self.assertFalse(line["zone"]["Faulted"])
        self.assertEqual(lamps["panel_fault"].mode, 0)
        self.assertTrue(stopped(), "RESET never restarts")
        jam.control = "sim"                                                   # (a load may still sit there:
                                                                              #  it moves on with the line)
        press("panel_start")
        run(3.0)
        self.assertEqual(len(moving()), BELTS)
        # the E-stop: the relay trips, everything stops; RESET, then START, runs again
        latch("panel_estop", True)
        run(2.0)
        self.assertTrue(relay.tripped)
        self.assertTrue(stopped())
        self.assertFalse(line["zone"]["Running"])
        latch("panel_estop", False)
        press("panel_reset")
        run(0.5)
        self.assertTrue(relay.ok)
        self.assertTrue(stopped(), "RESET never restarts")
        press("panel_start")
        run(3.0)
        self.assertEqual(len(moving()), BELTS)
        # a lost link stops the line like the safety circuit
        run(1.0, link_ok=False)
        run(2.0, link_ok=False)
        self.assertTrue(stopped())
        print(f"\npanel demo: {e.sim_time:.0f} s simulated in {time.monotonic() - started:.0f} s; delivered "
              f"{dict(e.delivered)}; zone starts {line['zone']['Starts']}, stops {line['zone']['Stops']}")


if __name__ == "__main__":
    unittest.main()
