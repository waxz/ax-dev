#!/usr/bin/env python3
"""
tools/line_topology.py - validate a line written with the data-and-functions
library (AxDev.Logistics.Line, design section 15, reviews 30-34), as
plant_topology.py does for the first generation (src/network).

The new design has no network object: what the validator needs is in two
places, and it reads both.

  data   run the application's Configure in st_sim and read every named
         TrackedBelt (its path, width, sink) and Eye (its place) - by type,
         wherever they are declared
  calls  the flow and the eyes' belts are calls by name in the
         application's source: HandOver(fromBelt := a, toBelt := b, ...)
         and EyeUpdate(eye := e, belt := a, ...)

Checks (error unless said):
  - every tracked belt has a path; every hand-over and eye update names
    tracked belts and eyes that exist
  - every belt that is not a sink hands its loads on (else they would stop
    at its end); a sink hands nothing on (warning)
  - an end-to-end hand-over: the belt's end meets the next one's start
    (within --join-tolerance) and turns no more than --heading-tolerance
  - a side hand-over (side := TRUE): onto a belt's side, the load's exit
    point lies on the next belt's surface (along it, within its width across);
    out of a junction's side (atS_um given), the next belt starts on the
    junction's surface at that point
  - every eye is updated with exactly one belt, and lies on it
With --layout (the simulator's layout JSON; run in the simulator's
environment): each tracked belt (its name, --prefix taken off) against the
layout's belt of that name - its start and end - and every layout sensor on
that belt an eye at the same place. It always says how many it compared:
a comparison of nothing is reported, not passed.

    python tools/line_topology.py --project tests/plant-demo --class AxDev.Tests.PlantDemo.MergeLine
    uv run --project $CONVEYOR_SIMULATOR python tools/line_topology.py --project tests/plant-demo \\
        --class AxDev.Tests.PlantDemo.MergeLine --layout $CONVEYOR_SIMULATOR/merge_demo.json --prefix track_
"""
import argparse
import math
import os
import re
import sys
from dataclasses import dataclass, field
from pathlib import Path
from typing import Dict, List, Optional, Tuple

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
sys.path.insert(0, str(HERE))

import st_sim  # noqa: E402
import plant_geometry as geo  # noqa: E402

BELT_TYPE = "AXDEV.LOGISTICS.LINE.TRACKEDBELT"
EYE_TYPE = "AXDEV.LOGISTICS.LINE.EYE"


@dataclass
class Belt:
    name: str
    path: geo.ConveyorPath
    width_m: float
    sink: bool


@dataclass
class HandOver:
    from_belt: str
    to_belt: str
    side: bool = False
    route: int = 0
    at_s_um: Optional[int] = None
    where: str = ""                 # file:line


@dataclass
class Finding:
    level: str                      # error, warning, info
    text: str


@dataclass
class Line:
    belts: Dict[str, Belt] = field(default_factory=dict)
    eyes: Dict[str, int] = field(default_factory=dict)              # eye -> its S_um
    hand_overs: List[HandOver] = field(default_factory=list)
    eye_belts: Dict[str, List[str]] = field(default_factory=dict)   # eye -> the belts it is updated with
    findings: List[Finding] = field(default_factory=list)
    compared: int = 0
    spelling: Dict[str, str] = field(default_factory=dict)          # key -> the name as the source writes it

    def name(self, k: str) -> str:
        return self.spelling.get(k, k)

    def add(self, level: str, text: str):
        self.findings.append(Finding(level, text))


# -- reading ---------------------------------------------------------------------------------------

def _name(owner, key: str) -> str:
    """A field's name as declared (st_sim keeps them upper-case): a class
    instance's from its declarations; a struct's field as st_sim has it."""
    for cls in getattr(owner, "chain", []):
        for d in cls.vars:
            if d.name.upper() == key:
                return d.name
    return key


def walk(value, prefix: str = "", depth: int = 0, seen=None):
    """(name, Struct) for every struct reachable through the fields of
    `value` (class instances and structs; not arrays: named equipment)."""
    seen = seen if seen is not None else set()
    if id(value) in seen or depth > 5:
        return
    seen.add(id(value))
    for key, v in getattr(value, "vars", {}).items():
        name = f"{prefix}{_name(value, key)}"
        if isinstance(v, st_sim.Struct):
            yield name, v
            yield from walk(v, name + ".", depth + 1, seen)
        elif isinstance(v, st_sim.Instance):
            yield from walk(v, name + ".", depth + 1, seen)


