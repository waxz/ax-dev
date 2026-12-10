#!/usr/bin/env python3
"""
test_st_sim.py - tests of tools/st_sim.py (the ST interpreter) and
tools/st_sim_libs.py (the AX libraries in Python), and the demo PLC program
tests/sim-exchange (AxDev.Tests.SimExchange.SimExchangeDemo with the TCP client, the
stream parser and the frame codec of libs/) run end to end over a real TCP
socket against a small fake simulator that speaks the simulator's framing.

    python tools/test_st_sim.py
"""
import os
import socket
import struct
import sys
import threading
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import st_sim  # noqa: E402
from st_sim import StAssert, StError  # noqa: E402


def program(text: str) -> st_sim.Program:
    return st_sim.load([], sources=[("<test>", text)])


class LanguageTest(unittest.TestCase):
    def test_struct_copy_and_nested_members(self):
        p = program("""
            TYPE
                Inner : STRUCT v : REAL; END_STRUCT;
                Outer : STRUCT a : INT := 5; inner : Inner; list : ARRAY[0..2] OF BYTE; END_STRUCT;
            END_TYPE
            CLASS C
                VAR PUBLIC x, y : Outer; END_VAR
                METHOD PUBLIC Run
                    x.inner.v := REAL#1.5;
                    x.list[1] := BYTE#7;
                    y := x;                       // a copy, not a reference
                    x.inner.v := REAL#2.0;
                    x.list[1] := BYTE#9;
                END_METHOD
            END_CLASS""")
        c = p.new("C")
        c.call("Run")
        self.assertEqual(c["y"]["a"], 5)
        self.assertEqual(c["y"]["inner"]["v"], 1.5)
        self.assertEqual(c["y"]["list"][1], 7)
        self.assertEqual(c["x"]["list"][1], 9)

    def test_overloads_by_struct_type(self):
        p = program("""
            TYPE A : STRUCT v : INT; END_STRUCT; B : STRUCT v : INT; END_STRUCT; END_TYPE
            FUNCTION Size : INT VAR_IN_OUT value : A; END_VAR Size := 1; END_FUNCTION
            FUNCTION Size : INT VAR_IN_OUT value : B; END_VAR Size := 2; END_FUNCTION
            CLASS C
                VAR PUBLIC a : A; b : B; ra, rb : INT; END_VAR
                METHOD PUBLIC Run
                    ra := Size(value := a);
                    rb := Size(value := b);
                END_METHOD
            END_CLASS""")
        c = p.new("C")
        c.call("Run")
        self.assertEqual((c["ra"], c["rb"]), (1, 2))

    def test_interfaces_extends_super(self):
        p = program("""
            INTERFACE IShape METHOD Area : REAL END_METHOD END_INTERFACE
            CLASS Base IMPLEMENTS IShape
                VAR PUBLIC k : REAL := REAL#2.0; END_VAR
                METHOD PUBLIC Area : REAL Area := k; END_METHOD
            END_CLASS
            CLASS Twice EXTENDS Base
                METHOD PUBLIC OVERRIDE Area : REAL Area := SUPER.Area() * REAL#2.0; END_METHOD
            END_CLASS
            CLASS User
                VAR PUBLIC shape : IShape; t : Twice; result : REAL; END_VAR
                METHOD PUBLIC Use VAR_INPUT s : IShape; END_VAR shape := s; END_METHOD
                METHOD PUBLIC Run result := shape.Area(); END_METHOD
                METHOD PUBLIC Self THIS.Use(s := t); END_METHOD
            END_CLASS""")
        user = p.new("User")
        with self.assertRaisesRegex(StError, "NULL"):
            user.call("Run")
        user.call("Self")
        user.call("Run")
        self.assertEqual(user["result"], 4.0)
        self.assertTrue(user["t"].implements("IShape"))

    def test_function_block_call_and_program_temps(self):
        p = program("""
            FUNCTION_BLOCK Adder
                VAR_INPUT a, b : INT; END_VAR
                VAR_OUTPUT sum : INT; END_VAR
                VAR calls : INT; END_VAR
                sum := a + b;
                calls := calls + 1;
            END_FUNCTION_BLOCK
            PROGRAM Main
                VAR adder : Adder; out1, out2, calls : INT; END_VAR
                VAR_TEMP t : INT; END_VAR
                t := t + 1;                         // VAR_TEMP: fresh every scan
                adder(a := INT#2, b := t, sum => out1);
                adder(a := INT#10, sum => out2);    // b keeps its last value
                calls := adder.calls;
            END_PROGRAM""")
        main = p.new("Main")
        main.cycle()
        main.cycle()
        self.assertEqual((main["out1"], main["out2"], main["calls"]), (3, 11, 4))

    def test_case_continue_power_and_wrap(self):
        p = program("""
            TYPE Mode : (Idle, Run, Fault); END_TYPE
            FUNCTION Pick : INT
                VAR_INPUT x : INT; m : Mode; END_VAR
                CASE x OF
                    1, 2: Pick := 10;
                    3..5: Pick := 20;
                ELSE
                    Pick := 0;
                END_CASE;
                CASE m OF
                    Mode#Fault: Pick := Pick + 1;
                END_CASE;
            END_FUNCTION
            FUNCTION Odd : INT
                VAR i : INT; END_VAR
                FOR i := 1 TO 9 DO
                    IF i MOD 2 = 0 THEN CONTINUE; END_IF;
                    Odd := Odd + i;
                END_FOR;
            END_FUNCTION
            FUNCTION Calc : REAL Calc := REAL#2.0 ** REAL#3.0; END_FUNCTION
            FUNCTION Wrap : USINT VAR b : USINT := USINT#250; END_VAR Wrap := b + USINT#10; END_FUNCTION
            FUNCTION Bits : BYTE VAR b : BYTE := BYTE#250; END_VAR Bits := b + BYTE#10; END_FUNCTION""")
        with self.assertRaisesRegex(StError, "not defined for BYTE"):  # no arithmetic on bit strings in AX
            p.function("Bits")
        self.assertEqual(p.function("Pick", x=2), 10)
        self.assertEqual(p.function("Pick", x=4), 20)
        self.assertEqual(p.function("Pick", x=9), 0)
        self.assertEqual(p.invoke(p.pou("Pick"), None, {"x": st_sim.TV(3, "INT"),
                                                       "m": st_sim.TV("MODE#FAULT", "ENUM")}), 21)
        self.assertEqual(p.function("Odd"), 25)
        self.assertEqual(p.function("Calc"), 8.0)
        self.assertEqual(p.function("Wrap"), 4)

    def test_errors_are_reported_not_skipped(self):
        p = program("""
            FUNCTION Out : BYTE VAR a : ARRAY[0..3] OF BYTE; END_VAR Out := a[4]; END_FUNCTION
            FUNCTION Copy : INT VAR a : ARRAY[0..3] OF BYTE; b : ARRAY[0..4] OF BYTE; END_VAR a := b; END_FUNCTION""")
        with self.assertRaisesRegex(StError, "outside"):
            p.function("Out")
        with self.assertRaisesRegex(StError, "same size"):
            p.function("Copy")
        with self.assertRaisesRegex(StError, "not supported"):
            program("FUNCTION F : INT VAR p : REF_TO INT; END_VAR END_FUNCTION")


