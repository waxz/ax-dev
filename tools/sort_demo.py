#!/usr/bin/env python3
"""
sort_demo.py - the sorting demo (libs/axdev-logistics/test/sort_demo.st:
AxDev.Logistics.Demo.SortDemo) run in st_sim against a small plant model:

  - an operator starts the line from the control panel, stops it for a while,
    starts it again;
  - loads are put on the infeed one after another; the induction eye creates
    each in the PLC (ids 1, 2, 3, ... in that order);
  - the sorter's policy sends even ids to chute 1 (its wheel divert, 45 degrees
    right, then belt_1) and odd ids to chute 2 (straight on, the arc belt
    `curve`, then belt_2);
  - the plant moves the loads physically: belts at their commanded speed,
    chutes by gravity, the sorter's wheels taking a load to belt_1 when they
    are set as the load crosses its side outlet; it follows the PLC's links.

At the end every load must have arrived in the chute its id asks for, both
physically and in the PLC's archive, and nothing may have moved while the
line was stopped.

    python tools/sort_demo.py [--seconds 45] [--html sort_demo.html]
"""
from __future__ import annotations

import argparse
import html
import sys
from dataclasses import dataclass
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import st_sim  # noqa: E402
import st_sim_tests  # noqa: E402
import plant_geometry as geo  # noqa: E402

LIB = HERE.parent / "libs" / "axdev-logistics"
DT_NS = 20_000_000                     # a 20 ms task
LOAD_LENGTH_M = 0.4
PITCH_M = 1.4                          # a load every 1.4 m of infeed travel
CHUTE_SPEED_MPS = 0.8                  # gravity


@dataclass
class PhysLoad:
    order: int                         # 1, 2, 3, ...: the order they were put on (= the PLC's id)
    carrier: str
    s_m: float                         # its centre along the carrier's path
    length_m: float = LOAD_LENGTH_M


class Plant:
    """The physical side: where the loads really are. It follows the PLC's own
    network (the links Configure made): a load leaves a carrier at a side
    outlet when the carrier's actuator is set to that outlet as the load
    crosses it, else at the carrier's end; a chute (no outlets) delivers it at
    its end."""

    FIRST = "accumulation"                  # where the operator puts loads on

    def __init__(self, demo):
        self.demo = demo
        net = demo["network"]
        names = [d.name for cls in demo.chain for d in cls.vars       # the demo's carrier fields, by name
                 if isinstance(demo.vars.get(d.name.upper()), st_sim.Instance)
                 and demo.vars[d.name.upper()].qualified.upper().endswith(".CONTINUOUSCARRIER")]
        self.carriers = {n: demo[n] for n in names}
        self.by_id = {int(c.call("CarrierId")): n for n, c in self.carriers.items()}
        self.length = {n: geo.from_st(c["Path"]).length_um / 1e6 for n, c in self.carriers.items()}
        self.links = {}                     # (carrier, outlet) -> next carrier
        for k in range(int(net["LinkCount"])):
            link = net["_links"].values[k]
            self.links[(self.by_id[int(link["FromCarrier"])], int(link["FromOutlet"]))] = self.by_id[int(link["ToCarrier"])]
        self.side = {}                      # carrier -> [(outlet, s_m)] for its side outlets
        for n, c in self.carriers.items():
            places = c["OutletPlace"]
            for k in range(1, int(c["Outlets"])):
                s_um = int(places[places.lower + k]["S_um"])
                self.side.setdefault(n, []).append((k, s_um / 1e6))
        self.loads: list[PhysLoad] = []
        self.delivered: dict[int, str] = {}
        self.spawned = 0
        self.since_spawn_m = PITCH_M
        self.feeding = True

    def is_chute(self, name) -> bool:
        return int(self.carriers[name]["Outlets"]) == 0

    def speed(self, name) -> float:
        c = self.carriers[name]
        if self.is_chute(name):
            return CHUTE_SPEED_MPS
        return float(c["SpeedCommand_mps"]) if bool(c["Run"]) else 0.0

    def step(self, dt_s: float):
        moved_first = self.speed(self.FIRST) * dt_s
        for load in list(self.loads):
            before = load.s_m
            load.s_m += self.speed(load.carrier) * dt_s
            c = load.carrier
            if self.is_chute(c):
                if load.s_m >= self.length[c]:
                    self.delivered[load.order] = c
                    self.loads.remove(load)
                continue
            active = int(self.carriers[c]["ActiveOutlet"])
            taken = next(((k, s) for k, s in self.side.get(c, []) if before < s <= load.s_m and active == k), None)
            if taken:
                load.carrier, load.s_m = self.links[(c, taken[0])], load.s_m - taken[1]
            elif load.s_m >= self.length[c]:
                load.carrier, load.s_m = self.links[(c, 0)], load.s_m - self.length[c]
        # the operator puts the next load on while the first belt runs
        self.since_spawn_m += moved_first
        if self.feeding and moved_first > 0 and self.since_spawn_m >= PITCH_M:
            self.spawned += 1
            self.loads.append(PhysLoad(self.spawned, self.FIRST, 0.2))
            self.since_spawn_m = 0.0

    def write_inputs(self):
        """Eyes from the loads' extents; the drives report their command."""
        for name, c in self.carriers.items():
            eyes = c["Eyes"]
            for k in range(int(c["EyeCount"])):
                eye = eyes[eyes.lower + k]
                at = int(eye["S_um"]) / 1e6
                eye["Signal"] = any(l.carrier == name and abs(l.s_m - at) <= l.length_m / 2 for l in self.loads)
            c["SpeedFeedback_mps"] = c["SpeedCommand_mps"]
            c["FeedbackValid"] = True


def load_program():
    sources = st_sim_tests.sources(LIB, st_sim_tests.members())
    return st_sim.load(sources)