def path_of(segment) -> geo.ConveyorPath:
    """A PathSegment struct (LinePath / ArcPath) -> the Python model."""
    out = geo.ConveyorPath()
    length = int(segment["Length_um"])
    if length > 0:
        def pt(name):
            p = segment[name]
            return (float(p["X_m"]), float(p["Y_m"]), float(p["Z_m"]))
        out.segments.append(geo.Segment(
            kind=int(segment["Kind"]), start=pt("StartPoint"), end=pt("EndPoint"), center=pt("Center"),
            ccw=bool(segment["Ccw"]), radius_m=float(segment["Radius_m"]),
            start_angle_rad=float(segment["StartAngle_rad"]), sweep_rad=float(segment["Sweep_rad"]),
            yaw_rad=float(segment["Yaw_rad"]), start_s_um=0, length_um=length))
    out.length_um = length
    return out


_CALL = {"HANDOVER": re.compile(r"\bHandOver\s*\((.*?)\)\s*;", re.IGNORECASE | re.DOTALL),
         "EYEUPDATE": re.compile(r"\bEyeUpdate\s*\((.*?)\)\s*;", re.IGNORECASE | re.DOTALL)}
_ARG = re.compile(r"(\w+)\s*:=\s*([^,]+)")
_COMMENT = re.compile(r"//[^\n]*|\(\*.*?\*\)", re.DOTALL)


def key(name: str, line: "Line" = None) -> str:
    """A name as ST compares it: not case-sensitive (st_sim keeps struct
    fields upper-case; the source writes them as declared)."""
    written = name.replace("THIS.", "").replace("this.", "").strip()
    if line is not None:
        line.spelling.setdefault(written.upper(), written)
    return written.upper()


def _literal_int(text: str) -> Optional[int]:
    m = re.fullmatch(r"\s*(?:\w+#)?(-?\d+)\s*", text)
    return int(m.group(1)) if m else None


def calls(files: List[Path]):
    """The HandOver and EyeUpdate calls written in the application's source,
    their named arguments (comments taken off; the function bodies in the
    library are not the application's files)."""
    for f in files:
        text = f.read_text(encoding="utf-8")
        clean = _COMMENT.sub(lambda m: " " * len(m.group(0)), text)
        for kind, rx in _CALL.items():
            for m in rx.finditer(clean):
                args = {k.lower(): v.strip() for k, v in _ARG.findall(m.group(1))}
                line = clean.count("\n", 0, m.start()) + 1
                yield kind, args, f"{f.name}:{line}"


def read(sources: List[str], app_files: List[Path], cls: str, configure: str) -> Line:
    line = Line()
    program = st_sim.load(sources)
    app = program.new(cls)
    result = app.call(configure)
    if result is not None and int(result) != 0:
        line.add("warning", f"{configure} returned {result}")
    declared = {}
    for name, s in walk(app):
        t = s.type_name.upper()
        if t == BELT_TYPE:
            line.belts[key(name)] = Belt(name, path_of(s["Path"]), float(s["Width_m"]), bool(s["Sink"]))
            declared[key(name)] = name
        elif t == EYE_TYPE:
            line.eyes[key(name)] = int(s["S_um"])
            declared[key(name)] = name

    def number(text: Optional[str]) -> Optional[int]:
        """A literal, or a constant of the application (WHEELS_OUTLET_UM)."""
        if text is None:
            return None
        value = _literal_int(text)
        if value is None:
            try:
                value = int(app[text.replace("THIS.", "").strip()])
            except Exception:                                   # noqa: BLE001 - not one it can read
                line.add("warning", f"cannot read {text!r} (a literal or a constant of the class)")
        return value
    for kind, args, where in calls(app_files):
        if kind == "HANDOVER":
            route = number(args.get("route", "0"))
            line.hand_overs.append(HandOver(
                key(args.get("frombelt", "?"), line), key(args.get("tobelt", "?"), line),
                side=args.get("side", "FALSE").upper().endswith("TRUE"),
                route=route if route is not None else 0,
                at_s_um=number(args.get("ats_um")), where=where))
        else:
            line.eye_belts.setdefault(key(args.get("eye", "?"), line), []).append(key(args.get("belt", "?"), line))
    for k, written in declared.items():
        line.spelling.setdefault(k, written)                    # no call names it: as declared
    for k, b in line.belts.items():
        b.name = line.name(k)
    return line


# -- checking --------------------------------------------------------------------------------------