class LibraryTest(unittest.TestCase):
    def test_timers_on_the_program_clock(self):
        p = program("""
            PROGRAM Main
                VAR PUBLIC on : IEC.TON; off : IEC.TOF; pulse : IEC.TP; delay : System.Timer.OnDelay;
                    go : BOOL; q1, q2, q3, q4 : BOOL; END_VAR
                on(IN := go, PT := T#100MS, Q => q1);
                off(IN := go, PT := T#100MS, Q => q2);
                pulse(IN := go, PT := T#50MS, Q => q3);
                delay(signal := go, duration := LTIME#100MS, output => q4);
            END_PROGRAM""")
        main = p.new("Main")
        seen = []
        for scan in range(35):                                          # 10 ms scans, IN from scan 2 to 19
            p.clock_ns = scan * 10_000_000
            main["go"] = 2 <= scan < 20
            main.cycle()
            seen.append((main["q1"], main["q2"], main["q3"], main["q4"]))
        ton, tof, tp = ([s[k] for s in seen] for k in range(3))
        self.assertEqual(ton.index(True), 12)                           # TON: 100 ms after IN
        self.assertFalse(ton[20])                                       # ... off with IN
        self.assertEqual(tof.index(True), 2)                            # TOF: on with IN ...
        self.assertEqual(tof[2:].index(False) + 2, 30)                  # ... off 100 ms after IN fell
        self.assertEqual(tp, [False] * 2 + [True] * 5 + [False] * 28)   # TP: one 50 ms pulse
        self.assertEqual([s[3] for s in seen], [s[0] for s in seen])   # OnDelay = TON

    def test_serialization(self):
        p = program("""
            USING System.Serialization;
            CLASS C
                VAR PUBLIC buf : ARRAY[0..15] OF BYTE; n : UDINT; w : WORD := WORD#16#1234; text : STRING := 'ab';
                    back : STRING; r : REAL := REAL#1.5; rb : REAL; big : WORD; END_VAR
                METHOD PUBLIC Run
                    n := Serialize(UDINT#0, w, buf);                         // little-endian by default
                    n := Serialize(n, text, buf);                            // length byte + characters
                    n := Serialize(n, r, buf, Endianness#Big);
                    n := Deserialize(UDINT#2, buf, back);
                    n := Deserialize(UDINT#5, buf, rb, Endianness#Big);
                    n := DeserializeBig(UDINT#0, buf, big);
                END_METHOD
            END_CLASS""")
        c = p.new("C")
        c.call("Run")
        self.assertEqual(c["buf"].values[:9], [0x34, 0x12, 2, ord("a"), ord("b"), 0x3F, 0xC0, 0, 0])
        self.assertEqual((c["n"], c["back"], c["rb"], c["big"]), (2, "ab", 1.5, 0x3412))

    def test_bits_strings_math(self):
        p = program("""
            FUNCTION F : BOOL
                VAR b : BYTE; s : STRING; END_VAR
                b := SetBit(value := BYTE#0, index := USINT#3, bitValue := TRUE);
                s := CONCAT('ab', 'cd');
                F := GetBit(b, USINT#3) AND NOT GetBit(b, USINT#9) AND LengthOf(s) = 4
                     AND System.Math.FMod(LREAL#7.5, LREAL#2.0) = LREAL#1.5 AND SHL(BYTE#16#81, 1) = BYTE#16#02;
            END_FUNCTION""")
        self.assertTrue(p.function("F"))

    def test_axunit_asserts(self):
        p = program("""
            {TestFixture}
            CLASS T
                {test} METHOD PUBLIC passes Equal(actual := 1, expected := 1); GreaterOrEqual(3, 2); END_METHOD
                {test} METHOD PUBLIC fails Equal(actual := 1, expected := 2); END_METHOD
            END_CLASS""")
        results = dict(st_sim.run_tests(p))
        self.assertIsNone(results["T.passes"])
        self.assertIn("StAssert", results["T.fails"])


