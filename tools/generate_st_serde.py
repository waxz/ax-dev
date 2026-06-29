#!/usr/bin/env python3
"""Generate SIMATIC AX ST Serialize/Deserialize helpers for simple STRUCT types."""

from __future__ import annotations

import argparse
import re
from dataclasses import dataclass
from pathlib import Path


ELEMENTARY_TYPES = {
    "BOOL",
    "BYTE",
    "WORD",
    "DWORD",
    "LWORD",
    "SINT",
    "USINT",
    "INT",
    "UINT",
    "DINT",
    "UDINT",
    "LINT",
    "ULINT",
    "REAL",
    "LREAL",
    "CHAR",
    "WCHAR",
    "TIME",
    "LTIME",
    "DATE",
    "LDATE",
    "TIME_OF_DAY",
    "LTIME_OF_DAY",
    "TOD",
    "LTOD",
    "DATE_AND_TIME",
    "LDATE_AND_TIME",
    "DT",
    "LDT",
}

TYPE_BYTE_SIZES = {
    "BOOL": 1,
    "BYTE": 1,
    "SINT": 1,
    "USINT": 1,
    "CHAR": 1,
    "WORD": 2,
    "INT": 2,
    "UINT": 2,
    "WCHAR": 2,
    "DWORD": 4,
    "DINT": 4,
    "UDINT": 4,
    "REAL": 4,
    "TIME": 4,
    "DATE": 4,
    "TIME_OF_DAY": 4,
    "TOD": 4,
    "LWORD": 8,
    "LINT": 8,
    "ULINT": 8,
    "LREAL": 8,
    "LTIME": 8,
    "LDATE": 8,
    "LTIME_OF_DAY": 8,
    "LTOD": 8,
    "DATE_AND_TIME": 8,
    "DT": 8,
    "LDATE_AND_TIME": 8,
    "LDT": 8,
}


@dataclass(frozen=True)
class Field:
    name: str
    type_name: str
    line: int
    array_lower: int | None = None
    array_upper: int | None = None

    @property
    def is_array(self) -> bool:
        return self.array_lower is not None and self.array_upper is not None

    @property
    def element_count(self) -> int:
        if not self.is_array:
            return 1
        return self.array_upper - self.array_lower + 1

    @property
    def declaration_type(self) -> str:
        if not self.is_array:
            return self.type_name
        return f"ARRAY[{self.array_lower}..{self.array_upper}] OF {self.type_name}"


@dataclass(frozen=True)
class FieldElement:
    field: Field
    array_index: int | None = None

    @property
    def type_name(self) -> str:
        return self.field.type_name

    @property
    def display_name(self) -> str:
        if self.array_index is None:
            return self.field.name
        return f"{self.field.name}[{self.array_index}]"

    @property
    def value_expr(self) -> str:
        if self.array_index is None:
            return f"value.{self.field.name}"
        return f"value.{self.field.name}[{self.array_index}]"


@dataclass(frozen=True)
class FieldMapping:
    element: FieldElement
    byte_offset: int
    bit_offset: int | None
    byte_size: int


@dataclass(frozen=True)
class PaddingMapping:
    byte_offset: int
    first_bit: int
    last_bit: int


Mapping = FieldMapping | PaddingMapping


@dataclass(frozen=True)
class StructDef:
    name: str
    fields: list[Field]
    source: Path
    line: int


def strip_comments(text: str) -> str:
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    return re.sub(r"//.*", "", text)


def line_number(text: str, offset: int) -> int:
    return text.count("\n", 0, offset) + 1


def parse_structs(path: Path) -> list[StructDef]:
    original = path.read_text(encoding="utf-8")
    text = strip_comments(original)
    structs: list[StructDef] = []

    pattern = re.compile(
        r"\b(?P<name>[A-Za-z_][A-Za-z0-9_]*)\s*:\s*STRUCT\b(?P<body>.*?)\bEND_STRUCT\s*;",
        re.I | re.S,
    )
    for match in pattern.finditer(text):
        name = match.group("name")
        body = match.group("body")
        base_line = line_number(text, match.start())
        fields = parse_fields(body, base_line)
        if fields:
            structs.append(StructDef(name=name, fields=fields, source=path, line=base_line))
    return structs


