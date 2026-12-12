#!/usr/bin/env python3
"""
plant_topology.py - run an application's Configure (in st_sim), then draw and
check the plant topology it programmed: the carriers' paths, ports and eyes,
the network's links, the control panels (docs/design/
conveyor-network.md, section 7; plan step 1).

The program stays the source: this tool reads what Configure built, it never
writes the topology.

    python tools/plant_topology.py --project libs/axdev-logistics --class AxDev.Logistics.Demo.SortDemo \\
        --html topology.html
    # against the simulator's layout (its geometry code needs its own environment):
    uv run --project <python_sim> python tools/plant_topology.py ... --layout <python_sim>/layout.json

Checks (errors make the exit code 1):
  - Configure's result (when it returns a Status);
  - Network.Check: every outlet linked; Add / Connect calls refused;
  - each path: segments refused in Configure;
  - joins: at every link, the outlet port (on its carrier's path, with its
    lateral offset) meets the inlet port (--join-tolerance, m) in the same
    direction (--heading-tolerance, degrees); side ports included;
  - capacities: each table's use against its CONSTANT (a warning above 80 %);
  - with --layout: each carrier's inlet / outlet against its belts' ports in
    the layout (matched by name, or --map field=belt[+belt...]), and the
    program's links against the layout's connections.
"""
from __future__ import annotations

import argparse
import html
import json
import math
import os
import sys
from dataclasses import dataclass, field
from pathlib import Path
from typing import Dict, List, Optional, Tuple

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
sys.path.insert(0, str(HERE))

import st_sim  # noqa: E402
import plant_geometry as geo  # noqa: E402

CARRIER_INTERFACE = "ICARRIER"
NETWORK_CLASS = "AxDev.Logistics.Network"
PATH_CLASS = "AxDev.Logistics.ConveyorPath"
PANEL_CLASS = "AxDev.Logistics.ControlPanel"
EYE_USES = {0: "occupied", 1: "jam", 2: "full", 3: "presence"}


@dataclass
class Port:
    s_um: int = 0
    lateral_m: float = 0.0
    rel_yaw_rad: float = 0.0


@dataclass
class Carrier:
    name: str                       # the field path in the application, e.g. "infeed" or "line.diverter"
    instance: object
    path: Optional[geo.ConveyorPath]
    inlets: int = 0
    outlets: int = 0
    id: int = 0
    kind: str = ""
    inlet_places: List[Port] = field(default_factory=list)
    outlet_places: List[Port] = field(default_factory=list)
    eyes: List[Tuple[int, str]] = field(default_factory=list)      # (s_um, use)
    width_m: float = 0.5
    speed_mps: float = 1.0          # DesignSpeed_mps
    refused: int = 0                # the carrier's own configuration calls refused (AddEye, PlaceOutlet, ...)

    def label(self) -> str:
        return f"#{self.id} {self.name}" + (f" ({self.kind})" if self.kind else "")


@dataclass
class Link:
    from_id: int
    from_outlet: int
    to_id: int
    to_inlet: int


@dataclass
class Finding:
    level: str                      # "error", "warning", "info"
    text: str
    where: str = ""                 # the carrier it is about (drawn in red when an error)


@dataclass
class Topology:
    configure_status: Optional[str] = None
    networks: List[str] = field(default_factory=list)
    carriers: Dict[int, Carrier] = field(default_factory=dict)   # by network number (the first network)
    unnetworked: List[Carrier] = field(default_factory=list)      # carriers no network added
    links: List[Link] = field(default_factory=list)
    panels: List[Tuple[str, Tuple[float, float, float]]] = field(default_factory=list)
    objects: List[Tuple[str, str]] = field(default_factory=list)  # (field path, class) of every object in the app
    findings: List[Finding] = field(default_factory=list)

    def add(self, level, text, where=""):
        self.findings.append(Finding(level, text, where))

    @property
    def errors(self):
        return [f for f in self.findings if f.level == "error"]

    def name(self, cid: int) -> str:
        c = self.carriers.get(cid)
        return c.name if c else f"#{cid}"


# -- running the program -----------------------------------------------------------------

def enum_names(program, qualified_suffix: str) -> Dict[int, str]:
    for key, td in program.types.items():
        if key.upper().endswith(qualified_suffix.upper()) and td.kind == "ENUM":
            out = {}
            scope = st_sim.Scope(program, None, {}, {})
            values = td.values or [None] * len(td.members)
            for k, (member, expr) in enumerate(zip(td.members, values)):
                try:
                    out[int(program.evaluate(expr, scope).value) if expr is not None else k] = member
                except Exception:              # noqa: BLE001 - a value we can't evaluate stays unnamed
                    pass
            return out
    return {}


def status_names(program) -> Dict[int, str]:
    return enum_names(program, "AxDev.Types.Status")


def implements(program, instance, interface_upper: str) -> bool:
    """The instance's class (or a base) implements the interface, directly or
    through an interface that extends it (ICarrierScan EXTENDS ICarrier)."""
    names = [i for cls in getattr(instance, "chain", []) for i in cls.implements]
    seen = set()
    while names:
        name = names.pop()
        if name.upper().split(".")[-1] == interface_upper:
            return True
        found = program.lookup(name)
        if found and found[0] == "POU" and found[1] not in seen:
            seen.add(found[1])
            names += program.pous[found[1]][0].implements
    return False


def walk(program, instance, prefix="", depth=0, seen=None, arrays=True):
    """(name, instance) for every class instance reachable through fields (and,
    with `arrays`, through arrays of instances: a network's store, eyes, ...)."""
    seen = seen if seen is not None else set()
    if id(instance) in seen or depth > 4:
        return
    seen.add(id(instance))
    for key, value in instance.vars.items():
        name = f"{prefix}{_decl_name(instance, key)}"
        if isinstance(value, st_sim.Instance):
            yield name, value
            yield from walk(program, value, name + ".", depth + 1, seen, arrays)
        elif arrays and isinstance(value, st_sim.Array):
            for k, item in enumerate(value.values):
                if isinstance(item, st_sim.Instance):
                    item_name = f"{name}[{value.lower + k}]"
                    yield item_name, item
                    yield from walk(program, item, item_name + ".", depth + 1, seen, arrays)


def _decl_name(instance, key: str) -> str:
    for cls in instance.chain:
        for d in cls.vars:
            if d.name.upper() == key:
                return d.name
    return key


def _get(inst, name, default=None):
    try:
        return inst[name]
    except Exception:                          # noqa: BLE001 - a carrier class without that field
        return default


def _ports(inst, name, count) -> List[Port]:
    arr = _get(inst, name)
    if arr is None:
        return [Port() for _ in range(count)]
    return [Port(int(p["S_um"]), float(p["Lateral_m"]), float(p["RelYaw_rad"]))
            for p in arr.values[:max(count, 0)]]


def run(sources: List[str], cls: str, configure: str = "Configure", texts=()) -> Tuple[object, Topology]:
    """Load the sources (and `texts`: (name, ST) pairs), create `cls`, call its
    `configure`, and read the topology it built."""
    program = st_sim.load(sources, sources=list(texts))
    names = status_names(program)
    app = program.new(cls)
    top = Topology()
    result = app.call(configure)
    if result is not None:
        top.configure_status = names.get(int(result), str(result))
    read(program, app, top)
    return program, top