class CheckTest(unittest.TestCase):
    """st_check.py: what the AX compiler reports, before anything runs."""

    def diags(self, text):
        import st_check
        return [(d.severity, d.line, d.code, d.message) for d in st_check.check(program(text))]

    def test_the_compiler_errors_of_the_problems_view(self):
        found = self.diags("""
            NAMESPACE ax.control
            CLASS C
                VAR i : INT; w : WORD; r : REAL; END_VAR
                METHOD PUBLIC M
                    VAR_TEMP k : INT; END_VAR
                    w := SHL(WORD#1, USINT#3) - WORD#1;
                    r := ABS(r);
                    FOR i := 0 TO 3 DO END_FOR;
                    FOR k := 0 TO 3 DO k := 1; END_FOR;
                    k := k AND 1;
                    w := SHL(k, USINT#1);
                END_METHOD
            END_CLASS
            END_NAMESPACE""")
        codes = {(line, code) for _s, line, code, _m in found}
        self.assertEqual(codes, {(7, "Core.TypeMismatch"), (8, "Core.UnresolvedName"), (9, "Core.InvalidAccess"),
                                 (10, "Core.InvalidAccess"), (11, "Core.TypeMismatch"), (12, "Core.TypeMismatch")},
                         found)

    def test_hidden_fields_overloads_and_duplicate_tests(self):
        """A parameter named like a field (case-insensitive) compiles but
        'Low := low' then assigns the parameter to itself; a test defined
        twice runs once in st_sim and is refused by AxUnit."""
        found = self.diags("""
            NAMESPACE N
            CLASS H
                VAR PUBLIC Low : LREAL; END_VAR
                METHOD PUBLIC Configure
                    VAR_INPUT low : LREAL; END_VAR
                    Low := low;
                END_METHOD
                METHOD PUBLIC F : INT
                    F := 1;
                END_METHOD
                METHOD PUBLIC F : INT
                    VAR_INPUT x : INT; END_VAR
                    F := x;
                END_METHOD
            END_CLASS
            CLASS T
                {Test}
                METHOD PUBLIC a
                    ;
                END_METHOD
                {Test}
                METHOD PUBLIC a
                    ;
                END_METHOD
            END_CLASS
            END_NAMESPACE""")
        codes = sorted((sev, code) for sev, _line, code, _m in found)
        self.assertEqual(codes, [("error", "Check.DuplicateTest"), ("error", "Check.HidesField"),   # a bug: fails
                                 ("warning", "Check.Overload")], found)

    def test_shared_fixture_fields(self):
        """A fixture field two tests use and one changes is reported; scratch
        set first in each test, and read-only shared data, are not."""
        found = self.diags("""
            NAMESPACE N
            CLASS FINAL Box
                VAR PUBLIC n : INT; END_VAR
                METHOD PUBLIC Add
                    n := n + 1;
                END_METHOD
            END_CLASS
            {TestFixture}
            CLASS T
                VAR
                    shared : Box;
                    scratch : INT;
                    data : INT := 5;
                END_VAR
                {Test}
                METHOD PUBLIC a
                    shared.Add();
                    scratch := data;
                END_METHOD
                {Test}
                METHOD PUBLIC b
                    scratch := shared.n + data;
                END_METHOD
            END_CLASS
            END_NAMESPACE""")
        self.assertEqual(sorted((line, code) for _s, line, code, _m in found),
                         [(12, "Check.SharedFixture")], found)

    def test_reserved_words_as_names(self):
        found = self.diags("""
            NAMESPACE N
            CLASS C
                VAR PUBLIC Program : INT; END_VAR
                METHOD PUBLIC M
                    VAR_TEMP at : DINT; END_VAR
                    at := 1;
                END_METHOD
            END_CLASS
            END_NAMESPACE""")
        self.assertEqual(sorted((line, code) for _s, line, code, _m in found),
                         [(4, "Check.ReservedWord"), (6, "Check.ReservedWord")], found)

    def test_namespaces_usings_and_qualified_names(self):
        self.assertEqual(self.diags("""
            USING System.Math;
            NAMESPACE A.B
            FUNCTION F : REAL VAR_INPUT x : REAL; END_VAR
                F := Abs(x) + System.Math.Max(x, REAL#1.0) + IEC.SQRT(x) + TO_REAL(G());
            END_FUNCTION
            END_NAMESPACE
            NAMESPACE A
            FUNCTION G : INT G := 1; END_FUNCTION
            END_NAMESPACE"""), [])
        found = self.diags("""
            NAMESPACE A FUNCTION F : INT F := Nope(1) + B.G(); END_FUNCTION END_NAMESPACE
            NAMESPACE B FUNCTION G : INT G := 1; END_FUNCTION END_NAMESPACE""")
        self.assertEqual([m for _s, _l, _c, m in found], ["'Nope' does not exist or is invalid in current context."])

    def test_members_parameters_unused_programs(self):
        found = self.diags("""
            TYPE S : STRUCT a : INT; END_STRUCT; END_TYPE
            CLASS K VAR CONSTANT LIMIT : INT := 3; END_VAR VAR s : S; END_VAR
                METHOD PUBLIC Go VAR_INPUT n : INT; END_VAR s.b := n; LIMIT := 4; THIS.Go(m := 1); END_METHOD
            END_CLASS
            PROGRAM P END_PROGRAM""")
        messages = " | ".join(m for _s, _l, _c, m in found)
        self.assertIn("'b' is not a member of S", messages)
        self.assertIn("'LIMIT' is a constant", messages)
        self.assertIn("'m' is not a parameter of Go", messages)
        self.assertIn("PROGRAM 'P' is unused", messages)

    def test_the_project_has_no_errors(self):
        import st_check
        p = st_sim.load([os.path.join(ROOT, d) for d in (
            "libs", "apps", "tests")], skipped=[])
        errors = [str(d) for d in st_check.check(p) + st_check.check_apax_files(ROOT) if d.severity == "error"]
        self.assertEqual(errors, [])


