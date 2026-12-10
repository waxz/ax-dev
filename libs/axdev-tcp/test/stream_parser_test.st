USING AxUnit.Assert;
USING AxDev.Communication;

NAMESPACE AxDev.Communication.Tests

    // A test codec: a frame is 4 bytes, 16#AA then a 3-byte payload; any
    // other first byte is skipped. With Lie set it claims a frame larger
    // than the buffer, which the parser must reject.
    CLASS FourByteCodec IMPLEMENTS IFrameCodec
        VAR PUBLIC
            Lie : BOOL := FALSE;
        END_VAR

        METHOD PUBLIC Pack
            VAR_IN_OUT
                payload : ARRAY[*] OF BYTE;
            END_VAR
            VAR_INPUT
                payloadLength : UDINT;
            END_VAR
            RETURN;                                 // not used by the parser tests
        END_METHOD

        METHOD PUBLIC TryExtract
            VAR_IN_OUT
                Buffer : ARRAY[*] OF BYTE;
            END_VAR
            VAR_INPUT
                Start : INT;
                BufferLength : INT;
            END_VAR
            VAR_OUTPUT
                Found : BOOL;
                SkipCount : INT;
                FrameSize : INT;
                PayloadOffset : INT;
                PayloadLength : INT;
            END_VAR
            Found := FALSE;
            SkipCount := INT#0;
            IF Buffer[LOWER_BOUND(Buffer, 1) + TO_DINT(Start)] <> BYTE#16#AA THEN
                SkipCount := INT#1;
                RETURN;
            END_IF;
            IF BufferLength < INT#4 THEN
                RETURN;
            END_IF;
            Found := TRUE;
            FrameSize := INT#4;
            PayloadOffset := INT#1;
            PayloadLength := INT#3;
            IF Lie THEN
                FrameSize := BufferLength + INT#1;
            END_IF;
        END_METHOD
    END_CLASS

    {TestFixture}
    CLASS StreamParserTest
        VAR
            overflowCodec : FourByteCodec;
            overflowParser : TcpStreamParser;      // a_chunk_that_does_not_fit_pushes_the_oldest_out only
            hugeCodec : FourByteCodec;
            hugeParser : TcpStreamParser;          // a_chunk_larger_than_the_buffer_keeps_its_tail only
            backlogCodec : FourByteCodec;
            backlogParser : TcpStreamParser;       // a_backlog_survives_the_move_to_the_front only
            lyingCodec : FourByteCodec;
            lyingParser : TcpStreamParser;         // bad_codec_sizes_are_counted only
            big : ARRAY[0..16383] OF BYTE;         // a chunk the size of the stream buffer (not on the stack)
            huge : ARRAY[0..16387] OF BYTE;        // a chunk 4 bytes larger than the stream buffer
        END_VAR

        // A chunk that does not fit pushes the OLDEST unread bytes out
        // (counted): the newest data wins.
        {Test}
        METHOD PUBLIC a_chunk_that_does_not_fit_pushes_the_oldest_out
            VAR_TEMP
                frame : ARRAY[0..3] OF BYTE := [BYTE#16#AA, BYTE#1, BYTE#2, BYTE#3];
                n : INT;
            END_VAR
            overflowParser.Configure(frameCodec := overflowCodec);
            n := INT#4;
            overflowParser.Append(RxTemp := frame, RxCount := n);
            big[0] := BYTE#16#AA;
            big[1] := BYTE#4;
            big[2] := BYTE#5;
            big[3] := BYTE#6;
            n := INT#16384;                         // BUFFER_CAPACITY: with the 4 already buffered, too much
            overflowParser.Append(RxTemp := big, RxCount := n);
            Equal(actual := overflowParser.OverflowCount, expected := UDINT#1);
            Equal(actual := overflowParser.DroppedBytes, expected := UDINT#4);
            Equal(actual := overflowParser.NextFrame(), expected := TRUE);
            Equal(actual := overflowParser.ExtractedLength, expected := INT#3);
            Equal(actual := overflowParser.ExtractedPayload[0], expected := BYTE#4);
            Equal(actual := overflowParser.ExtractedPayload[2], expected := BYTE#6);
        END_METHOD

        // A chunk larger than the whole buffer keeps its last BUFFER_CAPACITY
        // bytes; its head is counted as dropped. Never an INT overflow.
        {Test}
        METHOD PUBLIC a_chunk_larger_than_the_buffer_keeps_its_tail
            VAR_TEMP
                n : INT;
            END_VAR
            hugeParser.Configure(frameCodec := hugeCodec);
            huge[0] := BYTE#16#AA;                  // dropped: in the 4 bytes too many
            huge[4] := BYTE#16#AA;
            huge[5] := BYTE#7;
            huge[6] := BYTE#8;
            huge[7] := BYTE#9;
            n := INT#16388;
            hugeParser.Append(RxTemp := huge, RxCount := n);
            Equal(actual := hugeParser.OverflowCount, expected := UDINT#1);
            Equal(actual := hugeParser.DroppedBytes, expected := UDINT#4);
            Equal(actual := hugeParser.NextFrame(), expected := TRUE);
            Equal(actual := hugeParser.ExtractedPayload[0], expected := BYTE#7);
            Equal(actual := hugeParser.ExtractedPayload[2], expected := BYTE#9);
        END_METHOD

        // Frames left unread pile up while the read position walks through
        // the buffer; moving them to the front keeps every byte in order.
        {Test}
        METHOD PUBLIC a_backlog_survives_the_move_to_the_front
            VAR_TEMP
                chunk : ARRAY[0..11] OF BYTE := [BYTE#16#AA, BYTE#1, BYTE#2, BYTE#3, BYTE#16#AA, BYTE#4, BYTE#5, BYTE#6,
                                                 BYTE#16#AA, BYTE#7, BYTE#8, BYTE#9];
                n : INT;
                i : INT;
                expected : BYTE;
                wrong : INT;
            END_VAR
            backlogParser.Configure(frameCodec := backlogCodec);
            wrong := INT#0;
            expected := BYTE#1;
            FOR i := INT#1 TO INT#2000 DO           // 24000 bytes through a 16384-byte buffer, 4000 left behind
                n := INT#12;
                backlogParser.Append(RxTemp := chunk, RxCount := n);
                IF backlogParser.NextFrame() AND backlogParser.ExtractedPayload[0] <> expected THEN
                    wrong := wrong + INT#1;
                END_IF;
                expected := TO_BYTE((TO_INT(expected) + INT#2) MOD INT#9 + INT#1);    // 1, 4, 7, 1, ...
                IF backlogParser.NextFrame() AND backlogParser.ExtractedPayload[0] <> expected THEN
                    wrong := wrong + INT#1;
                END_IF;
                expected := TO_BYTE((TO_INT(expected) + INT#2) MOD INT#9 + INT#1);
            END_FOR;
            WHILE backlogParser.NextFrame() DO
                IF backlogParser.ExtractedPayload[0] <> expected THEN
                    wrong := wrong + INT#1;
                END_IF;
                expected := TO_BYTE((TO_INT(expected) + INT#2) MOD INT#9 + INT#1);
            END_WHILE;
            Equal(actual := wrong, expected := INT#0);
            Equal(actual := backlogParser.PayloadReadyCount, expected := UDINT#6000);
            Equal(actual := backlogParser.OverflowCount, expected := UDINT#0);
        END_METHOD

        // A codec answer that fails the size checks is counted and its
        // bytes are dropped one at a time, never extracted.
        {Test}
        METHOD PUBLIC bad_codec_sizes_are_counted
            VAR_TEMP
                frames : ARRAY[0..7] OF BYTE := [BYTE#16#AA, BYTE#1, BYTE#2, BYTE#3,
                                                 BYTE#16#AA, BYTE#4, BYTE#5, BYTE#6];
                n : INT;
            END_VAR
            lyingParser.Configure(frameCodec := lyingCodec);
            n := INT#8;
            lyingParser.Append(RxTemp := frames, RxCount := n);
            lyingCodec.Lie := TRUE;
            Equal(actual := lyingParser.NextFrame(), expected := FALSE);
            Equal(actual := lyingParser.RejectedFrameCount > UDINT#0, expected := TRUE);
            Equal(actual := lyingParser.RejectedFrameCount, expected := UDINT#2);   // one per 16#AA
        END_METHOD
    END_CLASS

END_NAMESPACE
