USING AxUnit.Assert;
USING AxDev.Communication;

// RecordWriter's bytes (docs/testing.md, U-REC-1..4). The expected bytes are
// what the simulator's plc_records.py packs for the same fields and values.
NAMESPACE AxDev.Communication.Tests
    {TestFixture}
    CLASS RecordWriterTest
        VAR
            rec1 : RecordWriter;                  // field_list_and_values only
            rec2 : RecordWriter;                  // values_only only
            rec3 : RecordWriter;                  // udint_dint_and_text only
            rec4 : RecordWriter;                  // overflow_is_reported only
        END_VAR

        // U-REC-1: field list and values of a BOOL and a REAL.
        {Test}
        METHOD PUBLIC field_list_and_values
            VAR_TEMP
                fieldList : ARRAY[0..11] OF BYTE := [BYTE#16#00, BYTE#16#02, BYTE#16#00, BYTE#16#01, BYTE#16#74,
                                                     BYTE#16#01, BYTE#16#02, BYTE#16#6F, BYTE#16#6B,
                                                     BYTE#16#05, BYTE#16#01, BYTE#16#76];
                values : ARRAY[0..9] OF BYTE := [BYTE#16#00, BYTE#16#02, BYTE#16#00, BYTE#16#05, BYTE#16#00,
                                                 BYTE#16#01, BYTE#16#00, BYTE#16#00, BYTE#16#00, BYTE#16#3F];
            END_VAR

            rec1.Slot := BYTE#0;
            rec1.Begin(topic := 't', withFieldList := TRUE);
            rec1.AddBool('ok', TRUE);
            rec1.AddReal('v', REAL#0.5);
            Equal(actual := rec1.Finish(), expected := TRUE);
            Equal(actual := TO_DINT(rec1.FieldCount), expected := DINT#2);
            Equal(actual := TO_DINT(rec1.SchemaLength), expected := DINT#12);
            Equal(actual := FirstByteDifference(rec1.Schema, fieldList, DINT#12), expected := DINT#-1);
            Equal(actual := TO_DINT(rec1.ValuesLength), expected := DINT#10);
            Equal(actual := FirstByteDifference(rec1.Values, values, DINT#10), expected := DINT#-1);
        END_METHOD

        // U-REC-2: without the field list, the same values and no list.
        {Test}
        METHOD PUBLIC values_only
            VAR_TEMP
                values : ARRAY[0..9] OF BYTE := [BYTE#16#00, BYTE#16#02, BYTE#16#00, BYTE#16#05, BYTE#16#00,
                                                 BYTE#16#01, BYTE#16#00, BYTE#16#00, BYTE#16#00, BYTE#16#3F];
            END_VAR

            rec2.Slot := BYTE#0;
            rec2.Begin(topic := 't', withFieldList := FALSE);
            rec2.AddBool('ok', TRUE);
            rec2.AddReal('v', REAL#0.5);
            Equal(actual := rec2.Finish(), expected := TRUE);
            Equal(actual := TO_DINT(rec2.SchemaLength), expected := DINT#0);
            Equal(actual := TO_DINT(rec2.ValuesLength), expected := DINT#10);
            Equal(actual := FirstByteDifference(rec2.Values, values, DINT#10), expected := DINT#-1);
        END_METHOD

        // U-REC-3: slot 1, UDINT, negative DINT and text.
        {Test}
        METHOD PUBLIC udint_dint_and_text
            VAR_TEMP
                fieldList : ARRAY[0..13] OF BYTE := [BYTE#16#01, BYTE#16#03, BYTE#16#00, BYTE#16#01, BYTE#16#78,
                                                     BYTE#16#03, BYTE#16#01, BYTE#16#6E,
                                                     BYTE#16#02, BYTE#16#01, BYTE#16#64,
                                                     BYTE#16#07, BYTE#16#01, BYTE#16#73];
                values : ARRAY[0..15] OF BYTE := [BYTE#16#01, BYTE#16#03, BYTE#16#00, BYTE#16#0B, BYTE#16#00,
                                                  BYTE#16#02, BYTE#16#01, BYTE#16#00, BYTE#16#00,
                                                  BYTE#16#FE, BYTE#16#FF, BYTE#16#FF, BYTE#16#FF,
                                                  BYTE#16#02, BYTE#16#61, BYTE#16#62];
            END_VAR

            rec3.Slot := BYTE#1;
            rec3.Begin(topic := 'x', withFieldList := TRUE);
            rec3.AddUdint('n', UDINT#258);
            rec3.AddDint('d', DINT#-2);
            rec3.AddText('s', 'ab');
            Equal(actual := rec3.Finish(), expected := TRUE);
            Equal(actual := TO_DINT(rec3.SchemaLength), expected := DINT#14);
            Equal(actual := FirstByteDifference(rec3.Schema, fieldList, DINT#14), expected := DINT#-1);
            Equal(actual := TO_DINT(rec3.ValuesLength), expected := DINT#16);
            Equal(actual := FirstByteDifference(rec3.Values, values, DINT#16), expected := DINT#-1);
        END_METHOD

        // U-REC-4: 124 LREALs fit (5 + 124 * 8 = 997 bytes), the 125th does not.
        {Test}
        METHOD PUBLIC overflow_is_reported
            VAR_TEMP
                i : INT;
            END_VAR

            rec4.Slot := BYTE#0;
            rec4.Begin(topic := 't', withFieldList := FALSE);
            FOR i := 1 TO 124 DO
                rec4.AddLreal('v', LREAL#1.0);
            END_FOR;
            Equal(actual := rec4.Overflow, expected := FALSE);
            rec4.AddLreal('v', LREAL#1.0);
            Equal(actual := rec4.Overflow, expected := TRUE);
            Equal(actual := rec4.Finish(), expected := FALSE);
        END_METHOD
    END_CLASS
END_NAMESPACE