def read(program, app, top: Topology):
    kinds = enum_names(program, "AxDev.Logistics.CarrierKind")
    # a carrier by its field's name (belt_5_a), not by a list that also holds it (a line's _scan[3],
    # the network's store): the fields first, then what only an array reaches
    fields = list(walk(program, app, arrays=False))
    named = {id(i) for _n, i in fields}
    found = fields + [(n, i) for n, i in walk(program, app) if id(i) not in named]
    top.objects = [(n, i.qualified) for n, i in fields]                              # the fields, as declared
    nets = [(n, i) for n, i in found if i.qualified.upper() == NETWORK_CLASS.upper()]
    carriers = [(n, i) for n, i in found if implements(program, i, CARRIER_INTERFACE)]
    for name, inst in found:
        if inst.qualified.upper() == PANEL_CLASS.upper():
            p = inst["Placement"]
            top.panels.append((name, (float(p["X_m"]), float(p["Y_m"]), float(p["Z_m"]))))
    if not nets:
        top.add("error", "no AxDev.Logistics.Network found in the application")
    if len(nets) > 1:
        top.add("warning", f"{len(nets)} networks: only the first ({nets[0][0]}) is checked")
    by_instance = {}
    for name, inst in carriers:
        path_inst = next((v for v in inst.vars.values()
                          if isinstance(v, st_sim.Instance) and v.qualified.upper() == PATH_CLASS.upper()), None)
        inlets, outlets = int(inst.call("InletCount")), int(inst.call("OutletCount"))
        c = Carrier(name, inst, geo.from_st(path_inst) if path_inst is not None else None,
                    inlets, outlets, int(inst.call("CarrierId")))
        kind = _get(inst, "Kind")
        c.kind = kinds.get(int(kind), str(kind)) if kind is not None else ""
        c.inlet_places = _ports(inst, "InletPlace", inlets)
        c.outlet_places = _ports(inst, "OutletPlace", outlets)
        eyes = _get(inst, "Eyes")
        for k in range(int(_get(inst, "EyeCount", 0) or 0)):
            e = eyes.values[k]
            c.eyes.append((int(e["S_um"]), EYE_USES.get(int(e["Use"]), "?")))
        c.width_m = float(_get(inst, "Width_m", 0.5))
        c.speed_mps = float(_get(inst, "DesignSpeed_mps", 1.0))
        c.refused = int(_get(inst, "Refused", 0) or 0)
        by_instance[id(inst)] = c
    if not nets:
        top.unnetworked = list(by_instance.values())
        return
    net_name, net = nets[0]
    top.networks = [n for n, _ in nets]
    stored = net["_carriers"]
    for k in range(int(net["CarrierCount"])):
        inst = stored.values[k]
        c = by_instance.get(id(inst)) or Carrier(f"#{k + 1}", inst, None, int(inst.call("InletCount")),
                                                 int(inst.call("OutletCount")))
        c.id = k + 1
        top.carriers[k + 1] = c
    in_net = {id(c.instance) for c in top.carriers.values()}
    top.unnetworked = [c for c in by_instance.values() if id(c.instance) not in in_net]
    for k in range(int(net["LinkCount"])):
        link = net["_links"].values[k]
        top.links.append(Link(int(link["FromCarrier"]), int(link["FromOutlet"]),
                              int(link["ToCarrier"]), int(link["ToInlet"])))
    _network_findings(program, net_name, net, top)


# -- geometry of ports ------------------------------------------------------------------------

def port_pose(c: Carrier, outlet: bool, k: int) -> Optional[Tuple[float, float, float, float]]:
    """(x, y, z, heading) of a port: on the path at its S, moved across by its
    lateral offset (+ left), heading = the path's + its relative yaw. An
    outlet at S <= 0 is the path's end."""
    if not (c.path and c.path.segments):
        return None
    places = c.outlet_places if outlet else c.inlet_places
    place = places[k] if 0 <= k < len(places) else Port()
    s = place.s_um
    if outlet and s <= 0:
        s = c.path.length_um
    s = max(0, min(s, c.path.length_um))
    p = c.path.pose_at(s)[1]
    x = p.x_m - place.lateral_m * math.sin(p.yaw_rad)
    y = p.y_m + place.lateral_m * math.cos(p.yaw_rad)
    return x, y, p.z_m, geo.wrap(p.yaw_rad + place.rel_yaw_rad)


# -- checks -----------------------------------------------------------------------------

def _network_findings(program, net_name, net, top: Topology):
    if int(net["Refused"]):
        top.add("error", f"{net_name}: {int(net['Refused'])} Add / Connect call(s) refused in Configure")
    names = status_names(program)
    check = names.get(int(net.call("Check")), "?")
    if check != "Ok":
        top.add("error", f"{net_name}.Check: {check}")
    linked = {(l.from_id, l.from_outlet) for l in top.links}
    for cid, c in sorted(top.carriers.items()):
        for port in range(c.outlets):
            if (cid, port) not in linked:
                top.add("error", f"{c.name}: outlet {port} is not linked (only a sink may have no outlets)", c.name)
    for c in top.unnetworked:
        top.add("warning", f"{c.name}: a carrier the network does not contain (Network.Add not called)", c.name)
    cap = {k: _const(program, NETWORK_CLASS, k) for k in ("CARRIER_CAPACITY", "LINK_CAPACITY")}
    _capacity(top, f"{net_name} carriers", len(top.carriers), cap["CARRIER_CAPACITY"])
    _capacity(top, f"{net_name} links", len(top.links), cap["LINK_CAPACITY"])


def _const(program, cls, name) -> Optional[int]:
    key = program.find(cls)
    if key is None:
        return None
    for d in program.pous[key][0].vars:
        if d.section == "VAR CONSTANT" and d.name.upper() == name:
            try:
                return int(program.evaluate(d.init, st_sim.Scope(program, None, {}, {})).value)
            except Exception:                  # noqa: BLE001
                return None
    return None


def _capacity(top, what, used, capacity):
    if capacity is None:
        return
    if used > capacity:
        top.add("error", f"{what}: {used} used, capacity {capacity}")
    elif used > 0.8 * capacity:
        top.add("warning", f"{what}: {used} of {capacity} used (over 80 %)")
    else:
        top.add("info", f"{what}: {used} of {capacity}")


def check_paths(top: Topology, program, join_tol_m: float, heading_tol_deg: float, max_divert_deg: float = 45.0):
    seg_cap = _const(program, PATH_CLASS, "SEGMENT_CAPACITY")
    for c in list(top.carriers.values()) + top.unnetworked:
        if c.path is None:
            top.add("warning", f"{c.name}: no ConveyorPath field: it cannot be drawn or joined", c.name)
            continue
        if c.path.refused:
            top.add("error", f"{c.name}.Path: {c.path.refused} call(s) refused in Configure (a vertical line, "
                             f"an arc's unequal radii, or a second segment: one line or one arc per carrier)", c.name)
        if not c.path.segments:
            top.add("error", f"{c.name}.Path: empty", c.name)
        elif seg_cap and len(c.path.segments) > 0.8 * seg_cap:
            top.add("warning", f"{c.name}.Path: {len(c.path.segments)} of {seg_cap} segments", c.name)
    check_placements(top)
    check_widths(top)
    check_merges(top)
    for c in top.carriers.values():
        for k, place in enumerate(c.outlet_places):
            turn = abs(math.degrees(place.rel_yaw_rad))
            if k > 0 and turn > max_divert_deg + 0.5:
                top.add("warning", f"{c.name}: outlet {k} leaves at {turn:.0f} degrees to the travel: a load "
                                   f"cannot change direction (or speed) at once; a wheel diverter turns "
                                   f"{max_divert_deg:.0f} degrees or less", c.name)
    for l in top.links:
        a, b = top.carriers.get(l.from_id), top.carriers.get(l.to_id)
        if not (a and b):
            continue
        out, inn = port_pose(a, True, l.from_outlet), port_pose(b, False, l.to_inlet)
        if out is None or inn is None:
            continue
        label = f"{a.name}.outlet[{l.from_outlet}] -> {b.name}.inlet[{l.to_inlet}]"
        gap = math.dist(out[:3], inn[:3])
        turn = abs(math.degrees(geo.wrap(inn[3] - out[3])))
        if gap > join_tol_m:
            top.add("error", f"{label}: the ports don't meet: a gap of {gap * 1000:.1f} mm", b.name)
        if turn > heading_tol_deg:
            top.add("error", f"{label}: the direction turns {turn:.1f} degrees at the join", b.name)


ROUTING_KINDS = {"Diverter", "Merge", "Turntable", "Elevator", "Transfer"}
CONTINUOUS = {"Belt", "Roller", "Chute", "Stopper", "Merge", "Diverter"}