# -- the demo PLC program against a fake simulator over TCP ------------------------------

MAGIC = bytes([0x12, 0x34, 0x56, 0x78])


def frame(frame_type: int, payload: bytes) -> bytes:
    return MAGIC + bytes([0, frame_type]) + struct.pack("<I", len(payload)) + payload + MAGIC


class FakeSimulator(threading.Thread):
    """Accepts the PLC, answers its layout check, sends input frames
    (Sim_Input: 18 bytes, START of station 1 pressed) and keeps the output
    frames it gets; `drop()` closes the connection, as a restarted simulator
    would."""

    def __init__(self):
        super().__init__(daemon=True)
        self.server = socket.socket()
        self.server.bind(("127.0.0.1", 0))
        self.server.listen(1)
        self.server.settimeout(0.2)
        self.port = self.server.getsockname()[1]
        self.outputs, self.checks, self.accepted = [], [], 0
        self.press_start = True
        self.stop = False
        self._drop = False

    def drop(self):
        self._drop = True

    def run(self):
        while not self.stop:
            try:
                conn, _ = self.server.accept()
            except socket.timeout:
                continue
            self.accepted += 1
            conn.settimeout(0.005)
            buf = b""
            while not self.stop and not self._drop:
                inputs = bytearray(18)
                inputs[0] = 0x01 if self.press_start else 0x00
                try:
                    conn.sendall(frame(1, bytes(inputs)))
                    buf += conn.recv(4096)
                except socket.timeout:
                    pass
                except OSError:
                    break
                while len(buf) >= 14 and buf[:4] == MAGIC:
                    size = struct.unpack("<I", buf[6:10])[0]
                    if len(buf) < size + 14:
                        break
                    ftype, payload = buf[5], buf[10:10 + size]
                    buf = buf[size + 14:]
                    if ftype == 7:                                  # the layout check: matching
                        self.checks.append(payload)
                        conn.sendall(frame(7, payload[:12] + b"\x01"))
                    elif ftype == 1:
                        self.outputs.append(payload)
            conn.close()
            self._drop = False
        self.server.close()


