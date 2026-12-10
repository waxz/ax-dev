USING AxUnit.Assert;
USING AxDev.Communication;

NAMESPACE AxDev.Communication.Tests

    // The ready-made codecs (frame_codecs.st) through a real TcpStreamParser: what Pack makes is what the parser
    // takes apart, split across chunks, with garbage, and refused when it should be.
    /// One test's own instances and helpers (a fixture field shared between tests makes them depend on order).
    CLASS PUBLIC FrameCodecsTestRig
        VAR PUBLIC
            lp : LengthPrefixCodec;
            lpParser : TcpStreamParser;
            dl : DelimiterCodec;
            dlParser : TcpStreamParser;
            fx : FixedSizeCodec;
            fxParser : TcpStreamParser;
            resetCodec : FixedSizeCodec;
            resetParser : TcpStreamParser;
            data : ARRAY[0..15] OF BYTE := [BYTE#1, BYTE#2, BYTE#3, BYTE#4, BYTE#5, BYTE#6, BYTE#7, BYTE#8,
                                            BYTE#9, BYTE#10, BYTE#11, BYTE#12, BYTE#13, BYTE#14, BYTE#15, BYTE#16];
            stream : ARRAY[0..63] OF BYTE;
        END_VAR

    END_CLASS

    {TestFixture}
    CLASS FrameCodecsTest
        VAR
            r1 : FrameCodecsTestRig;
            r2 : FrameCodecsTestRig;
            r3 : FrameCodecsTestRig;
            r4 : FrameCodecsTestRig;
            r5 : FrameCodecsTestRig;
            r6 : FrameCodecsTestRig;
            r7 : FrameCodecsTestRig;
            r8 : FrameCodecsTestRig;
            r9 : FrameCodecsTestRig;
            r10 : FrameCodecsTestRig;
            r11 : FrameCodecsTestRig;
            r12 : FrameCodecsTestRig;
        END_VAR


        // ---- LengthPrefixCodec ------------------------------------------------------------------------------

        {Test}
        METHOD PUBLIC length_prefix_packs_a_little_endian_two_byte_length
            r1.lp.PrefixSize := INT#2;
            r1.lp.Pack(payload := r1.data, payloadLength := UDINT#3);
            Equal(actual := r1.lp.PackedLength, expected := UDINT#5);
            Equal(actual := r1.lp.PackedBuffer[0], expected := BYTE#3);
            Equal(actual := r1.lp.PackedBuffer[1], expected := BYTE#0);
            Equal(actual := r1.lp.PackedBuffer[2], expected := BYTE#1);
            Equal(actual := r1.lp.PackedBuffer[4], expected := BYTE#3);
        END_METHOD

        {Test}
        METHOD PUBLIC length_prefix_packs_a_big_endian_four_byte_length_that_counts_itself
            r2.lp.PrefixSize := INT#4;
            r2.lp.BigEndian := TRUE;
            r2.lp.IncludesPrefix := TRUE;
            r2.lp.Pack(payload := r2.data, payloadLength := UDINT#2);
            Equal(actual := r2.lp.PackedLength, expected := UDINT#6);
            Equal(actual := r2.lp.PackedBuffer[0], expected := BYTE#0);
            Equal(actual := r2.lp.PackedBuffer[3], expected := BYTE#6);       // 4 + 2
            Equal(actual := r2.lp.PackedBuffer[5], expected := BYTE#2);
        END_METHOD

        {Test}
        METHOD PUBLIC length_prefix_round_trips_through_the_parser_in_pieces
            VAR_TEMP
                n : INT;
            END_VAR
            r3.lp.PrefixSize := INT#2;
            r3.lpParser.Configure(frameCodec := r3.lp);
            r3.lp.Pack(payload := r3.data, payloadLength := UDINT#4);              // 6 bytes: 4 0 1 2 3 4
            r3.stream[0] := r3.lp.PackedBuffer[0];
            r3.stream[1] := r3.lp.PackedBuffer[1];
            r3.stream[2] := r3.lp.PackedBuffer[2];
            n := INT#3;                                                      // the length and one payload byte
            r3.lpParser.Append(RxTemp := r3.stream, RxCount := n);
            Equal(actual := r3.lpParser.NextFrame(), expected := FALSE);        // the rest is not here yet
            r3.stream[0] := r3.lp.PackedBuffer[3];
            r3.stream[1] := r3.lp.PackedBuffer[4];
            r3.stream[2] := r3.lp.PackedBuffer[5];
            r3.lpParser.Append(RxTemp := r3.stream, RxCount := n);
            Equal(actual := r3.lpParser.NextFrame(), expected := TRUE);
            Equal(actual := r3.lpParser.ExtractedLength, expected := INT#4);
            Equal(actual := r3.lpParser.ExtractedPayload[0], expected := BYTE#1);
            Equal(actual := r3.lpParser.ExtractedPayload[3], expected := BYTE#4);
        END_METHOD

        {Test}
        METHOD PUBLIC length_prefix_drops_what_is_buffered_on_an_impossible_length
            VAR_TEMP
                n : INT;
            END_VAR
            r4.lp.PrefixSize := INT#2;
            r4.lp.MaxPayload := INT#8;
            r4.lpParser.Configure(frameCodec := r4.lp);
            r4.stream[0] := BYTE#200;                                           // 200 bytes: more than MaxPayload
            r4.stream[1] := BYTE#0;
            r4.stream[2] := BYTE#9;
            n := INT#3;
            r4.lpParser.Append(RxTemp := r4.stream, RxCount := n);
            Equal(actual := r4.lpParser.NextFrame(), expected := FALSE);
            Equal(actual := r4.lp.Resyncs, expected := UDINT#1);
            Equal(actual := r4.lpParser.Buffered(), expected := INT#0);
        END_METHOD

        {Test}
        METHOD PUBLIC length_prefix_refuses_a_payload_over_its_limit
            r5.lp.MaxPayload := INT#2;
            r5.lp.Pack(payload := r5.data, payloadLength := UDINT#3);
            Equal(actual := r5.lp.PackedLength, expected := UDINT#0);
            Equal(actual := r5.lp.DroppedPackCount, expected := UDINT#1);
        END_METHOD

        // ---- DelimiterCodec ---------------------------------------------------------------------------------

        {Test}
        METHOD PUBLIC delimiter_takes_each_line_of_a_chunk_in_turn
            VAR_TEMP
                n : INT;
            END_VAR
            r6.dlParser.Configure(frameCodec := r6.dl);                            // end byte 16#0A, no start
            r6.stream[0] := BYTE#16#41;                                         // "A\nBC\n"
            r6.stream[1] := BYTE#16#0A;
            r6.stream[2] := BYTE#16#42;
            r6.stream[3] := BYTE#16#43;
            r6.stream[4] := BYTE#16#0A;
            n := INT#5;
            r6.dlParser.Append(RxTemp := r6.stream, RxCount := n);
            Equal(actual := r6.dlParser.NextFrame(), expected := TRUE);
            Equal(actual := r6.dlParser.ExtractedLength, expected := INT#1);
            Equal(actual := r6.dlParser.ExtractedPayload[0], expected := BYTE#16#41);
            Equal(actual := r6.dlParser.NextFrame(), expected := TRUE);
            Equal(actual := r6.dlParser.ExtractedLength, expected := INT#2);
            Equal(actual := r6.dlParser.ExtractedPayload[1], expected := BYTE#16#43);
            Equal(actual := r6.dlParser.NextFrame(), expected := FALSE);
        END_METHOD

        {Test}
        METHOD PUBLIC delimiter_with_start_skips_garbage_and_a_cut_off_frame
            VAR_TEMP
                n : INT;
            END_VAR
            r7.dl.UseStart := TRUE;                                             // STX 16#02 .. 16#0A
            r7.dlParser.Configure(frameCodec := r7.dl);
            r7.stream[0] := BYTE#16#99;                                         // garbage
            r7.stream[1] := BYTE#16#02;                                         // a frame that is cut off ...
            r7.stream[2] := BYTE#16#11;
            r7.stream[3] := BYTE#16#02;                                         // ... by the next start
            r7.stream[4] := BYTE#16#21;
            r7.stream[5] := BYTE#16#22;
            r7.stream[6] := BYTE#16#0A;
            n := INT#7;
            r7.dlParser.Append(RxTemp := r7.stream, RxCount := n);
            Equal(actual := r7.dlParser.NextFrame(), expected := TRUE);
            Equal(actual := r7.dlParser.ExtractedLength, expected := INT#2);
            Equal(actual := r7.dlParser.ExtractedPayload[0], expected := BYTE#16#21);
            Equal(actual := r7.dlParser.ExtractedPayload[1], expected := BYTE#16#22);
        END_METHOD

        {Test}
        METHOD PUBLIC delimiter_drops_a_line_that_never_ends
            VAR_TEMP
                n : INT;
                i : INT;
            END_VAR
            r8.dl.MaxPayload := INT#4;
            r8.dlParser.Configure(frameCodec := r8.dl);
            FOR i := INT#0 TO INT#9 DO
                r8.stream[i] := BYTE#16#41;
            END_FOR;
            n := INT#10;
            r8.dlParser.Append(RxTemp := r8.stream, RxCount := n);
            Equal(actual := r8.dlParser.NextFrame(), expected := FALSE);
            Equal(actual := r8.dl.Resyncs, expected := UDINT#1);
            Equal(actual := r8.dlParser.Buffered(), expected := INT#0);
        END_METHOD

        {Test}
        METHOD PUBLIC delimiter_packs_around_the_payload_and_refuses_its_own_end_byte
            r9.dl.UseStart := TRUE;
            r9.dl.StartByte := BYTE#16#7F;                                      // not a byte of the payload
            r9.dl.Pack(payload := r9.data, payloadLength := UDINT#3);
            Equal(actual := r9.dl.PackedLength, expected := UDINT#5);
            Equal(actual := r9.dl.PackedBuffer[0], expected := BYTE#16#7F);
            Equal(actual := r9.dl.PackedBuffer[1], expected := BYTE#1);
            Equal(actual := r9.dl.PackedBuffer[4], expected := BYTE#16#0A);
            r9.dl.Pack(payload := r9.data, payloadLength := UDINT#10);             // the 10th byte is 16#0A
            Equal(actual := r9.dl.PackedLength, expected := UDINT#0);
            Equal(actual := r9.dl.DroppedPackCount, expected := UDINT#1);
        END_METHOD

        // ---- FixedSizeCodec ---------------------------------------------------------------------------------

        {Test}
        METHOD PUBLIC fixed_size_waits_for_a_whole_frame_then_takes_it
            VAR_TEMP
                n : INT;
            END_VAR
            r10.fx.FrameLength := INT#4;
            r10.fxParser.Configure(frameCodec := r10.fx);
            n := INT#3;
            r10.fxParser.Append(RxTemp := r10.data, RxCount := n);
            Equal(actual := r10.fxParser.NextFrame(), expected := FALSE);
            n := INT#2;
            r10.fxParser.Append(RxTemp := r10.data, RxCount := n);                   // 5 bytes buffered: one frame + 1
            Equal(actual := r10.fxParser.NextFrame(), expected := TRUE);
            Equal(actual := r10.fxParser.ExtractedLength, expected := INT#4);
            Equal(actual := r10.fxParser.Buffered(), expected := INT#1);
        END_METHOD

        {Test}
        METHOD PUBLIC fixed_size_refuses_another_length
            r11.fx.FrameLength := INT#4;
            r11.fx.Pack(payload := r11.data, payloadLength := UDINT#5);
            Equal(actual := r11.fx.PackedLength, expected := UDINT#0);
            Equal(actual := r11.fx.DroppedPackCount, expected := UDINT#1);
        END_METHOD

        // ---- TcpStreamParser.Reset --------------------------------------------------------------------------

        // The torn frame of a lost connection must not be joined to the first bytes of the next one.
        {Test}
        METHOD PUBLIC reset_forgets_a_partial_frame
            VAR_TEMP
                n : INT;
            END_VAR
            r12.resetCodec.FrameLength := INT#4;
            r12.resetParser.Configure(frameCodec := r12.resetCodec);
            n := INT#3;
            r12.resetParser.Append(RxTemp := r12.data, RxCount := n);                // 3 of 4 bytes, then the link drops
            Equal(actual := r12.resetParser.Buffered(), expected := INT#3);
            r12.resetParser.Reset();
            Equal(actual := r12.resetParser.Buffered(), expected := INT#0);
            Equal(actual := r12.resetParser.Resets, expected := UDINT#1);
            Equal(actual := r12.resetParser.DroppedBytes, expected := UDINT#3);
            n := INT#4;
            r12.resetParser.Append(RxTemp := r12.data, RxCount := n);                // the new connection's first frame
            Equal(actual := r12.resetParser.NextFrame(), expected := TRUE);
            Equal(actual := r12.resetParser.ExtractedPayload[0], expected := BYTE#1);
        END_METHOD
    END_CLASS

END_NAMESPACE