def check(line: Line, join_tol_m: float = 0.005, heading_tol_deg: float = 2.0):
    if not line.belts:
        line.add("error", "no TrackedBelt found in the application")
    for b in line.belts.values():
        if b.path.length_um <= 0:
            line.add("error", f"{b.name}: no path (LinePath / ArcPath refused or not set)")
    out_of = {}
    for h in line.hand_overs:
        bad = [n for n in (h.from_belt, h.to_belt) if n not in line.belts]
        if bad:
            line.add("error", f"{h.where}: HandOver names no tracked belt: {', '.join(line.name(n) for n in bad)}")
            continue
        out_of.setdefault(h.from_belt, []).append(h)
        a, b = line.belts[h.from_belt], line.belts[h.to_belt]
        if not a.path.segments or not b.path.segments:
            continue
        exit_s = h.at_s_um if h.at_s_um is not None else a.path.length_um
        _st, exit_pose = a.path.pose_at(min(max(exit_s, 0), a.path.length_um))
        if not h.side:
            start = b.path.inlet()
            gap = math.hypot(start.x_m - exit_pose.x_m, start.y_m - exit_pose.y_m)
            turn = abs(math.degrees(geo.wrap(start.yaw_rad - exit_pose.yaw_rad)))
            if gap > join_tol_m:
                line.add("error", f"{h.where}: {a.name} -> {b.name}: its end and the next start are {gap * 1000:.1f} mm "
                                  f"apart (end to end; a side join is side := TRUE)")
            elif turn > heading_tol_deg:
                line.add("error", f"{h.where}: {a.name} -> {b.name}: a turn of {turn:.1f} deg at the join "
                                  f"(end to end; a side join is side := TRUE)")
        elif h.at_s_um is not None:
            # out of a junction's side: the next belt starts on its surface, at that point along it
            start = b.path.inlet()
            _st, s_um, lateral_um = a.path.locate(start.x_m, start.y_m)
            near = abs(s_um - h.at_s_um) <= (b.width_m / 2 + join_tol_m) * 1e6
            across = abs(lateral_um) <= (a.width_m / 2 + join_tol_m) * 1e6
            if not (near and across):
                line.add("error", f"{h.where}: {a.name} -> {b.name}: {b.name} starts at ({start.x_m:.3f}, "
                                  f"{start.y_m:.3f}), not on {a.name}'s surface at {h.at_s_um / 1000:.0f} mm "
                                  f"({s_um / 1000:.0f} mm along, {lateral_um / 1000:.0f} mm across)")
        else:
            _st, s_um, lateral_um = b.path.locate(exit_pose.x_m, exit_pose.y_m)
            on = -join_tol_m * 1e6 <= s_um <= b.path.length_um + join_tol_m * 1e6
            across = abs(lateral_um) <= (b.width_m / 2 + join_tol_m) * 1e6
            if not (on and across):
                line.add("error", f"{h.where}: {a.name} -> {b.name}: the load leaves at "
                                  f"({exit_pose.x_m:.3f}, {exit_pose.y_m:.3f}), not on {b.name}'s surface "
                                  f"({s_um / 1000:.0f} mm along, {lateral_um / 1000:.0f} mm across)")
    for k, b in line.belts.items():
        if b.sink and k in out_of:
            line.add("warning", f"{b.name}: a sink that hands loads on")
        elif not b.sink and k not in out_of:
            line.add("error", f"{b.name}: hands no load on (no HandOver from it, not a sink): its loads would stop at its end")
    for eye, s_um in line.eyes.items():
        belts = line.eye_belts.get(eye, [])
        shown = line.name(eye)
        if len(belts) != 1:
            line.add("error", f"{shown}: updated with {len(belts)} belt(s) "
                              f"({', '.join(line.name(b) for b in belts) or 'none'}): one, by EyeUpdate")
            continue
        b = line.belts.get(belts[0])
        if b is None:
            line.add("error", f"{shown}: EyeUpdate names no tracked belt: {line.name(belts[0])}")
        elif not 0 <= s_um <= b.path.length_um:
            line.add("error", f"{shown}: at {s_um / 1000:.0f} mm, off {b.name} ({b.path.length_um / 1000:.0f} mm long)")
    for eye in line.eye_belts:
        if eye not in line.eyes:
            line.add("error", f"EyeUpdate names no eye: {line.name(eye)}")