class TcpClientRetryTest(unittest.TestCase):
    def test_a_refused_connect_is_retried(self):
        """TcpClient after a failed Connect waits retryDelay (2 s) and tries
        again - its retry timer must run every scan, not only in the one scan
        ConnectError is TRUE (then it never expired and the client gave up)."""
        p = st_sim.load([os.path.join(ROOT, "libs", "axdev-tcp", "src"),
                    os.path.join(ROOT, "libs", "axdev-communication", "src"),
                         os.path.join(ROOT, "libs", "axdev-types", "src")])
        p.libs.use_fast_block_move(p)
        probe = socket.socket()
        probe.bind(("127.0.0.1", 0))
        port = probe.getsockname()[1]
        probe.close()                                          # nothing listens there now
        client = p.new("AxDev.Communication.TcpClient")
        client.call("Configure", remoteAddress=st_sim.array("BYTE", [127, 0, 0, 1]), remotePort=port)
        try:
            deadline = time.time() + 30
            while time.time() < deadline and client["ConnectAttemptCount"] < 3:
                p.clock_ns += 10_000_000                       # a 10 ms task
                client.call("Run")
                time.sleep(0.001)
            self.assertGreaterEqual(client["ConnectErrorCount"], 2)
            self.assertGreaterEqual(client["ConnectAttemptCount"], 3)
            self.assertFalse(client["IsConnected"])
        finally:
            p.ouc.close_all()


