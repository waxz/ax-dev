#!/usr/bin/env python3
"""
st_sim.py - runs SIMATIC AX Structured Text in Python, without the AX
toolchain, a PLC or PLCSIM: for unit-testing station logic against a Python
reference model, and for running a whole PLC program (a PROGRAM with its
classes, the TCP client, the frame codec) cyclically against the conveyor
simulator, on any PC, in CI.

    import st_sim
    program = st_sim.load(["libs/axdev-logistics/src/laser_banner_scanner.st"])
    scanner = program.new("AxDev.Logistics.LaserBannerScanner")
    scanner.call("Set", beam_buffer_num=32, beam_buffer_dist=0.03, buffer_direction=True,
                 max_width=0.8, max_length=1.4)
    scanner.call("UpdateBeams", beltVel=1.0, dt_ns=10_000_000, beams=st_sim.array("BYTE", [0, 0x3C, 0, 0]))
    scanner["_SHAPE_READY"]

AxUnit tests ({TestFixture} classes, {test} methods, Equal):

    python tools/st_sim.py --test libs/axdev-logistics/test libs/axdev-logistics/src ...   (or tools/st_sim_tests.py)

A PROGRAM, cyclically (folders are read for every .st in them; the Siemens
TCP blocks talk to real sockets - see st_sim_libs.py):

    python tools/st_sim.py --run AxDev.Tests.SimExchange.SimExchangeDemo --cycle-ms 10 --seconds 30
        --map 192.168.10.11=127.0.0.1 --set ReportToBridge=FALSE --watch LinkOk,InputFrameCount
        tests/sim-exchange/src libs/axdev-tcp/src libs/axdev-communication/src libs/axdev-sim-exchange/src

The language: NAMESPACE / USING; TYPE with STRUCT, enums and aliases;
CLASS (VAR PUBLIC / PRIVATE / CONSTANT, METHODs, EXTENDS, IMPLEMENTS,
THIS, SUPER), INTERFACE (variables of an interface type hold an instance;
calls dispatch on it), FUNCTION (overloads chosen by argument types),
FUNCTION_BLOCK and PROGRAM (instance calls fb(IN := x, Q => y)); VAR_INPUT
/ VAR_OUTPUT (=> in calls) / VAR_IN_OUT (by reference) / VAR_TEMP;
elementary types, STRING, TIME / LTIME, ARRAY[a..b] OF and ARRAY[*] OF any
type; := (STRUCTs and ARRAYs copied by value), IF, CASE, FOR .. BY, WHILE,
REPEAT, EXIT, CONTINUE, RETURN; arithmetic, **, comparison, AND / OR /
XOR / NOT (bitwise on bit strings), MOD; typed literals (INT#8,
BYTE#16#FF, T#10MS, Endianness#Little, 'text').

The libraries (st_sim_libs.py), from the AX docs installed under
.apax/packages: IEC.TON / TOF / TP (System.Timer.OnDelay / OffDelay /
Pulse); System.Serialization Serialize / Deserialize (+ Little / Big);
System.BitAccess GetBit / SetBit; System.Strings LengthOf; System.Math
Min / Max / Abs ...; Siemens.Simatic.Communication.OUC Connect / Disconnect
/ Reset / TcpSend / TcpReceive with ConnectionConfiguration and IPv4, on
real non-blocking sockets.

Faithful where it matters for logic: every value keeps its declared type -
a BYTE stays 8 bits (NOT, shifts and wrap-around), signed integers wrap,
integer division truncates and MOD takes the dividend's sign (IEC), REAL is
rounded to 32-bit float after every operation and assignment; an index
outside an array's bounds is an error, as on the PLC.

Not a compiler: no references or pointers (REF_TO, ^), PROPERTY, ACTION,
CONFIGURATION / TASK (the runner here is the task), multi-dimensional
arrays, date and time-of-day types; anything else unknown is an StError
naming the line - never silently skipped. It checks logic, not that the
code compiles: `apax build` / `apax test` remain the final word, and the
AX compiler's own llvm target (apax.yml targets) runs the real thing.
"""
from __future__ import annotations

import math
import os
import re
import struct
import sys
import time
from dataclasses import dataclass, field
from typing import Any, Dict, List, Optional


if os.path.dirname(os.path.abspath(__file__)) not in sys.path:      # st_sim_libs.py sits beside it
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))


class StError(Exception):
    pass


# -- types -------------------------------------------------------------------------------

INT_TYPES = {  # name: (bits, signed)
    "SINT": (8, True), "INT": (16, True), "DINT": (32, True), "LINT": (64, True),
    "USINT": (8, False), "UINT": (16, False), "UDINT": (32, False), "ULINT": (64, False),
    "BYTE": (8, False), "WORD": (16, False), "DWORD": (32, False), "LWORD": (64, False),
}
BIT_STRINGS = {"BYTE", "WORD", "DWORD", "LWORD"}
REAL_TYPES = {"REAL", "LREAL"}
TIME_TYPES = {"TIME", "LTIME"}            # held as nanoseconds
STRING_TYPES = {"STRING", "WSTRING"}
ELEMENTARY = set(INT_TYPES) | REAL_TYPES | TIME_TYPES | STRING_TYPES | {"BOOL", "CHAR", "WCHAR"}


def f32(x: float) -> float:
    return struct.unpack("<f", struct.pack("<f", x))[0]


def coerce(value, st_type: str):
    """A Python value as `st_type` holds it."""
    if st_type == "BOOL":
        return bool(value)
    if st_type in INT_TYPES:
        bits, signed = INT_TYPES[st_type]
        v = int(math.trunc(value)) if isinstance(value, float) else int(value)
        v &= (1 << bits) - 1
        if signed and v >= 1 << (bits - 1):
            v -= 1 << bits
        return v
    if st_type == "REAL":
        return f32(float(value))
    if st_type == "LREAL":
        return float(value)
    if st_type in TIME_TYPES:
        return int(value)
    if st_type in STRING_TYPES or st_type in ("CHAR", "WCHAR"):
        if not isinstance(value, str):
            raise StError(f"{value!r} is not a {st_type}")
        return value
    if st_type in ("ANY_INT", "ANY_REAL", "ANY", "ENUM"):
        return value
    raise StError(f"type {st_type} is not supported")


def default(st_type: str):
    if st_type == "BOOL":
        return False
    if st_type in REAL_TYPES:
        return 0.0
    if st_type in STRING_TYPES or st_type in ("CHAR", "WCHAR"):
        return ""
    return 0


@dataclass
class TV:
    """A typed value: what an expression gives."""
    value: Any
    type: Any


class Members:
    """Named members (a STRUCT, a CLASS / FB / PROGRAM instance, a library
    block): `types` and `vars` by upper-case name; assignment copies STRUCTs
    and ARRAYs into the member, as := does."""
    label = "?"
    ALIASES: Dict[str, str] = {}

    def _key(self, name: str) -> str:
        key = name.upper()
        return self.ALIASES.get(key, key)

    def __getitem__(self, name: str):
        key = self._key(name)
        if key in self.vars:
            return self.vars[key]
        consts = getattr(self, "consts", None)
        if consts and key in consts:
            return consts[key]
        raise StError(f"{self.label} has no member {name}")

    def __setitem__(self, name: str, value):
        key = self._key(name)
        if key not in self.vars:
            raise StError(f"cannot assign {self.label}.{name}")
        put(self.vars, self.types, key, value)

    def has(self, name: str) -> bool:
        key = self._key(name)
        return key in self.vars or key in (getattr(self, "consts", None) or {})

    def type_of(self, name: str):
        return self.types[self._key(name)]


def put(store: dict, types: dict, key: str, value):
    """store[key] := value: ARRAYs and STRUCTs are copied into the variable,
    elementary values take its type, an interface variable holds the instance."""
    current = store.get(key)
    if isinstance(current, (Array, Struct)):
        current.copy_from(value)
        return
    st_type = types[key]
    store[key] = coerce(value, st_type) if isinstance(st_type, str) else value


class Array:
    """An ARRAY[lower..upper] OF elem (also what an ARRAY[*] parameter refers to)."""

    def __init__(self, elem, lower: int, values: List[Any]):
        self.elem, self.lower, self.values = elem, lower, values

    @property
    def upper(self) -> int:
        return self.lower + len(self.values) - 1

    def _i(self, index: int) -> int:
        if not self.lower <= index <= self.upper:
            raise StError(f"index {index} outside [{self.lower}..{self.upper}]")
        return index - self.lower

    def __getitem__(self, index):
        return self.values[self._i(index)]

    def __setitem__(self, index, value):
        i = self._i(index)
        current = self.values[i]
        if isinstance(current, (Array, Struct)):
            current.copy_from(value)
        else:
            self.values[i] = coerce(value, self.elem) if isinstance(self.elem, str) else value

    def __len__(self):
        return len(self.values)

    def copy_from(self, other):
        if not isinstance(other, Array) or len(other.values) != len(self.values):
            raise StError(f"cannot assign {other!r} to {self!r}: not an array of the same size")
        if other is self:
            return
        for i, v in enumerate(other.values):
            current = self.values[i]
            if isinstance(current, (Array, Struct)):
                current.copy_from(v)
            else:
                self.values[i] = coerce(v, self.elem) if isinstance(self.elem, str) else v

    def __repr__(self):
        shown = self.values if len(self.values) <= 16 else self.values[:16] + ["..."]
        return f"ARRAY[{self.lower}..{self.upper}] OF {self.elem} {shown}"


def array(elem: str, values, lower: int = 0) -> Array:
    """An ST array for a test: st_sim.array("BYTE", [0x01, 0x80])."""
    return Array(elem, lower, [coerce(v, elem) for v in values])


class Struct(Members):
    """A STRUCT value."""

    def __init__(self, type_name: str, types: Dict[str, Any], values: Dict[str, Any]):
        self.type_name, self.types, self.vars = type_name, types, values
        self.label = type_name

    def copy_from(self, other):
        if not isinstance(other, Struct) or other.type_name != self.type_name:
            raise StError(f"cannot assign {getattr(other, 'label', other)!r} to a {self.type_name}")
        if other is self:
            return
        for key, value in other.vars.items():
            put(self.vars, self.types, key, value)

    def to_dict(self):
        def plain(v):
            if isinstance(v, Struct):
                return v.to_dict()
            if isinstance(v, Array):
                return [plain(x) for x in v.values]
            return v
        return {k: plain(v) for k, v in self.vars.items()}

    def __repr__(self):
        return f"{self.type_name}{self.to_dict()}"