def check_layout(line: Line, layout: str, prefix: str, tol_m: float = 0.02):
    """Each tracked belt against the layout's belt of its name: its ends, and
    an eye at every layout sensor on it."""
    try:
        sim = os.environ.get("CONVEYOR_SIMULATOR")
        if sim and sim not in sys.path:
            sys.path.insert(0, sim)
        from config_parser import load_config
        import ax_geometry
    except Exception as exc:                                    # noqa: BLE001
        line.add("error", f"--layout: the simulator's geometry code is not available ({exc}): nothing compared")
        return
    config = load_config(layout)
    belts = {b.id.upper(): b for b in config.belts}
    devices = ax_geometry.layout_geometry(config)["devices"]
    eyes_on: Dict[str, List[int]] = {}
    for eye, owners in line.eye_belts.items():
        if eye in line.eyes and len(owners) == 1:
            eyes_on.setdefault(owners[0], []).append(line.eyes[eye])
    for k, b in line.belts.items():
        short = k.split(".")[-1]
        wanted = short[len(prefix):] if prefix and short.startswith(prefix.upper()) else short
        lb = belts.get(wanted)
        if lb is None:
            line.add("info", f"{b.name}: no belt {wanted.lower()!r} in the layout")
            continue
        layout_id = lb.id
        path = ax_geometry.belt_path(config, lb)
        if not path.segments or not b.path.segments:
            continue
        line.compared += 1
        for which, point, pose in (("start", path.start, b.path.inlet()), ("end", path.end, b.path.outlet())):
            x, y = point[0], point[1]
            gap = math.hypot(x - pose.x_m, y - pose.y_m)
            if gap > tol_m:
                line.add("error", f"{b.name}: its {which} is at ({pose.x_m:.3f}, {pose.y_m:.3f}); "
                                  f"the layout's {layout_id} at ({x:.3f}, {y:.3f})")
        have = sorted(s / 1e6 for s in eyes_on.get(k, []))
        for d in devices:
            if d["kind"] in ("eye", "banner") and d["belt"] == layout_id:
                near = [h for h in have if abs(h - d["s"]) <= tol_m]
                if near:
                    have.remove(near[0])
                else:
                    line.add("error", f"{b.name}: the layout's sensor {d['id']} is {d['s']:.3f} m along "
                                      f"{layout_id}; no eye there")
    line.add("info", f"--layout: {line.compared} tracked belt(s) compared with the layout")
    if line.compared == 0:
        line.add("error", "--layout: no tracked belt compared (names: the layout's ids, --prefix taken off)")


# -- drawing ---------------------------------------------------------------------------------------

def to_topology(line: Line):
    """The line as plant_topology.py's model, so its drawing (an HTML page:
    top and side views, a table, a tree in flow order) shows it: a tracked
    belt a carrier (a sink a Chute, one with a routed side outlet a
    Diverter), a hand-over a link, a side port where the joining belt meets
    the edge (located from the geometry)."""
    import plant_topology as pt
    top = pt.Topology(configure_status="Ok", networks=["(hand-overs)"])
    top.add("info", "drawn from the tracked belts (paths), the HandOver calls (links) and the eyes' "
                    "EyeUpdate calls; side ports located from the geometry")
    ids = {k: i for i, k in enumerate(line.belts, start=1)}
    outs: Dict[str, List[HandOver]] = {}
    ins: Dict[str, List[HandOver]] = {}
    for h in line.hand_overs:
        if h.from_belt in ids and h.to_belt in ids:
            outs.setdefault(h.from_belt, []).append(h)
            ins.setdefault(h.to_belt, []).append(h)
    eyes_on: Dict[str, List[int]] = {}
    for eye, owners in line.eye_belts.items():
        if eye in line.eyes and len(owners) == 1:
            eyes_on.setdefault(owners[0], []).append(line.eyes[eye])
    # shorter labels: the prefix every belt's name shares (track. or track_), up to a . or _
    import os.path
    shared = os.path.commonprefix([b.name for b in line.belts.values()]) if len(line.belts) > 1 else ""
    common = shared[:max(shared.rfind("."), shared.rfind("_")) + 1]
    carriers = {}
    for k, b in line.belts.items():
        routes = sorted({h.route for h in outs.get(k, [])})
        kind = "Chute" if b.sink else ("Diverter" if len(routes) > 1 else "Belt")
        c = pt.Carrier(name=b.name[len(common):], instance=None, path=b.path, inlets=max(len(ins.get(k, [])), 1),
                       outlets=0 if b.sink else max(len(routes), 1), id=ids[k], kind=kind, width_m=b.width_m)
        c.eyes = [(s, "occupied") for s in sorted(eyes_on.get(k, []))]
        c.outlet_places = [pt.Port() for _ in range(c.outlets)]
        c.inlet_places = [pt.Port() for _ in range(c.inlets)]
        carriers[k] = c
        top.carriers[ids[k]] = c
    inlet_no: Dict[str, int] = {}
    for h in line.hand_overs:
        if h.from_belt not in ids or h.to_belt not in ids:
            continue
        a, b = line.belts[h.from_belt], line.belts[h.to_belt]
        ca, cb = carriers[h.from_belt], carriers[h.to_belt]
        outlet = sorted({x.route for x in outs[h.from_belt]}).index(h.route)
        if h.side and not b.path.segments == [] and h.at_s_um is None:
            inlet = inlet_no.get(h.to_belt, 0) + 1                   # inlet 0: its start; the side ones after
            inlet_no[h.to_belt] = inlet
            if inlet >= len(cb.inlet_places):
                cb.inlet_places += [pt.Port() for _ in range(inlet + 1 - len(cb.inlet_places))]
                cb.inlets = len(cb.inlet_places)
            if a.path.segments:
                end = a.path.outlet()
                _st, s_um, lateral_um = b.path.locate(end.x_m, end.y_m)
                to_yaw = b.path.pose_at(max(0, min(s_um, b.path.length_um)))[1].yaw_rad
                cb.inlet_places[inlet] = pt.Port(s_um, lateral_um / 1e6, geo.wrap(end.yaw_rad - to_yaw))
        else:
            inlet = 0
            if h.side and h.at_s_um is not None and b.path.segments:   # out of a junction's side
                start = b.path.inlet()
                _st, s_um, lateral_um = a.path.locate(start.x_m, start.y_m)
                from_yaw = a.path.pose_at(max(0, min(h.at_s_um, a.path.length_um)))[1].yaw_rad
                ca.outlet_places[outlet] = pt.Port(h.at_s_um, lateral_um / 1e6, geo.wrap(start.yaw_rad - from_yaw))
        top.links.append(pt.Link(ids[h.from_belt], outlet, ids[h.to_belt], inlet))
    for f in line.findings:
        top.add(f.level, f.text)
    return top


