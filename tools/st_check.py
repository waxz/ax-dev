#!/usr/bin/env python3
"""
st_check.py - static checks of AX ST, before st_sim.py runs it: the errors
the AX compiler (and the editor's Problems view) reports, which an
interpreter would otherwise only meet - or never meet - when the line runs.

    python tools/st_sim.py --check libs apps tests

What it checks (rules from the ST reference, st-docs, and the library docs
installed under .apax/packages/@ax/*/docs):

  names      every variable, member, method, FUNCTION, type and library
             function resolves the way AX resolves it: the enclosing
             namespaces, then the file's USINGs, or qualified. ABS, MIN,
             MAX, LIMIT, SQRT, LEN, TON, ... live in IEC (USING IEC, or
             System.Math.Abs, ...); only TO_*, SHL / SHR / ROL / ROR and
             LOWER_BOUND / UPPER_BOUND are global.       (Core.UnresolvedName)
  operators  + - * / take numbers (and durations), not bit strings (BYTE,
             WORD, DWORD, LWORD) or BOOL; MOD integers; AND / OR / XOR
             BOOL or bit strings; SHL / SHR a bit string.   (Core.TypeMismatch)
  FOR        the control variable is an elementary local integer variable
             (VAR / VAR_TEMP of the method or function) - not a class member,
             an array element or an output - and the body does not assign it.
                                                            (Core.InvalidAccess)
  calls      named parameters exist; constants are not assigned.
  PROGRAMs   one no CONFIGURATION runs is reported (warning).
  apax       with --project: a local library's file that .apax/dependencies.json
             does not list - the AX tools do not see it (apax install, or the
             entry's "files", brings it in).

A name st_check cannot find, in a file that USINGs a namespace st_sim
does not model (a Siemens library it has no Python for), is a warning, not
an error: it may well exist there.
"""
from __future__ import annotations

import json
import os
from dataclasses import dataclass
from typing import Dict, List, Optional

import st_sim
import st_sim_libs
from st_sim import BIT_STRINGS, ELEMENTARY, INTEGERS, INT_TYPES, TIME_TYPES, TV, operator_problem


@dataclass
class Diag:
    severity: str          # error, warning
    source: str
    line: int
    message: str
    code: str

    def __str__(self):
        return f"{self.source}:{self.line}: {self.severity}: {self.message} [{self.code}]"


UNSIGNED_OR_BITS = {t for t, (_b, signed) in INT_TYPES.items() if not signed}


def _is_global(name: str) -> Optional[str]:
    """A language function (no namespace): its name, upper-case."""
    up = name.upper()
    if up in st_sim_libs.GLOBAL_FUNCTIONS or (up.startswith("TO_") and up[3:] in ELEMENTARY) or \
            ("_TO_" in up and up.split("_TO_")[1] in ELEMENTARY):
        return up
    return None


# Words the AX language server rejects as a variable name (measured on
# AX 2510 with tools/st_lsp.py; it accepts STEP, ACTION, TRANSITION, FROM,
# EN, ENO). st_sim's parser lets these through as names: 'at' and
# 'Program' each slipped in before this check.
RESERVED = {
    "ABSTRACT", "AND", "ARRAY", "AT", "BY", "CLASS", "CONFIGURATION", "CONSTANT", "DO", "EXTENDS",
    "FALSE", "FINAL", "FUNCTION", "FUNCTION_BLOCK", "F_EDGE", "IMPLEMENTS", "INTERFACE", "INTERNAL",
    "INTERVAL", "METHOD", "MOD", "NAMESPACE", "NON_RETAIN", "NOT", "NULL", "OF", "ON", "OR",
    "OVERLAP", "OVERRIDE", "PRIORITY", "PRIVATE", "PROGRAM", "PROTECTED", "PUBLIC", "READ_ONLY",
    "READ_WRITE", "REF", "REF_TO", "RESOURCE", "RETAIN", "R_EDGE", "SINGLE", "STRING", "STRUCT",
    "SUPER", "TASK", "THIS", "TO", "TRUE", "TYPE", "UNTIL", "USING", "WITH", "WSTRING", "XOR",
}