def _port_s(c: Carrier, outlet: bool, k: int) -> int:
    places = c.outlet_places if outlet else c.inlet_places
    s = places[k].s_um if 0 <= k < len(places) else 0
    return c.path.length_um if outlet and s <= 0 else s


def check_placements(top: Topology):
    """Where things are on each carrier, as Configure placed them: eyes on the
    path; side outlets on the path; kinds that fit the ports. (Where a load is
    decided and the wheels set is the program's policy code, not checked here.)"""
    for c in list(top.carriers.values()) + top.unnetworked:
        if c.refused:
            top.add("error", f"{c.name}: {c.refused} configuration call(s) refused in Configure "
                             f"(AddEye / PlaceInlet / PlaceOutlet off its path?)", c.name)
        if not (c.path and c.path.segments):
            continue
        length = c.path.length_um

        def m(um):
            return f"{um / 1e6:.3f} m"

        for k, (s_um, use) in enumerate(c.eyes):
            if not 0 <= s_um <= length:
                top.add("error", f"{c.name}: eye {k} ({use}) at {m(s_um)} is off its path (0..{m(length)})", c.name)
        for k, place in enumerate(c.outlet_places):
            if k > 0 and not 0 < place.s_um <= length:
                top.add("error", f"{c.name}: side outlet {k} at {m(place.s_um)} is not on its path", c.name)
        if c.kind:
            if c.outlets > 1 and c.kind not in ROUTING_KINDS:
                top.add("warning", f"{c.name}: a {c.kind} with {c.outlets} outlets: a diverter's (or junction's) job",
                        c.name)
            if c.outlets == 0 and c.kind != "Chute":
                top.add("warning", f"{c.name}: a {c.kind} with no outlets (a sink): a chute's job", c.name)
            if c.kind == "Chute" and c.outlets > 0:
                top.add("warning", f"{c.name}: a chute with {c.outlets} outlet(s): a chute is a sink", c.name)


def side_joins(top: Topology):
    """Every link that meets a carrier's side (a merge onto its edge, a branch off
    it): (main carrier, is_outlet, port, other carrier, footprint). The other
    carrier's end crosses the main one's edge at the port's angle, so it covers
    (start, end) = s -/+ width / |sin(angle)| / 2 of that edge (in m)."""
    joins = []
    for l in top.links:
        a, b = top.carriers.get(l.from_id), top.carriers.get(l.to_id)
        if not (a and b):
            continue
        for main, is_out, k, other in ((a, True, l.from_outlet, b), (b, False, l.to_inlet, a)):
            places = main.outlet_places if is_out else main.inlet_places
            place = places[k] if 0 <= k < len(places) else Port()
            if not place.lateral_m or not (main.path and main.path.segments):
                continue
            s = _port_s(main, is_out, k) / 1e6
            sine = abs(math.sin(place.rel_yaw_rad))
            half = other.width_m / sine / 2 if sine > 1e-6 else float("inf")
            joins.append((main, is_out, k, other, place, (s - half, s + half)))
    return joins


def check_widths(top: Topology):
    """The carriers' widths where they join: every width positive; a side port on
    its carrier's edge; a carrier joining a side lies wholly along that side
    (its width / sin(angle) of the edge, within the path) and overlaps no other
    side join on the same edge; end to end, the next carrier is no narrower."""
    tol = 0.005
    for c in list(top.carriers.values()) + top.unnetworked:
        if c.width_m <= 0:
            top.add("error", f"{c.name}: width {c.width_m:g} m: a carrier needs a positive Width_m", c.name)
            continue
        for is_out, places, count in ((False, c.inlet_places, c.inlets), (True, c.outlet_places, c.outlets)):
            for k, place in enumerate(places[:count]):
                off = abs(place.lateral_m) - c.width_m / 2
                what = f"{'outlet' if is_out else 'inlet'} {k}"
                if off > tol:
                    top.add("error", f"{c.name}: {what} is {abs(place.lateral_m):.3f} m across, past its edge "
                                     f"({c.width_m / 2:.3f} m, Width_m {c.width_m:g}): off its surface", c.name)
                elif place.lateral_m and off < -tol:
                    top.add("warning", f"{c.name}: {what} is {abs(place.lateral_m):.3f} m across, inside its edge "
                                       f"({c.width_m / 2:.3f} m): a side port sits on the edge", c.name)
    by_edge = {}
    for main, is_out, k, other, place, (lo, hi) in side_joins(top):
        length = main.path.length_um / 1e6
        what = f"{other.name} ({'outlet' if is_out else 'inlet'} {k}, {other.width_m:g} m wide at "                f"{abs(math.degrees(place.rel_yaw_rad)):.0f} degrees)"
        if hi == float("inf"):
            top.add("error", f"{main.name}: {what} runs along its edge: a side join needs an angle", main.name)
            continue
        if lo < -tol / 1 or hi > length + tol:
            top.add("error", f"{main.name}: {what} covers {lo:.3f}..{hi:.3f} m of its edge, past its path "
                             f"(0..{length:.3f} m): move the port, narrow {other.name} or lengthen {main.name}",
                    main.name)
        by_edge.setdefault((main.name, place.lateral_m > 0), []).append((lo, hi, what))
    for (name, _left), spans in by_edge.items():
        spans.sort()
        for (lo1, hi1, w1), (lo2, hi2, w2) in zip(spans, spans[1:]):
            if lo2 < hi1 - tol:
                top.add("error", f"{name}: {w1} and {w2} overlap on its {'left' if _left else 'right'} edge "
                                 f"({lo2:.3f}..{min(hi1, hi2):.3f} m)", name)
    for l in top.links:
        a, b = top.carriers.get(l.from_id), top.carriers.get(l.to_id)
        if not (a and b):
            continue
        ends = not (a.outlet_places[l.from_outlet].lateral_m if l.from_outlet < len(a.outlet_places) else 0) \
            and not (b.inlet_places[l.to_inlet].lateral_m if l.to_inlet < len(b.inlet_places) else 0)
        if ends and b.width_m < a.width_m - tol and b.width_m > 0:
            top.add("warning", f"{a.name} ({a.width_m:g} m) -> {b.name} ({b.width_m:g} m): the next carrier is "
                               f"narrower: a load as wide as {a.name} does not fit", b.name)


def check_merges(top: Topology):
    """Merges onto a side (design 4.7): no eye inside a side join's stretch, the
    main carrier fast enough for its feeders, an induction eye on every source
    carrier."""
    m = lambda um: f"{um / 1e6:.3f} m"                                 # noqa: E731
    for main, is_out, k, other, _place, (lo, hi) in side_joins(top):
        if hi == float("inf"):
            continue
        for e, (s_um, use) in enumerate(main.eyes):
            if use in ("occupied", "jam", "full") and lo * 1e6 <= s_um <= hi * 1e6:
                top.add("warning", f"{main.name}: eye {e} ({use}) at {m(s_um)} lies inside {other.name}'s side join "
                                   f"({lo:.3f}..{hi:.3f} m): merging loads block it sideways, at odd times", main.name)
        if not is_out:
            along = other.speed_mps * abs(math.cos(_place.rel_yaw_rad))
            if main.speed_mps < along - 1e-3:
                top.add("warning", f"{main.name} ({main.speed_mps:g} m/s) is slower than {other.name}'s speed along it "
                                   f"({along:.2f} m/s at {abs(math.degrees(_place.rel_yaw_rad)):.0f} degrees): "
                                   f"merged loads pile up", main.name)
    fed = {l.to_id for l in top.links}
    for cid, c in top.carriers.items():
        if cid not in fed and c.outlets > 0 and not any(use == "occupied" for _s, use in c.eyes):
            top.add("warning", f"{c.name}: nothing feeds it, and it has no induction (occupied) eye: loads that "
                               f"enter here are never created", c.name)


