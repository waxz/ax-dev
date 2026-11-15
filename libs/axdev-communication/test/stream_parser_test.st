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
            IF Buffer[LOWER_BOUND(Buffer, 1)] <> BYTE#16#AA THEN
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
            overflowParser : TcpStreamParser;      // a_chunk_too_large_is_refused only
            lyingCodec : FourByteCodec;
            lyingParser : TcpStreamParser;         // bad_codec_sizes_are_counted only
            big : ARRAY[0..16383] OF BYTE;         // a chunk the size of the stream buffer (not on the stack)
        END_VAR

        // A chunk that does not fit is refused and counted; the frames
        // already buffered survive.
        {Test}
        METHOD PUBLIC a_chunk_too_large_is_refused
            VAR_TEMP
                frame : ARRAY[0..3] OF BYTE := [BYTE#16#AA, BYTE#1, BYTE#2, BYTE#3];
                n : INT;
            END_VAR
            overflowParser.Configure(frameCodec := overflowCodec);
            n := INT#4;
            overflowParser.Append(RxTemp := frame, RxCount := n);
            n := INT#16384;                         // BUFFER_CAPACITY: with the 4 already buffered, too much
            overflowParser.Append(RxTemp := big, RxCount := n);
            Equal(actual := overflowParser.OverflowCount, expected := UDINT#1);
            Equal(actual := overflowParser.NextFrame(), expected := TRUE);
            Equal(actual := overflowParser.ExtractedLength, expected := INT#3);
            Equal(actual := overflowParser.ExtractedPayload[2], expected := BYTE#3);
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