def _root_name(node) -> Optional[str]:
    """The variable an lvalue starts from (a.b[i].c -> A), upper case."""
    while isinstance(node, tuple) and node and node[0] in ("MEMBER", "INDEX"):
        node = node[1]
    if isinstance(node, tuple) and node and node[0] == "NAME":
        return node[1].upper()
    return None


def _first_use_defines(body, key: str, helpers=None, _depth=0) -> bool:
    """Whether a body's first use of `key` sets the whole variable (`key :=
    ...` with no read of it on the right, or an output `=> key`): then it is
    the body's scratch, whatever an earlier test left in it."""
    found = []                                         # the first event: "define" or "use"

    def walk(n):
        if found:
            return
        if isinstance(n, tuple) and n:
            kind = n[0]
            if kind == "ASSIGN":
                walk(n[2])                             # the value is evaluated first
                if found:
                    return
                t = n[1]
                if isinstance(t, tuple) and t[0] == "NAME" and t[1].upper() == key:
                    found.append("define")
                    return
                walk(n[1])
                return
            if kind == "CALL":
                callee = n[1]
                own = None                                 # a call of the fixture's own helper method
                if isinstance(callee, tuple) and callee[0] == "MEMBER" and callee[1] == ("NAME", "THIS"):
                    own = callee[2]
                elif isinstance(callee, tuple) and callee[0] == "NAME":
                    own = callee[1]
                if helpers and own and own.upper() in helpers and _depth < 3:
                    for arg in n[2] or []:
                        walk(arg)
                        if found:
                            return
                    if _first_use_defines(helpers[own.upper()], key, helpers, _depth + 1):
                        found.append("define")
                        return
                walk(n[1])
                for arg in n[2] or []:
                    if found:
                        return
                    if isinstance(arg, tuple) and len(arg) == 3 and arg[2] == "=>":
                        e = arg[1]
                        if isinstance(e, tuple) and e[0] == "NAME" and e[1].upper() == key:
                            found.append("define")
                            return
                    walk(arg)
                return
            if kind == "NAME" and isinstance(n[1], str) and n[1].upper() == key:
                found.append("use")
                return
            for child in n[1:]:
                walk(child)
        elif isinstance(n, list):
            for child in n:
                walk(child)
    walk(body)
    return bool(found) and found[0] == "define"


def _reads_and_writes(body):
    """The names a body uses, and those it may change: assigned (or a part
    of them), given a method call (it may change its object), or written as
    an output (=>)."""
    reads, writes = set(), set()

    def walk(n):
        if isinstance(n, tuple) and n:
            kind = n[0]
            if kind == "NAME" and isinstance(n[1], str):
                reads.add(n[1].upper())
            elif kind == "ASSIGN":
                root = _root_name(n[1])
                if root:
                    writes.add(root)
            elif kind == "CALL":
                if isinstance(n[1], tuple) and n[1][0] == "MEMBER":
                    root = _root_name(n[1][1])
                    if root:
                        writes.add(root)
                for arg in n[2] or []:
                    if isinstance(arg, tuple) and len(arg) == 3 and arg[2] == "=>":
                        root = _root_name(arg[1])
                        if root:
                            writes.add(root)
            for child in n[1:]:
                walk(child)
        elif isinstance(n, list):
            for child in n:
                walk(child)
    walk(body)
    return reads, writes