def check_layout(top: Topology, layout_path: str, mapping: Dict[str, str], tol_m: float, heading_tol_deg: float):
    """Compare with the simulator's layout (needs its geometry code: run in its environment)."""
    try:
        sim = os.environ.get("CONVEYOR_SIMULATOR")
        if sim and sim not in sys.path:
            sys.path.insert(0, sim)
        from config_parser import load_config          # the simulator's
        from cad.ports import belt_ports, Port         # the simulator's
    except Exception as exc:                            # noqa: BLE001
        top.add("warning", f"--layout: the simulator's geometry code is not available ({exc}); "
                           f"run with `uv run --project <python_sim>` and CONVEYOR_SIMULATOR set")
        return
    config = load_config(layout_path)
    belts = {b.id: b for b in config.belts}
    try:
        import ax_geometry                             # the simulator's: outline (cut) belts' ports too
    except Exception:                                   # noqa: BLE001 - an older simulator: rectangles and arcs only
        ax_geometry = None

    def ports(belt):
        """(inlet, outlet) as Port, as AX states the belt (ax_geometry), else the simulator's ports."""
        if ax_geometry is not None:
            path = ax_geometry.belt_path(config, belt)
            if path.segments:
                return (Port(path.start[0], path.start[1], path.heading_start),
                        Port(path.end[0], path.end[1], path.heading_end))
        found = belt_ports(belt)
        return None if found is None else (found.inlet, found.outlet)
    compared, skipped = 0, []
    norm = lambda s: "".join(ch for ch in s.lower() if ch.isalnum())     # noqa: E731
    by_norm = {norm(k): k for k in belts}
    matched: Dict[int, List[str]] = {}          # carrier -> its belts, inlet first (one carrier may span several)
    for cid, c in top.carriers.items():
        chain = mapping.get(c.name)
        chain = chain.split("+") if chain else [by_norm.get(norm(c.name.split(".")[-1]))]
        if None in chain or any(b not in belts for b in chain):
            top.add("info", f"{c.name}: no belt of that name in the layout (use --map {c.name}=<beltId>[+<beltId>...])")
            continue
        matched[cid] = chain
        first, last = ports(belts[chain[0]]), ports(belts[chain[-1]])
        if first is None or last is None or c.path is None or not c.path.segments:
            skipped.append(c.name)
            continue
        compared += 1
        belt_id = "+".join(chain)
        for which, port, pose in (("inlet", first[0], c.path.inlet()), ("outlet", last[1], c.path.outlet())):
            gap = math.hypot(port.x - pose.x_m, port.y - pose.y_m)
            turn = abs(math.degrees(geo.wrap(math.radians(port.heading) - pose.yaw_rad)))
            if gap > tol_m or turn > heading_tol_deg:
                top.add("error", f"{c.name} ({belt_id}): the {which} is at ({pose.x_m:.3f}, {pose.y_m:.3f}), "
                                 f"heading {math.degrees(pose.yaw_rad):.1f} deg; the layout has "
                                 f"({port.x:.3f}, {port.y:.3f}), {port.heading:.1f} deg", c.name)
    top.add("info", f"--layout: {compared} carrier(s) compared with their belts"
                    + (f"; not compared (no inlet / outlet in the layout): {', '.join(skipped)}" if skipped else ""))
    # the eyes: each sensor over a belt has an eye on its carrier, at the same distance along (and no other)
    if ax_geometry is not None:
        layout_geo = ax_geometry.layout_geometry(config)
        for cid, chain in matched.items():
            c = top.carriers[cid]
            if len(chain) != 1:
                continue
            want = sorted((d["s"], d["id"]) for d in layout_geo["devices"]
                          if d["kind"] in ("eye", "banner") and d["belt"] == chain[0])
            have = sorted(s_um / 1e6 for s_um, _use in c.eyes)
            for s, sensor in want:
                near = [h for h in have if abs(h - s) <= tol_m]
                if not near:
                    top.add("error", f"{c.name}: the layout's sensor {sensor} is {s:.3f} m along {chain[0]}; "
                                     f"the program has no eye there (eyes at {', '.join(f'{h:.3f}' for h in have) or 'none'})",
                            c.name)
                else:
                    have.remove(near[0])
            for h in have:
                top.add("warning", f"{c.name}: an eye at {h:.3f} m that no sensor of the layout is at", c.name)
    # a program link joins the last belt of one chain to the first of the next;
    # inside a chain, consecutive belts are joined by the carrier itself
    program_links = {(matched[l.from_id][-1], matched[l.to_id][0]) for l in top.links
                     if l.from_id in matched and l.to_id in matched}
    program_links |= {(chain[k], chain[k + 1]) for chain in matched.values() for k in range(len(chain) - 1)}
    layout_links = {(c.fromBelt, c.toBelt) for c in config.connections}
    known = {b for chain in matched.values() for b in chain}
    for a, b in sorted(layout_links - program_links):
        if a in known and b in known:
            top.add("warning", f"the layout connects {a} -> {b}; the program does not")
    for a, b in sorted(program_links - layout_links):
        top.add("info", f"the program links {a} -> {b}; the layout has no connection for it (a branch?)")


# -- report and drawing --------------------------------------------------------------------

def report(top: Topology) -> str:
    lines = []
    if top.configure_status is not None:
        lines.append(f"Configure: {top.configure_status}")
    lines.append(f"carriers: {len(top.carriers)}, links: {len(top.links)}, panels: {len(top.panels)}")
    for cid, c in sorted(top.carriers.items()):
        length = f"{c.path.length_um / 1e6:.3f} m" if c.path else "no path"
        extra = f", {len(c.eyes)} eye(s)" if c.eyes else ""
        lines.append(f"  {c.label()}: {c.inlets} in / {c.outlets} out, {length}{extra}")
    lines.append("  start and end (x, y, z m; heading deg), as Configure placed them:")
    for cid, c in sorted(top.carriers.items()):
        if c.path and c.path.segments:
            a, b = c.path.inlet(), c.path.outlet()
            lines.append(f"    {c.name}: ({a.x_m:.3f}, {a.y_m:.3f}, {a.z_m:.3f}) {math.degrees(a.yaw_rad):.1f} -> "
                         f"({b.x_m:.3f}, {b.y_m:.3f}, {b.z_m:.3f}) {math.degrees(b.yaw_rad):.1f}")
    for l in top.links:
        lines.append(f"  {top.name(l.from_id)}.outlet[{l.from_outlet}] -> {top.name(l.to_id)}.inlet[{l.to_inlet}]")
    for name, (x, y, z) in top.panels:
        lines.append(f"  panel {name} at ({x:.2f}, {y:.2f}, {z:.2f})")
    for f in top.findings:
        lines.append(f"{f.level}: {f.text}")
    lines.append(f"{len(top.errors)} error(s), {sum(f.level == 'warning' for f in top.findings)} warning(s)")
    return "\n".join(lines)


STYLE = """<style>
:root { --bg:#f7f7f5; --card:#fff; --text:#1d1d1b; --muted:#6b6a66; --line:#d6d4cf; --grid:#ecebe7;
  --band:#c9dbe8; --path:#2f6f9f; --link:#2e7d4f; --bad:#c0392b; --warn:#b7791f; --eye:#7a4fb0; --point:#b7791f;
  --chute:#e7c9a9; --edge:#3b5a73; --outlet:#1d6b3a; }
@media (prefers-color-scheme: dark) { :root { --bg:#1b1b1a; --card:#232322; --text:#ecebe8; --muted:#a3a29e;
  --line:#3a3936; --grid:#2c2c2a; --band:#2d4659; --path:#7fb3d9; --link:#6cc08f; --bad:#e57366; --warn:#d9a84e;
  --eye:#b79be0; --point:#d9a84e; --chute:#6b5440; --edge:#a9c4da; --outlet:#7fd39f; } }
body { background:var(--bg); color:var(--text); font:14px system-ui, sans-serif; margin:16px; }
li.error { color:var(--bad); } li.warning { color:var(--warn); } li.info { color:var(--muted); }
pre { white-space:pre-wrap; } svg { max-width:100%; height:auto; display:block; }
table { border-collapse:collapse; } td, th { border:1px solid var(--line); padding:2px 8px; text-align:left; }
.legend span { display:inline-block; margin-right:14px; }
.views { display:flex; gap:16px; align-items:flex-start; flex-wrap:wrap; }
.views > .tree { flex:0 0 300px; max-height:720px; overflow:auto; border:1px solid var(--line);
  background:var(--card); padding:8px; }
.views > .plot { flex:1 1 600px; min-width:0; }
.tree details { margin-left:12px; } .tree > details { margin-left:0; }
.tree summary { cursor:pointer; padding:1px 2px; border-radius:3px; }
.tree summary:hover, .tree .on > summary { background:var(--grid); }
.tree .leaf { margin-left:26px; color:var(--muted); font-size:12px; }
.tree .cls { color:var(--muted); font-size:12px; }
.tree input { width:100%; box-sizing:border-box; margin-bottom:6px; }
.tree button { font-size:12px; margin:0 4px 6px 0; }
svg .carrier.hot { stroke:var(--warn); stroke-width:4; }
.coord { font-size:12px; color:var(--muted); min-height:1.2em; }
</style>"""