class TcpClientCloseAndSilenceTest(unittest.TestCase):
    """SetEnabled(FALSE) closes the connection and keeps it closed; the silent-peer timeout drops a link that
    carries no bytes (both against a real server through the OUC model)."""

    def _setup(self, **extra):
        p = st_sim.load([os.path.join(ROOT, "libs", "axdev-tcp", "src"),
                         os.path.join(ROOT, "libs", "axdev-communication", "src"),
                         os.path.join(ROOT, "libs", "axdev-types", "src")])
        p.libs.use_fast_block_move(p)
        server = socket.socket()
        server.bind(("127.0.0.1", 0))
        server.listen(2)
        server.setblocking(False)
        client = p.new("AxDev.Communication.TcpClient")
        client.call("Configure", remoteAddress=st_sim.array("BYTE", [127, 0, 0, 1]),
                    remotePort=server.getsockname()[1], connectionID=7, **extra)
        return p, server, client

    @staticmethod
    def _scan(p, client, n=1):
        for _ in range(n):
            p.clock_ns += 10_000_000
            client.call("Run")
            time.sleep(0.002)

    def _connect(self, p, server, client):
        conn = None
        for _ in range(500):
            self._scan(p, client)
            if conn is None:
                try:
                    conn, _ = server.accept()
                except BlockingIOError:
                    pass
            if conn is not None and client["IsConnected"]:
                return conn
        self.fail("did not connect")

    def test_disable_closes_and_enable_connects_again(self):
        p, server, client = self._setup()
        try:
            conn = self._connect(p, server, client)
            client.call("SetEnabled", enabled=False)
            for _ in range(300):
                self._scan(p, client)
                if not client["IsConnected"]:
                    break
            self.assertFalse(client["IsConnected"])
            self.assertEqual(client["LinkLostCount"], 0, "a deliberate close is not a lost link")
            attempts = client["ConnectAttemptCount"]
            self._scan(p, client, 300)                                    # 3 s: stays closed, no attempts
            self.assertEqual(client["ConnectAttemptCount"], attempts)
            self.assertFalse(client["IsConnected"])
            conn.close()
            client.call("SetEnabled", enabled=True)
            conn2 = self._connect(p, server, client)
            conn2.close()
        finally:
            p.ouc.close_all()
            server.close()

    def test_a_silent_peer_is_dropped_after_the_rx_timeout(self):
        p, server, client = self._setup(rxTimeout=st_sim.TV(500_000_000, "TIME"))
        try:
            conn = self._connect(p, server, client)
            self._scan(p, client, 30)                                     # 0.3 s of silence: still up
            self.assertTrue(client["IsConnected"])
            conn.send(b"x")                                               # a byte resets the silence
            self._scan(p, client, 40)
            self.assertTrue(client["IsConnected"])
            for _ in range(200):                                          # then 2 s of nothing
                self._scan(p, client)
                if not client["IsConnected"]:
                    break
            self.assertFalse(client["IsConnected"], "a silent peer was not dropped")
            self.assertGreaterEqual(client["SilentDropCount"], 1)
            conn.close()
        finally:
            p.ouc.close_all()
            server.close()


class NonFiniteTest(unittest.TestCase):
    def test_nan_and_infinity_are_refused(self):
        """A NaN or an infinity (a broken sensor value) must not poison a
        running mean or a moving average until Reset: refused and counted.
        (Made here, in Python: dividing by zero on a PLC may stop it.)"""
        p = st_sim.load([os.path.join(ROOT, "libs", "axdev-math", "src"),
                         os.path.join(ROOT, "libs", "axdev-algorithm", "src"),
                         os.path.join(ROOT, "libs", "axdev-types", "src")])
        stats = p.new("AxDev.Math.RunningStats")
        avg = p.new("AxDev.Algorithm.MovingAverage")
        for x in (1.0, float("nan"), 3.0, float("inf")):
            stats.call("Add", x=x)
            avg.call("Update", x=x)
        self.assertEqual((stats["Count"], stats["Rejected"], stats["Mean"]), (2, 2, 2.0))
        self.assertEqual((avg["Count"], avg["Rejected"], avg["Value"]), (2, 2, 2.0))


