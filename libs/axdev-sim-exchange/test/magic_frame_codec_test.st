USING AxUnit.Assert;
USING AxDev.SimExchange;

// MagicFrameCodec (docs/testing.md, U-CODEC-1..12). The frames are what the
// simulator's TcpFrameCodec.pack produces.
NAMESPACE AxDev.SimExchange.Tests
    {TestFixture}
    CLASS MagicFrameCodecTest
        VAR
            codec : MagicFrameCodec;                  // the Extract helper's (and extract_whole_and_incomplete's)
            packer1 : MagicFrameCodec;              // pack_a_payload only
            packer2 : MagicFrameCodec;              // pack_an_empty_payload only
            packer3 : MagicFrameCodec;              // pack_too_long_is_dropped only
            packer4 : MagicFrameCodec;              // pack_longer_than_the_payload_is_dropped only
            shiftedCodec : MagicFrameCodec;         // extract_from_an_array_not_starting_at_0 only
            found : BOOL;
            skipCount : INT;
            frameSize : INT;
            payloadOffset : INT;
            payloadLength : INT;
        END_VAR

        // U-CODEC-1
        {Test}
        METHOD PUBLIC pack_a_payload
            VAR_TEMP
                payload : ARRAY[0..2] OF BYTE := [BYTE#16#01, BYTE#16#02, BYTE#16#03];
                frame : ARRAY[0..16] OF BYTE := [BYTE#16#12, BYTE#16#34, BYTE#16#56, BYTE#16#78, BYTE#16#00,
                                                 BYTE#16#01, BYTE#16#03, BYTE#16#00, BYTE#16#00, BYTE#16#00,
                                                 BYTE#16#01, BYTE#16#02, BYTE#16#03,
                                                 BYTE#16#12, BYTE#16#34, BYTE#16#56, BYTE#16#78];
            END_VAR

            packer1.SendNodeId := BYTE#0;
            packer1.SendFrameType := BYTE#1;
            packer1.Pack(payload := payload, payloadLength := UDINT#3);
            Equal(actual := TO_DINT(packer1.PackedLength), expected := DINT#17);
            Equal(actual := FirstByteDifference(packer1.PackedBuffer, frame, DINT#17), expected := DINT#-1);
        END_METHOD

        // U-CODEC-2
        {Test}
        METHOD PUBLIC pack_an_empty_payload
            VAR_TEMP
                payload : ARRAY[0..0] OF BYTE;
                frame : ARRAY[0..13] OF BYTE := [BYTE#16#12, BYTE#16#34, BYTE#16#56, BYTE#16#78, BYTE#16#00,
                                                 BYTE#16#07, BYTE#16#00, BYTE#16#00, BYTE#16#00, BYTE#16#00,
                                                 BYTE#16#12, BYTE#16#34, BYTE#16#56, BYTE#16#78];
            END_VAR

            packer2.SendNodeId := BYTE#0;
            packer2.SendFrameType := BYTE#7;
            packer2.Pack(payload := payload, payloadLength := UDINT#0);
            Equal(actual := TO_DINT(packer2.PackedLength), expected := DINT#14);
            Equal(actual := FirstByteDifference(packer2.PackedBuffer, frame, DINT#14), expected := DINT#-1);
        END_METHOD

        // U-CODEC-3: 4097 + 14 bytes do not fit MAX_PACKED_LENGTH (4110).
        {Test}
        METHOD PUBLIC pack_too_long_is_dropped
            VAR_TEMP
                payload : ARRAY[0..2] OF BYTE;
                dropped : UDINT;
            END_VAR

            dropped := packer3.DroppedPackCount;
            packer3.Pack(payload := payload, payloadLength := UDINT#4097);
            Equal(actual := TO_DINT(packer3.PackedLength), expected := DINT#0);
            Equal(actual := TO_DINT(packer3.DroppedPackCount - dropped), expected := DINT#1);
        END_METHOD

        // A length that fits the frame but not the caller's array (10 of 3
        // bytes) is refused too: a frame is never packed from bytes the
        // caller doesn't have.
        {Test}
        METHOD PUBLIC pack_longer_than_the_payload_is_dropped
            VAR_TEMP
                payload : ARRAY[0..2] OF BYTE;
            END_VAR
            packer4.Pack(payload := payload, payloadLength := UDINT#10);
            Equal(actual := TO_DINT(packer4.PackedLength), expected := DINT#0);
            Equal(actual := packer4.DroppedPackCount, expected := UDINT#1);
        END_METHOD

        // U-CODEC-4, 5, 6: a whole frame, one byte short, shorter than the header.
        {Test}
        METHOD PUBLIC extract_whole_and_incomplete
            VAR_TEMP
                frame : ARRAY[0..16] OF BYTE := [BYTE#16#12, BYTE#16#34, BYTE#16#56, BYTE#16#78, BYTE#16#00,
                                                 BYTE#16#01, BYTE#16#03, BYTE#16#00, BYTE#16#00, BYTE#16#00,
                                                 BYTE#16#01, BYTE#16#02, BYTE#16#03,
                                                 BYTE#16#12, BYTE#16#34, BYTE#16#56, BYTE#16#78];
            END_VAR

            THIS.Extract(frame, 17);
            Equal(actual := found, expected := TRUE);
            Equal(actual := frameSize, expected := 17);
            Equal(actual := payloadOffset, expected := 10);
            Equal(actual := payloadLength, expected := 3);
            Equal(actual := TO_DINT(codec.ReceivedFrameType), expected := DINT#1);
            Equal(actual := TO_DINT(codec.ReceivedNodeId), expected := DINT#0);

            THIS.Extract(frame, 16);
            Equal(actual := found, expected := FALSE);
            Equal(actual := skipCount, expected := 0);

            THIS.Extract(frame, 9);
            Equal(actual := found, expected := FALSE);
            Equal(actual := skipCount, expected := 0);
        END_METHOD

        // U-CODEC-7: garbage before the marker is skipped.
        {Test}
        METHOD PUBLIC extract_skips_garbage
            VAR_TEMP
                buffer : ARRAY[0..18] OF BYTE := [BYTE#16#AA, BYTE#16#BB,
                                                  BYTE#16#12, BYTE#16#34, BYTE#16#56, BYTE#16#78, BYTE#16#00,
                                                  BYTE#16#01, BYTE#16#03, BYTE#16#00, BYTE#16#00, BYTE#16#00,
                                                  BYTE#16#01, BYTE#16#02, BYTE#16#03,
                                                  BYTE#16#12, BYTE#16#34, BYTE#16#56, BYTE#16#78];
            END_VAR

            THIS.Extract(buffer, 19);
            Equal(actual := found, expected := FALSE);
            Equal(actual := skipCount, expected := 2);
        END_METHOD

        // U-CODEC-8: no marker at all: all but the last 3 bytes (a split marker) go.
        {Test}
        METHOD PUBLIC extract_without_a_marker
            VAR_TEMP
                buffer : ARRAY[0..11] OF BYTE;
            END_VAR

            THIS.Extract(buffer, 12);
            Equal(actual := found, expected := FALSE);
            Equal(actual := skipCount, expected := 9);
        END_METHOD

        // U-CODEC-9, 10: a negative length, a length above MAX_PAYLOAD_LENGTH.
        {Test}
        METHOD PUBLIC extract_rejects_bad_lengths
            VAR_TEMP
                negative : ARRAY[0..17] OF BYTE := [BYTE#16#12, BYTE#16#34, BYTE#16#56, BYTE#16#78, BYTE#16#00,
                                                    BYTE#16#01, BYTE#16#FF, BYTE#16#FF, BYTE#16#FF, BYTE#16#FF,
                                                    BYTE#0, BYTE#0, BYTE#0, BYTE#0, BYTE#0, BYTE#0, BYTE#0, BYTE#0];
                // length 4097 (16#1001, little-endian): MAX_PAYLOAD_LENGTH (4096) + 1
                tooLong : ARRAY[0..17] OF BYTE := [BYTE#16#12, BYTE#16#34, BYTE#16#56, BYTE#16#78, BYTE#16#00,
                                                   BYTE#16#01, BYTE#16#01, BYTE#16#10, BYTE#16#00, BYTE#16#00,
                                                   BYTE#0, BYTE#0, BYTE#0, BYTE#0, BYTE#0, BYTE#0, BYTE#0, BYTE#0];
            END_VAR

            THIS.Extract(negative, 18);
            Equal(actual := found, expected := FALSE);
            Equal(actual := skipCount, expected := 1);

            THIS.Extract(tooLong, 18);
            Equal(actual := found, expected := FALSE);
            Equal(actual := skipCount, expected := 1);
        END_METHOD

        // U-CODEC-11: the trailing marker does not match.
        {Test}
        METHOD PUBLIC extract_rejects_a_wrong_trailer
            VAR_TEMP
                frame : ARRAY[0..16] OF BYTE := [BYTE#16#12, BYTE#16#34, BYTE#16#56, BYTE#16#78, BYTE#16#00,
                                                 BYTE#16#01, BYTE#16#03, BYTE#16#00, BYTE#16#00, BYTE#16#00,
                                                 BYTE#16#01, BYTE#16#02, BYTE#16#03,
                                                 BYTE#16#12, BYTE#16#34, BYTE#16#56, BYTE#16#00];
            END_VAR

            THIS.Extract(frame, 17);
            Equal(actual := found, expected := FALSE);
            Equal(actual := skipCount, expected := 1);
        END_METHOD

        // U-CODEC-12: a frame that cannot fit the array is skipped, never read past its end.
        {Test}
        METHOD PUBLIC extract_never_reads_past_the_array
            VAR_TEMP
                small : ARRAY[0..99] OF BYTE := [BYTE#16#12, BYTE#16#34, BYTE#16#56, BYTE#16#78, BYTE#16#00,
                                                 BYTE#16#01, BYTE#16#00, BYTE#16#08, BYTE#16#00, BYTE#16#00,
                                                 90(BYTE#16#00)];
            END_VAR

            THIS.Extract(small, 18);
            Equal(actual := found, expected := FALSE);
            Equal(actual := skipCount, expected := 1);
        END_METHOD

        METHOD PRIVATE Extract
            VAR_IN_OUT
                buffer : ARRAY[*] OF BYTE;
            END_VAR
            VAR_INPUT
                bufferLength : INT;
            END_VAR

            codec.TryExtract(
                Buffer := buffer,
                Start := INT#0,
                BufferLength := bufferLength,
                Found => found,
                SkipCount => skipCount,
                FrameSize => frameSize,
                PayloadOffset => payloadOffset,
                PayloadLength => payloadLength
            );
        END_METHOD

        // U-CODEC-13: a frame in an array that does not start at 0, and a
        // BufferLength larger than the array - indexed from the lower bound,
        // never read past the end.
        {Test}
        METHOD PUBLIC extract_from_an_array_not_starting_at_0
            VAR_TEMP
                shifted : ARRAY[10..30] OF BYTE := [BYTE#16#12, BYTE#16#34, BYTE#16#56, BYTE#16#78, BYTE#16#05,
                                                    BYTE#16#01, BYTE#16#03, BYTE#16#00, BYTE#16#00, BYTE#16#00,
                                                    BYTE#16#01, BYTE#16#02, BYTE#16#03,
                                                    BYTE#16#12, BYTE#16#34, BYTE#16#56, BYTE#16#78,
                                                    4(BYTE#16#00)];
            END_VAR

            shiftedCodec.TryExtract(Buffer := shifted, Start := INT#0, BufferLength := INT#17, Found => found, SkipCount => skipCount,
                             FrameSize => frameSize, PayloadOffset => payloadOffset, PayloadLength => payloadLength);
            Equal(actual := found, expected := TRUE);
            Equal(actual := frameSize, expected := INT#17);
            Equal(actual := payloadOffset, expected := INT#10);           // from the array's start
            Equal(actual := payloadLength, expected := INT#3);
            Equal(actual := shiftedCodec.ReceivedNodeId, expected := BYTE#16#05);
            Equal(actual := shiftedCodec.ReceivedFrameType, expected := BYTE#16#01);
            // a length the array cannot hold: clamped to the array, still found
            shiftedCodec.TryExtract(Buffer := shifted, Start := INT#0, BufferLength := INT#1000, Found => found, SkipCount => skipCount,
                             FrameSize => frameSize, PayloadOffset => payloadOffset, PayloadLength => payloadLength);
            Equal(actual := found, expected := TRUE);
            Equal(actual := frameSize, expected := INT#17);
        END_METHOD
    END_CLASS
END_NAMESPACE
