USING System.Strings;        // LengthOf
USING System.Serialization;  // Serialize

NAMESPACE AxDev.Communication

/// test Writes a record of named values for a monitor (the conveyor simulator's
/// plc_foxglove_bridge.py, which turns it into a JSON message): the field
/// names and types once (Schema, when Begin is told to), the values every
/// time (Values) - so a period's work is only Serialize calls, no text.
///
///   rec.Begin(topic := 'stations', withFieldList := reporter.FieldListDue);
///   rec.AddBool('link_ok', linkOk);
///   rec.AddReal('belt_speed', speed);
///   rec.AddBool('stations.0.running', running);   // a number in a name: an array index
///   ok := rec.Finish();
///
/// Add the same fields in the same order every time: the values carry no
/// names, the receiver matches them to the field list by position.
///
/// Bytes (little-endian), matching plc_records.py:
///   Schema: slot BYTE, count UINT, topic STR8, then per field type BYTE + name STR8
///   Values: slot BYTE, count UINT, size UINT, then the values
///   STR8: length byte + characters (how Serialize writes a STRING)
CLASS FINAL RecordWriter
    VAR CONSTANT PUBLIC
        MAX_LENGTH : UINT := UINT#1000;    // + 14 bytes of framing fits TcpClient.MAX_SEND_LENGTH
        TYPE_BOOL : BYTE := BYTE#1;        // 1 byte, 0 / 1
        TYPE_DINT : BYTE := BYTE#2;        // 4 bytes
        TYPE_UDINT : BYTE := BYTE#3;       // 4 bytes
        TYPE_LINT : BYTE := BYTE#4;        // 8 bytes
        TYPE_REAL : BYTE := BYTE#5;        // 4 bytes
        TYPE_LREAL : BYTE := BYTE#6;       // 8 bytes
        TYPE_STRING : BYTE := BYTE#7;      // STR8
        VALUES_HEADER : UDINT := UDINT#5;  // slot, count, size
        SCHEMA_HEADER : UDINT := UDINT#3;  // slot, count
    END_VAR

    VAR PUBLIC
        Slot : BYTE := BYTE#0;             // which record, when one connection sends several
        Schema : ARRAY[0..MAX_LENGTH - UINT#1] OF BYTE;
        SchemaLength : UDINT := UDINT#0;   // 0: this pass wrote no field list
        Values : ARRAY[0..MAX_LENGTH - UINT#1] OF BYTE;
        ValuesLength : UDINT := UDINT#0;
        FieldCount : UINT := UINT#0;
        Overflow : BOOL := FALSE;          // something did not fit: do not send this pass
    END_VAR

    VAR PRIVATE
        withSchema : BOOL := FALSE;
    END_VAR

    METHOD PUBLIC Begin
        VAR_INPUT
            topic : STRING;                // published as /plc/json/<topic>
            withFieldList : BOOL;          // also write the field list (Schema) this pass
        END_VAR

        FieldCount := UINT#0;
        Overflow := FALSE;
        withSchema := withFieldList;
        ValuesLength := VALUES_HEADER;
        SchemaLength := UDINT#0;
        IF withSchema THEN
            SchemaLength := SCHEMA_HEADER;
            THIS.SchemaText(topic);
        END_IF;
    END_METHOD

    /// Writes the headers; TRUE when everything fit.
    METHOD PUBLIC Finish : BOOL
        VAR_TEMP
            size : UINT;
            offset : UDINT;
        END_VAR

        Values[0] := Slot;
        offset := Serialize(UDINT#1, FieldCount, Values, Endianness#Little);
        size := TO_UINT(ValuesLength - VALUES_HEADER);
        offset := Serialize(UDINT#3, size, Values, Endianness#Little);
        IF withSchema THEN
            Schema[0] := Slot;
            offset := Serialize(UDINT#1, FieldCount, Schema, Endianness#Little);
        ELSE
            SchemaLength := UDINT#0;
        END_IF;
        Finish := NOT Overflow;
    END_METHOD

    METHOD PUBLIC AddBool
        VAR_INPUT
            name : STRING;
            value : BOOL;
        END_VAR
        THIS.Field(name, TYPE_BOOL);
        IF THIS.Room(UDINT#1) THEN
            IF value THEN
                Values[TO_DINT(ValuesLength)] := BYTE#1;
            ELSE
                Values[TO_DINT(ValuesLength)] := BYTE#0;
            END_IF;
            ValuesLength := ValuesLength + UDINT#1;
        END_IF;
    END_METHOD

    METHOD PUBLIC AddDint
        VAR_INPUT
            name : STRING;
            value : DINT;
        END_VAR
        THIS.Field(name, TYPE_DINT);
        IF THIS.Room(UDINT#4) THEN
            ValuesLength := Serialize(ValuesLength, value, Values, Endianness#Little);
        END_IF;
    END_METHOD

    METHOD PUBLIC AddUdint
        VAR_INPUT
            name : STRING;
            value : UDINT;
        END_VAR
        THIS.Field(name, TYPE_UDINT);
        IF THIS.Room(UDINT#4) THEN
            ValuesLength := Serialize(ValuesLength, value, Values, Endianness#Little);
        END_IF;
    END_METHOD

    METHOD PUBLIC AddLint
        VAR_INPUT
            name : STRING;
            value : LINT;
        END_VAR
        THIS.Field(name, TYPE_LINT);
        IF THIS.Room(UDINT#8) THEN
            ValuesLength := Serialize(ValuesLength, value, Values, Endianness#Little);
        END_IF;
    END_METHOD

    METHOD PUBLIC AddReal
        VAR_INPUT
            name : STRING;
            value : REAL;
        END_VAR
        THIS.Field(name, TYPE_REAL);
        IF THIS.Room(UDINT#4) THEN
            ValuesLength := Serialize(ValuesLength, value, Values, Endianness#Little);
        END_IF;
    END_METHOD

    METHOD PUBLIC AddLreal
        VAR_INPUT
            name : STRING;
            value : LREAL;
        END_VAR
        THIS.Field(name, TYPE_LREAL);
        IF THIS.Room(UDINT#8) THEN
            ValuesLength := Serialize(ValuesLength, value, Values, Endianness#Little);
        END_IF;
    END_METHOD

    METHOD PUBLIC AddText
        VAR_INPUT
            name : STRING;
            value : STRING;
        END_VAR
        THIS.Field(name, TYPE_STRING);
        IF THIS.Room(UDINT#1 + TO_UDINT(LengthOf(value))) THEN
            ValuesLength := Serialize(ValuesLength, value, Values, Endianness#Little);
        END_IF;
    END_METHOD

    /// Counts the field and, on a schema pass, lists its type and name.
    METHOD PRIVATE Field
        VAR_INPUT
            name : STRING;
            fieldType : BYTE;
        END_VAR
        FieldCount := FieldCount + UINT#1;
        IF withSchema THEN
            IF SchemaLength + UDINT#1 > TO_UDINT(MAX_LENGTH) THEN
                Overflow := TRUE;
                RETURN;
            END_IF;
            Schema[TO_DINT(SchemaLength)] := fieldType;
            SchemaLength := SchemaLength + UDINT#1;
            THIS.SchemaText(name);
        END_IF;
    END_METHOD

    /// A STRING into Schema as STR8 - Serialize writes exactly that.
    METHOD PRIVATE SchemaText
        VAR_INPUT
            text : STRING;
        END_VAR
        IF SchemaLength + UDINT#1 + TO_UDINT(LengthOf(text)) > TO_UDINT(MAX_LENGTH) THEN
            Overflow := TRUE;
            RETURN;
        END_IF;
        SchemaLength := Serialize(SchemaLength, text, Schema);
    END_METHOD

    /// TRUE when count more bytes of values fit; else marks the overflow.
    METHOD PRIVATE Room : BOOL
        VAR_INPUT
            count : UDINT;
        END_VAR
        Room := ValuesLength + count <= TO_UDINT(MAX_LENGTH);
        IF NOT Room THEN
            Overflow := TRUE;
        END_IF;
    END_METHOD
END_CLASS

END_NAMESPACE