class TcpClientMailboxTest(unittest.TestCase):
    def test_primary_stays_primary_and_nothing_is_replayed(self):
        """The two send mailboxes against a real server: primary frames keep
        coming after a metric frame has gone out (the metric frame used to
        take over the primary's buffer), and after the link is lost and set up
        again nothing of the old connection is sent until something new is
        queued (a stale output image could restart a peer's belts)."""
        p = st_sim.load([os.path.join(ROOT, "libs", "axdev-tcp", "src"),
                    os.path.join(ROOT, "libs", "axdev-communication", "src"),
                         os.path.join(ROOT, "libs", "axdev-types", "src")])
        p.libs.use_fast_block_move(p)
        server = socket.socket()
        server.bind(("127.0.0.1", 0))
        server.listen(2)
        server.settimeout(5)
        port = server.getsockname()[1]
        client = p.new("AxDev.Communication.TcpClient")
        client.call("Configure", remoteAddress=st_sim.array("BYTE", [127, 0, 0, 1]), remotePort=port,
                    connectionID=7, period=st_sim.TV(50_000_000, "TIME"), metricPeriod=st_sim.TV(30_000_000, "TIME"))

        def scan(n=1):
            for _ in range(n):
                p.clock_ns += 10_000_000
                client.call("Run")
                time.sleep(0.002)

        def read(conn):
            conn.setblocking(False)
            out = b""
            try:
                while True:
                    chunk = conn.recv(4096)
                    if not chunk:
                        break
                    out += chunk
            except BlockingIOError:
                pass
            return out

        try:
            scan()
            conn, _ = server.accept()
            for _ in range(200):
                if client["IsConnected"]:
                    break
                scan()
            self.assertTrue(client["IsConnected"])
            client.call("QueueSend", dataLength=4, data=st_sim.array("BYTE", [0xAA] * 4))
            client.call("QueueMetricSend", dataLength=3, data=st_sim.array("BYTE", [0x55] * 3))
            scan(60)                                           # 0.6 s: the primary (50 ms) leaves the metric (30 ms) slots
            got = read(conn)
            primary, metric = bytes([0xAA] * 4), bytes([0x55] * 3)
            self.assertIn(metric, got)
            self.assertGreater(got.rfind(primary), got.find(metric), "no primary frame after the metric frame")
            self.assertEqual(got.replace(primary, b"").replace(metric, b""), b"")
            # a too-long length for the caller's array is refused, not sent
            dropped = client["DroppedSendCount"]
            client.call("QueueSend", dataLength=10, data=st_sim.array("BYTE", [1, 2, 3]))
            self.assertEqual(client["DroppedSendCount"], dropped + 1)

            conn.close()                                       # the peer drops the link
            for _ in range(300):
                scan()
                if client["LinkLostCount"] >= 1 and not client["IsConnected"]:
                    break
            self.assertGreaterEqual(client["LinkLostCount"], 1)
            server.setblocking(False)                          # the client reconnects only while it is scanned
            conn2 = None
            for _ in range(500):
                scan()
                if conn2 is None:
                    try:
                        conn2, _ = server.accept()
                    except BlockingIOError:
                        pass
                if conn2 is not None and client["IsConnected"]:
                    break
            self.assertIsNotNone(conn2)
            self.assertTrue(client["IsConnected"])
            scan(30)
            self.assertEqual(read(conn2), b"", "a frame of the lost connection was replayed")
            conn2.close()
        finally:
            p.ouc.close_all()
            server.close()


MQTT_BROKER = ("127.0.0.1", 1883)


def broker_reachable() -> bool:
    try:
        socket.create_connection(MQTT_BROKER, timeout=0.5).close()
        return True
    except OSError:
        return False


