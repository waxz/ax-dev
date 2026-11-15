"""
st_sim_libs.py - the AX libraries st_sim.py runs ST against, in Python.

Modelled on the AX documentation installed with the project
(.apax/packages/@ax/*/docs):

  IEC.TON / TOF / TP              system-timer, iec-docs (= System.Timer.OnDelay / OffDelay / Pulse:
                                  signal, duration, output, elapsedTime). Time is the
                                  program's clock_ns, which the runner advances.
  System.Serialization            system-serde: Serialize / Deserialize (offset, value, buffer
                                  [, Endianness#Little | #Big]) and the ...Little / ...Big
                                  variants: the next offset; STRING = length byte + characters.
  System.BitAccess                GetBit / SetBit (an index outside the type: FALSE / unchanged).
  System.Strings, System.Math     LengthOf / LEN / CONCAT; MIN, MAX, LIMIT / Clamp, ABS, SQRT, SIN,
                                  ATAN2, FMod, IsValid, ...
  Siemens.Simatic.S71500.Clocks   simatic-1500-clocks: GetOperatingTime (ms, wraps at 2^31 ms),
                                  RuntimeMeasurement (Start, Stop, GetElapsed...) - on clock_ns.
  Siemens.Simatic.Communication   simatic-communication (ouc/): Connect, Disconnect, Reset,
    .OUC                          TcpSend, TcpReceive, ConnectionConfiguration; IPConfiguration.IPv4.
                                  Real non-blocking TCP sockets, one per connectionID:
                                  `execute` starts a job on its rising edge, `busy` while it
                                  runs (16#7001 / 16#7002), then `done` (status 0) or `error`
                                  (16#80xx) for one call; TcpReceive works while `enable`.
                                  Status: 16#80A1 not connected, 16#80C5 the partner closed,
                                  16#80C6 unreachable / refused, 16#80C7 timeout, 16#8085 the
                                  connectionID is in use, 16#8086 out of range, 16#8088 longer
                                  than data, 16#80A3 (Disconnect) not connected, 16#80B7 IP or
                                  port zero.

  Siemens.Simatic.Communication   simatic-communication (mqtt/, openuser/): MQTTClient (MQTT 3.1.1,
    .MQTT / .OpenUser             clean session, QoS 0, on a real socket to the connection's broker;
                                  8 subscription slots subscribed again on every reconnect;
                                  AutoReconnect after a loss, not after Disconnect), TopicFilterSink
                                  (filter / compare mode, first match), Ip4AddressConnection (where
                                  the broker is), CommunicationStatus, QualityOfService,
                                  ITopicReceiveSink.

Where the model is simpler than the PLC: a lost connection stays lost until
Disconnect (the PLC re-establishes an active connection by itself);
TcpSend's done comes one call after execute at the earliest; the OpenUser
layer (Ip4AddressConnection, TcpSendC) is not modelled.

`OucRuntime.address_map` redirects where a connection goes: {"192.168.10.11":
"127.0.0.1"}, {"192.168.10.11:5001": "127.0.0.1:15001"} (one port), or
{"*": "127.0.0.1"} for every address.
"""
from __future__ import annotations

import math
import select
import socket
import struct
import time
from typing import Dict

import st_sim
from st_sim import (INT_TYPES, REAL_TYPES, STRING_TYPES, TIME_TYPES, Array, StAssert, StError, TV,
                    _common, coerce)

# Types the AX libraries declare, as ST: parsed with the project's files.
PRELUDE = """
NAMESPACE Siemens.Simatic.Communication.IPConfiguration
TYPE
    IPv4 : ARRAY[0..3] OF BYTE;
END_TYPE
END_NAMESPACE

NAMESPACE Siemens.Simatic.Communication.OUC
TYPE
    ConnectionType : BYTE (Tcp := BYTE#16#0B, IsoOnTcp := BYTE#16#11, Udp := BYTE#16#13) := Tcp;
    ConnectionConfiguration : STRUCT
        HardwareID : UINT := UINT#64;
        ConnectionID : WORD := WORD#1;
        ConnectionType : ConnectionType := ConnectionType#Tcp;
        ActiveEstablished : BOOL := TRUE;
        RemoteAddress : Siemens.Simatic.Communication.IPConfiguration.IPv4;
        RemotePort : UINT := UINT#0;
        LocalPort : UINT := UINT#0;
    END_STRUCT;
END_TYPE
END_NAMESPACE

NAMESPACE System.Serialization
TYPE
    Endianness : (Big, Little) := Little;
END_TYPE
END_NAMESPACE

NAMESPACE Siemens.Simatic.Communication.OpenUser
TYPE
    CommunicationStatus : WORD (NotActive := WORD#16#7000, Configured := WORD#16#7001,
        Connecting := WORD#16#7002, Connected := WORD#16#7005, Transmitting := WORD#16#7008,
        Disconnecting := WORD#16#700B, Disconnected := WORD#16#700C) := NotActive;
END_TYPE
END_NAMESPACE

NAMESPACE Siemens.Simatic.Communication.MQTT
TYPE
    QualityOfService : USINT (NoAck := USINT#0, AckFromBroker := USINT#1, AckFromReceiver := USINT#2) := NoAck;
END_TYPE

INTERFACE ITopicReceiveSink
    METHOD ReceiveMessage
        VAR_INPUT
            topic : WSTRING;
            dataOffset : UDINT;
            dataLength : UDINT;
            complete : BOOL;
        END_VAR
        VAR_IN_OUT
            data : ARRAY[*] OF BYTE;
        END_VAR
    END_METHOD
END_INTERFACE
END_NAMESPACE
"""


# -- argument helpers --------------------------------------------------------------------

def bind(program, args, scope, names, refs=(), required=None) -> Dict[str, object]:
    """A builtin's arguments by parameter name (positional ones in `names`
    order): TVs, or for the names in `refs` the variable itself (Array /
    Ref)."""
    upper = [n.upper() for n in names]
    out = {}
    for i, (name, expr, _op) in enumerate(args):
        key = name.upper() if name else (upper[i] if i < len(upper) else None)
        if key not in upper:
            raise StError(f"no parameter {name or i + 1} (parameters: {', '.join(names)})")
        out[key] = program.ref(expr, scope) if key in refs else program.evaluate(expr, scope)
    for key in required if required is not None else upper:
        if key not in out:
            raise StError(f"parameter {key} not given")
    return out


def _array(value, what="buffer") -> Array:
    value = value.value if isinstance(value, TV) else value
    if not isinstance(value, Array):
        raise StError(f"{what} must be an ARRAY")
    return value


def _copy_array(program, args, scope):
    """System.Data.Operations.CopyArray(srcArray, srcIndex, destIndex, count,
    destArray) : WORD - indexes are array indexes (not offsets); the status
    codes of its documentation, nothing copied on an error. Overlapping
    copies (the same array) are not documented: refused here."""
    values = bind(program, args, scope, ["srcArray", "srcIndex", "destIndex", "count", "destArray"],
                  refs=("SRCARRAY", "DESTARRAY"))
    src, dest = _array(values["SRCARRAY"]), _array(values["DESTARRAY"])
    si, di, n = (int(values[k].value) for k in ("SRCINDEX", "DESTINDEX", "COUNT"))
    if src is dest:
        raise StError("CopyArray within one array: overlapping copies are not documented")
    if src.elem != dest.elem:
        raise StError(f"CopyArray: {src.elem} to {dest.elem}")
    status = 0
    if n > len(src.values):
        status = 0x8153
    elif n > len(dest.values):
        status = 0x8553
    elif not src.lower <= si <= src.upper:
        status = 0x8382
    elif si + n > src.upper + 1:
        status = 0x8383
    elif not dest.lower <= di <= dest.upper:
        status = 0x8482
    elif di + n > dest.upper + 1:
        status = 0x8483
    else:
        for k in range(n):
            dest[di + k] = src[si + k]
    return TV(status, "WORD")


