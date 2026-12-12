#!/usr/bin/env python3
"""
plant_geometry.py - AxDev.Logistics.ConveyorPath (libs/axdev-logistics/src/
network/geometry.st) in Python: the same segments, the same formulas, the
same rounding (TO_LINT rounds to the nearest, ties to even: Python's round).

One line or one arc per path, as the ST; its poses (pose_at, sample) are
for drawing only. Used by tools/plant_topology.py to draw and check paths,
and by tools/test_plant_topology.py to run ConveyorPath in lockstep with the
ST class. Units as in the ST: micrometres (int) along the path, metres
(float) in the plant, radians.
"""
from __future__ import annotations

import math
from dataclasses import dataclass, field
from typing import List, Optional, Tuple

PI = 3.141592653589793
JOIN_TOLERANCE_M = 1.0e-4         # ConveyorPath.TOLERANCE_M
SEGMENT_CAPACITY = 1               # one line or one arc per carrier (reviews 16, 17)

LINE, ARC = 0, 1
KIND_NAMES = {LINE: "Line", ARC: "Arc"}

Point3 = Tuple[float, float, float]


@dataclass
class Segment:
    kind: int
    start: Point3
    end: Point3
    center: Point3 = (0.0, 0.0, 0.0)
    ccw: bool = False
    radius_m: float = 0.0
    start_angle_rad: float = 0.0
    sweep_rad: float = 0.0
    yaw_rad: float = 0.0
    start_s_um: int = 0
    length_um: int = 0


@dataclass
class Pose:
    s_um: int = 0
    x_m: float = 0.0
    y_m: float = 0.0
    z_m: float = 0.0
    yaw_rad: float = 0.0
    segment: int = 0


def wrap(angle: float) -> float:
    """[-PI, PI), as ConveyorPath.Wrap (FMod keeps the dividend's sign)."""
    w = math.fmod(angle + PI, 2.0 * PI)
    if w < 0.0:
        w += 2.0 * PI
    return w - PI