# -- lexer -------------------------------------------------------------------------------

TOKEN = re.compile(r"""
    (?P<ws>\s+) | (?P<line>//[^\n]*) | (?P<block>\(\*.*?\*\)|/\*.*?\*/) | (?P<pragma>\{[^}]*\})
  | (?P<time>(?:LTIME|TIME|LT|T)\#-?[0-9][0-9A-Za-z_.]*)
  | (?P<typed>[A-Za-z_][A-Za-z0-9_]*\#(?:-?\d+\#[0-9A-Fa-f_]+|-?[0-9_]+(?:\.[0-9_]+)?(?:[eE][-+]?\d+)?|TRUE|FALSE)(?![A-Za-z0-9_]))
  | (?P<enum>[A-Za-z_][A-Za-z0-9_]*\#[A-Za-z_][A-Za-z0-9_]*)
  | (?P<real>\d[\d_]*\.\d[\d_]*(?:[eE][-+]?\d+)?) | (?P<based>\d+\#[0-9A-Fa-f_]+) | (?P<int>\d[\d_]*)
  | (?P<addr>%[IQM][XBWDL]?\d+(?:\.\d+)?)
  | (?P<str>'(?:\$.|[^'$])*') | (?P<wstr>"(?:\$.|[^"$])*")
  | (?P<op>:=|<>|<=|>=|\.\.|=>|\*\*|&&|\|\||[-+*/=<>()\[\],;:.^&|])
  | (?P<id>[A-Za-z_][A-Za-z0-9_]*)
""", re.X | re.S | re.I)


@dataclass
class Tok:
    kind: str
    text: str
    line: int
    pragmas: List[str] = field(default_factory=list)    # {TestFixture}, {test}, ... just before it


def tokenize(text: str) -> List[Tok]:
    out, pos, line, pragmas = [], 0, 1, []
    while pos < len(text):
        m = TOKEN.match(text, pos)
        if not m:
            raise StError(f"line {line}: cannot read {text[pos:pos + 20]!r}")
        kind = m.lastgroup
        if kind == "pragma":
            pragmas.append(m.group()[1:-1].strip().upper())
        elif kind not in ("ws", "line", "block"):
            out.append(Tok(kind, m.group(), line, pragmas))
            pragmas = []
        line += m.group().count("\n")
        pos = m.end()
    out.append(Tok("eof", "", line))
    return out


TIME_UNITS = {"D": 86_400e9, "H": 3_600e9, "M": 60e9, "S": 1e9, "MS": 1e6, "US": 1e3, "NS": 1.0}


def time_literal(text: str) -> TV:
    prefix, _, rest = text.partition("#")
    st_type = "LTIME" if prefix.upper().startswith("LT") else "TIME"
    rest = rest.upper().replace("_", "")
    sign = -1 if rest.startswith("-") else 1
    rest = rest.lstrip("-")
    parts = re.findall(r"(\d+(?:\.\d+)?)(MS|US|NS|D|H|M|S)", rest)
    if not parts or "".join(n + u for n, u in parts) != rest:
        raise StError(f"cannot read the time {text!r}")
    return TV(sign * int(round(sum(float(n) * TIME_UNITS[u] for n, u in parts))), st_type)


def string_literal(text: str) -> str:
    body = text[1:-1]
    escapes = {"$": "$", "'": "'", '"': '"', "N": "\n", "L": "\n", "R": "\r", "T": "\t", "P": "\f"}
    out, i = [], 0
    while i < len(body):
        c = body[i]
        if c == "$" and i + 1 < len(body):
            nxt = body[i + 1].upper()
            if nxt in escapes:
                out.append(escapes[nxt])
                i += 2
                continue
            if re.match(r"[0-9A-Fa-f]{2}", body[i + 1:i + 3]):
                out.append(chr(int(body[i + 1:i + 3], 16)))
                i += 3
                continue
        out.append(c)
        i += 1
    return "".join(out)


def literal(tok: Tok) -> TV:
    if tok.kind == "time":
        return time_literal(tok.text)
    if tok.kind in ("str", "wstr"):
        return TV(string_literal(tok.text), "STRING" if tok.kind == "str" else "WSTRING")
    if tok.kind == "enum":
        type_name, _, member = tok.text.partition("#")
        return TV(f"{type_name.split('.')[-1]}#{member}".upper(), "ENUM")
    text = tok.text.replace("_", "") if tok.kind != "typed" else tok.text
    if tok.kind == "int":
        return TV(int(text), "ANY_INT")
    if tok.kind == "real":
        return TV(float(text), "ANY_REAL")
    if tok.kind == "based":
        base, digits = text.split("#")
        return TV(int(digits, int(base)), "ANY_INT")
    type_name, _, rest = tok.text.partition("#")
    type_name = type_name.upper()
    rest = rest.replace("_", "")
    if rest.upper() in ("TRUE", "FALSE"):
        return TV(rest.upper() == "TRUE", "BOOL")
    if type_name not in INT_TYPES and type_name not in REAL_TYPES and type_name != "BOOL":
        raise StError(f"line {tok.line}: typed literal {tok.text!r} is not supported")
    if "#" in rest:
        base, digits = rest.split("#")
        neg = base.startswith("-")
        value = int(digits, int(base.lstrip("-")))
        return TV(coerce(-value if neg else value, type_name), type_name)
    if type_name == "BOOL":
        return TV(int(rest) != 0, "BOOL")
    value = float(rest) if type_name in REAL_TYPES else int(float(rest)) if "." in rest or "e" in rest.lower() else int(rest)
    return TV(coerce(value, type_name), type_name)


# -- parser ------------------------------------------------------------------------------

@dataclass
class VarDecl:
    name: str
    section: str          # VAR, VAR_INPUT, VAR_OUTPUT, VAR_IN_OUT, VAR_TEMP, VAR CONSTANT
    type: Any             # str, ("ARRAY", lower_expr, upper_expr | None, elem), ("NAMED", name)
    init: Any = None      # expression node, or ("ARRAY_INIT", [nodes])
    line: int = 0


@dataclass
class Pou:
    kind: str             # CLASS, METHOD, FUNCTION, FUNCTION_BLOCK, PROGRAM, INTERFACE
    name: str
    return_type: Any = None
    vars: List[VarDecl] = field(default_factory=list)
    body: List[Any] = field(default_factory=list)
    methods: Dict[str, "Pou"] = field(default_factory=dict)
    pragmas: List[str] = field(default_factory=list)
    extends: Optional[str] = None
    implements: List[str] = field(default_factory=list)
    owner: Optional["Pou"] = None      # a METHOD's class
    overloaded: List[Any] = field(default_factory=list)   # (earlier, later) methods of one name
    qualified: str = ""
    namespace: str = ""                # where it is declared, and the USINGs in force there
    usings: List[str] = field(default_factory=list)
    source: str = ""
    line: int = 0


@dataclass
class TypeDef:
    kind: str             # STRUCT, ENUM, ALIAS
    name: str
    fields: List[VarDecl] = field(default_factory=list)   # STRUCT
    members: List[str] = field(default_factory=list)      # ENUM
    values: List[Any] = field(default_factory=list)       # ENUM with named values: each member's expression
    alias: Any = None     # ALIAS: the type; ENUM: the base type
    init: Any = None
    namespace: str = ""
    usings: List[str] = field(default_factory=list)
    source: str = ""
    line: int = 0


SECTIONS = {"VAR", "VAR_INPUT", "VAR_OUTPUT", "VAR_IN_OUT", "VAR_TEMP", "VAR_STAT", "VAR_GLOBAL", "VAR_EXTERNAL"}
MODIFIERS = ("PUBLIC", "PRIVATE", "PROTECTED", "INTERNAL", "FINAL", "ABSTRACT", "OVERRIDE")


