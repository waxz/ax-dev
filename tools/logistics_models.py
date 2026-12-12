#!/usr/bin/env python3
"""
logistics_models.py - the reference behaviour of axdev-logistics' equipment
modules, in Python: the conveyor simulator's own PLC program (its
plc_logic.py device programs and their helpers in machines.py and
logistics.py), ported one-to-one but with time in integer ns, so a lockstep
test compares the ST classes with them exactly (tools/test_logistics_equipment.py).

Each model: settings in __init__, then step(running, <feedback>, dt_ns)
once per scan -> the outputs, as the simulator's MachineControl.step()
gives a device program `scan.running` and `scan.dt`.

Source (conveyor-flow-simulator/python_sim):
  Stopper      plc_logic._stopper + machines.stopper_wants_up
  Turntable    plc_logic._turntable + logistics.turntable_auto
  Elevator     plc_logic._elevator + machines.elevator_auto
  Transfer     plc_logic._transfer
  RobotCell    plc_logic._robot
  RouteBook    plc_logic._scanner (code -> destination), _diverter
  Chute        plc_logic._chute
  Line         plc_logic.DeliveryController: buttons, jam, drive faults
"""
from collections import OrderedDict
from typing import Optional

MS = 1_000_000
S = 1_000_000_000


class Stopper:
    """Holds what arrives for hold, then lowers for release; stopped: up
    (and its timing waits)."""

    def __init__(self, hold_ns=2 * S, release_ns=1 * S):
        self.hold, self.release_t = hold_ns, release_ns
        self.phase, self.t = "hold", 0
        self.release = False

    def step(self, running: bool, occupied: bool, dt_ns: int) -> bool:
        if not running:
            self.release = False
            return self.release
        self.t += dt_ns
        if self.phase == "hold":
            if not occupied:
                self.t = 0
                wants_up = True
            elif self.t >= self.hold:
                self.phase, self.t = "release", 0
                wants_up = False
            else:
                wants_up = True
        elif self.t >= self.release_t:
            self.phase, self.t = "hold", 0
            wants_up = True
        else:
            wants_up = False
        self.release = not wants_up
        return self.release


TABLE_LOADED_NS = 300 * MS
TABLE_EMPTY_NS = 500 * MS


class Turntable:
    """Loads at auto_from (belt runs until a parcel has been on board
    TABLE_LOADED), turns to auto_to, unloads (belt runs until empty for
    TABLE_EMPTY) and turns back. Outputs (target index, run the belt)."""

    def __init__(self, auto_from=0, auto_to=1, index=0):
        self.auto_from, self.auto_to = auto_from, auto_to
        self.target_state: Optional[int] = None      # logistics.turntable_auto's state["target"]
        self.on, self.off = 0, 0
        self.target_index = index                    # the command (table.targetIndex)
        self.run = False

    def _auto(self, in_position, index, occupied, dt):
        if not in_position:
            return (self.target_state if self.target_state is not None else index), False
        if index == self.auto_from:
            self.on = self.on + dt if occupied else 0
            if self.on >= TABLE_LOADED_NS:
                self.target_state, self.on = self.auto_to, 0
                return self.auto_to, False
            return self.auto_from, True
        self.off = self.off + dt if not occupied else 0
        if self.off >= TABLE_EMPTY_NS:
            self.target_state, self.off = self.auto_from, 0
            return self.auto_from, False
        return index, True

    def step(self, running, in_position, index, occupied, dt_ns):
        target, run = self._auto(in_position, index, occupied, dt_ns)
        if running and target != self.target_index:
            self.target_index = target
        self.run = run and running
        return self.target_index, self.run


LOADED_AFTER_NS = 500 * MS
UNLOAD_CLEAR_NS = 500 * MS


class Elevator:
    """Loads at auto_from (platform belt runs until a part has been on board
    LOADED_AFTER), lifts to auto_to, unloads (belt runs until the platform is
    empty for UNLOAD_CLEAR) and goes back. Outputs (target level, run)."""

    def __init__(self, auto_from=0, auto_to=1, level=0):
        self.auto_from, self.auto_to = auto_from, auto_to
        self.phase, self.on, self.empty = "load", 0, 0
        self.loaded = False
        self.target_level = level
        self.run = False

    def _auto(self, at_level, level, occupied, dt):
        if not at_level:
            return self.target_level, False
        if self.phase == "load":
            if level != self.auto_from:
                return self.auto_from, False
            if self.loaded:
                self.phase, self.empty = "unload", 0
                return self.auto_to, False
            return self.auto_from, True
        if level != self.auto_to:
            return self.auto_to, False
        self.empty = 0 if occupied else self.empty + dt
        if self.empty >= UNLOAD_CLEAR_NS:
            self.phase = "load"
            return self.auto_from, False
        return self.auto_to, True

    def step(self, running, at_level, level, occupied, dt_ns):
        on_board = occupied and at_level
        self.on = self.on + dt_ns if on_board else 0
        self.loaded = self.on >= LOADED_AFTER_NS
        target, run = self._auto(at_level, level, occupied, dt_ns)
        if not running:
            run = False
        elif target != self.target_level:
            self.target_level = target
        self.run = run
        return self.target_level, self.run