LEGEND = """<p class="legend">
<span><svg width="30" height="12"><rect x="1" y="1" width="28" height="10" fill="var(--band)" stroke="var(--edge)" stroke-width="1.5"/></svg> carrier: its outline (one segment, start and end edges)</span>
<span><svg width="20" height="20"><circle cx="10" cy="10" r="8" fill="var(--card)" stroke="var(--edge)" stroke-width="1.5"/><text x="10" y="14" font-size="10" text-anchor="middle" fill="var(--text)">3</text></svg> its number (see the table)</span>
<span><svg width="14" height="12"><polyline points="3,1 9,6 3,11" fill="none" stroke="var(--path)" stroke-width="2"/></svg> flow</span>
<span style="font-size:11px;color:var(--muted)">(x, y) a carrier's start / end, in m</span>
<span><svg width="12" height="12"><circle cx="6" cy="6" r="4" fill="var(--card)" stroke="var(--path)" stroke-width="2"/></svg> inlet</span>
<span><svg width="14" height="12"><polygon points="1,1 13,6 1,11" fill="var(--outlet)"/></svg> outlet</span>
<span><svg width="12" height="12"><line x1="6" y1="0" x2="6" y2="12" stroke="var(--eye)" stroke-width="2"/></svg> eye (O occupied, J jam, F full)</span>
<span><svg width="18" height="12"><line x1="1" y1="6" x2="17" y2="6" stroke="var(--point)" stroke-width="4"/></svg> side join: the edge a merge / branch covers (width / sin angle)</span>
<span><svg width="16" height="12"><rect x="1" y="1" width="14" height="10" fill="url(#hatch-legend)" stroke="var(--edge)"/><defs><pattern id="hatch-legend" width="4" height="4" patternUnits="userSpaceOnUse" patternTransform="rotate(45)"><line x1="0" y1="0" x2="0" y2="4" stroke="var(--point)" stroke-width="1.5"/></pattern></defs></svg> wheel diverter</span>
<span><svg width="12" height="12"><rect x="1" y="1" width="10" height="10" fill="var(--chute)" stroke="var(--edge)"/></svg> chute</span>
<span><svg width="12" height="12"><rect x="1" y="1" width="10" height="10" fill="none" stroke="var(--text)" stroke-width="2"/></svg> control panel</span>
<span style="color:var(--bad)">red: an error (a red line: ports that don't meet)</span></p>"""


def _nice_step(span: float) -> float:
    for step in (0.5, 1, 2, 5, 10, 20, 50, 100):
        if span / step <= 16:
            return step
    return 200


def carrier_table(top: Topology) -> str:
    rows = []
    for cid, c in sorted(top.carriers.items()):
        if c.path and c.path.segments:
            a, b = c.path.inlet(), c.path.outlet()
            shape = geo.KIND_NAMES.get(c.path.segments[0].kind, "?")
            where = (f"({a.x_m:.2f}, {a.y_m:.2f}) &#8594; ({b.x_m:.2f}, {b.y_m:.2f})"
                     f", {c.path.length_um / 1e6:.3f} m {shape.lower()}")
        else:
            where = "no path"
        rows.append(f"<tr><td>{cid}</td><td>{html.escape(c.name)}</td><td>{html.escape(c.kind)}</td>"
                    f"<td>{c.inlets} / {c.outlets}</td><td>{where}</td></tr>")
    return ("<table><tr><th>#</th><th>carrier</th><th>kind</th><th>in / out</th><th>start &#8594; end</th></tr>"
            + "".join(rows) + "</table>")


def _leaf(text: str) -> str:
    return f'<div class="leaf">{text}</div>'


def _carrier_node(c: Carrier, top: Topology, children: str = "", open_: bool = False) -> str:
    """One carrier: what Configure set on it, then the carriers it feeds."""
    m = lambda um: f"{um / 1e6:.3f} m"                                   # noqa: E731
    facts = [_leaf(f"#{c.id or '-'} {html.escape(c.kind or '?')}, width {c.width_m:g} m")]
    if c.path and c.path.segments:
        a, b = c.path.inlet(), c.path.outlet()
        shape = geo.KIND_NAMES.get(c.path.segments[0].kind, "?").lower()
        facts.append(_leaf(f"{shape} {m(c.path.length_um)}: ({a.x_m:.2f}, {a.y_m:.2f}, {a.z_m:.2f}) &#8594; "
                           f"({b.x_m:.2f}, {b.y_m:.2f}, {b.z_m:.2f})"))
    else:
        facts.append(_leaf("no path"))
    for k in range(c.inlets):
        pose = port_pose(c, False, k)
        facts.append(_leaf(f"inlet {k}" + (f" at ({pose[0]:.2f}, {pose[1]:.2f})" if pose else "")))
    for k in range(c.outlets):
        pose = port_pose(c, True, k)
        to = [top.carriers[l.to_id].name for l in top.links
              if l.from_id == c.id and l.from_outlet == k and l.to_id in top.carriers]
        facts.append(_leaf(f"outlet {k}" + (f" at ({pose[0]:.2f}, {pose[1]:.2f}), "
                                            f"{math.degrees(pose[3]):.0f}&deg;" if pose else "")
                           + (f" &#8594; {html.escape(', '.join(to))}" if to else " (unlinked)")))
    for k, (s_um, use) in enumerate(c.eyes):
        facts.append(_leaf(f"eye {k}: {use} at {m(s_um)}"))
    for main, is_out, k, other, _place, (lo, hi) in side_joins(top):
        if main is c and hi != float("inf"):
            facts.append(_leaf(f"{'outlet' if is_out else 'inlet'} {k}: {html.escape(other.name)} covers "
                               f"{lo:.3f}..{hi:.3f} m of its edge"))
    name = html.escape(c.name)
    return (f'<details data-carrier="{name}"{" open" if open_ else ""}><summary>{name} '
            f'<span class="cls">{html.escape(c.kind)}</span></summary>{"".join(facts)}{children}</details>')