class Parser:
    def __init__(self, tokens: List[Tok], source: str):
        self.t, self.i, self.source = tokens, 0, source
        self.pous: List[Pou] = []
        self.types: List[TypeDef] = []
        self.configured: List[tuple] = []      # (program type, namespace, usings, line) a CONFIGURATION runs
        self.globals: List[tuple] = []         # (VarDecl, namespace, usings): a CONFIGURATION's VAR_GLOBAL

    # helpers
    def peek(self, k=0) -> Tok:
        return self.t[min(self.i + k, len(self.t) - 1)]

    def at(self, *words) -> bool:
        tok = self.peek()
        return tok.text.upper() in words if tok.kind in ("id", "op") else False

    def next(self) -> Tok:
        tok = self.t[self.i]
        self.i += 1
        return tok

    def expect(self, text: str) -> Tok:
        tok = self.next()
        if tok.text.upper() != text:
            self.fail(f"expected {text}, found {tok.text!r}", tok)
        return tok

    def fail(self, message: str, tok: Optional[Tok] = None):
        tok = tok or self.peek()
        raise StError(f"{self.source}:{tok.line}: {message}")

    def name(self) -> str:
        tok = self.next()
        if tok.kind != "id":
            self.fail(f"expected a name, found {tok.text!r}", tok)
        return tok.text

    def dotted(self) -> str:
        parts = [self.name()]
        while self.at("."):
            self.next()
            parts.append(self.name())
        return ".".join(parts)

    def names(self) -> List[str]:
        out = [self.dotted()]
        while self.at(","):
            self.next()
            out.append(self.dotted())
        return out

    def semicolon(self):
        if self.at(";"):
            self.next()

    # top level
    def program(self, namespace="", usings=None):
        usings = list(usings or [])                  # USINGs hold for the rest of the file / namespace
        while self.peek().kind != "eof" and not self.at("END_NAMESPACE"):
            word = self.peek().text.upper()
            line = self.peek().line
            if word == "USING":
                self.next()
                usings += self.names()
                self.expect(";")
            elif word == "NAMESPACE":
                self.next()
                while self.at(*MODIFIERS):
                    self.next()
                ns = self.dotted()
                self.program(f"{namespace}.{ns}" if namespace else ns, usings)
                self.expect("END_NAMESPACE")
            elif word in ("CLASS", "FUNCTION", "FUNCTION_BLOCK", "PROGRAM", "INTERFACE"):
                pou = {"CLASS": self.class_, "FUNCTION": self.function, "FUNCTION_BLOCK": self.function_block,
                       "PROGRAM": self.program_pou, "INTERFACE": self.interface}[word]()
                pou.qualified = f"{namespace}.{pou.name}" if namespace else pou.name
                for p in [pou] + list(pou.methods.values()):
                    p.namespace, p.usings, p.source = namespace, list(usings), self.source
                pou.line = line
                self.pous.append(pou)
            elif word == "TYPE":
                first = len(self.types)
                self.type_section(namespace)
                for td in self.types[first:]:
                    td.namespace, td.usings, td.source = namespace, list(usings), self.source
            elif word == "CONFIGURATION":                 # the runner is the task: only what it runs is kept
                while not self.at("END_CONFIGURATION"):
                    if self.peek().kind == "eof":
                        self.fail("unexpected end of file in CONFIGURATION")
                    if self.at("VAR_GLOBAL"):
                        self.globals += [(d, namespace, list(usings)) for d in self.var_block()]
                        continue
                    if self.at("PROGRAM"):                # PROGRAM P1 WITH Task : Type;
                        pline = self.next().line
                        while not self.at(":", ";") and self.peek().kind != "eof":
                            self.next()
                        if self.at(":"):
                            self.next()
                            self.configured.append((self.dotted(), namespace, list(usings), pline))
                        continue
                    self.next()
                self.next()
            else:
                self.fail(f"not supported here: {self.peek().text!r}")

    def modifiers(self):
        while self.at(*MODIFIERS):
            self.next()

    def class_(self) -> Pou:
        pragmas = self.expect("CLASS").pragmas
        self.modifiers()
        pou = Pou("CLASS", self.name(), pragmas=pragmas)
        self.heritage(pou)
        while not self.at("END_CLASS"):
            if self.peek().text.upper() in SECTIONS:
                pou.vars += self.var_block()
            elif self.at("METHOD"):
                self.add_method(pou, self.method())
            else:
                self.fail(f"not supported in a CLASS: {self.peek().text!r}")
        self.expect("END_CLASS")
        return pou

    def heritage(self, pou: Pou):
        while self.at("EXTENDS", "IMPLEMENTS"):
            word = self.next().text.upper()
            names = self.names()
            if word == "EXTENDS":
                if pou.kind == "INTERFACE":
                    pou.implements += names
                else:
                    pou.extends = names[0]
            else:
                pou.implements += names

    @staticmethod
    def add_method(pou: Pou, method: Pou):
        method.owner = pou
        key = method.name.upper()
        if key in pou.methods:                 # an overload: st_sim keeps the last (st_check reports it)
            pou.overloaded.append((pou.methods[key], method))
        pou.methods[key] = method

    def function_block(self) -> Pou:
        pragmas = self.expect("FUNCTION_BLOCK").pragmas
        self.modifiers()
        pou = Pou("FUNCTION_BLOCK", self.name(), pragmas=pragmas)
        self.heritage(pou)
        while not self.at("END_FUNCTION_BLOCK"):
            if self.peek().text.upper() in SECTIONS:
                pou.vars += self.var_block()
            elif self.at("METHOD"):
                self.add_method(pou, self.method())
            else:
                pou.body += self.statements({"METHOD", "END_FUNCTION_BLOCK"})
        self.expect("END_FUNCTION_BLOCK")
        return pou

    def program_pou(self) -> Pou:
        self.expect("PROGRAM")
        pou = Pou("PROGRAM", self.name())
        self.vars_and_body(pou, "END_PROGRAM")
        return pou

    def interface(self) -> Pou:
        self.expect("INTERFACE")
        self.modifiers()
        pou = Pou("INTERFACE", self.name())
        self.heritage(pou)
        while not self.at("END_INTERFACE"):
            if self.at("METHOD"):
                self.add_method(pou, self.method())
            else:
                self.fail(f"not supported in an INTERFACE: {self.peek().text!r}")
        self.expect("END_INTERFACE")
        return pou

    def method(self) -> Pou:
        pragmas = self.expect("METHOD").pragmas
        self.modifiers()
        pou = Pou("METHOD", self.name(), pragmas=pragmas)
        if self.at(":"):
            self.next()
            pou.return_type = self.type_()
        self.vars_and_body(pou, "END_METHOD")
        return pou

    def function(self) -> Pou:
        self.expect("FUNCTION")
        self.modifiers()
        pou = Pou("FUNCTION", self.name())
        if self.at(":"):
            self.next()
            pou.return_type = self.type_()
        self.vars_and_body(pou, "END_FUNCTION")
        return pou

    def vars_and_body(self, pou: Pou, end: str):
        while self.peek().text.upper() in SECTIONS:
            pou.vars += self.var_block()
        pou.body = self.statements({end})
        self.expect(end)

    def var_block(self) -> List[VarDecl]:
        section = self.next().text.upper()
        while self.at("PUBLIC", "PRIVATE", "PROTECTED", "INTERNAL", "CONSTANT", "RETAIN", "NON_RETAIN"):
            if self.next().text.upper() == "CONSTANT":
                section = "VAR CONSTANT"
        decls = self.declarations("END_VAR", section)
        self.expect("END_VAR")
        return decls

    def declarations(self, end: str, section: str) -> List[VarDecl]:
        decls = []
        while not self.at(end):
            constant = False
            if self.at("CONSTANT"):
                self.next()
                constant = True
            line = self.peek().line
            names = [self.name()]
            while self.at(","):
                self.next()
                names.append(self.name())
            if self.at("AT"):
                self.fail("AT addresses are not supported")
            self.expect(":")
            st_type = self.type_()
            init = None
            if self.at(":="):
                self.next()
                init = self.initializer()
            self.expect(";")
            decls += [VarDecl(n, "VAR CONSTANT" if constant else section, st_type, init, line) for n in names]
        return decls

    def initializer(self):
        if self.at("["):
            return self.array_init()
        if self.at("(") and self.peek(1).kind == "id" and self.peek(2).text == ":=":
            self.next()
            fields = []
            while not self.at(")"):
                fname = self.name()
                self.expect(":=")
                fields.append((fname, self.initializer()))
                if self.at(","):
                    self.next()
            self.expect(")")
            return ("STRUCT_INIT", fields)
        return self.expr()

    def type_(self):
        if self.at("ARRAY"):
            self.next()
            self.expect("[")
            if self.at("*"):
                self.next()
                lower = upper = None
            else:
                lower = self.expr()
                self.expect("..")
                upper = self.expr()
            if self.at(","):
                self.fail("multi-dimensional arrays are not supported")
            self.expect("]")
            self.expect("OF")
            return ("ARRAY", lower, upper, self.type_())
        if self.at("REF_TO", "POINTER", "REFERENCE"):
            self.fail("references and pointers are not supported")
        name = self.dotted()
        upper = name.upper()
        if upper in STRING_TYPES:
            if self.at("["):                      # STRING[80]: the length is not modelled
                self.next()
                self.expr()
                self.expect("]")
            return upper
        if upper in ELEMENTARY:
            return upper
        return ("NAMED", name)

    def type_section(self, namespace: str):
        self.expect("TYPE")
        self.modifiers()
        while not self.at("END_TYPE"):
            self.modifiers()
            tline = self.peek().line
            name = self.name()
            self.expect(":")
            qualified = f"{namespace}.{name}" if namespace else name
            if self.at("STRUCT"):
                self.next()
                fields = self.declarations("END_STRUCT", "FIELD")
                self.expect("END_STRUCT")
                self.types.append(TypeDef("STRUCT", qualified, fields=fields, line=tline))
            else:
                base = None
                if not self.at("(") and self.peek(1).text == "(":   # TYPE E : BYTE (A, B)
                    base = self.type_()
                if self.at("("):
                    self.next()
                    members, values = [], []
                    while not self.at(")"):
                        members.append(self.name())
                        value = None
                        if self.at(":="):
                            self.next()
                            value = self.expr()         # a data type with named values: a number
                        values.append(value)
                        if self.at(","):
                            self.next()
                    self.expect(")")
                    if self.peek().kind == "id" and self.peek().text.upper() in ELEMENTARY:
                        base = self.type_()
                    init = None
                    if self.at(":="):
                        self.next()
                        init = self.expr()
                    self.types.append(TypeDef("ENUM", qualified, members=members, alias=base, init=init,
                                              values=values if base is not None and all(
                                                  v is not None for v in values) else [],
                                              line=tline))
                else:
                    alias = self.type_()
                    init = None
                    if self.at(":="):
                        self.next()
                        init = self.initializer()
                    self.types.append(TypeDef("ALIAS", qualified, alias=alias, init=init, line=tline))
            self.semicolon()
        self.expect("END_TYPE")

    def array_init(self):
        self.expect("[")
        items = []
        while not self.at("]"):
            if self.peek().kind == "int" and self.peek(1).text == "(":
                count = int(self.next().text)
                self.expect("(")
                value = self.initializer()
                self.expect(")")
                items += [value] * count
            else:
                items.append(self.initializer())
            if self.at(","):
                self.next()
        self.expect("]")
        return ("ARRAY_INIT", items)

    # statements
    def statements(self, ends) -> List[Any]:
        out = []
        while not (self.peek().kind == "id" and self.peek().text.upper() in ends):
            if self.peek().kind == "eof":
                self.fail("unexpected end of file")
            out.append(self.statement())
        return out

    def statement(self):
        tok = self.peek()
        word = tok.text.upper() if tok.kind == "id" else None
        if tok.kind == "op" and tok.text == ";":
            self.next()
            return ("NOP",)
        if word == "IF":
            self.next()
            branches = []
            cond = self.expr()
            self.expect("THEN")
            branches.append((cond, self.statements({"ELSIF", "ELSE", "END_IF"})))
            while self.at("ELSIF"):
                self.next()
                cond = self.expr()
                self.expect("THEN")
                branches.append((cond, self.statements({"ELSIF", "ELSE", "END_IF"})))
            other = []
            if self.at("ELSE"):
                self.next()
                other = self.statements({"END_IF"})
            self.expect("END_IF")
            self.semicolon()
            return ("IF", branches, other, tok.line)
        if word == "CASE":
            return self.case()
        if word == "FOR":
            self.next()
            var = self.name()
            self.expect(":=")
            start = self.expr()
            self.expect("TO")
            stop = self.expr()
            step = None
            if self.at("BY"):
                self.next()
                step = self.expr()
            self.expect("DO")
            body = self.statements({"END_FOR"})
            self.expect("END_FOR")
            self.semicolon()
            return ("FOR", var, start, stop, step, body, tok.line)
        if word == "WHILE":
            self.next()
            cond = self.expr()
            self.expect("DO")
            body = self.statements({"END_WHILE"})
            self.expect("END_WHILE")
            self.semicolon()
            return ("WHILE", cond, body, tok.line)
        if word == "REPEAT":
            self.next()
            body = self.statements({"UNTIL"})
            self.expect("UNTIL")
            cond = self.expr()
            self.expect("END_REPEAT")
            self.semicolon()
            return ("REPEAT", body, cond, tok.line)
        if word in ("EXIT", "RETURN", "CONTINUE"):
            self.next()
            self.semicolon()
            return (word,)
        target = self.postfix()
        if self.at(":="):
            self.next()
            value = self.expr()
            self.semicolon()
            return ("ASSIGN", target, value, tok.line)
        if target[0] == "CALL":
            self.semicolon()
            return ("EXPR", target, tok.line)
        self.fail(f"not a statement: {tok.text!r}", tok)

    def case_label_ahead(self) -> bool:
        """Is the next thing a CASE label (`1, 3..5 :`), not a statement?"""
        j, depth = self.i, 0
        while True:
            tok = self.t[j]
            if tok.kind == "eof":
                return False
            if tok.kind == "op":
                if tok.text in ("(", "["):
                    depth += 1
                elif tok.text in (")", "]"):
                    depth -= 1
                elif depth == 0 and tok.text == ":":
                    return True
                elif tok.text in (";", ":="):
                    return False
            elif tok.kind == "id" and tok.text.upper() in ("ELSE", "END_CASE", "THEN", "DO"):
                return False
            j += 1

    def case(self):
        line = self.expect("CASE").line
        selector = self.expr()
        self.expect("OF")
        branches, other = [], []
        while not self.at("END_CASE", "ELSE"):
            labels = []
            while True:
                low = self.expr()
                if self.at(".."):
                    self.next()
                    labels.append((low, self.expr()))
                else:
                    labels.append((low, None))
                if self.at(","):
                    self.next()
                    continue
                break
            self.expect(":")
            body = []
            while not self.at("END_CASE", "ELSE") and not self.case_label_ahead():
                body.append(self.statement())
            branches.append((labels, body))
        if self.at("ELSE"):
            self.next()
            other = self.statements({"END_CASE"})
        self.expect("END_CASE")
        self.semicolon()
        return ("CASE", selector, branches, other, line)

    # expressions
    def expr(self):
        return self.binary(0)

    LEVELS = [("OR", "|", "||"), ("XOR",), ("AND", "&", "&&"), ("=", "<>"), ("<", ">", "<=", ">="), ("+", "-"),
              ("*", "/", "MOD"), ("**",)]

    def binary(self, level):
        if level == len(self.LEVELS):
            return self.unary()
        left = self.binary(level + 1)
        while self.peek().kind in ("op", "id") and self.peek().text.upper() in self.LEVELS[level]:
            op = self.next().text.upper()
            right = self.binary(level + 1)
            left = ("BIN", op, left, right)
        return left

    def unary(self):
        if self.at("NOT"):
            self.next()
            return ("NOT", self.unary())
        if self.at("-"):
            self.next()
            return ("NEG", self.unary())
        if self.at("+"):
            self.next()
            return self.unary()
        return self.postfix()

    def postfix(self):
        tok = self.next()
        if tok.kind in ("int", "real", "based", "typed", "time", "str", "wstr", "enum"):
            return ("LIT", literal(tok))
        if tok.kind == "op" and tok.text == "(":
            node = self.expr()
            self.expect(")")
            return node
        if tok.kind != "id":
            self.fail(f"unexpected {tok.text!r}", tok)
        if tok.text.upper() in ("TRUE", "FALSE"):
            return ("LIT", TV(tok.text.upper() == "TRUE", "BOOL"))
        node = ("NAME", tok.text)
        while True:
            if self.at("."):
                self.next()
                node = ("MEMBER", node, self.name())
            elif self.at("["):
                self.next()
                index = self.expr()
                if self.at(","):
                    self.fail("multi-dimensional arrays are not supported")
                self.expect("]")
                node = ("INDEX", node, index)
            elif self.at("^"):
                self.fail("dereferencing (^) is not supported")
            elif self.at("("):
                self.next()
                args = []
                while not self.at(")"):
                    if self.peek().kind == "id" and self.peek(1).text in (":=", "=>"):
                        arg_name = self.next().text
                        op = self.next().text
                        args.append((arg_name, self.expr(), op))
                    else:
                        args.append((None, self.expr(), None))
                    if self.at(","):
                        self.next()
                self.expect(")")
                node = ("CALL", node, args)
            else:
                return node