@dataclass
class ConveyorPath:
    segments: List[Segment] = field(default_factory=list)
    length_um: int = 0
    refused: int = 0

    # -- building (AddLine / AddArc) -----------------------------------------------------
    def add_line(self, start: Point3, end: Point3) -> str:
        dx, dy, dz = (end[i] - start[i] for i in range(3))
        horizontal = math.sqrt(dx * dx + dy * dy)
        if horizontal < JOIN_TOLERANCE_M:
            return self._refuse("Invalid")
        seg = Segment(LINE, start, end, yaw_rad=math.atan2(dy, dx))
        return self._append(seg, math.sqrt(horizontal * horizontal + dz * dz))

    def add_arc(self, start: Point3, end: Point3, center: Point3, ccw: bool) -> str:
        r0 = math.sqrt((start[0] - center[0]) ** 2 + (start[1] - center[1]) ** 2)
        r1 = math.sqrt((end[0] - center[0]) ** 2 + (end[1] - center[1]) ** 2)
        if r0 < JOIN_TOLERANCE_M or abs(r1 - r0) > JOIN_TOLERANCE_M:
            return self._refuse("Invalid")
        a0 = math.atan2(start[1] - center[1], start[0] - center[0])
        a1 = math.atan2(end[1] - center[1], end[0] - center[0])
        sweep = a1 - a0
        if ccw:
            if sweep <= 0.0:
                sweep += 2.0 * PI
        elif sweep >= 0.0:
            sweep -= 2.0 * PI
        planar = r0 * abs(sweep)
        dz = end[2] - start[2]
        seg = Segment(ARC, start, end, center, ccw, r0, a0, sweep)
        return self._append(seg, math.sqrt(planar * planar + dz * dz))

    def _refuse(self, status: str) -> str:
        self.refused += 1
        return status

    def _append(self, seg: Segment, length_m: float) -> str:
        if len(self.segments) >= SEGMENT_CAPACITY:
            return self._refuse("Full")                # already set: a second segment is another carrier
        seg.start_s_um = self.length_um
        seg.length_um = round(length_m * 1.0e6)
        if seg.length_um <= 0:
            return self._refuse("Invalid")
        self.segments.append(seg)
        self.length_um += seg.length_um
        return "Ok"

    # -- poses, for drawing --------------------------------------------------------------
    def pose_at(self, s_um: int, pose: Optional[Pose] = None) -> Tuple[str, Pose]:
        pose = pose if pose is not None else Pose()
        n = len(self.segments)
        if n == 0:
            return "NotConfigured", pose
        if s_um < 0 or s_um > self.length_um:
            return "OutOfRange", pose
        i = pose.segment if 0 <= pose.segment < n else 0
        while i > 0 and s_um < self.segments[i].start_s_um:
            i -= 1
        while i < n - 1 and s_um > self.segments[i].start_s_um + self.segments[i].length_um:
            i += 1
        seg = self.segments[i]
        f = (s_um - seg.start_s_um) / seg.length_um
        dz = seg.end[2] - seg.start[2]
        if seg.kind == ARC:
            a = seg.start_angle_rad + f * seg.sweep_rad
            pose.x_m = seg.center[0] + seg.radius_m * math.cos(a)
            pose.y_m = seg.center[1] + seg.radius_m * math.sin(a)
            pose.yaw_rad = wrap(a + PI / 2.0) if seg.ccw else wrap(a - PI / 2.0)
        else:
            pose.x_m = seg.start[0] + f * (seg.end[0] - seg.start[0])
            pose.y_m = seg.start[1] + f * (seg.end[1] - seg.start[1])
            pose.yaw_rad = seg.yaw_rad
        pose.z_m = seg.start[2] + f * dz
        pose.s_um, pose.segment = s_um, i
        return "Ok", pose

    def locate(self, x: float, y: float) -> Tuple[str, int, int]:
        """The inverse of pose_at, as ConveyorPath.Locate: (status, s_um,
        lateral_um) of the plant point - along the line or arc (not clamped)
        and across it, + = left of the travel."""
        if not self.segments:
            return "NotConfigured", 0, 0
        seg = self.segments[0]
        if seg.kind == ARC:
            dx, dy = x - seg.center[0], y - seg.center[1]
            r = math.sqrt(dx * dx + dy * dy)
            if r < JOIN_TOLERANCE_M:
                return "Invalid", 0, 0
            delta = wrap(math.atan2(dy, dx) - seg.start_angle_rad)
            if not seg.ccw:
                delta = -delta
            if delta < abs(seg.sweep_rad) / 2.0 - PI:
                delta += 2.0 * PI
            s = round(delta / abs(seg.sweep_rad) * seg.length_um)
            lateral = round((seg.radius_m - r) * 1.0e6) if seg.ccw else round((r - seg.radius_m) * 1.0e6)
            return "Ok", s, lateral
        dx, dy = seg.end[0] - seg.start[0], seg.end[1] - seg.start[1]
        len2 = dx * dx + dy * dy
        t = ((x - seg.start[0]) * dx + (y - seg.start[1]) * dy) / len2
        lateral = (dx * (y - seg.start[1]) - dy * (x - seg.start[0])) / math.sqrt(len2)
        return "Ok", round(t * seg.length_um), round(lateral * 1.0e6)

    def sample(self, step_um: int = 50_000) -> List[Pose]:
        """Poses every step_um, and at every segment end: for drawing."""
        out, s = [], 0
        stops = sorted({seg.start_s_um for seg in self.segments} | {self.length_um}
                       | set(range(0, self.length_um, max(1, step_um))))
        pose = Pose()
        for s in stops:
            _status, pose = self.pose_at(s, Pose(segment=pose.segment))
            out.append(pose)
        return out

    def inlet(self) -> Pose:
        return self.pose_at(0)[1]

    def outlet(self) -> Pose:
        return self.pose_at(self.length_um, Pose(segment=len(self.segments) - 1))[1]


def from_st(path_instance) -> ConveyorPath:
    """A ConveyorPath instance run by st_sim -> the Python model, from the
    segment the ST computed (so the drawing shows exactly what the PLC has)."""
    out = ConveyorPath()
    if bool(path_instance["Defined"]):
        s = path_instance["Segment"]

        def pt(name):
            p = s[name]
            return (float(p["X_m"]), float(p["Y_m"]), float(p["Z_m"]))

        out.segments.append(Segment(
            kind=int(s["Kind"]), start=pt("StartPoint"), end=pt("EndPoint"), center=pt("Center"),
            ccw=bool(s["Ccw"]), radius_m=float(s["Radius_m"]), start_angle_rad=float(s["StartAngle_rad"]),
            sweep_rad=float(s["Sweep_rad"]), yaw_rad=float(s["Yaw_rad"]), start_s_um=0,
            length_um=int(s["Length_um"])))
    out.length_um = int(path_instance["Length_um"])
    out.refused = int(path_instance["Refused"])
    return out