def parse_fields(body: str, base_line: int) -> list[Field]:
    fields: list[Field] = []
    for index, raw_line in enumerate(body.splitlines(), start=1):
        line = raw_line.strip()
        if not line:
            continue
        match = re.match(
            r"(?P<name>[A-Za-z_][A-Za-z0-9_]*)"
            r"(?:\s+AT\s+%[A-Za-z][A-Za-z0-9.]*)?"
            r"\s*:\s*"
            r"(?P<type>"
            r"ARRAY\s*\[\s*(?P<array_lower>-?\d+)\s*\.\.\s*(?P<array_upper>-?\d+)\s*\]"
            r"\s+OF\s+(?P<array_type>[A-Za-z_][A-Za-z0-9_]*)"
            r"|[A-Za-z_][A-Za-z0-9_]*"
            r")"
            r"(?:\s*:=\s*[^;]+)?\s*;",
            line,
            flags=re.I,
        )
        if not match:
            continue
        array_type = match.group("array_type")
        if array_type:
            fields.append(
                Field(
                    name=match.group("name"),
                    type_name=array_type.upper(),
                    line=base_line + index,
                    array_lower=int(match.group("array_lower")),
                    array_upper=int(match.group("array_upper")),
                )
            )
            continue

        type_name = match.group("type").upper()
        fields.append(
            Field(name=match.group("name"), type_name=type_name, line=base_line + index)
        )
    return fields


def validate_struct(struct: StructDef) -> list[str]:
    errors: list[str] = []
    seen: set[str] = set()
    for field in struct.fields:
        if field.name.lower() in seen:
            errors.append(f"{struct.source}:{field.line}: duplicate field {field.name!r}")
        seen.add(field.name.lower())
        if field.is_array and field.element_count <= 0:
            errors.append(
                f"{struct.source}:{field.line}: unsupported field {field.name!r} "
                f"of type {field.declaration_type!r}; array upper bound must be >= lower bound"
            )
        if field.type_name not in ELEMENTARY_TYPES:
            errors.append(
                f"{struct.source}:{field.line}: unsupported field {field.name!r} "
                f"of type {field.declaration_type!r}; only elementary fields and "
                "one-dimensional arrays of elementary fields are generated"
            )
    return errors


def iter_field_elements(field: Field) -> list[FieldElement]:
    if not field.is_array:
        return [FieldElement(field=field)]
    return [
        FieldElement(field=field, array_index=array_index)
        for array_index in range(field.array_lower, field.array_upper + 1)
    ]


def build_mapping(struct: StructDef) -> tuple[list[Mapping], int]:
    mapping: list[Mapping] = []
    byte_offset = 0
    bit_offset = 0

    for field in struct.fields:
        for element in iter_field_elements(field):
            if element.type_name == "BOOL":
                mapping.append(
                    FieldMapping(
                        element=element,
                        byte_offset=byte_offset,
                        bit_offset=bit_offset,
                        byte_size=1,
                    )
                )
                bit_offset += 1
                if bit_offset == 8:
                    byte_offset += 1
                    bit_offset = 0
                continue

            if bit_offset:
                mapping.append(
                    PaddingMapping(
                        byte_offset=byte_offset,
                        first_bit=bit_offset,
                        last_bit=7,
                    )
                )
                byte_offset += 1
                bit_offset = 0

            byte_size = TYPE_BYTE_SIZES[element.type_name]
            mapping.append(
                FieldMapping(
                    element=element,
                    byte_offset=byte_offset,
                    bit_offset=None,
                    byte_size=byte_size,
                )
            )
            byte_offset += byte_size

    if bit_offset:
        mapping.append(
            PaddingMapping(
                byte_offset=byte_offset,
                first_bit=bit_offset,
                last_bit=7,
            )
        )
        byte_offset += 1

    return mapping, byte_offset


def emit_mapping_comment(mapping: list[Mapping], total_size: int) -> list[str]:
    lines = ["// Byte mapping, relative to startOffset:"]
    for item in mapping:
        if isinstance(item, PaddingMapping):
            lines.append(
                f"//   <padding> -> byte {item.byte_offset}, bits {item.first_bit}..{item.last_bit}"
            )
            continue

        if item.bit_offset is not None:
            lines.append(
                f"//   {item.element.display_name} -> byte {item.byte_offset}, bit {item.bit_offset}"
            )
            continue

        if item.byte_size == 1:
            byte_range = f"byte {item.byte_offset}"
        else:
            byte_range = f"bytes {item.byte_offset}..{item.byte_offset + item.byte_size - 1}"
        lines.append(f"//   {item.element.display_name} -> {byte_range}")

    lines.append(f"// Total serialized size: {total_size} byte(s)")
    return lines