def write_html(line: Line, out: str, title: str):
    import plant_topology as pt
    pt.write_html(to_topology(line), out, title)


def report(line: Line) -> str:
    out = [f"tracked belts: {len(line.belts)}, hand-overs: {len(line.hand_overs)}, eyes: {len(line.eyes)}"]
    for f in line.findings:
        out.append(f"{f.level}: {f.text}")
    errors = sum(1 for f in line.findings if f.level == "error")
    warnings = sum(1 for f in line.findings if f.level == "warning")
    out.append(f"{errors} error(s), {warnings} warning(s)")
    return "\n".join(out)


def project_files(project: str) -> Tuple[List[str], List[Path]]:
    """An apax project's sources (its src, the workspace libraries) and its
    own files (where the application's calls are)."""
    folder = Path(project)
    own = sorted((folder / "src").rglob("*.st")) if (folder / "src").is_dir() else sorted(folder.rglob("*.st"))
    libs = [str(f / "src") for f in sorted((ROOT / "libs").glob("*")) if (f / "src").is_dir()]
    return [str(p) for p in own] + libs, own


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--project", required=True, help="the application's folder (its src: the calls are read there)")
    ap.add_argument("--class", dest="cls", required=True)
    ap.add_argument("--configure", default="Configure")
    ap.add_argument("--layout", help="the simulator's layout JSON, to compare with")
    ap.add_argument("--prefix", default="", help="taken off a tracked belt's name to find its layout belt (track_)")
    ap.add_argument("--join-tolerance", type=float, default=0.005, help="m (default 5 mm)")
    ap.add_argument("--heading-tolerance", type=float, default=2.0, help="degrees (default 2)")
    ap.add_argument("--layout-tolerance", type=float, default=0.02, help="m (default 20 mm)")
    ap.add_argument("--html", help="draw it here (plant_topology.py's drawing: top and side views, a table, a tree)")
    args = ap.parse_args(argv)
    sources, own = project_files(args.project)
    line = read(sources, own, args.cls, args.configure)
    check(line, args.join_tolerance, args.heading_tolerance)
    if args.layout:
        check_layout(line, args.layout, args.prefix, args.layout_tolerance)
    print(report(line))
    if args.html:
        write_html(line, args.html, args.cls)
        print(f"wrote {args.html}")
    return 1 if any(f.level == "error" for f in line.findings) else 0


if __name__ == "__main__":
    sys.exit(main())