def run(seconds: float = 45.0, stop_at: float = 12.0, restart_at: float = 15.0, feed_until: float = 30.0):
    program = load_program()
    demo = program.new("AxDev.Logistics.Demo.SortDemo")
    status = demo.call("Configure")
    plant = Plant(demo)
    panel = demo["panel"]
    now = 0
    events = []
    still = {"infeed_travel": None, "moved_while_stopped": 0}
    steps = int(seconds * 1e9 / DT_NS)
    for i in range(steps):
        t = now / 1e9
        panel["StartButton"] = 0.2 <= t < 0.4 or restart_at <= t < restart_at + 0.2
        panel["StopButton"] = stop_at <= t < stop_at + 0.3
        plant.feeding = t < feed_until
        plant.write_inputs()
        demo.call("Run", now_ns=st_sim.TV(now, "LINT"))
        # nothing moves between the stop and the restart
        if stop_at + 0.5 <= t < restart_at:
            travel = sum(int(c["Travel_um"]) for c in plant.carriers.values())
            if still["infeed_travel"] is None:
                still["infeed_travel"] = travel
            elif travel != still["infeed_travel"]:
                still["moved_while_stopped"] += 1
        plant.step(DT_NS / 1e9)
        now += DT_NS
        if i % int(1e9 / DT_NS) == 0:
            events.append((round(t), bool(demo["zone"]["Running"]), bool(panel["RunLamp"]),
                           int(demo["loads"]["ActiveCount"]), len(plant.delivered)))
    return program, demo, plant, status, still, events


def archive(demo) -> dict[int, int]:
    """The PLC's archive ring (oldest first): load id -> the carrier it finished in."""
    loads = demo["loads"]
    out = {}
    ring = loads["_archive"]
    count = int(loads["ArchiveCount"])
    cap = len(ring.values)
    for n in range(max(0, count - cap), count):
        r = ring.values[n % cap]
        out[int(r["Id"])] = int(r["Sink"])
    return out


def check(demo, plant, status, still) -> list[str]:
    problems = []
    if int(status) != 0:
        problems.append(f"Configure returned {status}")
    chute_id = {int(demo[n].call("CarrierId")): n for n in ("chute1", "chute2")}
    arch = archive(demo)
    for order in range(1, plant.spawned + 1):
        want = "chute1" if order % 2 == 0 else "chute2"
        got = plant.delivered.get(order)
        if got != want:
            problems.append(f"load {order}: physically in {got}, its id asks for {want}")
        plc = chute_id.get(arch.get(order, -1))
        if plc != want:
            problems.append(f"load {order}: the PLC archived it in {plc}, its id asks for {want}")
    if plant.loads:
        problems.append(f"{len(plant.loads)} load(s) still on the line at the end")
    if still["moved_while_stopped"]:
        problems.append(f"the belts moved in {still['moved_while_stopped']} scan(s) while the line was stopped")
    # a wheel setting that changed under a load shows above, as a load in the wrong chute
    if int(demo["loads"]["Defaulted"]):
        problems.append(f"{int(demo['loads']['Defaulted'])} load(s) left the wheels with no route set by the policy")
    return problems


def summary(demo, plant, problems, events) -> str:
    z = demo["zone"]
    lines = [f"loads put on: {plant.spawned}, delivered: {len(plant.delivered)} "
             f"(chute 1: {sum(v == 'chute1' for v in plant.delivered.values())}, "
             f"chute 2: {sum(v == 'chute2' for v in plant.delivered.values())})",
             f"PLC: inducted {int(demo['induct']['Inducted'])}, archived {int(demo['loads']['ArchiveCount'])}, "
             f"routed by the policy: {int(demo['ToChute1'])} to chute 1, {int(demo['ToChute2'])} to chute 2, "
             f"{int(demo['loads']['Defaulted'])} with no route; "
             f"zone starts {int(z['Starts'])}, stops {int(z['Stops'])}"]
    lines.append("t (s) | running | run lamp | loads in process | delivered")
    for t, running, lamp, active, delivered in events[::3]:
        lines.append(f"{t:5} | {running!s:7} | {lamp!s:8} | {active:16} | {delivered}")
    lines += [f"problem: {p}" for p in problems] or ["OK: every load in the chute its id asks for"]
    return "\n".join(lines)


def write_html(path, demo, plant, problems, text):
    import plant_topology as topo
    _program, top = topo.run(st_sim_tests.sources(LIB, st_sim_tests.members()), "AxDev.Logistics.Demo.SortDemo")
    topo.check_paths(top, _program, 0.005, 2.0)
    rows = "".join(f"<tr><td>{o}</td><td>{'even' if o % 2 == 0 else 'odd'}</td><td>{html.escape(c)}</td></tr>"
                   for o, c in sorted(plant.delivered.items()))
    doc = f"""<!doctype html><html><head><meta charset="utf-8"><title>Sort demo</title>{topo.STYLE}</head><body>
<h1>Sort demo</h1><p>Even ids to chute 1, odd ids to chute 2.</p>{topo.svg_views(top)}
<h3>Run</h3><pre>{html.escape(text)}</pre>
<h3>Deliveries</h3><table><tr><th>load id</th><th></th><th>chute</th></tr>{rows}</table></body></html>"""
    Path(path).write_text(doc, encoding="utf-8")


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--seconds", type=float, default=45.0)
    ap.add_argument("--html", help="write the topology and the run here")
    args = ap.parse_args(argv)
    _program, demo, plant, status, still, events = run(args.seconds)
    problems = check(demo, plant, status, still)
    text = summary(demo, plant, problems, events)
    print(text)
    if args.html:
        write_html(args.html, demo, plant, problems, text)
        print(f"wrote {args.html}")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