def emit_struct_helpers(struct: StructDef) -> str:
    mapping, total_size = build_mapping(struct)
    lines: list[str] = [
        f"// Generated from {struct.source.as_posix()}:{struct.line}",
        *emit_mapping_comment(mapping, total_size),
        f"FUNCTION DeserializeFromBytes : UDINT",
        "    VAR_INPUT",
        "        startOffset : UDINT := UDINT#0;",
        "    END_VAR",
        "    VAR_IN_OUT",
        "        source : ARRAY[*] OF BYTE;",
        f"        value : {struct.name};",
        "    END_VAR",
        "    VAR_TEMP",
        "        offset : UDINT;",
        "        baseIdx : DINT;",
        "        byteIdx : DINT;",
        "    END_VAR",
        "",
        "    offset := startOffset;",
        "    baseIdx := LOWER_BOUND(source, 1);",
    ]

    last_bool_byte: int | None = None
    for item in mapping:
        if isinstance(item, PaddingMapping):
            lines.append("    offset := offset + UDINT#1;")
            last_bool_byte = None
            continue

        if item.bit_offset is not None:
            if last_bool_byte != item.byte_offset:
                if last_bool_byte is not None:
                    lines.append("    offset := offset + UDINT#1;")
                lines.append("    byteIdx := baseIdx + TO_DINT(offset);")
                last_bool_byte = item.byte_offset
            lines.append(
                f"    {item.element.value_expr} := GetBit(source[byteIdx], USINT#{item.bit_offset});"
            )
            continue

        if last_bool_byte is not None:
            lines.append("    offset := offset + UDINT#1;")
        lines.append(f"    offset := Deserialize(offset, source, {item.element.value_expr});")
        last_bool_byte = None

    if last_bool_byte is not None:
        lines.append("    offset := offset + UDINT#1;")

    lines.extend(
        [
            f"    DeserializeFromBytes := offset;",
            "END_FUNCTION",
            "",
            f"FUNCTION SerializeToBytes : UDINT",
            "    VAR_INPUT",
            "        startOffset : UDINT := UDINT#0;",
            "    END_VAR",
            "    VAR_IN_OUT",
            f"        value : {struct.name};",
            "        dest : ARRAY[*] OF BYTE;",
            "    END_VAR",
            "    VAR_TEMP",
            "        offset : UDINT;",
            "        baseIdx : DINT;",
            "        byteIdx : DINT;",
            "    END_VAR",
            "",
            "    offset := startOffset;",
            "    baseIdx := LOWER_BOUND(dest, 1);",
        ]
    )

    last_bool_byte = None
    for item in mapping:
        if isinstance(item, PaddingMapping):
            lines.append("    offset := offset + UDINT#1;")
            last_bool_byte = None
            continue

        if item.bit_offset is not None:
            if last_bool_byte != item.byte_offset:
                if last_bool_byte is not None:
                    lines.append("    offset := offset + UDINT#1;")
                lines.append("    byteIdx := baseIdx + TO_DINT(offset);")
                lines.append("    dest[byteIdx] := BYTE#16#00;")
                last_bool_byte = item.byte_offset
            lines.append(
                "    dest[byteIdx] := SetBit("
                f"value := dest[byteIdx], index := USINT#{item.bit_offset}, "
                f"bitValue := {item.element.value_expr});"
            )
            continue

        if last_bool_byte is not None:
            lines.append("    offset := offset + UDINT#1;")
        lines.append(f"    offset := Serialize(offset, {item.element.value_expr}, dest);")
        last_bool_byte = None

    if last_bool_byte is not None:
        lines.append("    offset := offset + UDINT#1;")

    lines.extend([f"    SerializeToBytes := offset;", "END_FUNCTION", ""])
    return "\n".join(lines)


def generate(paths: list[Path]) -> tuple[str, list[str]]:
    structs: list[StructDef] = []
    errors: list[str] = []
    for path in paths:
        structs.extend(parse_structs(path))

    for struct in structs:
        errors.extend(validate_struct(struct))

    if errors:
        return "", errors

    output = [
        "// -----------------------------------------------------------------------------",
        "// <auto-generated>",
        "// Generated by tools/generate_st_serde.py. Do not edit by hand.",
        "// -----------------------------------------------------------------------------",
        "USING System.Serialization;",
        "USING System.BitAccess;",
        "",
    ]
    for struct in structs:
        output.append(emit_struct_helpers(struct))
    return "\n".join(output), []


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Generate AX ST Serialize/Deserialize helpers for simple STRUCT types."
    )
    parser.add_argument("inputs", nargs="+", type=Path, help="ST source files to scan")
    parser.add_argument("-o", "--output", type=Path, help="Write generated ST to this file")
    args = parser.parse_args()

    missing = [str(path) for path in args.inputs if not path.exists()]
    if missing:
        parser.error(f"input file(s) not found: {', '.join(missing)}")

    generated, errors = generate(args.inputs)
    if errors:
        for error in errors:
            print(error)
        return 1

    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(generated, encoding="utf-8", newline="\n")
    else:
        print(generated)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