class Transfer:
    """Lifts once a pallet stands centred; keeps running until it has left."""

    def __init__(self):
        self.transfer = False

    def step(self, running, centered, present, dt_ns=0):
        self.transfer = running and (centered or (self.transfer and present))
        return self.transfer


class RobotCell:
    """Program 1 (pick and place) when a part waits and the place point is
    ready; a fault is reset with the line's reset."""

    def step(self, running, ready, part_at_pick, place_ready, fault, reset):
        start = running and ready and part_at_pick and place_ready
        fault_reset = fault and reset
        return start, fault_reset


class RouteBook:
    """Code -> destination as the scanners read them, forgetting the oldest
    beyond `capacity` (an update keeps the code's place)."""

    def __init__(self, capacity=1024):
        self.capacity = capacity
        self.track: "OrderedDict[int, int]" = OrderedDict()

    def learn(self, code, destination):
        self.track[code] = destination           # an existing code keeps its place
        if len(self.track) > self.capacity:
            self.track.popitem(last=False)

    def destination_of(self, code):
        return self.track.get(code)


class Scanner:
    """A new read (its read count changed) of a code teaches the route book."""

    def __init__(self, book: RouteBook):
        self.book, self.last = book, None

    def step(self, code, destination, read_count):
        if self.last != read_count:
            self.last = read_count
            if code and read_count:
                self.book.learn(code, destination)


class Diverter:
    """Fires while the code in its zone is booked to its destination."""

    def __init__(self, book: RouteBook, destination, speed=1.0):
        self.book, self.destination, self.speed = book, destination, speed

    def step(self, running, present_code):
        return running and present_code != 0 and self.book.destination_of(present_code) == self.destination


CHUTE_SWAP_NS = 5 * S


class Chute:
    """A full chute is emptied CHUTE_SWAP after it fills (the bin swapped)."""

    def __init__(self):
        self.full_t = 0

    def step(self, full, dt_ns):
        self.full_t = self.full_t + dt_ns if full else 0
        return self.full_t >= CHUTE_SWAP_NS


class ConveyorLine:
    """One line of plc_logic.LineController, phase by phase (the controller
    runs each phase for every line before the next): sense (eyes, drive
    faults), command (buttons), merge (feeders)."""

    def __init__(self, jam_ns=5 * S, feeder=False, eyes=4, waiting=()):
        self.jam_ns, self.feeder = jam_ns, feeder
        self.running = False
        self.jammed: Optional[int] = None
        self.faulted = False
        self.holding = False
        self.yields = 0
        self.counts = [0] * eyes
        self.occupied = [False] * eyes
        self.since = [0] * eyes
        self.waiting = set(waiting)
        self.pressed = {"start": False, "stop": False, "reset": False}
        self.reset_pulse = False

    @property
    def moving(self):
        return self.running and self.jammed is None and not self.faulted and not self.holding

    def sense(self, eyes, drive_fault, now):
        self.reset_pulse = False
        moving = self.moving
        for i, blocked in enumerate(eyes):
            if blocked and not self.occupied[i]:
                self.counts[i] += 1
                self.since[i] = now
            elif blocked and (not moving or i in self.waiting):
                self.since[i] = now
            self.occupied[i] = blocked
            if blocked and self.jammed is None and moving and now - self.since[i] > self.jam_ns:
                self.jammed = i
                self.running = False            # restart needs START (the simulator's jam keeps it running)
        if drive_fault and not self.faulted:
            self.running = False
        self.faulted = drive_fault

    def _clear_jam(self):
        if self.jammed is not None and not self.occupied[self.jammed]:
            self.jammed = None

    def command(self, start, stop, reset, feeds_running=True):
        # STOP is a level here (held: stopped, START refused). The simulator's
        # LineController takes it on its edge only, so START could run a line
        # with STOP or an E-stop's status still held: deliberately not ported.
        edges = {}
        for name, value in (("start", start), ("stop", stop), ("reset", reset)):
            edges[name] = value and not self.pressed[name]
            self.pressed[name] = value
        if stop:
            self.running = False
        if edges["start"]:
            self._clear_jam()
            if not self.running and not stop and self.jammed is None and not self.faulted \
                    and not (self.feeder and not feeds_running):
                self.running = True
        if edges["reset"]:
            self._clear_jam()
            self.reset_pulse = True

    def merge(self, feeds_moving, at_merge, merge_busy):
        if not self.feeder:
            return
        waiting = self.running and (at_merge or self.holding)
        blocked_target = waiting and not feeds_moving
        hold = blocked_target or (waiting and merge_busy)
        if hold != self.holding:
            self.holding = hold
            if hold and not blocked_target:
                self.yields += 1