# -- conversions -------------------------------------------------------------------------

def convert(tv: TV, target: str) -> TV:
    """TO_<target>(value) / <type>_TO_<target>(value)."""
    v, src = tv.value, tv.type
    if target in INT_TYPES and src in ("CHAR", "WCHAR"):
        return TV(coerce(ord(v) if v else 0, target), target)
    if target in INT_TYPES:
        if src in TIME_TYPES:
            v = v // 1_000_000 if src == "TIME" else v           # TIME as ms, LTIME as ns
        elif isinstance(v, float):
            v = round(v)                                        # REAL -> integer rounds (IEC)
        elif isinstance(v, str):
            v = int(float(v.strip() or "0"))
        return TV(coerce(v, target), target)
    if target in REAL_TYPES:
        if src in TIME_TYPES:
            v = v / 1e6 if src == "TIME" else float(v)
        elif isinstance(v, str):
            v = float(v.strip() or "0")
        return TV(coerce(float(v), target), target)
    if target in TIME_TYPES:
        if src in TIME_TYPES:
            return TV(int(v), target)
        return TV(int(v) * 1_000_000 if target == "TIME" else int(v), target)
    if target == "BOOL":
        return TV(bool(v), "BOOL")
    if target in ("CHAR", "WCHAR"):
        if isinstance(v, str):
            return TV(v[:1], target)
        return TV(chr(int(v) & (0xFF if target == "CHAR" else 0xFFFF)), target)
    if target in STRING_TYPES:
        if isinstance(v, bool):
            return TV("TRUE" if v else "FALSE", target)
        if isinstance(v, float):
            return TV(repr(st_sim.f32(v)) if src == "REAL" else repr(v), target)
        return TV(str(v), target)
    raise StError(f"TO_{target} is not supported")


# -- serialization -----------------------------------------------------------------------

FORMATS = {"BOOL": "B", "SINT": "b", "USINT": "B", "BYTE": "B", "CHAR": "B", "INT": "h", "UINT": "H",
           "WORD": "H", "DINT": "i", "UDINT": "I", "DWORD": "I", "LINT": "q", "ULINT": "Q", "LWORD": "Q",
           "REAL": "f", "LREAL": "d", "TIME": "i", "LTIME": "q"}


def _offset(tv: TV):
    if tv.type not in INT_TYPES and tv.type != "ANY_INT":
        raise StError(f"an offset must be an integer, not {tv.type}")
    return tv.value, (tv.type if tv.type in INT_TYPES else "UDINT")


def _endian(values: Dict[str, object], fixed) -> str:
    if fixed:
        return fixed
    tv = values.get("ENDIANNESS")
    if tv is None:
        return "<"                                              # the library's default: little
    return ">" if str(tv.value).upper().endswith("#BIG") else "<"


def _encode(value, st_type: str, endian: str) -> bytes:
    if st_type in STRING_TYPES:
        raw = value.encode("latin-1", "replace") if st_type == "STRING" else value.encode(
            "utf-16-be" if endian == ">" else "utf-16-le")
        count = len(value)
        if st_type == "STRING":
            if count > 254:
                raise StError("a STRING longer than 254 characters")
            return bytes([count]) + raw
        return struct.pack(endian + "H", count) + raw
    fmt = FORMATS.get(st_type)
    if fmt is None:
        raise StError(f"Serialize of a {st_type} is not supported (a variable or typed literal is needed)")
    if st_type == "TIME":
        value = value // 1_000_000
    if st_type == "CHAR":
        value = ord(value) if isinstance(value, str) and value else 0
    return struct.pack(endian + fmt, int(value) if fmt not in "fd" else float(value))


def _serialize(fixed=None):
    def handler(program, args, scope):
        values = bind(program, args, scope, ["offset", "value", "buffer", "endianness"], refs=("BUFFER",),
                      required=["OFFSET", "VALUE", "BUFFER"])
        offset, offset_type = _offset(values["OFFSET"])
        value: TV = values["VALUE"]
        buffer = _array(values["BUFFER"])
        if value.type in ("ANY_INT", "ANY_REAL"):
            raise StError("Serialize needs a typed value: a variable or a typed literal (UINT#5)")
        data = _encode(value.value, value.type, _endian(values, fixed))
        if offset < 0 or offset + len(data) > len(buffer.values):
            raise StError(f"Serialize: {len(data)} bytes at offset {offset} do not fit the buffer of "
                          f"{len(buffer.values)}")
        for k, b in enumerate(data):
            buffer.values[offset + k] = coerce(b, buffer.elem)
        return TV(coerce(offset + len(data), offset_type), offset_type)
    return handler


def _deserialize(fixed=None):
    def handler(program, args, scope):
        values = bind(program, args, scope, ["offset", "buffer", "value", "endianness"],
                      refs=("BUFFER", "VALUE"), required=["OFFSET", "BUFFER", "VALUE"])
        offset, offset_type = _offset(values["OFFSET"])
        buffer = _array(values["BUFFER"])
        target = values["VALUE"]
        if not isinstance(target, st_sim.Ref):
            raise StError("Deserialize: value must be a variable of an elementary type")
        st_type, endian = target.type, _endian(values, fixed)
        raw = buffer.values

        def take(n):
            if offset < 0 or offset + n > len(raw):
                raise StError(f"Deserialize: {n} bytes at offset {offset} are beyond the buffer of {len(raw)}")
            return bytes(raw[offset:offset + n])
        if st_type == "STRING":
            count = take(1)[0]
            text = bytes(raw[offset + 1:offset + 1 + count])
            if len(text) < count:
                raise StError("Deserialize: the STRING runs beyond the buffer")
            target.set(text.decode("latin-1"))
            return TV(coerce(offset + 1 + count, offset_type), offset_type)
        if st_type == "WSTRING":
            count = struct.unpack(endian + "H", take(2))[0]
            text = bytes(raw[offset + 2:offset + 2 + 2 * count])
            target.set(text.decode("utf-16-be" if endian == ">" else "utf-16-le"))
            return TV(coerce(offset + 2 + 2 * count, offset_type), offset_type)
        fmt = FORMATS.get(st_type)
        if fmt is None:
            raise StError(f"Deserialize into a {st_type} is not supported")
        size = struct.calcsize(fmt)
        value = struct.unpack(endian + fmt, take(size))[0]
        if st_type == "TIME":
            value *= 1_000_000
        elif st_type == "CHAR":
            value = chr(value)
        elif st_type == "BOOL":
            value = value != 0
        elif st_type == "REAL":
            value = st_sim.f32(value)
        target.set(value)
        return TV(coerce(offset + size, offset_type), offset_type)
    return handler


# -- other functions ---------------------------------------------------------------------

def _values(program, args, scope):
    return [program.evaluate(e, scope) for _n, e, _o in args]


def _shift(kind):
    def handler(program, args, scope):
        values = bind(program, args, scope, ["IN", "N"])
        v, n = values["IN"], values["N"]
        t = v.type if v.type in INT_TYPES else "DWORD"
        bits = INT_TYPES[t][0]
        raw = v.value & ((1 << bits) - 1)
        k = n.value
        if kind == "SHL":
            out = raw << k
        elif kind == "SHR":
            out = raw >> k
        elif kind == "ROL":
            k %= bits
            out = (raw << k) | (raw >> (bits - k))
        else:
            k %= bits
            out = (raw >> k) | (raw << (bits - k))
        return TV(coerce(out, t), t)
    return handler


def _abs(program, args, scope):
    v = _values(program, args, scope)[0]
    return TV(coerce(abs(v.value), v.type) if v.type in INT_TYPES or v.type in REAL_TYPES else abs(v.value), v.type)


def _minmax(pick):
    def handler(program, args, scope):
        values = _values(program, args, scope)
        t = values[0].type
        for v in values[1:]:
            t = _common(TV(0, t), v)
        best = pick(v.value for v in values)
        return TV(coerce(best, t) if t in INT_TYPES or t in REAL_TYPES else best, t)
    return handler