class Checker:
    def __init__(self, program: st_sim.Program):
        self.p = program
        self.diags: List[Diag] = []
        self.index: Dict[str, tuple] = {}
        for key in program.pous:
            self.index[key.upper()] = ("POU", key)
        for key in program.types:
            self.index[key.upper()] = ("TYPE", key)
        for key in program.natives:
            self.index[key.upper()] = ("NATIVE", key)
        for key in st_sim_libs.LIBRARY:
            self.index[key.upper()] = ("LIB", key)
        self.namespaces = set()
        for key in self.index:
            parts = key.split(".")
            for i in range(1, len(parts)):
                self.namespaces.add(".".join(parts[:i]))
        self._members: Dict[tuple, Optional[dict]] = {}
        self.globals = {}                       # a CONFIGURATION's VAR_GLOBAL: what PROGRAMs reach
        for decl, ns, usings, _source in getattr(program, "global_decls", []):
            self.globals[decl.name.upper()] = (decl, ns, usings)
        self.where = ("", 0)
        self.ctx = ("", [])
        self.inst, self.owner, self.locals, self.loop_vars = None, None, {}, []

    # -- reporting -------------------------------------------------------------------
    def report(self, severity, message, code, line=None):
        source, cur = self.where
        diag = Diag(severity, source, line if line is not None else cur, message, code)
        if not any(d.source == diag.source and d.line == diag.line and d.message == diag.message
                   for d in self.diags):
            self.diags.append(diag)

    def unresolved(self, name, what="name"):
        unknown = [u for u in self.ctx[1] if u.upper() not in self.namespaces and u.upper() not in self.index]
        if "." in name and not self.is_var(("NAME", name.split(".")[0])):
            prefix = name.rsplit(".", 1)[0]                 # System.FastMath.Max: is System.FastMath known?
            if prefix.upper() not in self.namespaces and prefix.upper() not in self.index and \
                    prefix.split(".")[0].upper() in self.namespaces | {u.split(".")[0].upper() for u in self.ctx[1]}:
                unknown = [prefix]
        if unknown:
            self.report("warning", f"'{name}' is not known here; it may come from {', '.join(unknown)}, "
                                   f"which st_sim does not model", "Check.UnmodelledLibrary")
        else:
            self.report("error", f"'{name}' does not exist or is invalid in current context.",
                        "Core.UnresolvedName")

    # -- names -----------------------------------------------------------------------
    def resolve(self, name: str, ctx=None):
        """What `name` is from a namespace with its USINGs: ("POU" | "TYPE" |
        "NATIVE" | "LIB", key), or None."""
        namespace, usings = ctx or self.ctx
        up = name.upper()
        parts = namespace.split(".") if namespace else []
        for i in range(len(parts), -1, -1):                 # the enclosing namespaces, innermost first
            prefix = ".".join(parts[:i]).upper()
            hit = self.index.get(f"{prefix}.{up}" if prefix else up)
            if hit:
                return hit
        hits = {self.index[f"{u.upper()}.{up}"] for u in usings if f"{u.upper()}.{up}" in self.index}
        if len(hits) > 1:
            self.report("error", f"'{name}' is ambiguous: {', '.join(sorted(k for _t, k in hits))}",
                        "Core.AmbiguousName")
        return next(iter(hits)) if hits else None

    def static(self, st_type, ctx=None, report=True):
        """A declared type as st_check tracks it: an elementary name,
        ("ARRAY", elem), ("STRUCT" | "POU" | "NATIVE" | "ENUM", key), or None."""
        if isinstance(st_type, str):
            return st_type
        if st_type is None:
            return None
        if st_type[0] == "ARRAY":
            return ("ARRAY", self.static(st_type[3], ctx, report))
        hit = self.resolve(st_type[1], ctx)
        if hit is None:
            if report:
                saved = self.ctx
                self.ctx = ctx or self.ctx
                self.unresolved(st_type[1], "type")
                self.ctx = saved
            return None
        kind, key = hit
        if kind == "TYPE":
            td = self.p.types[key]
            if td.kind == "ALIAS":
                return self.static(td.alias, (td.namespace, td.usings), report)
            return (td.kind, key)
        if kind == "LIB":
            if report:
                self.report("error", f"'{st_type[1]}' is a function, not a type", "Core.UnresolvedName")
            return None
        return (kind, key)

    def members(self, stype) -> Optional[dict]:
        """{NAME: (static type, section)} of a STRUCT / instance / block."""
        if not isinstance(stype, tuple) or stype[0] not in ("STRUCT", "POU", "NATIVE"):
            return None
        if stype in self._members:
            return self._members[stype]
        out = {}
        self._members[stype] = out
        if stype[0] == "STRUCT":
            td = self.p.types[stype[1]]
            for f in td.fields:
                out[f.name.upper()] = (self.static(f.type, (td.namespace, td.usings), report=False), "FIELD")
        elif stype[0] == "NATIVE":
            for name, t, kind in self.p.natives[stype[1]].PARAMS:
                out[name.upper()] = (self.static(t, ("", []), report=False), kind)
        else:
            pou = self.p.pous[stype[1]][0]
            sections = {"VAR", "VAR_STAT", "VAR CONSTANT", "VAR_EXTERNAL"} | (
                {"VAR_INPUT", "VAR_OUTPUT"} if pou.kind in ("FUNCTION_BLOCK", "PROGRAM") else set())
            for cls in self.chain(pou):
                for d in cls.vars:
                    if d.section in sections:
                        out[d.name.upper()] = (self.static(d.type, (cls.namespace, cls.usings), report=False),
                                               d.section)
        return out

    def chain(self, pou):
        try:
            return self.p.class_chain(pou)
        except st_sim.StError:
            return [pou]

    def methods(self, stype) -> Optional[dict]:
        """{NAME: METHOD Pou | return type (library block)} of an instance type."""
        if not isinstance(stype, tuple):
            return None
        if stype[0] == "NATIVE":
            return dict(self.p.natives[stype[1]].METHODS)
        if stype[0] != "POU":
            return None
        pou = self.p.pous[stype[1]][0]
        out = {}
        todo, seen = [pou], set()
        while todo:
            cur = todo.pop()
            if id(cur) in seen:
                continue
            seen.add(id(cur))
            for cls in self.chain(cur):
                for name, m in cls.methods.items():
                    out.setdefault(name, m)
                for i in cls.implements:
                    hit = self.resolve(i, (cls.namespace, cls.usings))
                    if hit and hit[0] == "POU":
                        todo.append(self.p.pous[hit[1]][0])
        return out

    # -- POUs ------------------------------------------------------------------------
    def run(self) -> List[Diag]:
        for key, pous in self.p.pous.items():
            for pou in pous:
                self.check_pou(key, pou)
        for key, td in self.p.types.items():
            if td.source.startswith("<st_sim_libs"):
                continue
            self.where, self.ctx = (td.source, td.line), (td.namespace, td.usings)
            for f in td.fields:
                self.where = (td.source, f.line or td.line)
                self.static(f.type)
                if f.name.upper() in RESERVED:
                    self.report("error", f"'{f.name}' is a reserved word in AX: rename the field.",
                                "Check.ReservedWord")
            if td.kind == "ALIAS":
                self.static(td.alias)
        for decl, ns, usings, source in getattr(self.p, "global_decls", []):
            self.where, self.ctx = (source, decl.line), (ns, usings)
            self.static(decl.type)
        self.check_configured()
        return self.diags

    def check_pou(self, key, pou):
        self.where, self.ctx = (pou.source, pou.line), (pou.namespace, pou.usings)
        if pou.extends and self.resolve(pou.extends) is None:
            self.unresolved(pou.extends)
        for i in pou.implements:
            if self.resolve(i) is None:
                self.unresolved(i)
        for d in pou.vars:
            self.where = (pou.source, d.line or pou.line)
            self.static(d.type)
        inst = ("POU", key) if pou.kind in ("CLASS", "FUNCTION_BLOCK", "PROGRAM") else None
        if pou.kind == "CLASS" and any(t.upper() == "TESTFIXTURE" for t in pou.pragmas):
            self.shared_fixture_fields(pou)
        for first, later in pou.overloaded:
            self.where = (pou.source, later.line or pou.line)
            tests = [m for m in (first, later) if any(t.upper() == "TEST" for t in m.pragmas)]
            if tests:
                self.report("error", f"Test '{later.name}' is defined twice: AxUnit does not allow overloaded "
                            f"tests, and st_sim runs only the last.", "Check.DuplicateTest")
            else:
                self.report("warning", f"Method '{later.name}' is overloaded: st_sim keeps only the last "
                            f"declaration.", "Check.Overload")
        named = [(d.name, d.line, "variable") for d in pou.vars]
        for method in pou.methods.values():
            named.append((method.name, method.line, "method"))
            named += [(d.name, d.line or method.line, "variable") for d in method.vars]
        for name, line, what in named:
            if name.upper() in RESERVED:
                self.where = (pou.source, line or pou.line)
                self.report("error", f"'{name}' is a reserved word in AX: rename the {what}.",
                            "Check.ReservedWord")
        if pou.kind in ("CLASS", "FUNCTION_BLOCK"):
            fields = {}
            for cls in self.chain(pou):
                for d in cls.vars:
                    fields.setdefault(d.name.upper(), d.name)
            method_names = {}
            for cls in self.chain(pou):
                for m in cls.methods.values():
                    method_names.setdefault(m.name.upper(), m.name)
            for method in pou.methods.values():
                for d in method.vars:
                    if d.name.upper() in method_names and d.name.upper() not in fields:
                        self.where = (pou.source, d.line or method.line or pou.line)
                        self.report("warning", f"'{d.name}' in {method.name} has the name of the method "
                                    f"'{method_names[d.name.upper()]}' (names are case-insensitive).",
                                    "Check.HidesMethod")
                    if d.name.upper() in fields:
                        self.where = (pou.source, d.line or method.line or pou.line)
                        self.report("error", f"'{d.name}' in {method.name} hides the field "
                                    f"'{fields[d.name.upper()]}' (names are case-insensitive): "
                                    f"'{fields[d.name.upper()]} := {d.name}' assigns it to itself.",
                                    "Check.HidesField")
        if pou.kind == "FUNCTION":
            self.check_body(pou, None, pou.vars)
        for method in pou.methods.values():
            self.where = (pou.source, pou.line)
            for d in method.vars:
                self.where = (pou.source, d.line or pou.line)
                self.static(d.type)
            if pou.kind != "INTERFACE":
                self.check_body(method, inst, method.vars)
        if pou.kind in ("FUNCTION_BLOCK", "PROGRAM") and pou.body:
            self.check_body(pou, inst, [d for d in pou.vars if d.section == "VAR_TEMP"])

    def shared_fixture_fields(self, pou):
        """H2: a test fixture's field that two or more tests use and at
        least one changes makes the result depend on the order the tests run
        in (AxUnit's order; st_sim makes each fixture fresh, so it can't
        show). Read-only shared data is fine."""
        tests = [m for m in pou.methods.values() if any(t.upper() == "TEST" for t in m.pragmas)]
        uses = {m.name: _reads_and_writes(m.body) for m in tests}
        bodies = {m.name: m.body for m in tests}
        helpers = {m.name.upper(): m.body for m in pou.methods.values() if m not in tests}
        for d in pou.vars:
            key = d.name.upper()
            # a test that sets the field before anything else uses it doesn't depend on what it held
            users = [name for name, (r, w) in uses.items()
                     if (key in r or key in w) and not _first_use_defines(bodies[name], key, helpers)]
            writers = [name for name, (_r, w) in uses.items() if key in w]
            if len(users) >= 1 and len([n for n, (r, w) in uses.items() if key in r or key in w]) >= 2 and writers                     and (len(users) >= 2 or any(w != users[0] for w in writers)):
                self.where = (pou.source, d.line or pou.line)
                self.report("warning", f"Fixture field '{d.name}' is used by {', '.join(users)} and changed by "
                            f"{', '.join(writers)}: the tests depend on their order. Give each test its own field.",
                            "Check.SharedFixture")

    def check_body(self, pou, inst, decls):
        self.ctx = (pou.namespace, pou.usings)
        self.inst = inst
        self.owner = pou.owner
        self.locals = {}
        for d in decls:
            self.locals[d.name.upper()] = (self.static(d.type, report=False), d.section)
        if pou.return_type is not None and pou.kind in ("FUNCTION", "METHOD"):
            self.locals[pou.name.upper()] = (self.static(pou.return_type, report=False), "RETURN")
        self.loop_vars = []
        self.statements(pou.body, pou.source)

    def statements(self, body, source):
        for stmt in body:
            kind = stmt[0]
            line = stmt[-1] if isinstance(stmt[-1], int) else self.where[1]
            self.where = (source, line)
            if kind == "ASSIGN":
                self.assign_target(stmt[1])
                self.infer(stmt[2])
            elif kind == "EXPR":
                self.infer(stmt[1])
            elif kind == "IF":
                for cond, branch in stmt[1]:
                    self.where = (source, line)
                    self.condition(cond)
                    self.statements(branch, source)
                self.statements(stmt[2], source)
            elif kind == "CASE":
                self.infer(stmt[1])
                for labels, branch in stmt[2]:
                    self.statements(branch, source)
                self.statements(stmt[3], source)
            elif kind == "FOR":
                self.for_loop(stmt, source)
            elif kind == "WHILE":
                self.condition(stmt[1])
                self.statements(stmt[2], source)
            elif kind == "REPEAT":
                self.statements(stmt[1], source)
                self.where = (source, line)
                self.condition(stmt[2])

    def condition(self, node):
        t = self.infer(node)
        if isinstance(t, str) and t in ELEMENTARY and t != "BOOL":
            self.report("error", f"The condition must be BOOL, not {t}.", "Core.TypeMismatch")

    def for_loop(self, stmt, source):
        _k, var, start, stop, step, body, line = stmt
        local = self.locals.get(var.upper())
        if local is None or local[1] not in ("VAR", "VAR_TEMP"):
            if local is None and self.var_type(var) is None:
                self.unresolved(var)
            else:
                self.report("error", f"'{var}' cannot be used as loop control variable (take elementary "
                                     f"local variables only).", "Core.InvalidAccess")
        elif isinstance(local[0], str) and local[0] not in INTEGERS:
            self.report("error", f"The FOR control variable '{var}' must be a signed or unsigned integer "
                                 f"(SINT .. ULINT), not {local[0]}.", "Core.TypeMismatch")
        for node in (start, stop, step):
            if node is not None:
                t = self.infer(node)
                if isinstance(t, str) and t in ELEMENTARY and t not in INTEGERS:
                    self.report("error", f"FOR start, end and step must be integers, not {t}.",
                                "Core.TypeMismatch")
        self.loop_vars.append(var.upper())
        self.statements(body, source)
        self.loop_vars.pop()

    # -- expressions -----------------------------------------------------------------
    def var_type(self, name):
        up = name.upper()
        if up in self.locals:
            return self.locals[up]
        if self.inst is not None:
            members = self.members(self.inst)
            if members and up in members:
                return members[up]
            if up in self.globals and self.p.pous[self.inst[1]][0].kind == "PROGRAM":
                decl, ns, usings = self.globals[up]
                return (self.static(decl.type, (ns, usings), report=False), "VAR_GLOBAL")
        return None

    def is_var(self, node) -> bool:
        root = node
        while root[0] in ("MEMBER", "INDEX", "CALL"):
            root = root[1]
        return root[0] == "NAME" and (root[1].upper() in ("THIS", "SUPER") or self.var_type(root[1]) is not None)

    def assign_target(self, node):
        if node[0] == "NAME":
            up = node[1].upper()
            if up in self.loop_vars:
                self.report("error", f"The FOR control variable '{node[1]}' must not be assigned in the loop.",
                            "Core.InvalidAccess")
            found = self.var_type(node[1])
            if found and found[1] == "VAR CONSTANT":
                self.report("error", f"'{node[1]}' is a constant and cannot be assigned.", "Core.InvalidAccess")
        return self.infer(node)

    def infer(self, node):
        kind = node[0]
        if kind == "LIT":
            return node[1].type
        if kind == "NAME":
            up = node[1].upper()
            if up == "THIS":
                return self.inst
            if up == "NULL" and self.var_type(node[1]) is None:
                return None
            found = self.var_type(node[1])
            if found is None:
                self.unresolved(node[1])
                return None
            return found[0]
        if kind == "MEMBER":
            if not self.is_var(node):
                name = st_sim.Program.callee_name(node)
                if name is None or self.resolve(name) is None:
                    self.unresolved(name or node[2])
                return None
            owner = self.infer(node[1])
            members = self.members(owner)
            if members is None:
                return None
            if node[2].upper() in members:
                return members[node[2].upper()][0]
            label = owner[1] if isinstance(owner, tuple) else owner
            self.report("error", f"'{node[2]}' is not a member of {label}.", "Core.UnresolvedName")
            return None
        if kind == "INDEX":
            owner = self.infer(node[1])
            index = self.infer(node[2])
            if isinstance(index, str) and index in ELEMENTARY and index not in INTEGERS:
                self.report("error", f"An array index must be an integer, not {index}.", "Core.TypeMismatch")
            if isinstance(owner, tuple) and owner[0] == "ARRAY":
                return owner[1]
            if owner in ("STRING", "WSTRING"):
                return "CHAR" if owner == "STRING" else "WCHAR"
            if owner is not None:
                self.report("error", f"{st_sim.Program.callee_name(node[1]) or 'this'} is not an array.",
                            "Core.TypeMismatch")
            return None
        if kind == "NOT":
            t = self.infer(node[1])
            if isinstance(t, str) and t in ELEMENTARY and t not in BIT_STRINGS | {"BOOL"}:
                self.report("error", f"The operation NOT is not defined for {t}.", "Core.TypeMismatch")
            return t
        if kind == "NEG":
            t = self.infer(node[1])
            if isinstance(t, str) and t in UNSIGNED_OR_BITS | {"BOOL", "STRING", "WSTRING"}:
                self.report("error", f"The operation - is not defined for {t}.", "Core.TypeMismatch")
            return t
        if kind == "BIN":
            op, a, b = node[1], self.infer(node[2]), self.infer(node[3])
            problem = operator_problem(op, a, b)
            if problem:
                self.report("error", problem, "Core.TypeMismatch")
                return None
            if op in ("=", "<>", "<", ">", "<=", ">=", "&&", "||"):
                return "BOOL"
            if isinstance(a, str) and isinstance(b, str):
                return st_sim._common(TV(0, a), TV(0, b))
            return None
        if kind == "CALL":
            return self.call(node)
        return None

    def call(self, node):
        _k, callee, args = node
        types = []
        for name, expr, op in args:
            types.append(self.assign_target(expr) if op == "=>" else self.infer(expr))
        named = [n for n, _e, _o in args if n]
        if callee[0] == "MEMBER" and callee[1][0] == "NAME" and callee[1][1].upper() == "SUPER":
            base = self.owner.extends if self.owner else None
            hit = self.resolve(base) if base else None
            methods = self.methods(hit) if hit else None
            method = (methods or {}).get(callee[2].upper())
            if method is None:
                self.report("error", f"SUPER has no method '{callee[2]}'.", "Core.UnresolvedName")
                return None
            return self.call_pou(method, named, len(args), callee[2])
        if callee[0] == "MEMBER" and self.is_var(callee[1]):          # instance.Method(...)
            owner = self.infer(callee[1])
            methods = self.methods(owner)
            if methods is None:
                return None
            method = methods.get(callee[2].upper(), "MISSING")
            if method == "MISSING":
                self.report("error", f"'{callee[2]}' does not exist or is invalid in current context.",
                            "Core.UnresolvedName")
                return None
            if isinstance(method, st_sim.Pou):
                return self.call_pou(method, named, len(args), callee[2])
            return method
        if self.is_var(callee):                                       # fb(IN := ..., Q => ...)
            t = self.infer(callee)
            members = self.members(t)
            if members is not None:
                if t[0] == "POU" and self.p.pous[t[1]][0].kind != "FUNCTION_BLOCK":
                    self.report("error", f"{t[1]} cannot be called.", "Core.TypeMismatch")
                for n in named:
                    if n.upper() not in members:
                        self.report("error", f"'{n}' is not a parameter of {t[1]}.", "Core.UnresolvedName")
            return None
        name = st_sim.Program.callee_name(callee)
        if name is None:
            return None
        up = _is_global(name)
        if up:
            return self.global_call(up, types)
        hit = self.resolve(name)
        if hit is None:
            if self.inst is not None and "." not in name:            # a method of this class, without THIS
                methods = self.methods(self.inst) or {}
                method = methods.get(name.upper())
                if isinstance(method, st_sim.Pou):
                    return self.call_pou(method, named, len(args), name)
            self.unresolved(name)
            return None
        kind, key = hit
        if kind == "LIB":
            return st_sim_libs.LIBRARY[key][1](types)
        if kind == "POU" and self.p.pous[key][0].kind == "FUNCTION":
            return self.call_pou(self.p.pous[key][0], named, len(args), name, overloads=self.p.pous[key])
        self.report("error", f"'{name}' cannot be called like a function.", "Core.TypeMismatch")
        return None

    def call_pou(self, pou, named, count, label, overloads=None):
        params = []
        for candidate in overloads or [pou]:
            params += [d.name.upper() for d in candidate.vars
                       if d.section in ("VAR_INPUT", "VAR_IN_OUT", "VAR_OUTPUT")]
        for n in named:
            if n.upper() not in params:
                self.report("error", f"'{n}' is not a parameter of {label}.", "Core.UnresolvedName")
        if not named and overloads is None and count > len(params):
            self.report("error", f"{label} takes {len(params)} parameters, not {count}.", "Core.TypeMismatch")
        if pou.return_type is None:
            return None
        return self.static(pou.return_type, (pou.namespace, pou.usings), report=False)

    def global_call(self, up, types):
        if up in ("SHL", "SHR", "ROL", "ROR"):
            t = types[0] if types else None
            if isinstance(t, str) and t in ELEMENTARY and t not in BIT_STRINGS:
                self.report("error", f"{up}: the value must be of a bit-aware type (BYTE, WORD, DWORD, "
                                     f"LWORD), not {t}.", "Core.TypeMismatch")
            return t
        if up in ("LOWER_BOUND", "UPPER_BOUND"):
            return "DINT"
        return up[3:] if up.startswith("TO_") else up.split("_TO_")[1]

    # -- the program as a whole ------------------------------------------------------
    def check_configured(self):
        runs = set()
        for name, ns, usings, _source, _line in getattr(self.p, "configured", []):
            hit = self.resolve(name, (ns, usings))
            if hit:
                runs.add(hit[1])
        for key, pous in self.p.pous.items():
            pou = pous[0]
            if pou.kind == "PROGRAM" and key not in runs:
                self.where = (pou.source, pou.line)
                self.report("warning", f"PROGRAM '{key}' is unused (no CONFIGURATION runs it).", "Check.Unused")


