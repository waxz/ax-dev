USING AxUnit.Assert;
USING AxDev.Tests.SimExchange.Io;

// The generated serializers of src/sim_io.st
// (docs/testing.md, U-IO-1, U-IO-2). The expected bytes are what the
// simulator packs for station_1.json; regenerate them with the layout.
NAMESPACE AxDev.Tests.SimExchange.Io.Tests
    {TestFixture}
    CLASS SimIoTest
        VAR
            simIn : Sim_Input;                      // input_bytes_and_back only
            tagIn : Sim_Input;                      // tags_from_and_to_the_frames only
            back : Sim_Input;
            simOut : Sim_Output;
            bytes : ARRAY[0..121] OF BYTE;          // input_bytes_and_back, a_short_buffer_is_left_alone
            outBytes : ARRAY[0..121] OF BYTE;       // output_bytes only
            size : UDINT;
        END_VAR

        // U-IO-1
        {Test}
        METHOD PUBLIC input_bytes_and_back
            VAR_TEMP
                expected : ARRAY[0..17] OF BYTE := [BYTE#16#01, BYTE#16#02, BYTE#16#03, BYTE#16#00, BYTE#16#00,
                                                    BYTE#16#00, BYTE#16#00, BYTE#16#00, BYTE#16#00, BYTE#16#00,
                                                    BYTE#16#40, BYTE#16#42, BYTE#16#0F, BYTE#16#00, BYTE#16#00,
                                                    BYTE#16#00, BYTE#16#00, BYTE#16#00];
            END_VAR

            simIn.button_1_1_1 := TRUE;
            simIn.button_1_3_3 := TRUE;
            simIn.sensor_1_2_1[0] := BYTE#16#03;                      // beams 0 and 1 (bytes 2..5: the banner)
            simIn.clock := LINT#1000000;
            size := AxDev.Tests.SimExchange.Io.SerializeToBytes(startOffset := UDINT#0, value := simIn, dest := bytes);
            Equal(actual := TO_DINT(size), expected := DINT#18);
            Equal(actual := FirstByteDifference(bytes, expected, DINT#18), expected := DINT#-1);

            size := AxDev.Tests.SimExchange.Io.DeserializeFromBytes(startOffset := UDINT#0, source := expected, value := back);
            Equal(actual := TO_DINT(size), expected := DINT#18);
            Equal(actual := back.button_1_1_1, expected := TRUE);
            Equal(actual := back.button_1_1_2, expected := FALSE);
            Equal(actual := back.button_1_3_3, expected := TRUE);
            Equal(actual := back.sensor_1_2_1[0] = BYTE#16#03, expected := TRUE);
            Equal(actual := back.sensor_1_2_1[3] = BYTE#16#00, expected := TRUE);
            Equal(actual := back.sensor_1_3_1[0] = BYTE#16#00, expected := TRUE);
            Equal(actual := back.clock = LINT#1000000, expected := TRUE);
        END_METHOD

        // U-IO-2
        {Test}
        METHOD PUBLIC output_bytes
            VAR_TEMP
                expected : ARRAY[0..121] OF BYTE := [BYTE#16#01, BYTE#16#00, BYTE#16#00, BYTE#16#00, BYTE#16#00,
                                                     BYTE#16#3F, 116(BYTE#16#00)];
            END_VAR

            simOut.led_1_1_1 := TRUE;
            simOut.belt_1_1_1.speed := REAL#0.5;
            size := AxDev.Tests.SimExchange.Io.SerializeToBytes(startOffset := UDINT#0, value := simOut, dest := outBytes);
            Equal(actual := TO_DINT(size), expected := DINT#122);
            Equal(actual := FirstByteDifference(outBytes, expected, DINT#122), expected := DINT#-1);
        END_METHOD

        // U-IO-3: the PLC tags - ReadTags / WriteTags copy between the frames
        // and the tag STRUCT (station_1.json has no renamed tags: the tag
        // names are the generated ones, the component ids).
        {Test}
        METHOD PUBLIC tags_from_and_to_the_frames
            VAR_TEMP
                tags : Sim_Tags;
                frameOut : Sim_Output;
            END_VAR

            tagIn.button_1_2_1 := TRUE;
            tagIn.sensor_1_3_1[0] := BYTE#16#01;                      // beams 0 and 31
            tagIn.sensor_1_3_1[3] := BYTE#16#80;
            AxDev.Tests.SimExchange.Io.ReadTags(source := tagIn, tags := tags);
            Equal(actual := tags.button_1_2_1, expected := TRUE);
            Equal(actual := tags.button_1_1_1, expected := FALSE);
            Equal(actual := tags.sensor_1_3_1[0] = BYTE#16#01, expected := TRUE);
            Equal(actual := tags.sensor_1_3_1[3] = BYTE#16#80, expected := TRUE);

            tags.led_1_2_3 := TRUE;
            tags.belt_1_3_2_speed := REAL#0.75;
            AxDev.Tests.SimExchange.Io.WriteTags(tags := tags, dest := frameOut);
            Equal(actual := frameOut.led_1_2_3, expected := TRUE);
            Equal(actual := frameOut.led_1_1_1, expected := FALSE);
            Equal(actual := frameOut.belt_1_3_2.speed = REAL#0.75, expected := TRUE);
        END_METHOD

        // U-IO-4: a buffer too short for the frame is not touched - the
        // functions return startOffset (nothing read / written).
        {Test}
        METHOD PUBLIC a_short_buffer_is_left_alone
            VAR_TEMP
                short : ARRAY[0..9] OF BYTE := [10(BYTE#16#FF)];
                untouched : Sim_Input;
            END_VAR

            size := AxDev.Tests.SimExchange.Io.DeserializeFromBytes(startOffset := UDINT#0, source := short, value := untouched);
            Equal(actual := TO_DINT(size), expected := DINT#0);
            Equal(actual := untouched.button_1_1_1, expected := FALSE);            // not read
            size := AxDev.Tests.SimExchange.Io.DeserializeFromBytes(startOffset := UDINT#110, source := bytes, value := untouched);
            Equal(actual := TO_DINT(size), expected := DINT#110);                    // 110 + 18 > 122 bytes
            untouched.button_1_1_1 := TRUE;
            size := AxDev.Tests.SimExchange.Io.SerializeToBytes(startOffset := UDINT#0, value := untouched, dest := short);
            Equal(actual := TO_DINT(size), expected := DINT#0);
            Equal(actual := short[0] = BYTE#16#FF, expected := TRUE);                // not written
        END_METHOD
    END_CLASS

    // The index (from 0) of the first of count bytes that differ, or -1.
    FUNCTION FirstByteDifference : DINT
        VAR_IN_OUT
            actual : ARRAY[*] OF BYTE;
            expected : ARRAY[*] OF BYTE;
        END_VAR
        VAR_INPUT
            count : DINT;
        END_VAR
        VAR_TEMP
            i : DINT;
        END_VAR

        FirstByteDifference := DINT#-1;
        FOR i := DINT#0 TO count - DINT#1 DO
            IF actual[LOWER_BOUND(actual, 1) + i] <> expected[LOWER_BOUND(expected, 1) + i] THEN
                FirstByteDifference := i;
                RETURN;
            END_IF;
        END_FOR;
    END_FUNCTION
END_NAMESPACE