def tree_view(top: Topology) -> str:
    """Two trees: the network in flow order (from the carriers nothing feeds, along
    the links), and the application's objects (its fields, by class)."""
    feeds = {}
    for l in sorted(top.links, key=lambda l: (l.from_id, l.from_outlet)):
        feeds.setdefault(l.from_id, []).append(l.to_id)
    fed = {l.to_id for l in top.links}
    shown = set()

    def flow(cid, depth=0):
        c = top.carriers[cid]
        if cid in shown:                                                # a merge or a loop: once only
            return _leaf(f"&#8594; {html.escape(c.name)} (above)")
        shown.add(cid)
        kids = "".join(flow(n, depth + 1) for n in feeds.get(cid, []) if n in top.carriers)
        return _carrier_node(c, top, kids, open_=depth < 8)

    roots = [cid for cid in sorted(top.carriers) if cid not in fed]
    body = "".join(flow(cid) for cid in roots)
    body += "".join(flow(cid) for cid in sorted(top.carriers) if cid not in shown)   # rings nothing feeds into
    body += "".join(_carrier_node(c, top) for c in top.unnetworked)
    network = (f'<details open><summary><b>Network</b> <span class="cls">{len(top.carriers)} carriers, '
               f'{len(top.links)} links, in flow order</span></summary>{body}</details>')

    # the application's objects, nested by field path
    by_name = {c.name: c for c in list(top.carriers.values()) + top.unnetworked}
    root = {}
    for name, cls in top.objects:
        if "[" in name:                                                  # array elements (eyes, ...): in the facts
            continue
        node = root
        for part in name.split("."):
            node = node.setdefault(part, {"": None})
        node[""] = cls

    def objs(node, prefix=""):
        out = []
        for part, sub in node.items():
            if part == "":
                continue
            name = prefix + part
            cls = html.escape((sub.get("") or "").split(".")[-1])
            kids = objs(sub, name + ".")
            attr = f' data-carrier="{html.escape(name)}"' if name in by_name else ""
            if name in by_name and by_name[name].kind:
                cls += f" &middot; {by_name[name].kind}"
            label = f'{html.escape(part)} <span class="cls">{cls}</span>'
            out.append(f'<details{attr}><summary>{label}</summary>{kids}</details>' if kids
                       else f'<details{attr}><summary>{label}</summary></details>')
        return "".join(out)

    equipment = (f'<details open><summary><b>Equipment</b> <span class="cls">the application\'s objects'
                 f'</span></summary>{objs(root)}</details>')
    panels = "".join(_leaf(f"{html.escape(n)} at ({x:.2f}, {y:.2f}, {z:.2f})") for n, (x, y, z) in top.panels)
    if panels:
        equipment += f'<details open><summary><b>Panels</b></summary>{panels}</details>'
    tools = ('<input type="search" placeholder="filter by name" oninput="treeFilter(this)">'
             '<button onclick="treeAll(this, true)">expand all</button>'
             '<button onclick="treeAll(this, false)">collapse all</button>')
    return tools + network + equipment


SCRIPT = """<script>
function treeAll(btn, open) { btn.closest('.tree').querySelectorAll('details').forEach(d => d.open = open); }
function treeFilter(box) {
  const q = box.value.trim().toLowerCase(), tree = box.closest('.tree');
  tree.querySelectorAll('details').forEach(d => {
    const hit = !q || d.textContent.toLowerCase().includes(q);
    d.style.display = hit ? '' : 'none'; if (q && hit) d.open = true; });
}
function hot(name) {
  document.querySelectorAll('svg .carrier').forEach(p => p.classList.toggle('hot', p.dataset.carrier === name));
  document.querySelectorAll('.tree details[data-carrier]').forEach(d => d.classList.toggle('on', d.dataset.carrier === name));
}
document.querySelectorAll('.tree details[data-carrier] > summary').forEach(s =>
  s.addEventListener('mouseenter', () => hot(s.parentElement.dataset.carrier)));
document.querySelectorAll('svg .carrier').forEach(p => p.addEventListener('click', () => {
  hot(p.dataset.carrier);
  const d = document.querySelector('.tree details[data-carrier="' + p.dataset.carrier + '"]');
  if (d) { for (let e = d; e && e.tagName === 'DETAILS'; e = e.parentElement.closest('details')) e.open = true;
           d.scrollIntoView({block: 'nearest'}); }
}));
document.querySelectorAll('svg.plotsvg').forEach(svg => svg.addEventListener('mousemove', ev => {
  const pt = svg.createSVGPoint(); pt.x = ev.clientX; pt.y = ev.clientY;
  const p = pt.matrixTransform(svg.getScreenCTM().inverse()), s = +svg.dataset.scale;
  document.getElementById(svg.dataset.coord).textContent =
    'x ' + (+svg.dataset.x0 + p.x / s).toFixed(2) + ' m, ' + svg.dataset.axis + ' ' + (+svg.dataset.v1 - p.y / s).toFixed(2) + ' m';
}));
</script>"""


