#!/usr/bin/env python3
"""
test_plant_app.py - the warehouse-line application on complete_plant.json,
in the conveyor simulator's physics, end to end.

The simulator's own acceptance test of the plant (python_sim/
test_complete_plant.py, test_the_plant_runs_under_the_plc) with the PLC
program swapped: instead of its Python program (plc_logic), the ST classes
of apps/warehouse-line (PlantFrames -> PlantControl), run by st_sim. The
frames are the real ones: the simulator packs its input frame
(ComponentMessage, as on the wire), the ST program deserializes it with the
generated serializers, scans, and serializes its output frame, which the
simulator applies. Only the TCP link is left out (TcpClient and the
framing have their own tests).

Run with the simulator's Python (it needs pymunk):

    $env:CONVEYOR_SIMULATOR = "<...>/conveyor-flow-simulator/python_sim"
    uv run --project $env:CONVEYOR_SIMULATOR python tools/test_plant_app.py

Checked, as the simulator's test does for its own program, over 120 s of
plant time: parcels sorted, each to the chute of its destination; only
no-reads rejected; the elevator, the tote line and the robot delivering;
robot cycles, every transfer working.
"""
import os
import random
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

SOURCES = [str(ROOT / "apps" / "warehouse-line" / "src")] + \
          [str(p / "src") for p in sorted((ROOT / "libs").iterdir()) if (p / "src").is_dir()]
SCAN_S = 0.02            # the PLC scan, as the simulator's test steps its program
RUN_S = 120.0


def simulator_ready() -> str:
    """'' when the simulator can be imported, else why not."""
    if not SIM or not os.path.isfile(os.path.join(SIM, "physics.py")):
        return "set CONVEYOR_SIMULATOR to the simulator's python_sim folder"
    try:
        import pymunk  # noqa: F401
    except ImportError:
        return "run with the simulator's Python: uv run --project %CONVEYOR_SIMULATOR% python ..."
    return ""


@unittest.skipIf(simulator_ready(), simulator_ready())
class PlantAppTest(unittest.TestCase):
    def test_the_plant_runs_under_the_st_program(self):
        from config_parser import load_config
        from mqtt_data_exchange import io_topics
        from mqtt_message_binding import ComponentMessage, custom_component_mapping
        from physics import PhysicsEngine

        random.seed(7)
        c = load_config(os.path.join(SIM, "complete_plant.json"))
        e = PhysicsEngine(c)
        endian = "<" if str(c.mqttSettings.endianness).upper() == "LE" else ">"
        publish, subscribe = io_topics(c)
        input_msg = ComponentMessage(custom_component_mapping(c, publish["input"]["custom_ids"], direction="out"),
                                     endianness=endian)
        output_msg = ComponentMessage(custom_component_mapping(c, subscribe["output"]["custom_ids"], direction="in"),
                                      endianness=endian)

        # Where each parcel left the plant (the simulator's test does the same).
        routes, take = [], e.handle_sinks

        def tracked():
            before = [(p, getattr(p, "destination", 0), getattr(p, "readable", True), tuple(p.body.position))
                      for p in e.parcels]
            take()
            alive = {id(p) for p in e.parcels}
            for p, destination, readable, (x, y) in before:
                if id(p) not in alive:
                    sink = next((s.id for s in c.sinks if abs(x - s.x) <= s.width / 2 and abs(y - s.y) <= s.height / 2),
                                None)
                    routes.append((destination, readable, sink))
        e.handle_sinks = tracked

        buttons = {b.id: b for b in c.buttons}

        program = st_sim.load(SOURCES)
        frames = program.new("AxDev.WarehouseLine.PlantFrames")
        out = st_sim.array("BYTE", [0] * PLC_MAX_PAYLOAD)          # as the program's own buffer
        started = time.monotonic()
        scans = 0
        while e.sim_time < RUN_S:
            # the operator presses START for the first 0.2 s
            buttons["op_panel_start"].sensor_states = 1 if e.sim_time < 0.2 else 0
            payload = input_msg.serialize(c)
            status = frames.call("TakeInput", payload=st_sim.array("BYTE", list(payload)), length=len(payload))
            self.assertEqual(status, 0, "input frame refused")                          # Status#Ok
            frames.call("Scan", now_ns=frames["Tags"]["clock"])
            n = frames.call("MakeOutput", buffer=out)
            self.assertEqual(n, output_msg.payload_size)
            output_msg.deserialize(bytes(out.values[:n]), c)
            e.run_for(SCAN_S)
            scans += 1
        wall = time.monotonic() - started

        plant = frames["Plant"]
        line = plant["Line"]
        print(f"\n{scans} scans in {wall:.0f} s; line running={line['Running']} jammed={line['Jammed']} "
              f"(jams {line['Jams']}); delivered {dict(e.delivered)}; robot cycles {c.robots[0].cycles}; "
              f"transfers {[t.transferred for t in c.transfers]}; routes learned {plant['Routes']['Learned']}, "
              f"diverted {[plant[d]['Diverted'] for d in ('Divert1', 'Divert2', 'Divert3')]}")
        chutes = {1: "chute_1", 2: "chute_2", 3: "chute_3"}
        sorted_ = [(d, r, s) for d, r, s in routes if s in chutes.values()]
        self.assertGreater(len(sorted_), 30)
        self.assertEqual([x for x in sorted_ if chutes.get(x[0]) != x[2]], [])          # each to its own chute
        rejects = [readable for _d, readable, s in routes if s == "reject_bin"]
        self.assertTrue(rejects)
        self.assertFalse(any(rejects))                                                    # only no-reads rejected
        for sink in ("upstairs", "tote_store", "unload"):
            self.assertGreater(e.delivered.get(sink, 0), 0, sink)                         # elevator, totes, robot
        self.assertGreater(c.robots[0].cycles, 3)
        self.assertTrue(all(t.transferred >= 2 for t in c.transfers))


if __name__ == "__main__":
    unittest.main(verbosity=2)
