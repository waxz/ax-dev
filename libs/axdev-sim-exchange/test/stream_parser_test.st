USING AxUnit.Assert;
USING AxDev.Communication;
USING AxDev.SimExchange;

// TcpStreamParser (axdev-communication) with MagicFrameCodec
// (docs/testing.md, U-PARSE-1..5). Each test has its own parser, so no
// buffered bytes carry over from another test.
NAMESPACE AxDev.SimExchange.Tests
    {TestFixture}
    CLASS StreamParserTest
        VAR
            codec : MagicFrameCodec;
            parser1, parser2, parser3, parser4, parser5, parser6 : TcpStreamParser;
            garbage : ARRAY[0..15999] OF BYTE;     // zeros: no marker (not on the stack)
            large : ARRAY[0..1013] OF BYTE;        // a frame with a 1000-byte payload
            largeTail : ARRAY[0..713] OF BYTE;     // large[300..1013]
            payload : ARRAY[0..2] OF BYTE := [BYTE#16#01, BYTE#16#02, BYTE#16#03];
            count : INT;
        END_VAR

        // U-PARSE-1: a frame in two reads.
        {Test}
        METHOD PUBLIC frame_split_across_reads
            VAR_TEMP
                first : ARRAY[0..7] OF BYTE := [BYTE#16#12, BYTE#16#34, BYTE#16#56, BYTE#16#78, BYTE#16#00,
                                                BYTE#16#01, BYTE#16#03, BYTE#16#00];
                rest : ARRAY[0..8] OF BYTE := [BYTE#16#00, BYTE#16#00, BYTE#16#01, BYTE#16#02, BYTE#16#03,
                                               BYTE#16#12, BYTE#16#34, BYTE#16#56, BYTE#16#78];
            END_VAR

            parser1.Configure(frameCodec := codec);
            count := 8;
            parser1.Append(RxTemp := first, RxCount := count);
            Equal(actual := parser1.NextFrame(), expected := FALSE);
            count := 9;
            parser1.Append(RxTemp := rest, RxCount := count);
            Equal(actual := parser1.NextFrame(), expected := TRUE);
            Equal(actual := parser1.ExtractedLength, expected := 3);
            Equal(actual := FirstByteDifference(parser1.ExtractedPayload, payload, DINT#3), expected := DINT#-1);
        END_METHOD

        // U-PARSE-2: two frames in one read, one per NextFrame, each with its type.
        {Test}
        METHOD PUBLIC two_frames_in_one_read
            VAR_TEMP
                both : ARRAY[0..30] OF BYTE := [BYTE#16#12, BYTE#16#34, BYTE#16#56, BYTE#16#78, BYTE#16#00,
                                                BYTE#16#01, BYTE#16#03, BYTE#16#00, BYTE#16#00, BYTE#16#00,
                                                BYTE#16#01, BYTE#16#02, BYTE#16#03,
                                                BYTE#16#12, BYTE#16#34, BYTE#16#56, BYTE#16#78,
                                                BYTE#16#12, BYTE#16#34, BYTE#16#56, BYTE#16#78, BYTE#16#00,
                                                BYTE#16#07, BYTE#16#00, BYTE#16#00, BYTE#16#00, BYTE#16#00,
                                                BYTE#16#12, BYTE#16#34, BYTE#16#56, BYTE#16#78];
            END_VAR

            parser2.Configure(frameCodec := codec);
            count := 31;
            parser2.Append(RxTemp := both, RxCount := count);
            Equal(actual := parser2.NextFrame(), expected := TRUE);
            Equal(actual := TO_DINT(codec.ReceivedFrameType), expected := DINT#1);
            Equal(actual := parser2.ExtractedLength, expected := 3);
            Equal(actual := parser2.NextFrame(), expected := TRUE);
            Equal(actual := TO_DINT(codec.ReceivedFrameType), expected := DINT#7);
            Equal(actual := parser2.ExtractedLength, expected := 0);
            Equal(actual := parser2.NextFrame(), expected := FALSE);
        END_METHOD

        // U-PARSE-3: garbage before a frame is dropped.
        {Test}
        METHOD PUBLIC garbage_before_a_frame
            VAR_TEMP
                buffer : ARRAY[0..19] OF BYTE := [BYTE#16#AA, BYTE#16#BB, BYTE#16#CC,
                                                  BYTE#16#12, BYTE#16#34, BYTE#16#56, BYTE#16#78, BYTE#16#00,
                                                  BYTE#16#01, BYTE#16#03, BYTE#16#00, BYTE#16#00, BYTE#16#00,
                                                  BYTE#16#01, BYTE#16#02, BYTE#16#03,
                                                  BYTE#16#12, BYTE#16#34, BYTE#16#56, BYTE#16#78];
            END_VAR

            parser3.Configure(frameCodec := codec);
            count := 20;
            parser3.Append(RxTemp := buffer, RxCount := count);
            Equal(actual := parser3.NextFrame(), expected := TRUE);
            Equal(actual := FirstByteDifference(parser3.ExtractedPayload, payload, DINT#3), expected := DINT#-1);
        END_METHOD

        // U-PARSE-4: Execute takes every frame of a read; the last one is left.
        {Test}
        METHOD PUBLIC execute_leaves_the_last_frame
            VAR_TEMP
                both : ARRAY[0..30] OF BYTE := [BYTE#16#12, BYTE#16#34, BYTE#16#56, BYTE#16#78, BYTE#16#00,
                                                BYTE#16#01, BYTE#16#03, BYTE#16#00, BYTE#16#00, BYTE#16#00,
                                                BYTE#16#01, BYTE#16#02, BYTE#16#03,
                                                BYTE#16#12, BYTE#16#34, BYTE#16#56, BYTE#16#78,
                                                BYTE#16#12, BYTE#16#34, BYTE#16#56, BYTE#16#78, BYTE#16#00,
                                                BYTE#16#07, BYTE#16#00, BYTE#16#00, BYTE#16#00, BYTE#16#00,
                                                BYTE#16#12, BYTE#16#34, BYTE#16#56, BYTE#16#78];
            END_VAR

            parser4.Configure(frameCodec := codec);
            count := 31;
            parser4.Execute(RxTemp := both, RxCount := count);
            Equal(actual := parser4.PayloadReady, expected := TRUE);
            Equal(actual := parser4.ExtractedLength, expected := 0);
            Equal(actual := TO_DINT(codec.ReceivedFrameType), expected := DINT#7);
        END_METHOD

        // U-PARSE-5: a receive array whose lower bound is not 0.
        {Test}
        METHOD PUBLIC receive_array_not_from_zero
            VAR_TEMP
                frame : ARRAY[5..21] OF BYTE := [BYTE#16#12, BYTE#16#34, BYTE#16#56, BYTE#16#78, BYTE#16#00,
                                                 BYTE#16#01, BYTE#16#03, BYTE#16#00, BYTE#16#00, BYTE#16#00,
                                                 BYTE#16#01, BYTE#16#02, BYTE#16#03,
                                                 BYTE#16#12, BYTE#16#34, BYTE#16#56, BYTE#16#78];
            END_VAR

            parser5.Configure(frameCodec := codec);
            count := 17;
            parser5.Append(RxTemp := frame, RxCount := count);
            Equal(actual := parser5.NextFrame(), expected := TRUE);
            Equal(actual := FirstByteDifference(parser5.ExtractedPayload, payload, DINT#3), expected := DINT#-1);
        END_METHOD

        // U-PARSE-6: a frame larger than the room left behind the read
        // position waits for its rest (its bytes move to the front then),
        // never dropped as too large.
        {Test}
        METHOD PUBLIC a_large_frame_near_the_buffer_end
            VAR_TEMP
                i : INT;
            END_VAR

            large[0] := BYTE#16#12;
            large[1] := BYTE#16#34;
            large[2] := BYTE#16#56;
            large[3] := BYTE#16#78;
            large[5] := BYTE#16#01;
            large[6] := BYTE#16#E8;                 // 1000, little-endian
            large[7] := BYTE#16#03;
            FOR i := INT#10 TO INT#1009 DO
                large[i] := BYTE#16#5A;
            END_FOR;
            large[1010] := BYTE#16#12;
            large[1011] := BYTE#16#34;
            large[1012] := BYTE#16#56;
            large[1013] := BYTE#16#78;

            parser6.Configure(frameCodec := codec);
            count := 16000;
            parser6.Append(RxTemp := garbage, RxCount := count);
            Equal(actual := parser6.NextFrame(), expected := FALSE);   // garbage gone, 3 bytes kept
            count := 300;                           // the header and some payload: 384 bytes of room left
            parser6.Append(RxTemp := large, RxCount := count);
            Equal(actual := parser6.NextFrame(), expected := FALSE);   // incomplete, not rejected
            Equal(actual := parser6.RejectedFrameCount, expected := UDINT#0);
            FOR i := INT#0 TO INT#713 DO
                largeTail[i] := large[i + INT#300];
            END_FOR;
            count := 714;
            parser6.Append(RxTemp := largeTail, RxCount := count);
            Equal(actual := parser6.NextFrame(), expected := TRUE);
            Equal(actual := parser6.ExtractedLength, expected := 1000);
            Equal(actual := parser6.ExtractedPayload[999], expected := BYTE#16#5A);
            Equal(actual := TO_DINT(codec.ReceivedFrameType), expected := DINT#1);
        END_METHOD
    END_CLASS
END_NAMESPACE