def _limit(program, args, scope):
    values = bind(program, args, scope, ["MN", "IN", "MX"])
    lo, v, hi = values["MN"], values["IN"], values["MX"]
    return TV(min(max(v.value, lo.value), hi.value), v.type)


def _clamp(program, args, scope):
    values = bind(program, args, scope, ["value", "min", "max"])
    v, lo, hi = values["VALUE"], values["MIN"], values["MAX"]
    return TV(min(max(v.value, lo.value), hi.value), v.type)


def _fmod(program, args, scope):
    values = bind(program, args, scope, ["x", "y"])
    x, y = float(values["X"].value), float(values["Y"].value)
    if y == 0.0:
        raise StError("FMod by zero")
    return TV(math.fmod(x, y), "LREAL")


def _atan2(program, args, scope):
    values = bind(program, args, scope, ["y", "x"])
    t = "LREAL" if "LREAL" in (values["Y"].type, values["X"].type) else "REAL"
    return TV(coerce(math.atan2(float(values["Y"].value), float(values["X"].value)), t), t)


def _is_valid(program, args, scope):
    v = _values(program, args, scope)[0]
    return TV(math.isfinite(float(v.value)), "BOOL")


def _operating_time(program, args, scope):
    ms = (program.clock_ns // 1_000_000) % (2 ** 31)
    return TV(ms * 1_000_000, "LTIME")


def _sel(program, args, scope):
    values = bind(program, args, scope, ["G", "IN0", "IN1"])
    return values["IN1"] if values["G"].value else values["IN0"]


def _bound(which):
    def handler(program, args, scope):
        values = _values(program, args, scope)
        arr = _array(values[0], "LOWER_BOUND / UPPER_BOUND's first parameter")
        if len(values) > 1 and values[1].value != 1:
            raise StError("only one-dimensional arrays")
        return TV(arr.lower if which == "LOWER" else arr.upper, "DINT")
    return handler


def _getbit(program, args, scope):
    values = bind(program, args, scope, ["value", "index"])
    v, i = values["VALUE"], values["INDEX"].value
    bits = INT_TYPES.get(v.type, (64, False))[0]
    if not 0 <= i < bits:
        return TV(False, "BOOL")
    return TV(bool((v.value >> i) & 1), "BOOL")


def _setbit(program, args, scope):
    values = bind(program, args, scope, ["value", "index", "bitValue"], required=["VALUE", "INDEX"])
    v, i = values["VALUE"], values["INDEX"].value
    on = values["BITVALUE"].value if "BITVALUE" in values else True
    bits = INT_TYPES.get(v.type, (64, False))[0]
    if not 0 <= i < bits:
        return v
    out = v.value | (1 << i) if on else v.value & ~(1 << i)
    return TV(coerce(out, v.type) if v.type in INT_TYPES else out, v.type)


def _equal(program, args, scope):                 # AxUnit.Assert.Equal(actual, expected)
    values = bind(program, args, scope, ["actual", "expected"])
    actual, expected = values["ACTUAL"], values["EXPECTED"]
    if actual.value != expected.value:
        raise StAssert(f"Equal: actual {actual.value!r}, expected {expected.value!r}")
    return TV(True, "BOOL")


def _not_equal(program, args, scope):
    values = bind(program, args, scope, ["actual", "notExpected"])
    if values["ACTUAL"].value == values["NOTEXPECTED"].value:
        raise StAssert(f"NotEqual: both {values['ACTUAL'].value!r}")
    return TV(True, "BOOL")


def _ordered(name, ok):
    def handler(program, args, scope):
        values = bind(program, args, scope, ["actual", "expected"])
        actual, expected = values["ACTUAL"].value, values["EXPECTED"].value
        if not ok(actual, expected):
            raise StAssert(f"{name}: actual {actual!r}, expected {expected!r}")
        return TV(True, "BOOL")
    return handler


def _is_bool(expected):
    def handler(program, args, scope):
        v = _values(program, args, scope)[0]
        if bool(v.value) != expected:
            raise StAssert(f"Is{'True' if expected else 'False'}: {v.value!r}")
        return TV(True, "BOOL")
    return handler


def _real(fn):
    def handler(program, args, scope):
        v = _values(program, args, scope)[0]
        t = "LREAL" if v.type == "LREAL" else "REAL"
        return TV(coerce(fn(float(v.value)), t), t)
    return handler


def _length(program, args, scope):
    v = _values(program, args, scope)[0]
    if not isinstance(v.value, str):
        raise StError("LengthOf / LEN takes a STRING")
    return TV(len(v.value), "INT")


def _concat(program, args, scope):
    values = _values(program, args, scope)
    if not all(isinstance(v.value, str) for v in values):
        raise StError("CONCAT takes STRINGs")
    return TV("".join(v.value for v in values), "STRING")


FUNCTIONS = {
    "COPYARRAY": _copy_array,
    "SERIALIZE": _serialize(), "SERIALIZELITTLE": _serialize("<"), "SERIALIZEBIG": _serialize(">"),
    "DESERIALIZE": _deserialize(), "DESERIALIZELITTLE": _deserialize("<"), "DESERIALIZEBIG": _deserialize(">"),
    "SHL": _shift("SHL"), "SHR": _shift("SHR"), "ROL": _shift("ROL"), "ROR": _shift("ROR"),
    "ABS": _abs, "MIN": _minmax(min), "MAX": _minmax(max), "LIMIT": _limit, "SEL": _sel,
    "LOWER_BOUND": _bound("LOWER"), "UPPER_BOUND": _bound("UPPER"),
    "GETBIT": _getbit, "SETBIT": _setbit,
    "EQUAL": _equal, "NOTEQUAL": _not_equal, "ISTRUE": _is_bool(True), "ISFALSE": _is_bool(False),
    "GREATEROREQUAL": _ordered("GreaterOrEqual", lambda a, e: a >= e),
    "LESSOREQUAL": _ordered("LessOrEqual", lambda a, e: a <= e),
    "SQRT": _real(math.sqrt), "SIN": _real(math.sin), "COS": _real(math.cos), "TAN": _real(math.tan),
    "ASIN": _real(math.asin), "ACOS": _real(math.acos), "ATAN": _real(math.atan), "EXP": _real(math.exp),
    "LN": _real(math.log), "LOG": _real(math.log10),
    "LENGTHOF": _length, "LEN": _length, "CONCAT": _concat,
    "CLAMP": _clamp, "FMOD": _fmod, "ATAN2": _atan2, "ISVALID": _is_valid, "GETOPERATINGTIME": _operating_time,
}


def _arg(i):
    return lambda types: types[i] if len(types) > i else None


def _fixed(t):
    return lambda types: t


# Where each library function lives, as the docs under .apax/packages/@ax/*/docs
# name it (a call resolves through its namespace: qualified, or by USING):
# the FUNCTIONS handler and the result type from the argument types. The
# language's own functions (TO_*, SHL, SHR, ROL, ROR, LOWER_BOUND,
# UPPER_BOUND) need no namespace: see GLOBAL_FUNCTIONS.
LIBRARY: Dict[str, tuple] = {}


def _lib(namespace, entries):
    for name, handler, returns in entries:
        LIBRARY[f"{namespace}.{name}"] = (handler, returns)


_MATH = [(n, n.upper(), _arg(0)) for n in ("Sqrt", "Sin", "Cos", "Tan", "Asin", "Acos", "Atan", "Exp", "Ln")]
_lib("IEC", [("ABS", "ABS", _arg(0)), ("MIN", "MIN", _arg(0)), ("MAX", "MAX", _arg(0)),
             ("LIMIT", "LIMIT", _arg(1)), ("SEL", "SEL", _arg(1)), ("ATAN2", "ATAN2", _arg(0)),
             ("LOG", "LOG", _arg(0)), ("LEN", "LEN", _fixed("INT")), ("CONCAT", "CONCAT", _fixed("STRING")),
             ("IS_VALID", "ISVALID", _fixed("BOOL"))] + [(n.upper(), h, r) for n, h, r in _MATH])
_lib("System.Math", [("Abs", "ABS", _arg(0)), ("Min", "MIN", _arg(0)), ("Max", "MAX", _arg(0)),
                     ("Clamp", "CLAMP", _arg(0)), ("Atan2", "ATAN2", _arg(0)), ("Log10", "LOG", _arg(0)),
                     ("FMod", "FMOD", _fixed("LREAL")), ("IsValid", "ISVALID", _fixed("BOOL"))] + _MATH)
_lib("System.Serialization", [(n, n.upper(), _arg(0)) for n in (
    "Serialize", "SerializeLittle", "SerializeBig", "Deserialize", "DeserializeLittle", "DeserializeBig")])
_lib("System.Data.Operations", [("CopyArray", "COPYARRAY", _fixed("WORD"))])
_lib("System.BitAccess", [("GetBit", "GETBIT", _fixed("BOOL")), ("SetBit", "SETBIT", _arg(0))])
_lib("System.Strings", [("LengthOf", "LENGTHOF", _fixed("INT")), ("Concat", "CONCAT", _fixed("STRING"))])
_lib("AxUnit.Assert", [(n, n.upper(), _fixed(None)) for n in ("Equal", "NotEqual", "GreaterOrEqual",
                                                                 "LessOrEqual")])
_lib("Siemens.Simatic.S71500.Clocks", [("GetOperatingTime", "GETOPERATINGTIME", _fixed("LTIME"))])

GLOBAL_FUNCTIONS = {"SHL", "SHR", "ROL", "ROR", "LOWER_BOUND", "UPPER_BOUND"}   # and TO_<type>, <a>_TO_<b>


# -- library blocks ----------------------------------------------------------------------

class NativeBlock(st_sim.Members):
    """A library function block written in Python: named inputs and outputs
    like an ST one, VAR_IN_OUT parameters bound to the caller's variable."""
    NAME = ""
    PARAMS = []                          # (name, type, "in" | "out" | "inout")
    METHODS: Dict[str, object] = {}      # upper-case name: return type (st_check)

    def __init__(self, program):
        self.program, self.label = program, self.NAME
        self.types, self.vars, self.inout = {}, {}, {}
        for name, st_type, kind in self.PARAMS:
            key = name.upper()
            self.types[key] = program.resolve(st_type)
            if kind == "inout":
                self.inout[key] = None
            else:
                self.vars[key] = program.make(st_type)

    def has(self, name):
        key = self._key(name)
        return key in self.vars or key in self.inout

    def is_in_out(self, name):
        return self._key(name) in self.inout

    def bind(self, name, target):
        self.inout[self._key(name)] = target

    def __getitem__(self, name):
        key = self._key(name)
        if key in self.inout:
            target = self.inout[key]
            return target.get() if isinstance(target, st_sim.Ref) else target
        return super().__getitem__(name)

    def out(self, **values):
        for name, value in values.items():
            st_sim.put(self.vars, self.types, name.upper(), value)

    def method(self, name, args, scope):
        raise StError(f"{self.NAME} has no method {name}")

    def execute(self):
        raise NotImplementedError


class TON(NativeBlock):
    NAME = "IEC.TON"
    PARAMS = [("IN", "BOOL", "in"), ("PT", "LTIME", "in"), ("Q", "BOOL", "out"), ("ET", "LTIME", "out")]
    ALIASES = {"SIGNAL": "IN", "DURATION": "PT", "OUTPUT": "Q", "ELAPSEDTIME": "ET"}

    def __init__(self, program):
        super().__init__(program)
        self._running, self._start = False, 0

    def execute(self):
        now = self.program.clock_ns
        if self.vars["IN"]:
            if not self._running:
                self._running, self._start = True, now
            et = min(now - self._start, self.vars["PT"])
            self.out(ET=et, Q=et >= self.vars["PT"])
        else:
            self._running = False
            self.out(ET=0, Q=False)


class TOF(NativeBlock):
    NAME = "IEC.TOF"
    PARAMS = TON.PARAMS
    ALIASES = TON.ALIASES

    def __init__(self, program):
        super().__init__(program)
        self._prev, self._running, self._start = False, False, 0

    def execute(self):
        now = self.program.clock_ns
        signal = self.vars["IN"]
        if signal:
            self._running = False
            self.out(Q=True, ET=0)
        else:
            if self._prev:                                  # falling edge: the delay starts
                self._running, self._start = True, now
            if self._running:
                et = min(now - self._start, self.vars["PT"])
                self.out(ET=et)
                if et >= self.vars["PT"]:
                    self._running = False
                    self.out(Q=False)
        self._prev = signal


class TP(NativeBlock):
    NAME = "IEC.TP"
    PARAMS = TON.PARAMS
    ALIASES = TON.ALIASES

    def __init__(self, program):
        super().__init__(program)
        self._prev, self._running, self._start = False, False, 0

    def execute(self):
        now = self.program.clock_ns
        signal = self.vars["IN"]
        if signal and not self._prev and not self._running:
            self._running, self._start = True, now
            self.out(Q=True)
        if self._running:
            et = min(now - self._start, self.vars["PT"])
            self.out(ET=et)
            if et >= self.vars["PT"]:
                self._running = False
                self.out(Q=False)
        elif not signal:
            self.out(ET=0)
        self._prev = signal


class RuntimeMeasurement(NativeBlock):
    """Siemens.Simatic.S71500.Clocks.RuntimeMeasurement, on the program's clock."""
    NAME = "Siemens.Simatic.S71500.Clocks.RuntimeMeasurement"
    METHODS = {"START": None, "STOP": "LTIME", "GETELAPSED": "LTIME", "GETELAPSEDNANOSECONDS": "LINT",
               "GETELAPSEDSECONDS": "LREAL", "GETISRUNNING": "BOOL"}       # name: return type

    def __init__(self, program):
        super().__init__(program)
        self._start, self._elapsed, self._running = 0, 0, False

    def method(self, name, args, scope):
        upper = name.upper()
        if args:
            raise StError(f"RuntimeMeasurement.{name} takes no parameters")
        now = self.program.clock_ns
        if upper == "START":
            self._start, self._elapsed, self._running = now, 0, True
            return TV(None, "ANY")
        if upper == "STOP":
            if self._running:
                self._elapsed, self._running = now - self._start, False
            return TV(self._elapsed, "LTIME")
        if upper == "GETELAPSED":
            return TV(self._elapsed, "LTIME")
        if upper == "GETELAPSEDNANOSECONDS":
            return TV(self._elapsed, "LINT")
        if upper == "GETELAPSEDSECONDS":
            return TV(self._elapsed / 1e9, "LREAL")
        if upper == "GETISRUNNING":
            return TV(self._running, "BOOL")
        return super().method(name, args, scope)


# -- Open User Communication: TCP on real sockets ----------------------------------------

class Conn:
    def __init__(self, cid: int, peer: str):
        self.cid, self.peer = cid, peer
        self.sock = None
        self.listener = None
        self.state = "connecting"            # connecting, connected, lost

    def close(self):
        for s in (self.sock, self.listener):
            if s is not None:
                try:
                    s.close()
                except OSError:
                    pass
        self.sock = self.listener = None
        self.state = "lost"


class OucRuntime:
    """The PLC's OUC connections, by connectionID."""
    CONNECT_TIMEOUT_S = 10.0

    def __init__(self):
        self.conns: Dict[int, Conn] = {}
        self.address_map: Dict[str, str] = {}

    def endpoint(self, ip: str, port: int):
        """Where a connection to ip:port really goes (address_map)."""
        for key in (f"{ip}:{port}", ip, "*"):
            if key in self.address_map:
                host, _, mapped = self.address_map[key].partition(":")
                return host, int(mapped) if mapped else port
        return ip, port

    def connected(self, cid: int):
        conn = self.conns.get(cid)
        return conn if conn is not None and conn.state == "connected" else None

    def close_all(self):
        for conn in self.conns.values():
            conn.close()
        self.conns.clear()


class _Job(NativeBlock):
    """execute / done / busy / error / status, as the OUC blocks have them."""
    COMMON = [("execute", "BOOL", "in"), ("connectionID", "WORD", "in")]
    OUTPUTS = [("done", "BOOL", "out"), ("busy", "BOOL", "out"), ("error", "BOOL", "out"),
               ("status", "WORD", "out")]

    def __init__(self, program):
        super().__init__(program)
        self._prev = False
        self._active = False

    def edge(self) -> bool:
        execute = self.vars["EXECUTE"]
        edge = execute and not self._prev
        self._prev = execute
        return edge

    def fail(self, status: int):
        self._active = False
        self.out(done=False, busy=False, error=True, status=status)

    def finish(self):
        self._active = False
        self.out(done=True, busy=False, error=False, status=0)

    def working(self, first: bool):
        self._active = True
        self.out(done=False, busy=True, error=False, status=0x7001 if first else 0x7002)

    def idle(self):
        self.out(done=False, busy=False, error=False, status=0x7000)

    @property
    def ouc(self) -> OucRuntime:
        return self.program.ouc


class Connect(_Job):
    NAME = "Siemens.Simatic.Communication.OUC.Connect"
    PARAMS = _Job.COMMON + [
        ("connectionConfiguration", ("NAMED", "Siemens.Simatic.Communication.OUC.ConnectionConfiguration"),
         "inout")] + _Job.OUTPUTS

    def __init__(self, program):
        super().__init__(program)
        self._conn = None
        self._t0 = 0.0

    def execute(self):
        edge = self.edge()
        if not self._active:
            if edge:
                self.start()
            else:
                self.idle()
            return
        self.poll()

    def start(self):
        cfg = self["connectionConfiguration"]
        if cfg is None:
            raise StError("Connect: connectionConfiguration not given")
        cid = self.vars["CONNECTIONID"]
        if not 1 <= cid <= 4095:
            return self.fail(0x8086)
        if cid in self.ouc.conns:
            return self.fail(0x8085)
        ip = ".".join(str(b) for b in cfg["RemoteAddress"].values)
        port = cfg["RemotePort"]
        conn = Conn(cid, f"{ip}:{port}")
        try:
            if cfg["ActiveEstablished"]:
                if port == 0 or ip == "0.0.0.0":
                    return self.fail(0x80B7)
                conn.sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
                conn.sock.setblocking(False)
                conn.sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
                conn.sock.connect_ex(self.ouc.endpoint(ip, port))
            else:                                        # passive: wait for the partner on LocalPort
                if cfg["LocalPort"] == 0:
                    return self.fail(0x80B7)
                conn.listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
                conn.listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
                conn.listener.bind(("0.0.0.0", cfg["LocalPort"]))
                conn.listener.listen(1)
                conn.listener.setblocking(False)
        except OSError:
            conn.close()
            return self.fail(0x80C6)
        self.ouc.conns[cid] = conn
        self._conn, self._t0 = conn, time.monotonic()
        self.working(first=True)

    def poll(self):
        conn = self._conn
        if conn.listener is not None:
            try:
                sock, _addr = conn.listener.accept()
            except BlockingIOError:
                return self.working(first=False)
            sock.setblocking(False)
            sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            conn.listener.close()
            conn.listener, conn.sock = None, sock
        else:
            _r, writable, failed = select.select([], [conn.sock], [conn.sock], 0)
            if not writable and not failed:
                if time.monotonic() - self._t0 > self.ouc.CONNECT_TIMEOUT_S:
                    return self.drop(0x80C7)
                return self.working(first=False)
            if conn.sock.getsockopt(socket.SOL_SOCKET, socket.SO_ERROR) != 0:
                return self.drop(0x80C6)
        conn.state = "connected"
        self._conn = None
        self.finish()

    def drop(self, status):
        self._conn.close()
        self.ouc.conns.pop(self._conn.cid, None)
        self._conn = None
        self.fail(status)


class Disconnect(_Job):
    NAME = "Siemens.Simatic.Communication.OUC.Disconnect"
    PARAMS = _Job.COMMON + _Job.OUTPUTS

    def execute(self):
        if not self.edge():
            return self.idle()
        conn = self.ouc.conns.pop(self.vars["CONNECTIONID"], None)
        if conn is None:
            return self.fail(0x80A3)
        conn.close()
        self.finish()


class Reset(Disconnect):
    NAME = "Siemens.Simatic.Communication.OUC.Reset"


class TcpSend(_Job):
    NAME = "Siemens.Simatic.Communication.OUC.TcpSend"
    PARAMS = _Job.COMMON + [("length", "UDINT", "in"),
                            ("data", ("ARRAY", None, None, "BYTE"), "inout")] + _Job.OUTPUTS

    def __init__(self, program):
        super().__init__(program)
        self._conn = None
        self._pending = b""

    def execute(self):
        edge = self.edge()
        if not self._active:
            if not edge:
                return self.idle()
            conn = self.ouc.connected(self.vars["CONNECTIONID"])
            if conn is None:
                return self.fail(0x80A1)
            data = _array(self["data"], "TcpSend data")
            length = self.vars["LENGTH"]
            if length > 65536:
                return self.fail(0x8085)
            if length > len(data.values):
                return self.fail(0x8088)
            self._conn, self._pending = conn, bytes(v & 0xFF for v in data.values[:length])
            self.working(first=True)
            self.flush()
            return
        if self._conn.state != "connected":
            return self.fail(0x80A1)
        if not self.flush():
            return
        if self._pending:
            self.working(first=False)
        else:
            self._conn = None
            self.finish()

    def flush(self) -> bool:
        try:
            while self._pending:
                sent = self._conn.sock.send(self._pending)
                self._pending = self._pending[sent:]
        except BlockingIOError:
            pass
        except OSError:
            self._conn.state = "lost"
            self._conn = None
            self.fail(0x80C5)
            return False
        return True


class TcpReceive(NativeBlock):
    NAME = "Siemens.Simatic.Communication.OUC.TcpReceive"
    PARAMS = [("enable", "BOOL", "in"), ("connectionID", "WORD", "in"), ("length", "UDINT", "in"),
              ("adhocMode", "BOOL", "in"), ("data", ("ARRAY", None, None, "BYTE"), "inout"),
              ("newDataReceived", "BOOL", "out"), ("receivedLength", "UDINT", "out"),
              ("busy", "BOOL", "out"), ("error", "BOOL", "out"), ("status", "WORD", "out")]

    def __init__(self, program):
        super().__init__(program)
        self._partial = b""

    def execute(self):
        self.out(newDataReceived=False, error=False)
        if not self.vars["ENABLE"]:
            self._partial = b""
            return self.out(busy=False, status=0x7000, receivedLength=0)
        conn = self.program.ouc.connected(self.vars["CONNECTIONID"])
        if conn is None:
            return self.out(busy=False, error=True, status=0x80A1, receivedLength=0)
        data = _array(self["data"], "TcpReceive data")
        length = self.vars["LENGTH"]
        if length > len(data.values):
            return self.out(busy=False, error=True, status=0x8088)
        adhoc = self.vars["ADHOCMODE"]
        want = length if adhoc else length - len(self._partial)
        try:
            chunk = conn.sock.recv(want) if want > 0 else None
        except BlockingIOError:
            chunk = None
        except OSError:
            chunk = b""
        if chunk == b"":                                     # the partner closed the connection
            conn.state = "lost"
            return self.out(busy=False, error=True, status=0x80C5, receivedLength=0)
        if chunk and not adhoc:
            self._partial += chunk
            chunk = None
            if len(self._partial) == length:
                chunk, self._partial = self._partial, b""
        if chunk:
            for k, b in enumerate(chunk):
                data.values[k] = coerce(b, data.elem)
            return self.out(busy=True, newDataReceived=True, receivedLength=len(chunk), status=0)
        self.out(busy=True, status=0x7002, receivedLength=0)


# -- MQTT (simatic-communication mqtt/, openuser/): MQTT 3.1.1 on a real socket -------------

def _method_args(program, args, scope, names, refs=()):
    """A native method's arguments: ({input: TV or Ref}, {output: target})."""
    upper = [n.upper() for n in names]
    values, outputs = {}, {}
    for i, (name, expr, op) in enumerate(args):
        key = name.upper() if name else (upper[i] if i < len(upper) else None)
        if key not in upper:
            raise StError(f"no parameter {name or i + 1} (parameters: {', '.join(names)})")
        if op == "=>":
            outputs[key] = expr
        elif key in refs:
            values[key] = program.ref(expr, scope)
        else:
            values[key] = program.evaluate(expr, scope)
    return values, outputs


def _deref(value):
    value = value.get() if isinstance(value, st_sim.Ref) else value
    return value.value if isinstance(value, TV) else value


def _set_outputs(program, outputs, scope, **values):
    for name, (value, st_type) in values.items():
        if name.upper() in outputs:
            program.assign(outputs[name.upper()], TV(value, st_type), scope)


def topic_matches(topic_filter: str, topic: str) -> bool:
    """MQTT 3.1.1 topic filter: '+' one level, '#' (last) the rest."""
    f, t = topic_filter.split("/"), topic.split("/")
    for i, level in enumerate(f):
        if level == "#":
            return True
        if i >= len(t) or (level != "+" and level != t[i]):
            return False
    return len(f) == len(t)


def deliver(program, sink, topic: str, payload: bytes, chunk: int):
    """Hand a message to an ITopicReceiveSink (an ST instance or a native
    sink): `data` holds the whole message, each call names the next `chunk`
    bytes by dataOffset / dataLength, `complete` on the last."""
    data = st_sim.array("BYTE", list(payload) or [0])
    offset = 0
    while True:
        n = min(chunk, len(payload) - offset)
        complete = offset + n >= len(payload)
        if isinstance(sink, TopicFilterSink):
            sink.receive(topic, offset, n, complete, data)
        elif isinstance(sink, st_sim.Instance):
            pou = sink.methods.get("RECEIVEMESSAGE")
            if pou is None:
                raise StError(f"{sink.qualified} does not implement ITopicReceiveSink.ReceiveMessage")
            program.invoke(pou, sink, {"topic": TV(topic, "WSTRING"), "dataOffset": TV(offset, "UDINT"),
                                       "dataLength": TV(n, "UDINT"), "complete": TV(complete, "BOOL"),
                                       "data": data})
        elif sink is not None:
            raise StError(f"{sink!r} is not an ITopicReceiveSink")
        offset += n
        if complete:
            return


class Ip4AddressConnection(NativeBlock):
    """OpenUser Ip4AddressConnection as the MQTTClient uses it: where the
    broker is (ConfigureLocal / ConfigureRemote) and AutoReconnect. The TCP
    socket itself belongs to the MQTTClient model."""
    NAME = "Siemens.Simatic.Communication.OpenUser.Ip4AddressConnection"
    PARAMS = [("AutoReconnect", "BOOL", "in")]
    METHODS = {"CONFIGURELOCAL": "UINT", "CONFIGUREREMOTE": "UINT", "CONNECTIONID": "WORD",
               "AUTORECONNECTACTIVE": "BOOL", "STATE": "UINT", "RUNCYCLIC": "UINT"}

    def __init__(self, program):
        super().__init__(program)
        self.connection_id, self.local_port = 1, 2000
        self.ip, self.port = "0.0.0.0", 2000
        self.status = 0x7000

    def method(self, name, args, scope):
        upper = name.upper()
        if upper == "CONFIGURELOCAL":
            v, _ = _method_args(self.program, args, scope, ["hardwareID", "connectionID", "port", "certificateIndex"])
            cid = int(v["CONNECTIONID"].value) if "CONNECTIONID" in v else 1
            if not 1 <= cid <= 4095:
                return TV(0x8086, "UINT")
            self.connection_id = cid
            self.local_port = int(v["PORT"].value) if "PORT" in v else 2000
            return TV(self.status, "UINT")
        if upper == "CONFIGUREREMOTE":
            v, _ = _method_args(self.program, args, scope, ["ip", "port", "connectionType", "certificateIndex"])
            if "IP" in v:
                self.ip = ".".join(str(b) for b in _array(v["IP"], "ip").values)
            self.port = int(v["PORT"].value) if "PORT" in v else 2000
            return TV(self.status, "UINT")
        if upper == "CONNECTIONID":
            return TV(self.connection_id, "WORD")
        if upper == "AUTORECONNECTACTIVE":
            return TV(bool(self.vars["AUTORECONNECT"]), "BOOL")
        if upper in ("STATE", "RUNCYCLIC"):
            return TV(self.status, "UINT")
        return super().method(name, args, scope)


class TopicFilterSink(NativeBlock):
    """mqtt/topicfiltersink: up to 8 (filter or topic, sink) pairs; a message
    goes to the first registered pair that matches its topic."""
    NAME = "Siemens.Simatic.Communication.MQTT.TopicFilterSink"
    METHODS = {"CONFIGURE": None, "REGISTERFILTERWITHSINK": None, "UNREGISTERFILTER": None,
               "RECEIVEMESSAGE": None}
    SLOTS = 8

    def __init__(self, program):
        super().__init__(program)
        self.filtering = False
        self.pairs = []                                      # [(filter, sink)]
        self._current = None                                 # the sink of the message being delivered

    def method(self, name, args, scope):
        upper = name.upper()
        p = self.program
        if upper == "CONFIGURE":
            v, _ = _method_args(p, args, scope, ["enableFiltering"])
            self.filtering = bool(v["ENABLEFILTERING"].value)
            return TV(None, "ANY")
        if upper == "REGISTERFILTERWITHSINK":
            v, out = _method_args(p, args, scope, ["sink", "filter", "error"])
            sink, topic_filter = v.get("SINK"), str(v["FILTER"].value) if "FILTER" in v else ""
            sink = sink.value if isinstance(sink, TV) else sink
            error = (sink is None or topic_filter == "" or len(self.pairs) >= self.SLOTS
                     or any(f == topic_filter for f, _s in self.pairs))
            if not error:
                self.pairs.append((topic_filter, sink))
            _set_outputs(p, out, scope, error=(error, "BOOL"))
            return TV(None, "ANY")
        if upper == "UNREGISTERFILTER":
            v, out = _method_args(p, args, scope, ["filter", "error"])
            topic_filter = str(v["FILTER"].value)
            before = len(self.pairs)
            self.pairs = [(f, s) for f, s in self.pairs if f != topic_filter]
            _set_outputs(p, out, scope, error=(topic_filter == "" or len(self.pairs) == before, "BOOL"))
            return TV(None, "ANY")
        if upper == "RECEIVEMESSAGE":
            v, _ = _method_args(p, args, scope, ["topic", "dataOffset", "dataLength", "complete", "data"],
                                refs=("DATA",))
            self.receive(str(v["TOPIC"].value), int(v["DATAOFFSET"].value), int(v["DATALENGTH"].value),
                         bool(v["COMPLETE"].value), _array(_deref(v["DATA"]), "data"))
            return TV(None, "ANY")
        return super().method(name, args, scope)

    def match(self, topic):
        for f, sink in self.pairs:
            if (topic_matches(f, topic) if self.filtering else f == topic):
                return sink
        return None

    def receive(self, topic, offset, length, complete, data):
        if self._current is None:                            # a message's first chunk picks the sink
            self._current = self.match(topic) or False
        sink = self._current
        if complete:
            self._current = None
        if sink:
            if isinstance(sink, TopicFilterSink):
                sink.receive(topic, offset, length, complete, data)
            else:
                pou = sink.methods["RECEIVEMESSAGE"]
                self.program.invoke(pou, sink, {"topic": TV(topic, "WSTRING"), "dataOffset": TV(offset, "UDINT"),
                                                "dataLength": TV(length, "UDINT"),
                                                "complete": TV(complete, "BOOL"), "data": data})


def _mqtt_str(text: str) -> bytes:
    raw = text.encode("utf-8")
    return struct.pack(">H", len(raw)) + raw


def _mqtt_packet(first: int, body: bytes) -> bytes:
    n, length = len(body), b""
    while True:
        digit, n = n % 128, n // 128
        length += bytes([digit | (0x80 if n else 0)])
        if not n:
            return bytes([first]) + length + body


class MQTTClient(NativeBlock):
    """mqtt/mqttclient: Configure, Connect, Disconnect, CyclicReceive,
    CyclicSend, RunCyclic, GetStatus, GetErrorCode, Subscribe, Unsubscribe,
    Publish, Reset - MQTT 3.1.1 (clean session) on a non-blocking socket to
    the connection's broker (OucRuntime.address_map applies).

    As documented: 8 subscription slots, subscribed again after every
    (auto) reconnect; Subscribe at any time (sent once connected); Publish
    is called every scan until done or error; AutoReconnect reconnects after
    a loss, not after Disconnect. Simpler than the PLC: QoS 0 only (Publish /
    Subscribe with another QoS: error); a received message is handed to the
    sink in chunks of CHUNK bytes; GetErrorCode: 16#80C5 the broker closed,
    16#80C6 unreachable, 16#80C7 / 16#8240 connect timeout, 16#8223 CONNACK
    refused, 16#8205 SUBSCRIBE refused."""
    NAME = "Siemens.Simatic.Communication.MQTT.MQTTClient"
    METHODS = {"CONFIGURE": None, "CONNECT": None, "DISCONNECT": None, "CYCLICRECEIVE": None,
               "CYCLICSEND": None, "RUNCYCLIC": None, "GETSTATUS": "UINT", "GETERRORCODE": "UINT",
               "SUBSCRIBE": None, "UNSUBSCRIBE": None, "PUBLISH": "UINT", "RESET": None}
    SLOTS = 8
    CHUNK = 1024
    CONNECT_TIMEOUT_S = 10.0
    RECONNECT_DELAY_S = 0.2
    NOT_ACTIVE, CONFIGURED, CONNECTING, CONNECTED, DISCONNECTING, DISCONNECTED = \
        0x7000, 0x7001, 0x7002, 0x7005, 0x700B, 0x700C

    def __init__(self, program):
        super().__init__(program)
        self.status, self.error_code = self.NOT_ACTIVE, 0
        self.connection, self.sink = None, None
        self.client_id, self.username, self.password, self.keep_alive_s = "", "", "", 60
        self.slots = []                                      # subscribed topics (filters)
        self.sock = None
        self._tcp_up = False
        self._t0 = 0.0
        self._inbuf, self._outbuf = b"", b""
        self._queued, self._sent = 0, 0                      # bytes queued / sent on this connection
        self._publish = None                                 # the byte count after the publish in flight
        self._want = False                                   # Connect called, Disconnect not
        self._lost_at = 0.0
        self._last_send = 0.0
        self._pid = 0
        self._messages = []                                  # (topic, payload) for CyclicReceive
        self.unacked = 0                                     # SUBSCRIBEs the broker has not acknowledged

    # -- methods ------------------------------------------------------------------------
    def method(self, name, args, scope):
        upper, p = name.upper(), self.program
        if upper == "CONFIGURE":
            v, out = _method_args(p, args, scope, ["connection", "sink", "clientId", "username", "password",
                                                   "keepAlive", "willTopic", "willMessage", "willMsgLen",
                                                   "willRetain", "willQos", "error"])
            busy = self.status in (self.CONNECTING, self.CONNECTED, self.DISCONNECTING)
            if not busy:
                self.connection = _deref(v.get("CONNECTION"))
                self.sink = _deref(v.get("SINK"))
                self.client_id = str(v["CLIENTID"].value) if "CLIENTID" in v else ""
                self.username = str(v["USERNAME"].value) if "USERNAME" in v else ""
                self.password = str(v["PASSWORD"].value) if "PASSWORD" in v else ""
                self.keep_alive_s = int(v["KEEPALIVE"].value) // 1_000_000_000 if "KEEPALIVE" in v else 60
                if not isinstance(self.connection, Ip4AddressConnection):
                    raise StError("MQTTClient.Configure: connection must be an Ip4AddressConnection")
                if self.client_id == "":
                    raise StError("MQTTClient.Configure: clientId is mandatory")
                self.status = self.CONFIGURED
            _set_outputs(p, out, scope, error=(busy, "BOOL"))
            return TV(None, "ANY")
        if upper == "CONNECT":
            self._want = True
            if self.status in (self.CONFIGURED, self.DISCONNECTED):
                self.status = self.CONNECTING
            return TV(None, "ANY")
        if upper == "DISCONNECT":
            self._want = False
            if self.status in (self.CONNECTING, self.CONNECTED):
                self.status = self.DISCONNECTING
            return TV(None, "ANY")
        if upper == "CYCLICRECEIVE":
            self.pump()
            self.dispatch()
            return TV(None, "ANY")
        if upper == "CYCLICSEND":
            self.pump()
            return TV(None, "ANY")
        if upper == "RUNCYCLIC":
            self.pump()
            self.dispatch()
            self.pump()
            return TV(None, "ANY")
        if upper == "GETSTATUS":
            return TV(self.status, "UINT")
        if upper == "GETERRORCODE":
            return TV(self.error_code, "UINT")
        if upper == "SUBSCRIBE":
            v, out = _method_args(p, args, scope, ["topic", "qos", "error"])
            topic = str(v["TOPIC"].value) if "TOPIC" in v else ""
            qos = int(v["QOS"].value) if "QOS" in v else 0
            error = topic == "" or qos != 0 or len(self.slots) >= self.SLOTS
            if not error:
                self.slots.append(topic)
                if self.status == self.CONNECTED:
                    self.send_subscribe(topic)
            _set_outputs(p, out, scope, error=(error, "BOOL"))
            return TV(None, "ANY")
        if upper == "UNSUBSCRIBE":
            v, out = _method_args(p, args, scope, ["topic", "error"])
            topic = str(v["TOPIC"].value)
            error = topic not in self.slots
            if not error:
                self.slots.remove(topic)
                if self.status == self.CONNECTED:
                    self.queue(_mqtt_packet(0xA2, struct.pack(">H", self.packet_id()) + _mqtt_str(topic)))
            _set_outputs(p, out, scope, error=(error, "BOOL"))
            return TV(None, "ANY")
        if upper == "PUBLISH":
            return self.publish(args, scope)
        if upper == "RESET":
            v, _ = _method_args(p, args, scope, ["resetSubscriptions"])
            self.close()
            self.status = self.CONFIGURED if self.connection is not None else self.NOT_ACTIVE
            self._want, self._publish = False, None
            if "RESETSUBSCRIPTIONS" in v and v["RESETSUBSCRIPTIONS"].value:
                self.slots = []
            return TV(None, "ANY")
        return super().method(name, args, scope)

    def publish(self, args, scope):
        p = self.program
        v, out = _method_args(p, args, scope, ["data", "dataOffset", "dataLength", "topic",
                                               "retainMessageOnBroker", "qos", "done", "error"],
                              refs=("DATA", "DATAOFFSET", "DATALENGTH"))
        done = error = False
        if self._publish is not None:                        # in flight: done once its bytes are sent
            if self.status != self.CONNECTED:
                self._publish, error = None, True
            elif self._sent >= self._publish:
                self._publish, done = None, True
        else:
            data = _array(_deref(v["DATA"]), "Publish data")
            offset, length = int(_deref(v["DATAOFFSET"])), int(_deref(v["DATALENGTH"]))
            topic = str(v["TOPIC"].value) if "TOPIC" in v else ""
            qos = int(v["QOS"].value) if "QOS" in v else 0
            if self.status != self.CONNECTED or topic == "" or qos != 0 or offset < 0 \
                    or offset + length > len(data.values):
                error = True
                if self.status == self.CONNECTED and topic != "" and qos == 0:
                    self.error_code = 0x8201                 # ERR_dataLen_greater_than_data
            else:
                retain = bool(v["RETAINMESSAGEONBROKER"].value) if "RETAINMESSAGEONBROKER" in v else False
                payload = bytes(int(b) & 0xFF for b in data.values[offset:offset + length])
                self.queue(_mqtt_packet(0x30 | (1 if retain else 0), _mqtt_str(topic) + payload))
                self._publish = self._queued
        _set_outputs(p, out, scope, done=(done, "BOOL"), error=(error, "BOOL"))
        return TV(0, "UINT")

    # -- the connection -----------------------------------------------------------------
    def packet_id(self):
        self._pid = self._pid % 0xFFFF + 1
        return self._pid

    def queue(self, packet: bytes):
        self._outbuf += packet
        self._queued += len(packet)

    def send_subscribe(self, topic):
        self.unacked += 1
        self.queue(_mqtt_packet(0x82, struct.pack(">H", self.packet_id()) + _mqtt_str(topic) + b"\x00"))

    def close(self):
        if self.sock is not None:
            try:
                self.sock.close()
            except OSError:
                pass
        self.sock, self._tcp_up = None, False
        self._inbuf = self._outbuf = b""
        self._queued = self._sent = 0
        self.unacked = 0

    def lost(self, code):
        self.close()
        self.error_code = code
        self.status = self.DISCONNECTED
        self._lost_at = time.monotonic()

    def open(self):
        conn = self.connection
        try:
            self.sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
            self.sock.setblocking(False)
            self.sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            self.sock.connect_ex(self.program.ouc.endpoint(conn.ip, conn.port))
        except OSError:
            return self.lost(0x80C6)
        self._t0 = time.monotonic()

    def pump(self):
        now = time.monotonic()
        if self.status == self.DISCONNECTING:
            if self.sock is not None and self._tcp_up:
                try:
                    self.sock.send(_mqtt_packet(0xE0, b""))
                except OSError:
                    pass
            self.close()
            self.status = self.DISCONNECTED
            return
        if self.status == self.DISCONNECTED:
            if self._want and self.connection.vars["AUTORECONNECT"] and now - self._lost_at >= self.RECONNECT_DELAY_S:
                self.status = self.CONNECTING
            else:
                return
        if self.status == self.CONNECTING:
            if self.sock is None:
                self.open()
                if self.sock is None:
                    return
            if not self._tcp_up:
                _r, writable, failed = select.select([], [self.sock], [self.sock], 0)
                if not writable and not failed:
                    if now - self._t0 > self.CONNECT_TIMEOUT_S:
                        self.lost(0x80C7)
                    return
                if self.sock.getsockopt(socket.SOL_SOCKET, socket.SO_ERROR) != 0:
                    return self.lost(0x80C6)
                self._tcp_up = True
                flags = 0x02 | (0x80 if self.username else 0) | (0x40 if self.password else 0)
                body = _mqtt_str("MQTT") + bytes([4, flags]) + struct.pack(">H", self.keep_alive_s) \
                    + _mqtt_str(self.client_id)
                body += (_mqtt_str(self.username) if self.username else b"") \
                    + (_mqtt_str(self.password) if self.password else b"")
                self.queue(_mqtt_packet(0x10, body))
            elif now - self._t0 > self.CONNECT_TIMEOUT_S:
                return self.lost(0x8240)
        if self.sock is None:
            return
        self.flush()
        if self.sock is not None:
            self.read()
        if self.status == self.CONNECTED and self.keep_alive_s and now - self._last_send > self.keep_alive_s / 2:
            self.queue(_mqtt_packet(0xC0, b""))
            self.flush()

    def flush(self):
        try:
            while self._outbuf:
                n = self.sock.send(self._outbuf)
                self._outbuf = self._outbuf[n:]
                self._sent += n
                self._last_send = time.monotonic()
        except BlockingIOError:
            pass
        except OSError:
            self.lost(0x80C5)

    def read(self):
        try:
            while True:
                chunk = self.sock.recv(65536)
                if chunk == b"":
                    return self.lost(0x80C5)
                self._inbuf += chunk
        except BlockingIOError:
            pass
        except OSError:
            return self.lost(0x80C5)
        while True:
            packet = self.next_packet()
            if packet is None:
                return
            kind, body = packet
            if kind == 0x20:                                 # CONNACK
                if len(body) < 2 or body[1] != 0:
                    return self.lost(0x8223)
                self.status = self.CONNECTED
                for topic in self.slots:                     # subscribed again on every connection
                    self.send_subscribe(topic)
                self.flush()
            elif kind == 0x30:                               # PUBLISH (QoS 0 subscriptions)
                n = struct.unpack(">H", body[:2])[0]
                topic = body[2:2 + n].decode("utf-8", "replace")
                qos = (self._first >> 1) & 3
                start = 2 + n + (2 if qos else 0)
                self._messages.append((topic, body[start:]))
            elif kind == 0x90:                               # SUBACK
                self.unacked = max(0, self.unacked - 1)
                if body[2:] and body[2] == 0x80:
                    self.error_code = 0x8205

    def next_packet(self):
        buf = self._inbuf
        if len(buf) < 2:
            return None
        length, mult, i = 0, 1, 1
        while True:
            if i >= len(buf):
                return None
            length += (buf[i] & 0x7F) * mult
            mult *= 128
            i += 1
            if not buf[i - 1] & 0x80:
                break
        if len(buf) < i + length:
            return None
        self._first = buf[0]
        self._inbuf = buf[i + length:]
        return buf[0] & 0xF0, buf[i:i + length]

    def dispatch(self):
        messages, self._messages = self._messages, []
        for topic, payload in messages:
            deliver(self.program, self.sink, topic, payload, self.CHUNK)


NATIVE_BLOCKS = {cls.NAME: cls for cls in (TON, TOF, TP, RuntimeMeasurement, Connect, Disconnect, Reset,
                                            TcpSend, TcpReceive, Ip4AddressConnection, TopicFilterSink,
                                            MQTTClient)}
NATIVE_BLOCKS.update({"System.Timer.OnDelay": TON, "System.Timer.OffDelay": TOF, "System.Timer.Pulse": TP})


# -- speed-ups (same result as the ST they replace) --------------------------------------

def _block_move(program, args, scope):
    """AxDev.Communication.TcpBlockMove in Python: the same element-by-element
    forward copy, the same bounds errors - without interpreting the loop."""
    values = bind(program, args, scope, ["source", "dest", "srcOffset", "dstOffset", "count"],
                  refs=("SOURCE", "DEST"))
    source, dest = _array(values["SOURCE"]), _array(values["DEST"])
    count = values["COUNT"].value
    if count == 0:
        return TV(None, "ANY")
    s0 = values["SRCOFFSET"].value
    d0 = values["DSTOFFSET"].value
    sv, dv = source.values, dest.values
    in_bounds = 0 <= s0 and s0 + count <= len(sv) and 0 <= d0 and d0 + count <= len(dv)
    if in_bounds and source.elem == dest.elem and not (source is dest and s0 < d0 < s0 + count):
        dv[d0:d0 + count] = sv[s0:s0 + count]
    else:
        for i in range(count):                               # overlapping, or it runs out of bounds
            dest[dest.lower + d0 + i] = source[source.lower + s0 + i]
    return TV(None, "ANY")


def use_fast_block_move(program):
    key = program.find("AxDev.Communication.TcpBlockMove")
    if key is None:
        raise StError("--fast: AxDev.Communication.TcpBlockMove is not loaded")
    program.overrides[key] = _block_move