def check(program: st_sim.Program) -> List[Diag]:
    return Checker(program).run()


def check_apax_files(project: str) -> List[Diag]:
    """A library's .st files that .apax/dependencies.json does not list: the
    AX tools (build, the editor) do not see them."""
    deps_path = os.path.join(project, ".apax", "dependencies.json")
    if not os.path.isfile(deps_path):
        return []
    with open(deps_path, encoding="utf-8") as f:
        data = json.load(f)
    entries = data if isinstance(data, list) else data.get("dependencies", data)
    entries = entries if isinstance(entries, list) else list(entries.values())
    out = []
    for entry in entries:
        if not isinstance(entry, dict) or not entry.get("path") or not os.path.isdir(entry["path"]):
            continue
        listed = {f.replace("\\", "/") for f in entry.get("files", [])}
        root = entry["path"]
        for folder in ("src", "test"):
            for dirpath, dirs, names in os.walk(os.path.join(root, folder)):
                dirs[:] = [d for d in dirs if not d.startswith(".")]
                for n in names:
                    if n.lower().endswith(".st"):
                        rel = os.path.relpath(os.path.join(dirpath, n), root).replace("\\", "/")
                        if rel not in listed:
                            out.append(Diag("error", deps_path, 0,
                                            f"{entry.get('name')}: {rel} is not listed in dependencies.json, so "
                                            f"the AX tools do not see it (its names are unresolved); "
                                            f"run apax install, or add it to the entry's files",
                                            "Check.ApaxFiles"))
    return out