# -- runtime -----------------------------------------------------------------------------

class StAssert(AssertionError):
    """An AxUnit assertion that failed."""


class _Exit(Exception):
    pass


class _Continue(Exception):
    pass


class _Return(Exception):
    pass


class Ref:
    """Where a VAR_IN_OUT parameter points: a variable, a member, an array element."""

    def __init__(self, get, set_, st_type):
        self.get, self.set, self.type = get, set_, st_type


COMPOSITE = (Array, Struct, Members)

SIGNED_INTS = {t for t, (_bits, signed) in INT_TYPES.items() if signed}
INTEGERS = set(INT_TYPES) - BIT_STRINGS
BIT_AWARE = BIT_STRINGS | {"BOOL"}
NUMBERS = INTEGERS | REAL_TYPES | {"ANY_INT", "ANY_REAL"}


def operator_problem(op: str, a, b) -> Optional[str]:
    """Why AX does not define `a op b` (the operator table of the ST
    reference, st-docs 05_expressions), or None. Types not known (None, a
    STRUCT, ...) are not judged."""
    known = ELEMENTARY | {"ANY_INT", "ANY_REAL"}
    if not (isinstance(a, str) and isinstance(b, str) and a in known and b in known):
        return None
    message = f"The operation {op} is not defined for {a} as left operand and {b} as right operand."
    if op in ("AND", "&", "OR", "|", "XOR"):            # bit-aware: BOOL, BYTE, WORD, DWORD, LWORD
        ok = lambda t: t in BIT_AWARE or t == "ANY_INT"
        return None if ok(a) and ok(b) and not (a == "ANY_INT" and b == "ANY_INT") and \
            ((a == "BOOL") == (b == "BOOL")) else message
    if op in ("&&", "||"):
        return None if a == b == "BOOL" else message
    if op == "MOD":
        return None if a in INTEGERS | {"ANY_INT"} and b in INTEGERS | {"ANY_INT"} else message
    if op == "**":
        return None if a in REAL_TYPES | {"ANY_REAL"} and b in NUMBERS else message
    if op in ("+", "-"):                                 # numbers and durations, not bit strings
        magnitude = NUMBERS | TIME_TYPES
        if a in magnitude and b in magnitude and (a in TIME_TYPES) == (b in TIME_TYPES):
            return None
        return message
    if op in ("*", "/"):                                 # numbers; a duration first, then a number
        if a in NUMBERS and b in NUMBERS:
            return None
        if a in TIME_TYPES and b in NUMBERS:
            return None
        return message
    if op in ("<", ">", "<=", ">="):
        return None if (a in NUMBERS | TIME_TYPES | BIT_STRINGS) == (b in NUMBERS | TIME_TYPES | BIT_STRINGS) \
            and a != "BOOL" and b != "BOOL" else message
    return None


def _common(a: TV, b: TV) -> str:
    if a.type in REAL_TYPES or b.type in REAL_TYPES:
        return "LREAL" if "LREAL" in (a.type, b.type) else "REAL"
    if a.type == "ANY_REAL" or b.type == "ANY_REAL":
        return "REAL"
    if a.type in TIME_TYPES or b.type in TIME_TYPES:
        return "LTIME" if "LTIME" in (a.type, b.type) else "TIME"
    if a.type == "ANY_INT" and b.type in INT_TYPES:
        return b.type
    if b.type == "ANY_INT" and a.type in INT_TYPES:
        return a.type
    if a.type in INT_TYPES and b.type in INT_TYPES:
        return a.type if INT_TYPES[a.type][0] >= INT_TYPES[b.type][0] else b.type
    if a.type == "BOOL" and b.type == "BOOL":
        return "BOOL"
    return a.type if a.type != "ANY_INT" else b.type


class Instance(Members):
    """A CLASS, FUNCTION_BLOCK or PROGRAM instance: its variables, its methods."""

    def __init__(self, program: "Program", pou: Pou, qualified: str):
        self.program, self.pou, self.qualified = program, pou, qualified
        self.label = qualified
        self.chain = program.class_chain(pou)              # base classes first
        self.methods: Dict[str, Pou] = {}
        for cls in self.chain:
            self.methods.update(cls.methods)
        self.vars: Dict[str, Any] = {}
        self.types: Dict[str, Any] = {}
        self.consts: Dict[str, Any] = {}
        decls = [d for cls in self.chain for d in cls.vars]
        scope = Scope(program, self, {}, {})
        for decl in decls:                                 # constants first: array bounds use them
            if decl.section == "VAR CONSTANT":
                self.types[decl.name.upper()] = program.resolve(decl.type)
                self.consts[decl.name.upper()] = program.make(decl.type, decl.init, scope)
        members = {"VAR", "VAR_STAT"} | ({"VAR_INPUT", "VAR_OUTPUT"} if pou.kind in ("FUNCTION_BLOCK", "PROGRAM")
                                         else set())
        for decl in decls:
            if decl.section in members:
                self.types[decl.name.upper()] = program.resolve(decl.type)
                self.vars[decl.name.upper()] = program.make(decl.type, decl.init, scope)
            elif decl.section == "VAR_EXTERNAL":
                if program.globals is None or not program.globals.has(decl.name):
                    raise StError(f"{qualified}: VAR_EXTERNAL {decl.name}: no CONFIGURATION declares it "
                                  f"VAR_GLOBAL (load the file with the CONFIGURATION)")
            elif decl.section == "VAR_GLOBAL" or (decl.section == "VAR_IN_OUT" and pou.kind != "METHOD"):
                raise StError(f"{qualified}: {decl.section} {decl.name} is not supported")
        # a FUNCTION_BLOCK / PROGRAM body runs with its VAR_TEMP fresh every call
        self.body_pou = Pou("BODY", pou.name, vars=[d for d in pou.vars if d.section == "VAR_TEMP"],
                            body=pou.body, owner=pou)

    def call(self, method: str, **args):
        pou = self.methods.get(method.upper())
        if pou is None:
            raise StError(f"{self.qualified} has no method {method}")
        return self.program.invoke(pou, self, {k: _as_arg(v) for k, v in args.items()})

    def cycle(self):
        """One run of a PROGRAM's (or FUNCTION_BLOCK's) body: one PLC scan."""
        self.program.invoke(self.body_pou, self, {})

    def implements(self, interface: str) -> bool:
        target = self.program.lookup(interface)
        names = [i for cls in self.chain for i in cls.implements]
        seen = set()
        while names:
            name = names.pop()
            found = self.program.lookup(name)
            if found == target:
                return True
            if found and found[0] == "POU" and found[1] not in seen:
                seen.add(found[1])
                names += self.program.pous[found[1]][0].implements
        return False

    def __repr__(self):
        return f"<{self.qualified}>"