def svg_views(top: Topology) -> str:
    carriers = [c for c in list(top.carriers.values()) + top.unnetworked if c.path and c.path.segments]
    if not carriers:
        return "<p>No paths to draw.</p>"
    samples = {id(c): c.path.sample(25_000) for c in carriers}
    pts = [(p.x_m, p.y_m, p.z_m) for s in samples.values() for p in s] + [p for _n, p in top.panels]
    pad = 1.0
    x0, x1 = min(p[0] for p in pts) - pad, max(p[0] for p in pts) + pad + 1.5   # room for labels on the right
    y0, y1 = min(p[1] for p in pts) - pad - 0.5, max(p[1] for p in pts) + pad + 0.5
    z0, z1 = min(p[2] for p in pts) - pad, max(p[2] for p in pts) + pad
    scale = 900.0 / max(x1 - x0, y1 - y0, 1e-6)
    red = {f.where for f in top.errors if f.where}

    def left(p, d):
        """A point d metres left of the path at pose p (negative: right)."""
        return p.x_m - d * math.sin(p.yaw_rad), p.y_m + d * math.cos(p.yaw_rad)

    def view(title, coord, v0, v1, top_view):
        w, h = (x1 - x0) * scale, (v1 - v0) * scale
        T = lambda x, v: (round((x - x0) * scale, 1), round((v1 - v) * scale, 1))   # noqa: E731  (up is up)
        out = [f'<h3>{title}</h3><div class="coord" id="coord-{"top" if top_view else "side"}">'
               f'move the pointer over the plot for its coordinates</div>'
               f'<svg xmlns="http://www.w3.org/2000/svg" width="{w:.0f}" height="{h:.0f}" '
               f'class="plotsvg" data-x0="{x0:.4f}" data-v1="{v1:.4f}" data-scale="{scale:.6f}" '
               f'data-axis="{"y" if top_view else "z"}" data-coord="coord-{"top" if top_view else "side"}" '
               f'viewBox="0 0 {w:.0f} {h:.0f}" style="border:1px solid var(--line);background:var(--card)" '
               f'font-family="system-ui, sans-serif"><defs><pattern id="hatch" width="6" height="6" '
               f'patternUnits="userSpaceOnUse" patternTransform="rotate(45)"><line x1="0" y1="0" x2="0" y2="6" '
               f'stroke="var(--point)" stroke-width="2"/></pattern></defs>']
        # 1. the grid, with metres on the axes
        step = _nice_step(max(x1 - x0, v1 - v0))
        g = math.ceil(x0 / step) * step
        while g <= x1:
            gx, _ = T(g, v0)
            out.append(f'<line x1="{gx}" y1="0" x2="{gx}" y2="{h:.0f}" stroke="var(--grid)"/>'
                       f'<text x="{gx + 2}" y="{h - 4:.0f}" font-size="10" fill="var(--muted)">{g:g}</text>')
            g += step
        g = math.ceil(v0 / step) * step
        while g <= v1:
            _, gy = T(x0, g)
            out.append(f'<line x1="0" y1="{gy}" x2="{w:.0f}" y2="{gy}" stroke="var(--grid)"/>'
                       f'<text x="2" y="{gy - 2}" font-size="10" fill="var(--muted)">{g:g}</text>')
            g += step
        out.append(f'<text x="{w - 70:.0f}" y="{h - 16:.0f}" font-size="11" fill="var(--muted)">'
                   f'x / {"y" if top_view else "z"} (m)</text>')

        if not top_view:
            for c in carriers:
                sm = samples[id(c)]
                line = " ".join(f"{T(p.x_m, coord(p))[0]},{T(p.x_m, coord(p))[1]}" for p in sm)
                colour = "var(--bad)" if c.name in red else "var(--path)"
                out.append(f'<polyline points="{line}" fill="none" stroke="{colour}" stroke-width="2.5">'
                           f'<title>{html.escape(c.label())}</title></polyline>')
                for p in (sm[0], sm[-1]):                         # its ends
                    px, py = T(p.x_m, coord(p))
                    out.append(f'<line x1="{px}" y1="{py - 5}" x2="{px}" y2="{py + 5}" stroke="var(--edge)" '
                               f'stroke-width="1.5"/>')
                mid = sm[len(sm) // 2]
                mx, my = T(mid.x_m, coord(mid))
                out.append(f'<text x="{mx}" y="{my - 8}" font-size="10" text-anchor="middle" fill="var(--text)">'
                           f'{c.id or ""}</text>')
            out.append("</svg>")
            return "".join(out)

        placed = []                                      # text boxes so far (px): labels must not overlap
        out_labels = []

        def place(cands, text, size):
            """The first candidate centre (in m) where the text's box overlaps no other; None if none."""
            w2, h2 = 0.31 * size * len(text) + 2, size * 0.6 + 1
            for mx, my in cands:
                cx, cy = T(mx, my)
                if all(abs(cx - bx) > w2 + bw or abs(cy - by) > h2 + bh for bx, by, bw, bh in placed):
                    placed.append((cx, cy, w2, h2))
                    return cx, cy
            return None

        # 2. each carrier's body: its outline along the path, at its width; start and end edges
        #    (a wheel diverter last: its square stays whole where a side belt leaves its edge)
        for c in sorted(carriers, key=lambda c: c.kind == "Diverter"):
            sm = samples[id(c)]
            half = c.width_m / 2
            if c.kind == "Chute":
                half = c.width_m * 0.7                            # a chute: a wider box
            outline = [left(p, half) for p in sm] + [left(p, -half) for p in reversed(sm)]
            poly = " ".join(f"{T(x, y)[0]},{T(x, y)[1]}" for x, y in outline)
            fill = {"Chute": "var(--chute)", "Diverter": "url(#hatch)"}.get(c.kind, "var(--band)")
            edge = "var(--bad)" if c.name in red else "var(--edge)"
            out.append(f'<polygon class="carrier" data-carrier="{html.escape(c.name)}" points="{poly}" '
                       f'fill="{fill}" stroke="{edge}" stroke-width="1.5" '
                       f'stroke-linejoin="round"><title>{html.escape(c.label())}</title></polygon>')
        # 2b. side joins: the stretch of the edge each merging / branching carrier covers
        for main, is_out, k, other, port, (lo, hi) in side_joins(top):
            if hi == float("inf"):
                continue
            L = main.path.length_um
            pts = []
            for i in range(9):
                s = min(max(lo + (hi - lo) * i / 8, 0.0), L / 1e6)
                pts.append(T(*left(main.path.pose_at(int(s * 1e6))[1], port.lateral_m)))
            bad = lo < -0.005 or hi > L / 1e6 + 0.005
            out.append(f'<polyline points="{" ".join(f"{x},{y}" for x, y in pts)}" fill="none" '
                       f'stroke="{"var(--bad)" if bad else "var(--point)"}" stroke-width="4" stroke-linecap="butt" '
                       f'opacity="0.85"><title>{html.escape(main.name)}: {html.escape(other.name)} covers '
                       f'{lo:.3f}..{hi:.3f} m of its edge</title></polyline>')
        # 3. the path (centre line) and flow chevrons
        for c in carriers:
            sm = samples[id(c)]
            line = " ".join(f"{T(p.x_m, p.y_m)[0]},{T(p.x_m, p.y_m)[1]}" for p in sm)
            out.append(f'<polyline points="{line}" fill="none" stroke="var(--path)" stroke-width="1" '
                       f'stroke-dasharray="4 3" opacity="0.7"/>')
            for p in sm[::40][1:]:
                px, py = T(p.x_m, p.y_m)
                out.append(f'<polyline points="{px - 3},{py - 5} {px + 3},{py} {px - 3},{py + 5}" fill="none" '
                           f'stroke="var(--path)" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" '
                           f'transform="rotate({-math.degrees(p.yaw_rad):.1f} {px} {py})"/>')
        # 4. eyes
        for c in carriers:
            for k, (s_um, use) in enumerate(c.eyes):
                p = c.path.pose_at(min(max(s_um, 0), c.path.length_um))[1]
                (ax, ay), (bx, by) = T(*left(p, c.width_m * 0.75)), T(*left(p, -c.width_m * 0.75))
                out.append(f'<line x1="{ax}" y1="{ay}" x2="{bx}" y2="{by}" stroke="var(--eye)" stroke-width="2.5">'
                           f'<title>{html.escape(c.name)} eye {k}: {use} at {s_um / 1e6:.3f} m</title></line>'
                           f'<text x="{ax}" y="{ay}" dx="{6 * math.copysign(1, ax - bx) if ax != bx else 0}" '
                           f'dy="{-6 if ay <= by else 10}" font-size="10" text-anchor="middle" '
                           f'fill="var(--eye)">{use[0].upper()}</text>')
        # 5. ports, just inside their carrier: inlets, then outlets on top (they are never hidden)
        for c in carriers:
            for k in range(c.inlets):
                x, y, _z, hd = port_pose(c, False, k)
                px, py = T(x + 0.08 * math.cos(hd), y + 0.08 * math.sin(hd))
                out.append(f'<circle cx="{px}" cy="{py}" r="4" fill="var(--card)" stroke="var(--path)" '
                           f'stroke-width="2"><title>{html.escape(c.name)} inlet {k}</title></circle>')
        for c in carriers:
            for k in range(c.outlets):
                x, y, _z, hd = port_pose(c, True, k)
                px, py = T(x - 0.04 * math.cos(hd), y - 0.04 * math.sin(hd))       # its tip just inside the port
                out.append(f'<polygon points="{px - 13},{py - 6} {px},{py} {px - 13},{py + 6}" fill="var(--outlet)" '
                           f'stroke="var(--card)" stroke-width="1" transform="rotate({-math.degrees(hd):.1f} {px} {py})">'
                           f'<title>{html.escape(c.name)} outlet {k}</title></polygon>')
                if c.outlets > 1:
                    out_labels.append((c, k))
        # 6. links whose ports don't meet: a red line between them (meeting ports need none)
        for l in top.links:
            a, b = top.carriers.get(l.from_id), top.carriers.get(l.to_id)
            if not (a and b):
                continue
            o, i = port_pose(a, True, l.from_outlet), port_pose(b, False, l.to_inlet)
            if o is None or i is None or math.dist(o[:3], i[:3]) <= 0.005:
                continue
            (ax, ay), (bx, by) = T(o[0], o[1]), T(i[0], i[1])
            out.append(f'<line x1="{ax}" y1="{ay}" x2="{bx}" y2="{by}" stroke="var(--bad)" stroke-width="2.5" '
                       f'stroke-dasharray="5 3"><title>{html.escape(a.name)}.out{l.from_outlet} -> '
                       f'{html.escape(b.name)}.in{l.to_inlet}: the ports don\'t meet</title></line>')
        # 7. a numbered badge on each carrier, its label beside it. A short carrier (a
        #    diverter, a chute) has its badge outside it, on a leader line from its middle,
        #    so it hides none of its ports.
        for c in carriers:
            sm = samples[id(c)]
            at = sm[len(sm) // 2]
            cx, cy = T(at.x_m, at.y_m)
            side = 1.0 if c.id % 2 else -1.0
            if c.outlets > 1:                                      # a junction: away from its side outlets
                side = 1.0 if all(p.lateral_m <= 0 for p in c.outlet_places[1:]) else -1.0
            short = c.path.length_um < 1_000_000
            dist = (c.width_m * 0.7 if c.kind == "Chute" else c.width_m / 2) + (0.55 if short else 0.45)
            lx, ly = T(*left(at, side * dist))
            bx, by = (lx, ly) if short else (cx, cy)
            dx, dy = lx - cx, ly - cy
            if short:                                              # the label continues past the badge
                n = math.hypot(dx, dy) or 1.0
                tx, ty = bx + 13 * dx / n, by + 13 * dy / n
            else:
                tx, ty = lx, ly
            anchor = "start" if dx > 6 else "end" if dx < -6 else "middle"
            if anchor == "middle":
                ty += 8 if dy > 0 else -8
            edge = "var(--bad)" if c.name in red else "var(--edge)"
            text = f"{c.name} ({c.kind})"
            tw = 0.31 * 12 * len(text) + 2
            placed.append((bx, by, 10, 10))
            placed.append((tx + (tw if anchor == "start" else -tw if anchor == "end" else 0), ty, tw, 8))
            out.append(f'<line x1="{cx}" y1="{cy}" x2="{lx}" y2="{ly}" stroke="var(--muted)" stroke-width="1"/>')
            if short:
                out.append(f'<circle cx="{cx}" cy="{cy}" r="2" fill="var(--muted)"/>')
            out.append(f'<circle cx="{bx}" cy="{by}" r="9" fill="var(--card)" stroke="{edge}" stroke-width="1.5"/>'
                       f'<text x="{bx}" y="{by}" font-size="10" text-anchor="middle" dominant-baseline="central" '
                       f'fill="var(--text)">{c.id or "?"}</text>'
                       f'<text x="{tx}" y="{ty}" font-size="12" fill="var(--text)" text-anchor="{anchor}" '
                       f'dominant-baseline="central" paint-order="stroke" stroke="var(--card)" stroke-width="3">'
                       f'{html.escape(c.name)} ({html.escape(c.kind)})</text>')
        # 7b. a junction's outlet numbers, beside its outlet arrows, outside its body
        for c, k in out_labels:
            place_k = c.outlet_places[k] if k < len(c.outlet_places) else Port()
            s_um = _port_s(c, True, k)
            pose = c.path.pose_at(max(0, min(s_um, c.path.length_um)))[1]
            outward = [math.copysign(1.0, place_k.lateral_m)] if place_k.lateral_m else [1.0, -1.0]
            outward += [-o for o in outward if -o not in outward]
            cands = []
            for o in outward:                            # across its edge, on the outlet's side first
                for along in (0.0, -0.18, 0.18):
                    q = c.path.pose_at(max(0, min(s_um + int(along * 1e6), c.path.length_um)))[1]
                    cands.append(left(q, o * (c.width_m / 2 + 0.13)))
            at = place(cands, f"out{k}", 10)
            if at:
                out.append(f'<text x="{at[0]}" y="{at[1]}" font-size="10" text-anchor="middle" '
                           f'dominant-baseline="central" fill="var(--outlet)" paint-order="stroke" stroke="var(--card)" '
                           f'stroke-width="3">out{k}</text>')
        # 7c. coordinates: each carrier's start and end point (a dot), once per distinct point;
        #     the text where it overlaps nothing (every point's coordinates are in the tree and the table)
        done = []
        for c in carriers:
            sm = samples[id(c)]
            half = c.width_m * 0.7 if c.kind == "Chute" else c.width_m / 2
            for p, sign in ((sm[0], -1.0), (sm[-1], 1.0)):
                if any(math.dist((p.x_m, p.y_m), q) < 0.05 for q in done):
                    continue
                done.append((p.x_m, p.y_m))
                px, py = T(p.x_m, p.y_m)
                text = f"({p.x_m:.2f}, {p.y_m:.2f})"
                ux, uy = math.cos(p.yaw_rad), math.sin(p.yaw_rad)
                cands = [left(p, s * (half + d)) for d in (0.12, 0.3) for s in (-1.0, 1.0)]
                cands += [(p.x_m + sign * 0.45 * ux, p.y_m + sign * 0.45 * uy)]
                at = place(cands, text, 9)
                out.append(f'<circle cx="{px}" cy="{py}" r="2" fill="var(--text)"><title>{text}</title></circle>')
                if at:
                    out.append(f'<line x1="{px}" y1="{py}" x2="{at[0]}" y2="{at[1]}" stroke="var(--muted)" '
                               f'stroke-width="0.6" stroke-dasharray="2 2"/>')
                    out.append(f'<text x="{at[0]}" y="{at[1]}" font-size="9" fill="var(--muted)" '
                               f'text-anchor="middle" dominant-baseline="central" paint-order="stroke" '
                               f'stroke="var(--card)" stroke-width="3">{text}</text>')
        # 8. control panels
        for name, (px_m, py_m, _pz) in top.panels:
            px, py = T(px_m, py_m)
            out.append(f'<rect x="{px - 7}" y="{py - 7}" width="14" height="14" fill="var(--card)" stroke="var(--text)" '
                       f'stroke-width="2"><title>{html.escape(name)}</title></rect>'
                       f'<text x="{px + 10}" y="{py + 4}" font-size="11" fill="var(--text)">{html.escape(name)}</text>')
        out.append("</svg>")
        return "".join(out)

    note = ('<p class="note">A sketch drawn from the positions the program sets in Configure (paths, ports, '
            'eyes, modules), not the real outline of the equipment.</p>')
    return (note + '<div class="views"><div class="tree">' + tree_view(top) + '</div><div class="plot">'
            + view("Top view", lambda p: p.y_m, y0, y1, True) + '</div></div>' + LEGEND + carrier_table(top)
            + view("Side view", lambda p: p.z_m, z0, z1, False) + SCRIPT)


def write_html(top: Topology, out: str, title: str):
    rows = "".join(f'<li class="{f.level}">{f.level}: {html.escape(f.text)}</li>' for f in top.findings)
    doc = f"""<!doctype html><html><head><meta charset="utf-8"><title>Plant topology</title>{STYLE}</head><body>
<h1>{html.escape(title)}</h1>
<p>{len(top.carriers)} carriers, {len(top.links)} links, {len(top.panels)} panel(s), {len(top.errors)} error(s).</p>
{svg_views(top)}<h3>Findings</h3><ul>{rows}</ul><h3>Report</h3><pre>{html.escape(report(top))}</pre></body></html>"""
    Path(out).write_text(doc, encoding="utf-8")


# -- command line ---------------------------------------------------------------------------

def project_sources(project: str) -> List[str]:
    folder = Path(project).resolve()
    if (folder / "apax.yml").is_file():
        import st_sim_tests                    # needs PyYAML: only for an apax project
        return st_sim_tests.sources(folder, st_sim_tests.members())
    # a plain folder (e.g. a fixture): it, and every workspace library's src
    libs = [str(f / "src") for f in sorted((ROOT / "libs").glob("*")) if (f / "src").is_dir()]
    return [str(folder)] + libs


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--project", help="an apax project (its src, test and dependencies), or a folder of .st files")
    ap.add_argument("--sources", nargs="*", default=[], help="more .st files or folders")
    ap.add_argument("--class", dest="cls", required=True, help="the application class, e.g. AxDev.Logistics.Demo.SortDemo")
    ap.add_argument("--configure", default="Configure", help="the method that builds the topology")
    ap.add_argument("--layout", help="the simulator's layout JSON, to compare with")
    ap.add_argument("--map", nargs="*", default=[], help="field=beltId[+beltId...], where the names differ")
    ap.add_argument("--join-tolerance", type=float, default=0.005, help="m (default 5 mm)")
    ap.add_argument("--heading-tolerance", type=float, default=2.0, help="degrees (default 2)")
    ap.add_argument("--layout-tolerance", type=float, default=0.02, help="m (default 20 mm)")
    ap.add_argument("--max-divert", type=float, default=45.0, help="degrees: the steepest side outlet (default 45)")
    ap.add_argument("--html", help="write the drawing and the report here")
    ap.add_argument("--json", help="write the findings here")
    args = ap.parse_args(argv)
    sources = (project_sources(args.project) if args.project else []) + args.sources
    program, top = run(sources, args.cls, args.configure)
    if top.configure_status not in (None, "Ok"):
        top.add("error", f"{args.configure} returned {top.configure_status}")
    check_paths(top, program, args.join_tolerance, args.heading_tolerance, args.max_divert)
    if args.layout:
        mapping = dict(m.split("=", 1) for m in args.map)
        check_layout(top, args.layout, mapping, args.layout_tolerance, args.heading_tolerance)
    print(report(top))
    if args.html:
        write_html(top, args.html, args.cls)
        print(f"wrote {args.html}")
    if args.json:
        Path(args.json).write_text(json.dumps([f.__dict__ for f in top.findings], indent=1), encoding="utf-8")
    return 1 if top.errors else 0


if __name__ == "__main__":
    sys.exit(main())
