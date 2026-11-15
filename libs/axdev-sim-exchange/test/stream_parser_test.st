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
            parser1, parser2, parser3, parser4, parser5 : TcpStreamParser;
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
    END_CLASS
END_NAMESPACE