def _as_arg(value):
    if isinstance(value, (Ref, TV)) or isinstance(value, COMPOSITE):
        return value
    if isinstance(value, bool):
        return TV(value, "BOOL")
    if isinstance(value, float):
        return TV(value, "ANY_REAL")
    if isinstance(value, str):
        return TV(value, "STRING")
    return TV(value, "ANY_INT")


class Scope:
    def __init__(self, program, instance: Optional[Instance], local: Dict[str, Any], types: Dict[str, Any],
                 refs: Optional[Dict[str, Ref]] = None, pou: Optional[Pou] = None):
        self.program, self.instance, self.local, self.types = program, instance, local, types
        self.refs = refs if refs is not None else {}
        self.pou = pou

    def _globals(self):
        g = self.program.globals if self.program is not None else None
        return g if g is not None and self.instance is not None and self.instance.pou.kind == "PROGRAM" else None

    def has(self, name: str) -> bool:
        key = name.upper()
        g = self._globals()
        return (key in self.refs or key in self.local or key in ("THIS", "SUPER")
                or (self.instance is not None and self.instance.has(key)) or (g is not None and g.has(key)))

    def lookup_type(self, name: str):
        key = name.upper()
        if key in self.refs:
            return self.refs[key].type
        if key in self.types:
            return self.types[key]
        if self.instance is not None and key in self.instance.types:
            return self.instance.types[key]
        g = self._globals()
        if g is not None and g.has(key):
            return g.types[key]
        raise StError(f"unknown variable {name}")

    def get(self, name: str):
        key = name.upper()
        if key in self.refs:
            return self.refs[key].get()
        if key in self.local:
            return self.local[key]
        if self.instance is not None:
            if key in self.instance.vars:
                return self.instance.vars[key]
            if key in self.instance.consts:
                return self.instance.consts[key]
        if key == "THIS" and self.instance is not None:
            return self.instance
        g = self._globals()
        if g is not None and g.has(key):
            return g[key]
        raise StError(f"unknown variable {name}")

    def set(self, name: str, value):
        key = name.upper()
        if key in self.refs:
            ref = self.refs[key]
            ref.set(coerce(value, ref.type) if isinstance(ref.type, str) else value)
        elif key in self.local:
            put(self.local, self.types, key, value)
        elif self.instance is not None and key in self.instance.vars:
            put(self.instance.vars, self.instance.types, key, value)
        elif self._globals() is not None and self._globals().has(key):
            self._globals()[key] = value
        else:
            raise StError(f"cannot assign to {name}")


_NOT_VAR = object()


