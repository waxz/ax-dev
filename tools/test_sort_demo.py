#!/usr/bin/env python3
"""
test_sort_demo.py - the sorting demo (tools/sort_demo.py, libs/axdev-logistics/
test/sort_demo.st) end to end in st_sim against its plant model:

  - started from the panel, stopped, started again: every load arrives in the
    chute its id asks for (even: chute 1, odd: chute 2), physically and in the
    PLC's archive; nothing moves while stopped; no decision goes unanswered;
  - STOP held: START is refused and nothing moves;
  - the topology the demo programs is clean (tools/plant_topology.py).

    python tools/test_sort_demo.py
"""
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import sort_demo  # noqa: E402


class SortDemoTest(unittest.TestCase):
    def test_even_to_chute_1_odd_to_chute_2(self):
        _program, demo, plant, status, still, _events = sort_demo.run(45.0)
        problems = sort_demo.check(demo, plant, status, still)
        self.assertEqual(problems, [])
        self.assertGreaterEqual(plant.spawned, 15)
        self.assertEqual(sorted(set(plant.delivered.values())), ["chute1", "chute2"])
        self.assertEqual(int(demo["zone"]["Starts"]), 2)          # started, stopped, started again
        self.assertEqual(int(demo["zone"]["Stops"]), 1)

    def test_stop_held_refuses_start(self):
        """STOP held from the start: START is refused, nothing moves, nothing is inducted."""
        _program, demo, plant, _status, _still, _events = sort_demo.run(6.0, stop_at=0.0, restart_at=100.0)
        # stop_at=0: STOP is held 0.0-0.3 s, while START is pressed 0.2-0.4 s
        self.assertGreaterEqual(int(demo["zone"]["Refused"]), 1)
        self.assertFalse(bool(demo["zone"]["Running"]))
        self.assertEqual(int(demo["accumulation"]["Travel_um"]), 0)
        self.assertEqual(plant.spawned, 0)


if __name__ == "__main__":
    unittest.main(verbosity=1)