@unittest.skipUnless(broker_reachable(), f"no MQTT broker on {MQTT_BROKER[0]}:{MQTT_BROKER[1]}")
class MqttBrokerTest(unittest.TestCase):
    def test_publish_receive_and_reconnect(self):
        """AxDev.Communication.MqttConnection on the MQTTClient model against a
        real broker: a message published to its own topic comes back through
        TopicFilterSink into a LatestMessageSink; while disconnected a publish
        is refused (never sent late); after a reconnect the subscription still
        works without MqttConnection subscribing again (MQTTClient does it),
        and MQTTClient's slots hold the topic once."""
        import uuid
        p = st_sim.load([os.path.join(ROOT, "libs", "axdev-tcp", "src"),
                    os.path.join(ROOT, "libs", "axdev-communication", "src"),
                         os.path.join(ROOT, "libs", "axdev-types", "src")])
        conn = p.new("AxDev.Communication.MqttConnection")
        sink = p.new("AxDev.Communication.LatestMessageSink")
        tag = uuid.uuid4().hex[:8]
        topic = st_sim.TV(f"axdev/st_sim/{tag}", "WSTRING")
        status = conn.call("Configure", brokerIp=st_sim.array("BYTE", [127, 0, 0, 1]),
                           clientId=st_sim.TV(f"axdev-{tag}", "WSTRING"), brokerPort=MQTT_BROKER[1])
        again = conn.call("Configure", brokerIp=st_sim.array("BYTE", [127, 0, 0, 1]),
                          clientId=st_sim.TV("x", "WSTRING"))
        self.assertNotEqual(again, status, "a second Configure was accepted (it must answer Busy)")
        conn.call("Subscribe", receiveTopic=topic, receiveSink=sink)
        mqtt = conn["mqtt"]

        def scan(**inputs):
            p.clock_ns += 10_000_000
            conn.call("Run", **inputs)
            time.sleep(0.002)

        def scan_until(condition, what, **inputs):
            deadline = time.monotonic() + 5
            while time.monotonic() < deadline:
                scan(**inputs)
                if condition():
                    return
            self.fail(f"timed out waiting for {what}: {conn['StatusText']}")

        def round_trip(text: bytes):
            before = sink["LastMsgId"]
            conn.call("QueuePublish", topic=topic, dataLength=len(text), data=st_sim.array("BYTE", list(text)))
            self.assertTrue(conn["QueueAccepted"])
            scan_until(lambda: sink["LastMsgId"] == before + 1 and sink["MessageReady"], "the message")
            self.assertEqual(sink["MessageLen"], len(text))
            self.assertEqual(bytes(sink["MessageBuffer"].values[:len(text)]), text)
            self.assertEqual(sink["LastTopic"], topic.value)

        try:
            scan_until(lambda: conn["IsConnected"] and mqtt.unacked == 0, "connect and SUBACK")
            round_trip(b"hello")
            self.assertEqual(conn["PublishCount"], 1)

            scan_until(lambda: not conn["IsConnected"], "disconnect", ForceDisconnect=True)
            dropped = conn["DroppedPublishCount"]
            conn.call("QueuePublish", topic=topic, dataLength=3, data=st_sim.array("BYTE", [1, 2, 3]))
            self.assertFalse(conn["QueueAccepted"])
            self.assertEqual(conn["DroppedPublishCount"], dropped + 1)
            for _ in range(30):                              # Disconnect holds: no auto-reconnect
                scan(ForceDisconnect=True)
            self.assertFalse(conn["IsConnected"])

            scan_until(lambda: conn["IsConnected"] and mqtt.unacked == 0, "reconnect", ForceReconnect=True)
            self.assertEqual(conn["Reconnects"], 1)
            round_trip(b"again")
            self.assertEqual(mqtt.slots, [topic.value], "the topic was subscribed twice")
        finally:
            mqtt.close()


class DemoProgramTest(unittest.TestCase):
    def test_sim_exchange_demo_over_tcp(self):
        p = st_sim.load([os.path.join(ROOT, "tests", "sim-exchange", "src"),
                         os.path.join(ROOT, "libs", "axdev-tcp", "src"),
                    os.path.join(ROOT, "libs", "axdev-communication", "src"),
                         os.path.join(ROOT, "libs", "axdev-types", "src"),
                         os.path.join(ROOT, "libs", "axdev-sim-exchange", "src")])
        p.libs.use_fast_block_move(p)
        sim = FakeSimulator()
        sim.start()
        p.ouc.address_map["192.168.10.11:5001"] = f"127.0.0.1:{sim.port}"
        main = p.new("AxDev.Tests.SimExchange.SimExchangeDemo")
        main["ReportToBridge"] = False
        try:
            def scan_until(condition, scans=600):
                for _ in range(scans):
                    p.clock_ns += 10_000_000                       # a 10 ms task
                    main.cycle()
                    if condition():
                        return True
                    time.sleep(0.002)
                return False

            self.assertTrue(scan_until(lambda: main["LayoutOk"] and main["station1"]["Running"]),
                            f"connected={main['tcpClient']['IsConnected']} checks={len(sim.checks)}")
            self.assertTrue(scan_until(lambda: len(sim.outputs) > 3))
            check = sim.checks[0]
            self.assertEqual(struct.unpack("<IHIH", check[:12]), (0x113B7613, 18, 0x586AFCAF, 122))
            out = sim.outputs[-1]
            self.assertEqual(len(out), 122)
            self.assertEqual(out[0] & 0x07, 0x01)                   # station 1: AUTO on, MANUAL / ERROR off
            self.assertEqual(struct.unpack("<ff", out[2:10]), (0.5, 0.0))   # belt_1_1_1 at BELT_SPEED
            self.assertTrue(main["LinkOk"])

            sim.drop()                                              # the simulator restarts
            self.assertTrue(scan_until(lambda: main["tcpClient"]["LinkLostCount"] >= 1))
            self.assertTrue(scan_until(lambda: sim.accepted >= 2 and main["LayoutOk"] and main["LinkOk"], 1500),
                            f"accepted={sim.accepted}")
        finally:
            sim.stop = True
            p.ouc.close_all()
            sim.join(2)


if __name__ == "__main__":
    unittest.main(verbosity=2)