class Program:
    """Every POU and type of the loaded files, the library blocks, the PLC's
    clock (`clock_ns`: virtual time, advanced by whoever runs the scans) and
    its open connections (`ouc`)."""

    def __init__(self, pous: Dict[str, List[Pou]], types: Dict[str, TypeDef]):
        self.pous, self.types = pous, types
        import st_sim_libs                                      # the library blocks and functions
        self.libs = st_sim_libs
        self.natives: Dict[str, Any] = dict(st_sim_libs.NATIVE_BLOCKS)
        self.overrides: Dict[str, Any] = {}                     # qualified FUNCTION -> Python
        self.clock_ns = 0
        self.ouc = st_sim_libs.OucRuntime()
        self._lookup_cache: Dict[str, Any] = {}

    # names
    def lookup(self, name: str, context: Optional["Pou"] = None):
        """("POU", key) / ("TYPE", key) / ("NATIVE", key) for a name - full,
        or its end after a namespace - ignoring case; None if unknown. A short
        name declared in several namespaces is resolved as AX does from where
        it is used (`context`: the calling POU): its own namespace and the
        ones enclosing it, then its USINGs."""
        upper = name.upper()
        if upper in self._lookup_cache:
            return self._lookup_cache[upper]
        hits = []
        for kind, table in (("POU", self.pous), ("TYPE", self.types), ("NATIVE", self.natives)):
            for key in table:
                k = key.upper()
                if k == upper:
                    hits = [(kind, key)]
                    break
                if k.endswith("." + upper):
                    hits.append((kind, key))
            else:
                continue
            break
        if len(hits) > 1:
            # the loaded sources before the library blocks of the same short name
            # (System.Timer.OnDelay vs AxDev.Schedule.OnDelay): which one a file
            # means is its USINGs' business, which st_check / the compiler check
            own = [h for h in hits if h[0] != "NATIVE"]
            if len(own) == 1:
                hits = own
        if len(hits) > 1 and context is not None:
            visible = self._visible_namespaces(context)
            near = [h for h in hits if h[1].rsplit(".", 1)[0].upper() in visible] if visible else []
            if len(near) == 1:
                return near[0]                      # not cached: another caller may see another one
        if len(hits) > 1:
            raise StError(f"{name} is ambiguous: {', '.join(k for _t, k in hits)}")
        found = hits[0] if hits else None
        self._lookup_cache[upper] = found
        return found

    @property
    def globals(self) -> Optional["Struct"]:
        """The CONFIGURATIONs' VAR_GLOBAL variables (made on first use), or None."""
        if not getattr(self, "global_decls", None):
            return None
        if getattr(self, "_globals", None) is None:
            types, values = {}, {}
            self._globals = Struct("VAR_GLOBAL", types, values)
            for decl, _ns, _usings, _source in self.global_decls:
                types[decl.name.upper()] = self.resolve(decl.type)
                values[decl.name.upper()] = self.make(decl.type, decl.init)
        return self._globals

    def named_value(self, literal_value: str) -> Optional[TV]:
        """TYPE#MEMBER of a data type with named values (TYPE Status : WORD
        (Ok := WORD#0, ...)): the member's number, typed; None for a plain
        enumeration, whose values are symbols."""
        table = getattr(self, "_named_values", None)
        if table is None:
            table = {}
            for td in self.types.values():
                if td.kind != "ENUM" or not td.values:
                    continue
                short = td.name.split(".")[-1].upper()
                for member, expr in zip(td.members, td.values):
                    v = self.evaluate(expr, Scope(self, None, {}, {}))
                    table[f"{short}#{member.upper()}"] = TV(coerce(v.value, td.alias), td.alias)
            self._named_values = table
        return table.get(literal_value)

    @staticmethod
    def _visible_namespaces(pou: "Pou") -> set:
        """The namespaces whose names a POU sees unqualified: its own and
        those enclosing it, and its USINGs."""
        out, ns = set(), (pou.namespace or "")
        while ns:
            out.add(ns.upper())
            ns = ns.rsplit(".", 1)[0] if "." in ns else ""
        out.update(u.upper() for u in (pou.usings or []))
        return out

    def find(self, name: str, context: Optional["Pou"] = None) -> Optional[str]:
        """A POU by its full or short name (ignoring case), seen from `context`."""
        found = self.lookup(name, context)
        return found[1] if found and found[0] == "POU" else None

    def pou(self, name: str) -> Optional[Pou]:
        key = self.find(name)
        return self.pous[key][0] if key else None

    def class_chain(self, pou: Pou) -> List[Pou]:
        chain = [pou]
        while chain[0].extends:
            base = self.pou(chain[0].extends)
            if base is None:
                raise StError(f"{pou.name} EXTENDS unknown {chain[0].extends}")
            if base in chain:
                raise StError(f"{pou.name}: EXTENDS loop")
            chain.insert(0, base)
        return chain

    def new(self, class_name: str) -> Instance:
        key = self.find(class_name)
        if key is None or self.pous[key][0].kind not in ("CLASS", "FUNCTION_BLOCK", "PROGRAM"):
            raise StError(f"no CLASS, FUNCTION_BLOCK or PROGRAM {class_name}")
        return Instance(self, self.pous[key][0], key)

    def function(self, name: str, **args):
        key = self.find(name)
        if key is None or self.pous[key][0].kind != "FUNCTION":
            raise StError(f"no FUNCTION {name}")
        return self.invoke(self.pous[key][0], None, {k: _as_arg(v) for k, v in args.items()})

    # types and values
    def resolve(self, st_type):
        """The type a variable stores: an alias to an elementary type is that
        type, an enum is ENUM; STRUCT / class / interface types stay named."""
        if isinstance(st_type, tuple) and st_type[0] == "NAMED":
            found = self.lookup(st_type[1])
            if found is None:
                raise StError(f"unknown type {st_type[1]}")
            if found[0] == "TYPE":
                td = self.types[found[1]]
                if td.kind == "ALIAS":
                    return self.resolve(td.alias)
                if td.kind == "ENUM":
                    return td.alias if td.values and isinstance(td.alias, str) else "ENUM"
        return st_type

    def make(self, st_type, init=None, scope: Optional[Scope] = None):
        """A new variable's value."""
        scope = scope or Scope(self, None, {}, {})
        if isinstance(st_type, str):
            if init is None:
                return default(st_type)
            return coerce(self.evaluate(init, scope).value, st_type)
        if st_type[0] == "ARRAY":
            _a, lower, upper, elem = st_type
            if lower is None:
                raise StError("ARRAY[*] only as a VAR_IN_OUT parameter")
            lo, hi = self.evaluate(lower, scope).value, self.evaluate(upper, scope).value
            stored = self.resolve(elem)
            arr = Array(stored, lo, [self.make(elem, None, scope) for _ in range(hi - lo + 1)])
            if init is not None:
                if init[0] != "ARRAY_INIT":
                    raise StError("an ARRAY is initialized with [ ... ]")
                if len(init[1]) > len(arr.values):
                    raise StError(f"{len(init[1])} initial values for an ARRAY of {len(arr.values)}")
                for i, item in enumerate(init[1]):
                    arr[lo + i] = self.make(elem, item, scope) if not isinstance(stored, str) else \
                        self.evaluate(item, scope).value
            return arr
        if st_type[0] == "NAMED":
            found = self.lookup(st_type[1])
            if found is None:
                raise StError(f"unknown type {st_type[1]}")
            kind, key = found
            if kind == "TYPE":
                td = self.types[key]
                if td.kind == "ALIAS":
                    return self.make(td.alias, init if init is not None else td.init, scope)
                if td.kind == "ENUM":
                    if init is None and td.init is not None:
                        init = td.init
                    member = td.members[0] if init is None else init[1] if init[0] == "NAME" else None
                    if member is not None:                 # TYPE E : (A, B) := A
                        literal_value = f"{td.name.split('.')[-1]}#{member}".upper()
                        if td.values:
                            return self.named_value(literal_value).value
                        return literal_value
                    return self.evaluate(init, scope).value
                fscope = Scope(self, None, {}, {})
                types, values = {}, {}
                for f in td.fields:
                    types[f.name.upper()] = self.resolve(f.type)
                    values[f.name.upper()] = self.make(f.type, f.init, fscope)
                value = Struct(key, types, values)
                if init is not None:
                    if init[0] != "STRUCT_INIT":
                        raise StError(f"a {key} is initialized with (field := value, ...)")
                    for fname, item in init[1]:
                        ftype = next((f.type for f in td.fields if f.name.upper() == fname.upper()), None)
                        if ftype is None:
                            raise StError(f"{key} has no field {fname}")
                        value[fname] = self.make(ftype, item, scope)
                return value
            if kind == "NATIVE":
                return self.natives[key](self)
            pou = self.pous[key][0]
            if pou.kind == "INTERFACE":
                return None                                    # NULL until an instance is assigned
            if pou.kind in ("CLASS", "FUNCTION_BLOCK"):
                return Instance(self, pou, key)
            raise StError(f"{st_type[1]} is not a type")
        raise StError(f"type {st_type} is not supported")

    def invoke(self, pou: Pou, instance: Optional[Instance], args: Dict[str, Any], outputs=None, caller=None):
        local, types, refs = {}, {}, {}
        scope = Scope(self, instance, local, types, refs, pou)
        params = {d.name.upper(): d for d in pou.vars if d.section in ("VAR_INPUT", "VAR_IN_OUT", "VAR_OUTPUT")}
        given = {k.upper() for k in args}
        for decl in pou.vars:
            key = decl.name.upper()
            if decl.section == "VAR_IN_OUT":
                if key not in given:
                    raise StError(f"{pou.name}: VAR_IN_OUT {decl.name} not given")
                continue
            if decl.section == "VAR CONSTANT" and pou.kind != "BODY":
                types[key] = self.resolve(decl.type)
                local[key] = self.make(decl.type, decl.init, scope)
                continue
            types[key] = self.resolve(decl.type)
            local[key] = self.make(decl.type, decl.init, scope)
        for name, value in args.items():
            key = name.upper()
            decl = params.get(key)
            if decl is None:
                raise StError(f"{pou.name} has no parameter {name}")
            if decl.section == "VAR_IN_OUT":
                if isinstance(value, Ref):
                    refs[key] = value
                elif isinstance(value, COMPOSITE):
                    local[key], types[key] = value, self.resolve(decl.type)   # the caller's own variable
                else:
                    stored = self.resolve(decl.type)                           # a test's literal
                    holder = {"v": coerce(value.value, stored)}
                    refs[key] = Ref(lambda h=holder: h["v"], lambda v, h=holder: h.__setitem__("v", v), stored)
            else:
                put(local, types, key, value.value if isinstance(value, TV) else value)
        if pou.return_type is not None:
            types[pou.name.upper()] = self.resolve(pou.return_type)
            local[pou.name.upper()] = self.make(pou.return_type)
        try:
            self.run(pou.body, scope)
        except _Return:
            pass
        for key, target in outputs or ():
            self.assign(target, TV(local[key], types[key]), caller)
        return local.get(pou.name.upper()) if pou.return_type is not None else None

    # statements
    def run(self, body, scope: Scope):
        for stmt in body:
            kind = stmt[0]
            if kind == "ASSIGN":
                self.assign(stmt[1], self.evaluate(stmt[2], scope), scope)
            elif kind == "EXPR":
                self.evaluate(stmt[1], scope)
            elif kind == "IF":
                for cond, branch in stmt[1]:
                    if self.truth(self.evaluate(cond, scope)):
                        self.run(branch, scope)
                        break
                else:
                    self.run(stmt[2], scope)
            elif kind == "CASE":
                self.case(stmt, scope)
            elif kind == "FOR":
                _k, var, start, stop, step, loop, _line = stmt
                value = self.evaluate(start, scope).value
                step_v = self.evaluate(step, scope).value if step is not None else 1
                if step_v == 0:
                    raise StError("FOR BY 0")
                stop_v = self.evaluate(stop, scope).value      # the final value: once, before the loop
                scope.set(var, value)
                try:
                    while True:
                        current = scope.get(var)
                        if (step_v > 0 and current > stop_v) or (step_v < 0 and current < stop_v):
                            break
                        try:
                            self.run(loop, scope)
                        except _Continue:
                            pass
                        nxt = scope.get(var) + step_v
                        scope.set(var, nxt)
                        if scope.get(var) != nxt:          # the counter wrapped: the loop is over
                            break
                except _Exit:
                    pass
            elif kind == "WHILE":
                try:
                    guard = 0
                    while self.truth(self.evaluate(stmt[1], scope)):
                        try:
                            self.run(stmt[2], scope)
                        except _Continue:
                            pass
                        guard += 1
                        if guard > 1_000_000:
                            raise StError(f"line {stmt[3]}: WHILE runs away")
                except _Exit:
                    pass
            elif kind == "REPEAT":
                try:
                    guard = 0
                    while True:
                        try:
                            self.run(stmt[1], scope)
                        except _Continue:
                            pass
                        if self.truth(self.evaluate(stmt[2], scope)):
                            break
                        guard += 1
                        if guard > 1_000_000:
                            raise StError(f"line {stmt[3]}: REPEAT runs away")
                except _Exit:
                    pass
            elif kind == "EXIT":
                raise _Exit()
            elif kind == "CONTINUE":
                raise _Continue()
            elif kind == "RETURN":
                raise _Return()
            elif kind == "NOP":
                pass
            else:
                raise StError(f"statement {kind} is not supported")

    def case(self, stmt, scope: Scope):
        _k, selector, branches, other, _line = stmt
        value = self.evaluate(selector, scope).value
        for labels, body in branches:
            for low, high in labels:
                lo = self.case_label(low, scope)
                if high is None:
                    hit = value == lo
                else:
                    hit = lo <= value <= self.case_label(high, scope)
                if hit:
                    self.run(body, scope)
                    return
        self.run(other, scope)

    def case_label(self, node, scope: Scope):
        if node[0] == "NAME" and not scope.has(node[1]):
            found = self.lookup(node[1])            # an enum member written without its type
            if found is None:
                raise StError(f"unknown CASE label {node[1]}")
        return self.evaluate(node, scope).value

    @staticmethod
    def truth(tv: TV) -> bool:
        if tv.type != "BOOL":
            raise StError(f"a condition must be BOOL, not {tv.type}")
        return bool(tv.value)

    def assign(self, target, tv: TV, scope: Scope):
        kind = target[0]
        if kind == "NAME":
            scope.set(target[1], tv.value)
        elif kind == "INDEX":
            arr = self.evaluate(target[1], scope).value
            if not isinstance(arr, Array):
                raise StError(f"{target[1]} is not an array")
            arr[self.evaluate(target[2], scope).value] = tv.value
        elif kind == "MEMBER":
            owner = self.evaluate(target[1], scope).value
            if not isinstance(owner, Members):
                raise StError(f"cannot assign a member of {target[1]}")
            owner[target[2]] = tv.value
        else:
            raise StError(f"cannot assign to {target}")

    def ref(self, node, scope: Scope):
        """A VAR_IN_OUT argument: the variable itself (ARRAY, STRUCT, instance)
        or a Ref to an elementary variable, member or element."""
        kind = node[0]
        if kind == "NAME":
            value = scope.get(node[1])
            if isinstance(value, COMPOSITE):
                return value
            name = node[1]
            return Ref(lambda: scope.get(name), lambda v: scope.set(name, v), scope.lookup_type(name))
        if kind == "MEMBER":
            owner = self.evaluate(node[1], scope).value
            if not isinstance(owner, Members):
                raise StError(f"not a variable for VAR_IN_OUT: {node}")
            value = owner[node[2]]
            if isinstance(value, COMPOSITE):
                return value
            member = node[2]
            return Ref(lambda: owner[member], lambda v: owner.__setitem__(member, v), owner.type_of(member))
        if kind == "INDEX":
            arr = self.evaluate(node[1], scope).value
            index = self.evaluate(node[2], scope).value
            value = arr[index]
            if isinstance(value, COMPOSITE):
                return value
            return Ref(lambda: arr[index], lambda v: arr.__setitem__(index, v), arr.elem)
        raise StError(f"not a variable for VAR_IN_OUT: {node}")

    # expressions
    def evaluate(self, node, scope: Scope) -> TV:
        kind = node[0]
        if kind == "LIT":
            if node[1].type == "ENUM":
                return self.named_value(node[1].value) or node[1]
            return node[1]
        if kind == "NAME":
            if node[1].upper() == "THIS":
                return TV(scope.instance, "OBJECT")
            if node[1].upper() == "NULL" and not scope.has(node[1]):
                return TV(None, "OBJECT")                  # an interface (or reference) to nothing
            value = scope.get(node[1])
            if isinstance(value, COMPOSITE):
                return TV(value, "OBJECT")
            st_type = scope.lookup_type(node[1])
            return TV(value, st_type if isinstance(st_type, str) else "OBJECT")
        if kind == "MEMBER":
            owner = self.evaluate(node[1], scope).value
            if not isinstance(owner, Members):
                if owner is None:
                    raise StError(f"{node[1]} is NULL (an interface variable no instance was assigned to)")
                raise StError(f"member access {node} is not supported")
            value = owner[node[2]]
            st_type = owner.type_of(node[2])
            return TV(value, st_type if isinstance(st_type, str) and not isinstance(value, COMPOSITE) else "OBJECT")
        if kind == "INDEX":
            arr = self.evaluate(node[1], scope).value
            if not isinstance(arr, Array):
                raise StError(f"{node[1]} is not an array")
            value = arr[self.evaluate(node[2], scope).value]
            return TV(value, arr.elem if isinstance(arr.elem, str) else "OBJECT")
        if kind == "BIN":
            if node[1] in ("&&", "||"):                     # short-circuit: the right side only if needed
                left = self.evaluate(node[2], scope)
                if left.type != "BOOL":
                    raise StError(f"{node[1]} takes BOOL, not {left.type}")
                if left.value == (node[1] == "||"):
                    return TV(left.value, "BOOL")
                right = self.evaluate(node[3], scope)
                if right.type != "BOOL":
                    raise StError(f"{node[1]} takes BOOL, not {right.type}")
                return TV(right.value, "BOOL")
            return self.binop(node[1], self.evaluate(node[2], scope), self.evaluate(node[3], scope))
        if kind == "CALL":
            return self.call(node, scope)
        if kind == "NOT":
            tv = self.evaluate(node[1], scope)
            if tv.type == "BOOL":
                return TV(not tv.value, "BOOL")
            if tv.type in BIT_STRINGS:
                return TV(coerce(~tv.value, tv.type), tv.type)
            raise StError(f"NOT on {tv.type}")
        if kind == "NEG":
            tv = self.evaluate(node[1], scope)
            return TV(coerce(-tv.value, tv.type) if tv.type in INT_TYPES or tv.type == "REAL" else -tv.value, tv.type)
        raise StError(f"expression {kind} is not supported")

    def binop(self, op: str, a: TV, b: TV) -> TV:
        problem = operator_problem(op, a.type, b.type)
        if problem:
            raise StError(problem)
        if op in ("AND", "&", "OR", "|", "XOR"):
            op = {"&": "AND", "|": "OR"}.get(op, op)
            if a.type == "BOOL" and b.type == "BOOL":
                v = {"AND": a.value and b.value, "OR": a.value or b.value, "XOR": a.value != b.value}[op]
                return TV(v, "BOOL")
            t = _common(a, b)
            v = {"AND": a.value & b.value, "OR": a.value | b.value, "XOR": a.value ^ b.value}[op]
            return TV(coerce(v, t), t)
        if op in ("=", "<>", "<", ">", "<=", ">="):
            if isinstance(a.value, COMPOSITE) or isinstance(b.value, COMPOSITE):
                if op in ("=", "<>") and (isinstance(a.value, Instance) or isinstance(b.value, Instance)):
                    same = a.value is b.value
                    return TV(same if op == "=" else not same, "BOOL")
                raise StError(f"cannot compare {a.type} and {b.type}")
            if a.value is None or b.value is None:                 # NULL (an unset interface)
                if op not in ("=", "<>"):
                    raise StError(f"cannot order {a.type} and {b.type}")
                same = a.value is b.value
                return TV(same if op == "=" else not same, "BOOL")
            v = {"=": a.value == b.value, "<>": a.value != b.value, "<": a.value < b.value, ">": a.value > b.value,
                 "<=": a.value <= b.value, ">=": a.value >= b.value}[op]
            return TV(v, "BOOL")
        t = _common(a, b)
        if op == "**":
            r = float(a.value) ** float(b.value)
            rt = "LREAL" if t == "LREAL" else "REAL"
            return TV(coerce(r, rt), rt)
        if t in REAL_TYPES or t == "ANY_REAL":
            x, y = float(a.value), float(b.value)
            if op == "/" and y == 0.0:
                raise StError("division by zero")
            v = {"+": x + y, "-": x - y, "*": x * y, "/": x / y if y else 0.0}.get(op)
            if v is None:
                raise StError(f"{op} on REAL")
            return TV(coerce(v, "REAL" if t == "ANY_REAL" else t), "REAL" if t == "ANY_REAL" else t)
        if isinstance(a.value, str) or isinstance(b.value, str):
            raise StError(f"{op} on {a.type}, {b.type}")
        x, y = int(a.value), int(b.value)
        if op == "+":
            v = x + y
        elif op == "-":
            v = x - y
        elif op == "*":
            v = x * y
        elif op == "/":
            if y == 0:
                raise StError("division by zero")
            v = int(x / y) if (x < 0) != (y < 0) else x // y            # truncate toward zero
        elif op == "MOD":
            if y == 0:
                raise StError("MOD by zero")
            v = x - y * (int(x / y) if (x < 0) != (y < 0) else x // y)  # sign of the dividend
        else:
            raise StError(f"operator {op}")
        return TV(coerce(v, t) if t in INT_TYPES else v, t)

    def object_of(self, node, scope: Scope):
        """What `node` is as a variable (an instance, a block, ...), or _NOT_VAR
        when it is a name of something else (a FUNCTION, a namespace)."""
        root = node
        while root[0] in ("MEMBER", "INDEX"):
            root = root[1]
        if root[0] != "NAME" or not scope.has(root[1]):
            return _NOT_VAR
        return self.evaluate(node, scope).value

    def call(self, node, scope: Scope) -> TV:
        _k, callee, args = node
        if callee[0] == "MEMBER":
            if callee[1] == ("NAME", "SUPER") or (callee[1][0] == "NAME" and callee[1][1].upper() == "SUPER"):
                owner_cls = scope.pou.owner if scope.pou else None
                base = self.pou(owner_cls.extends) if owner_cls and owner_cls.extends else None
                pou = None
                if base is not None:
                    for cls in reversed(self.class_chain(base)):
                        pou = cls.methods.get(callee[2].upper())
                        if pou:
                            break
                if pou is None:
                    raise StError(f"SUPER has no method {callee[2]}")
                return self.call_pou(pou, scope.instance, args, scope)
            owner = self.object_of(callee[1], scope)
            if owner is not _NOT_VAR:
                if owner is None:
                    raise StError(f"{Program.callee_name(callee[1])} is NULL: no instance was assigned to the interface")
                if isinstance(owner, Instance):
                    pou = owner.methods.get(callee[2].upper())
                    if pou is None:
                        raise StError(f"{owner.qualified} has no method {callee[2]}")
                    return self.call_pou(pou, owner, args, scope)
                if isinstance(owner, self.libs.NativeBlock):
                    return owner.method(callee[2], args, scope)
                raise StError(f"{callee[1]} has no methods")
        target = self.object_of(callee, scope)
        if target is not _NOT_VAR:                          # fb(IN := ..., Q => ...)
            if isinstance(target, self.libs.NativeBlock):
                return self.call_native(target, args, scope)
            if isinstance(target, Instance) and target.pou.kind == "FUNCTION_BLOCK":
                return self.call_block(target, args, scope)
            if callee[0] != "NAME":
                raise StError(f"{Program.callee_name(callee)} cannot be called")
            # a variable is not callable: the name means the function (a field Min, MIN(...))
        name = self.callee_name(callee)
        if name is None:
            raise StError(f"call of {callee} is not supported")
        key = self.find(name, scope.pou)
        if key is not None and self.pous[key][0].kind == "FUNCTION":
            if key in self.overrides:
                return self.overrides[key](self, args, scope)
            return self.call_pou(self.overload(self.pous[key], args, scope), None, args, scope)
        if scope.instance is not None and name.upper() in scope.instance.methods:
            return self.call_pou(scope.instance.methods[name.upper()], scope.instance, args, scope)
        return self.builtin(name, args, scope)

    def call_pou(self, pou: Pou, instance, args, scope: Scope) -> TV:
        inputs, outputs = self.arguments(pou, args, scope)
        value = self.invoke(pou, instance, inputs, outputs, scope)
        rt = self.resolve(pou.return_type) if pou.return_type is not None else "ANY"
        return TV(value, rt if isinstance(rt, str) else "OBJECT")

    def call_block(self, fb: Instance, args, scope: Scope) -> TV:
        outputs = []
        for name, expr, op in args:
            if name is None:
                raise StError(f"{fb.qualified}: call it with named parameters")
            if op == "=>":
                outputs.append((name, expr))
            else:
                fb[name] = self.evaluate(expr, scope).value
        fb.cycle()
        for name, target in outputs:
            self.assign(target, TV(fb[name], fb.type_of(name)), scope)
        return TV(None, "ANY")

    def call_native(self, block, args, scope: Scope) -> TV:
        outputs = []
        for name, expr, op in args:
            if name is None:
                raise StError(f"{block.label}: call it with named parameters")
            if op == "=>":
                outputs.append((name, expr))
            elif block.is_in_out(name):
                block.bind(name, self.ref(expr, scope))
            else:
                block[name] = self.evaluate(expr, scope).value
        block.execute()
        for name, target in outputs:
            value = block[name]
            st_type = block.type_of(name)
            self.assign(target, TV(value, st_type if isinstance(st_type, str) else "OBJECT"), scope)
        return TV(None, "ANY")

    def overload(self, candidates: List[Pou], args, scope: Scope) -> Pou:
        """The FUNCTION of this name whose parameters fit the arguments."""
        if len(candidates) == 1:
            return candidates[0]
        for pou in candidates:
            if self.fits(pou, args, scope):
                return pou
        raise StError(f"no overload of {candidates[0].name} fits these arguments")

    def fits(self, pou: Pou, args, scope: Scope) -> bool:
        params = [d for d in pou.vars if d.section in ("VAR_INPUT", "VAR_IN_OUT", "VAR_OUTPUT")]
        for i, (name, expr, op) in enumerate(args):
            decl = next((d for d in params if d.name.upper() == name.upper()), None) if name else \
                (params[i] if i < len(params) else None)
            if decl is None or (op == "=>" and decl.section != "VAR_OUTPUT"):
                return False
            if decl.section == "VAR_OUTPUT":
                continue
            if isinstance(decl.type, tuple) and decl.type[0] == "NAMED":
                found = self.lookup(decl.type[1])
                if found and found[0] == "TYPE" and self.types[found[1]].kind == "STRUCT":
                    value = self.evaluate(expr, scope).value
                    if not isinstance(value, Struct) or value.type_name != found[1]:
                        return False
        return True

    @staticmethod
    def callee_name(node) -> Optional[str]:
        parts = []
        while node[0] == "MEMBER":
            parts.append(node[2])
            node = node[1]
        if node[0] != "NAME":
            return None
        parts.append(node[1])
        return ".".join(reversed(parts))

    def arguments(self, pou: Pou, args, scope: Scope):
        """A call's arguments: {parameter: value or Ref}, [(output, target)]."""
        # positional arguments: the parameters in declaration order (inputs, in-outs, outputs)
        params = [d for d in pou.vars if d.section in ("VAR_INPUT", "VAR_IN_OUT", "VAR_OUTPUT")]
        inputs, outputs = {}, []
        for i, (name, expr, op) in enumerate(args):
            decl = next((d for d in params if d.name.upper() == name.upper()), None) if name else \
                (params[i] if i < len(params) else None)
            if decl is None:
                raise StError(f"{pou.name}: no parameter {name or i + 1}")
            if op == "=>" and decl.section != "VAR_OUTPUT":
                raise StError(f"{pou.name}: {name} is not an output")
            if decl.section == "VAR_OUTPUT":
                outputs.append((decl.name.upper(), expr))
                continue
            inputs[decl.name] = self.ref(expr, scope) if decl.section == "VAR_IN_OUT" else self.evaluate(expr, scope)
        return inputs, outputs

    def builtin(self, name: str, args, scope: Scope) -> TV:
        upper = name.upper().split(".")[-1]
        handler = self.libs.FUNCTIONS.get(upper)
        if handler is not None:
            return handler(self, args, scope)
        values = [self.evaluate(e, scope) for _n, e, _o in args]
        if upper.startswith("TO_") and len(values) == 1:
            return self.libs.convert(values[0], upper[3:])
        if "_TO_" in upper and len(values) == 1:           # INT_TO_REAL, ...
            return self.libs.convert(values[0], upper.split("_TO_")[1])
        raise StError(f"function {name} is not supported")


def load(paths, sources=(), skipped=None) -> Program:
    """The POUs and types of these ST files (folders: every .st in them),
    and of `sources`: (name, ST text) pairs. With a `skipped` list, a file
    st_sim cannot read is left out and noted there as (file, reason)."""
    import st_sim_libs
    files = []
    for path in paths:
        if os.path.isdir(path):
            for root, dirs, names in os.walk(path):
                # not the install records (.apax/packages links to the libraries) or build output
                dirs[:] = sorted(d for d in dirs if not d.startswith(".") and d not in ("bin", "obj", "node_modules"))
                files += [os.path.join(root, n) for n in sorted(names) if n.lower().endswith(".st")]
        else:
            files.append(path)
    pous: Dict[str, List[Pou]] = {}
    types: Dict[str, TypeDef] = {}
    texts = [("<st_sim_libs prelude>", st_sim_libs.PRELUDE)]
    configured, global_decls = [], []
    for path in files:
        with open(path, encoding="utf-8-sig") as f:
            texts.append((str(path), f.read()))
    for source, text in texts + list(sources):
        parser = Parser([], source)
        try:
            parser.t = tokenize(text)
            parser.program()
        except StError as exc:
            if skipped is None:
                raise StError(f"{source}: {exc}" if not str(exc).startswith(source) else str(exc))
            skipped.append((source, str(exc)))
            continue
        for pou in parser.pous:
            existing = pous.setdefault(pou.qualified, [])
            if existing and (pou.kind != "FUNCTION" or existing[0].kind != "FUNCTION"):
                raise StError(f"{source}: {pou.qualified} is defined twice")
            existing.append(pou)                            # FUNCTION overloads share a name
        for td in parser.types:
            if td.name in types:
                raise StError(f"{source}: TYPE {td.name} is defined twice")
            types[td.name] = td
        configured += [(name, ns, usings, source, line) for name, ns, usings, line in parser.configured]
        global_decls += [(d, ns, usings, source) for d, ns, usings in parser.globals]
    program = Program(pous, types)
    program.configured = configured            # the PROGRAMs CONFIGURATIONs run: (type, ns, usings, file, line)
    program.global_decls = global_decls        # their VAR_GLOBAL: (VarDecl, ns, usings, file)
    program.files = files
    return program


def run_tests(program: Program) -> List[tuple]:
    """AxUnit: every {test} METHOD of every {TestFixture} CLASS, each on a
    fresh fixture: [(test, None | the failure)]."""
    results = []
    for name, pous in program.pous.items():
        pou = pous[0]
        if pou.kind != "CLASS" or "TESTFIXTURE" not in pou.pragmas:
            continue
        for method in pou.methods.values():
            if "TEST" not in method.pragmas:
                continue
            label = f"{name}.{method.name}"
            try:
                program.new(name).call(method.name)
                results.append((label, None))
            except (StAssert, StError) as exc:
                results.append((label, f"{type(exc).__name__}: {exc}"))
    return results


def parse_value(program: Program, instance: Instance, text: str) -> TV:
    """An ST expression (a literal, a constant) evaluated in an instance."""
    parser = Parser(tokenize(text), "<value>")
    node = parser.initializer()
    if node[0] == "ARRAY_INIT":
        return TV(Array("ANY", 0, [program.evaluate(n, Scope(program, instance, {}, {})).value for n in node[1]]),
                  "OBJECT")
    return program.evaluate(node, Scope(program, instance, {}, {}))


def show(value) -> str:
    if isinstance(value, float):
        return f"{value:.6g}"
    if isinstance(value, Array):
        return "[" + ",".join(show(v) for v in value.values[:16]) + ("...]" if len(value.values) > 16 else "]")
    if isinstance(value, Struct):
        return repr(value.to_dict())
    return str(value)


def path_value(value, path: str):
    """`a.b[3].c` from `value` (an object, a STRUCT): fields by name, array
    elements by index (as `apax mon` names them)."""
    for part in path.split("."):
        name, *indexes = part.replace("]", "").split("[")
        value = value[name]
        for i in indexes:
            value = value[int(i)]
    return value


def run_program(program: Program, name: str, cycle_ms: float, seconds: float, sets, watch, virtual: bool,
                every_s: float = 1.0) -> Instance:
    """`name`'s body once per cycle_ms (a cyclic task) for `seconds`;
    the watched variables printed every `every_s` seconds."""
    main = program.new(name)

    def root(first: str):
        """Where a dotted name starts: the program's own variable, else a
        CONFIGURATION global (VAR_GLOBAL, reached by the program's VAR_EXTERNAL),
        as `apax mon` names them."""
        g = program.globals
        if main.has(first.upper()) or g is None or not g.has(first.upper()):
            return main
        return g

    for item in sets:
        var, _, text = item.partition("=")
        *path, last = var.strip().split(".")            # Frames.Plant.AutoStart: a member's member
        target = root(path[0] if path else last)
        for part in path:
            target = target[part]
        target[last] = parse_value(program, target, text.strip()).value
    cycle_ns = int(cycle_ms * 1e6)
    start = time.monotonic_ns()
    next_print, scans, slow = 0.0, 0, 0
    try:
        while True:
            now = time.monotonic_ns()
            elapsed = (now - start) / 1e9
            if seconds and elapsed >= seconds:
                break
            program.clock_ns = scans * cycle_ns if virtual else now - start
            main.cycle()
            scans += 1
            if elapsed >= next_print:
                fields = []
                for w in watch:
                    try:
                        value = path_value(root(w.split(".")[0].split("[")[0]), w)
                        fields.append(f"{w}={show(value)}")
                    except (StError, KeyError, TypeError) as exc:
                        fields.append(f"{w}=? ({exc})")
                print(f"[{elapsed:7.2f}s scan {scans}] " + "  ".join(fields), flush=True)
                next_print += every_s
            if not virtual:
                spent = time.monotonic_ns() - now
                if spent > cycle_ns:
                    slow += 1
                else:
                    time.sleep((cycle_ns - spent) / 1e9)
    except KeyboardInterrupt:
        pass
    finally:
        program.ouc.close_all()
    print(f"{scans} scans" + (f", {slow} longer than the {cycle_ms} ms cycle" if slow else ""))
    return main


def main(argv=None) -> int:
    import argparse
    ap = argparse.ArgumentParser(description="Run SIMATIC AX ST in Python: AxUnit tests or a PROGRAM.")
    mode = ap.add_mutually_exclusive_group(required=True)
    mode.add_argument("--test", action="store_true", help="run the {TestFixture} classes' {test} methods")
    mode.add_argument("--run", metavar="PROGRAM", help="run this PROGRAM cyclically")
    mode.add_argument("--check", action="store_true",
                      help="only check the code statically (st_check.py): names, operators, FOR, ...")
    ap.add_argument("--no-check", action="store_true", help="--test / --run even when the check finds errors")
    ap.add_argument("--project", metavar="DIR",
                    help="with --check: also the Apax project's .apax/dependencies.json file lists")
    ap.add_argument("files", nargs="+", help=".st files, or folders of them")
    ap.add_argument("--cycle-ms", type=float, default=10.0, help="the task's cycle (default 10 ms)")
    ap.add_argument("--seconds", type=float, default=0.0, help="stop after this long (default: until Ctrl+C)")
    ap.add_argument("--set", action="append", default=[], metavar="VAR=VALUE",
                    help="set a PROGRAM variable before the first scan, e.g. ReportToBridge=FALSE")
    ap.add_argument("--map", action="append", default=[], metavar="IP=HOST",
                    help="connect to HOST where the program connects to IP: 192.168.10.11=127.0.0.1, "
                         "192.168.10.11:5001=127.0.0.1:15001 (one port), *=127.0.0.1 (all)")
    ap.add_argument("--watch", default="", help="variables to print every second, comma separated "
                    "(the program's, else the CONFIGURATION's globals, as apax mon names them)")
    ap.add_argument("--virtual-time", action="store_true",
                    help="timers see cycle_ms per scan, however long a scan really takes")
    ap.add_argument("--fast", action="store_true",
                    help="run AxDev.Communication.TcpBlockMove in Python (same result, much faster)")
    args = ap.parse_args(argv)
    skipped = [] if args.check else None
    program = load(args.files, skipped=skipped)
    import st_check
    diags = st_check.check(program)
    if args.check:
        if args.project:
            diags += st_check.check_apax_files(args.project)
        for source, reason in skipped:
            diags.append(st_check.Diag("warning", source, 0, f"not checked: {reason}", "Check.Unsupported"))
        for d in diags:
            print(d)
        errors = sum(1 for d in diags if d.severity == "error")
        print(f"{errors} error(s), {len(diags) - errors} warning(s)")
        return 1 if errors else 0
    errors = [d for d in diags if d.severity == "error"]
    for d in errors:
        print(d)
    if errors and not args.no_check:
        print(f"{len(errors)} error(s): not run (--no-check runs it anyway)")
        return 1
    if args.test:
        results = run_tests(program)
        for label, failure in results:
            print(f"  [{'ok' if failure is None else 'FAIL'}] {label}" + (f" - {failure}" if failure else ""))
        failed = sum(1 for _l, f in results if f)
        print(f"{len(results) - failed} of {len(results)} tests passed")
        return 1 if failed or not results else 0
    for item in args.map:
        ip, _, host = item.partition("=")
        program.ouc.address_map[ip.strip()] = host.strip()
    if args.fast:
        program.libs.use_fast_block_move(program)
    run_program(program, args.run, args.cycle_ms, args.seconds, args.set,
                [w.strip() for w in args.watch.split(",") if w.strip()], args.virtual_time)
    return 0


if __name__ == "__main__":
    import st_sim                    # one copy of the module for st_sim_libs too (not __main__ and st_sim)
    raise SystemExit(st_sim.main())
