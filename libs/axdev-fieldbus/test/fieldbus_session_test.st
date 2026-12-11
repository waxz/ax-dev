USING AxUnit.Assert;
USING AxDev.Types;
USING AxDev.Communication;
USING AxDev.SimExchange;
USING AxDev.FieldbusLink;

// The whole PLC-side session of robotnode's fieldbus gateway, with no PLC: FieldbusClient on a
// LoopbackStreamTransport, the test playing the gateway. The wire values (frame types 1 IO, 7 LAYOUT_CHECK, 9 TEXT,
// 13 HOLD, the 17-byte verdict, the 14 bytes of framing) are written out here independently of the client's
// constants: a drift in either shows as a failing test.
//
// Contract used: inputs 4 bytes (fingerprint 11223344), outputs 2 bytes (fingerprint 55667788), node 1.
NAMESPACE AxDev.FieldbusLink.Tests

    /// One test's own instances and helpers (a fixture field shared between tests makes them depend on order).
    CLASS PUBLIC FieldbusSessionTestRig
        VAR PUBLIC
            client : FieldbusClient;
            net : LoopbackStreamTransport;
            peer : MagicFrameCodec;                    // the gateway's framing
            body : ARRAY[0..31] OF BYTE;
            piece : ARRAY[0..31] OF BYTE;
            now_ms : LINT := LINT#0;
        END_VAR


        // ---- the test's helpers ---------------------------------------------------------------------------------

        METHOD PUBLIC Boot
            VAR_TEMP
                status : Status;
            END_VAR
            net.Up := TRUE;
            status := client.ConfigureSession(transport := net, nodeId := BYTE#1,
                                              inputsFingerprint := DWORD#16#11223344, inputsSize := UDINT#4,
                                              outputsFingerprint := DWORD#16#55667788, outputsSize := UDINT#2);
            now_ms := LINT#0;
        END_METHOD

        /// One PLC scan: Receive, then Send (the output image is 2 bytes), and time moves 10 ms.
        METHOD PUBLIC Scan
            client.Receive(now_ns := now_ms * LINT#1000000);
            client.Send(payloadLength := UDINT#2);
            now_ms := now_ms + LINT#10;
        END_METHOD

        /// The gateway frames a frame of this type with body[0..length-1] (in peer.PackedBuffer), nothing sent yet.
        METHOD PUBLIC GatewayPacks
            VAR_INPUT
                frameType : BYTE;
                length : UDINT;
            END_VAR
            peer.SendNodeId := BYTE#1;
            peer.SendFrameType := frameType;
            peer.Pack(payload := body, payloadLength := length);
        END_METHOD

        /// Count bytes of that frame, from offset, reach the PLC with the next scan.
        METHOD PUBLIC GatewayInjects
            VAR_INPUT
                offset : INT;
                count : INT;
            END_VAR
            VAR_TEMP
                i : INT;
            END_VAR
            FOR i := INT#0 TO count - INT#1 DO
                piece[i] := peer.PackedBuffer[offset + i];
            END_FOR;
            net.Inject(bytes := piece, length := count);
        END_METHOD

        /// The gateway sends the frame whole.
        METHOD PUBLIC GatewaySends
            VAR_INPUT
                frameType : BYTE;
                length : UDINT;
            END_VAR
            THIS.GatewayPacks(frameType := frameType, length := length);
            THIS.GatewayInjects(offset := INT#0, count := TO_INT(peer.PackedLength));
        END_METHOD

        /// The verdict answer: the 16 request bytes echoed, then the verdict byte.
        METHOD PUBLIC GatewayPacksCheck
            VAR_INPUT
                verdict : BYTE;
            END_VAR
            VAR_TEMP
                i : INT;
            END_VAR
            FOR i := INT#0 TO INT#15 DO
                body[i] := BYTE#0;
            END_FOR;
            body[16] := verdict;
            THIS.GatewayPacks(frameType := BYTE#7, length := UDINT#17);
        END_METHOD

        METHOD PUBLIC GatewayAnswersCheck
            VAR_INPUT
                verdict : BYTE;
            END_VAR
            THIS.GatewayPacksCheck(verdict := verdict);
            THIS.GatewayInjects(offset := INT#0, count := TO_INT(peer.PackedLength));
        END_METHOD

        /// Brings the session to Cyclic (check answered 1, HOLD answered with outputs AA BB).
        METHOD PUBLIC ReachCyclic
            THIS.Boot();
            THIS.Scan();                                       // connect: the check goes out
            THIS.GatewayAnswersCheck(verdict := BYTE#1);
            THIS.Scan();                                       // verdict 1: Holding, HOLD goes out
            body[0] := BYTE#16#AA;
            body[1] := BYTE#16#BB;
            THIS.GatewaySends(frameType := BYTE#13, length := UDINT#2);
            THIS.Scan();                                       // HOLD answered: Cyclic
        END_METHOD

        METHOD PUBLIC SendImage
            VAR_INPUT
                a : BYTE;
            END_VAR
            body[0] := a;
            body[1] := BYTE#2;
            body[2] := BYTE#3;
            body[3] := BYTE#4;
            THIS.GatewaySends(frameType := BYTE#1, length := UDINT#4);
        END_METHOD

            END_CLASS

    {TestFixture}
    CLASS FieldbusSessionTest
        VAR
            r1 : FieldbusSessionTestRig;
            r2 : FieldbusSessionTestRig;
            r3 : FieldbusSessionTestRig;
            r4 : FieldbusSessionTestRig;
            r5 : FieldbusSessionTestRig;
            r6 : FieldbusSessionTestRig;
            r7 : FieldbusSessionTestRig;
            r8 : FieldbusSessionTestRig;
            r9 : FieldbusSessionTestRig;
            r10 : FieldbusSessionTestRig;
            r11 : FieldbusSessionTestRig;
            r12 : FieldbusSessionTestRig;
            r13 : FieldbusSessionTestRig;
            r14 : FieldbusSessionTestRig;
            r15 : FieldbusSessionTestRig;
            r16 : FieldbusSessionTestRig;
            r17 : FieldbusSessionTestRig;
            r18 : FieldbusSessionTestRig;
            r19 : FieldbusSessionTestRig;
            r20 : FieldbusSessionTestRig;
            r21 : FieldbusSessionTestRig;
            r22 : FieldbusSessionTestRig;
            r23 : FieldbusSessionTestRig;
            r24 : FieldbusSessionTestRig;
            r25 : FieldbusSessionTestRig;
            r26 : FieldbusSessionTestRig;
            r27 : FieldbusSessionTestRig;
            r28 : FieldbusSessionTestRig;
            r29 : FieldbusSessionTestRig;
            r30 : FieldbusSessionTestRig;
            unconfigured : FieldbusClient;
        END_VAR

// ---- the session ----------------------------------------------------------------------------------

        {Test}
        METHOD PUBLIC a_new_connection_sends_the_layout_check_of_the_contract
            r1.Boot();
            r1.Scan();
            Equal(actual := r1.client.State = FieldbusState#Checking, expected := TRUE);
            Equal(actual := r1.net.SentOnceCount, expected := UDINT#1);                 // a request: once, not cyclic
            Equal(actual := r1.net.SentCyclicCount, expected := UDINT#0);
            Equal(actual := r1.net.LastSentLength, expected := UDINT#30);               // 14 framing + 16
            Equal(actual := r1.net.LastSent[5], expected := BYTE#7);                    // LAYOUT_CHECK
            Equal(actual := r1.net.LastSent[10], expected := BYTE#16#44);               // inputs fingerprint, LE
            Equal(actual := r1.net.LastSent[13], expected := BYTE#16#11);
            Equal(actual := r1.net.LastSent[14], expected := BYTE#4);                   // inputs size, u32 LE
            Equal(actual := r1.net.LastSent[18], expected := BYTE#16#88);               // outputs fingerprint
            Equal(actual := r1.net.LastSent[22], expected := BYTE#2);                   // outputs size
        END_METHOD

        {Test}
        METHOD PUBLIC verdict_one_moves_on_and_asks_for_hold
            r2.Boot();
            r2.Scan();
            r2.GatewayAnswersCheck(verdict := BYTE#1);
            r2.Scan();
            Equal(actual := r2.client.State = FieldbusState#Holding, expected := TRUE);
            Equal(actual := r2.client.LastVerdict, expected := BYTE#1);
            Equal(actual := r2.net.LastSent[5], expected := BYTE#13);                   // HOLD
            Equal(actual := r2.net.LastSentLength, expected := UDINT#14);               // no payload
            Equal(actual := r2.client.RequestLatency.Count, expected := UDINT#1);
        END_METHOD

        {Test}
        METHOD PUBLIC the_hold_answer_starts_the_cyclic_exchange
            r3.ReachCyclic();
            Equal(actual := r3.client.State = FieldbusState#Cyclic, expected := TRUE);
            Equal(actual := r3.client.HoldPayload[0], expected := BYTE#16#AA);
            Equal(actual := r3.client.HoldPayload[1], expected := BYTE#16#BB);
            Equal(actual := r3.client.HoldLength, expected := UDINT#2);
            r3.Scan();                                                              // cyclic: the image goes out
            Equal(actual := r3.net.LastSent[5], expected := BYTE#1);                    // IO
            Equal(actual := r3.net.LastSentOnce, expected := FALSE);                    // cyclic
            Equal(actual := r3.client.OutputFrames > UDINT#0, expected := TRUE);
        END_METHOD

        {Test}
        METHOD PUBLIC an_input_image_reaches_the_program
            r4.ReachCyclic();
            r4.SendImage(a := BYTE#16#77);
            r4.Scan();
            Equal(actual := r4.client.NewInput, expected := TRUE);
            Equal(actual := r4.client.InputPayload[0], expected := BYTE#16#77);
            Equal(actual := r4.client.InputPayload[3], expected := BYTE#4);
            Equal(actual := r4.client.LinkOk, expected := TRUE);
        END_METHOD

        {Test}
        METHOD PUBLIC only_the_newest_of_several_images_in_a_scan_is_used
            r5.ReachCyclic();
            r5.SendImage(a := BYTE#1);
            r5.SendImage(a := BYTE#2);
            r5.SendImage(a := BYTE#3);
            r5.SendImage(a := BYTE#4);
            r5.SendImage(a := BYTE#5);                                              // one chunk: five images
            r5.Scan();
            Equal(actual := r5.client.NewInput, expected := TRUE);
            Equal(actual := r5.client.InputPayload[0], expected := BYTE#5);
            Equal(actual := r5.client.InputFrames, expected := UDINT#1);                // delivered once
            Equal(actual := r5.client.SkippedInputFrames, expected := UDINT#4);
            r5.Scan();
            Equal(actual := r5.client.NewInput, expected := FALSE);                     // nothing new: no flag
        END_METHOD

        {Test}
        METHOD PUBLIC every_image_is_read_when_latest_only_is_off
            r6.ReachCyclic();
            r6.client.LatestOnly := FALSE;
            r6.SendImage(a := BYTE#1);
            r6.SendImage(a := BYTE#2);
            r6.Scan();
            Equal(actual := r6.client.InputPayload[0], expected := BYTE#2);             // the last still wins
            Equal(actual := r6.client.InputFrames, expected := UDINT#2);
            Equal(actual := r6.client.SkippedInputFrames, expected := UDINT#0);
        END_METHOD

        {Test}
        METHOD PUBLIC an_image_split_over_two_chunks_is_put_together
            r7.ReachCyclic();
            r7.body[0] := BYTE#16#55;
            r7.body[1] := BYTE#2;
            r7.body[2] := BYTE#3;
            r7.body[3] := BYTE#4;
            r7.GatewayPacks(frameType := BYTE#1, length := UDINT#4);              // 18 bytes
            r7.GatewayInjects(offset := INT#0, count := INT#10);
            r7.Scan();
            Equal(actual := r7.client.NewInput, expected := FALSE);                     // not all here yet
            r7.GatewayInjects(offset := INT#10, count := INT#8);
            r7.Scan();
            Equal(actual := r7.client.NewInput, expected := TRUE);
            Equal(actual := r7.client.InputPayload[0], expected := BYTE#16#55);
        END_METHOD

        {Test}
        METHOD PUBLIC a_check_answer_in_two_pieces_is_put_together
            r8.Boot();
            r8.Scan();
            r8.GatewayPacksCheck(verdict := BYTE#1);                               // 31 bytes
            r8.GatewayInjects(offset := INT#0, count := INT#12);
            r8.Scan();
            Equal(actual := r8.client.State = FieldbusState#Checking, expected := TRUE);
            r8.GatewayInjects(offset := INT#12, count := INT#19);
            r8.Scan();
            Equal(actual := r8.client.State = FieldbusState#Holding, expected := TRUE);
        END_METHOD

        {Test}
        METHOD PUBLIC a_layout_mismatch_is_reported_and_stops_the_session
            r9.Boot();
            r9.Scan();
            r9.GatewayAnswersCheck(verdict := BYTE#0);
            r9.Scan();
            Equal(actual := r9.client.State = FieldbusState#LayoutMismatch, expected := TRUE);
            Equal(actual := r9.client.LayoutMismatches, expected := UDINT#1);
            Equal(actual := r9.client.LastVerdict, expected := BYTE#0);
            Equal(actual := r9.client.LinkOk, expected := FALSE);
            Equal(actual := r9.net.LastSent[5], expected := BYTE#7);                    // still the check, never HOLD or IO
        END_METHOD

        {Test}
        METHOD PUBLIC no_simulation_running_keeps_checking
            r10.Boot();
            r10.Scan();
            r10.GatewayAnswersCheck(verdict := BYTE#2);
            r10.Scan();
            Equal(actual := r10.client.State = FieldbusState#Checking, expected := TRUE);
            Equal(actual := r10.client.LastVerdict, expected := BYTE#2);
        END_METHOD

        {Test}
        METHOD PUBLIC an_image_of_another_size_is_counted_and_dropped
            r11.ReachCyclic();
            r11.GatewaySends(frameType := BYTE#1, length := UDINT#3);              // 3 bytes, the contract says 4
            r11.Scan();
            Equal(actual := r11.client.InputSizeErrors, expected := UDINT#1);
            Equal(actual := r11.client.NewInput, expected := FALSE);
        END_METHOD

        {Test}
        METHOD PUBLIC a_text_frame_is_kept
            r12.ReachCyclic();
            r12.body[0] := BYTE#16#6E;                                                    // "no"
            r12.body[1] := BYTE#16#6F;
            r12.GatewaySends(frameType := BYTE#9, length := UDINT#2);
            r12.Scan();
            Equal(actual := r12.client.TextFrames, expected := UDINT#1);
            Equal(actual := r12.client.LastTextLength, expected := INT#2);
            Equal(actual := r12.client.LastText[0], expected := BYTE#16#6E);
        END_METHOD

        {Test}
        METHOD PUBLIC an_unknown_frame_type_is_counted
            r13.ReachCyclic();
            r13.GatewaySends(frameType := BYTE#99, length := UDINT#1);
            r13.Scan();
            Equal(actual := r13.client.OtherFrames, expected := UDINT#1);
        END_METHOD

        {Test}
        METHOD PUBLIC garbage_before_a_frame_is_skipped
            VAR_TEMP
                junk : ARRAY[0..4] OF BYTE := [BYTE#1, BYTE#2, BYTE#3, BYTE#4, BYTE#5];
            END_VAR
            r14.ReachCyclic();
            r14.net.Inject(bytes := junk, length := INT#5);
            r14.SendImage(a := BYTE#16#42);
            r14.Scan();
            Equal(actual := r14.client.InputPayload[0], expected := BYTE#16#42);
        END_METHOD

        // ---- the link ----------------------------------------------------------------------------------------

        {Test}
        METHOD PUBLIC losing_the_connection_starts_the_session_again
            r15.ReachCyclic();
            r15.net.Up := FALSE;
            r15.Scan();
            Equal(actual := r15.client.State = FieldbusState#Disconnected, expected := TRUE);
            Equal(actual := r15.client.Reconnects, expected := UDINT#1);
            Equal(actual := r15.client.LinkOk, expected := FALSE);
            r15.net.Up := TRUE;
            r15.Scan();
            Equal(actual := r15.client.State = FieldbusState#Checking, expected := TRUE);
            Equal(actual := r15.net.LastSent[5], expected := BYTE#7);                    // asks the check again
        END_METHOD

        {Test}
        METHOD PUBLIC no_input_for_a_second_drops_the_link_ok_and_input_resumes_it
            VAR_TEMP
                i : INT;
            END_VAR
            r16.ReachCyclic();
            r16.SendImage(a := BYTE#1);
            r16.Scan();
            Equal(actual := r16.client.LinkOk, expected := TRUE);
            FOR i := INT#1 TO INT#110 DO                                              // 1.1 s without an image
                r16.Scan();
            END_FOR;
            Equal(actual := r16.client.LinkOk, expected := FALSE);
            r16.SendImage(a := BYTE#2);
            r16.Scan();
            Equal(actual := r16.client.LinkOk, expected := TRUE);
        END_METHOD

        {Test}
        METHOD PUBLIC an_unanswered_check_is_asked_again_every_second
            VAR_TEMP
                i : INT;
            END_VAR
            r17.Boot();
            r17.Scan();
            Equal(actual := r17.net.SentOnceCount, expected := UDINT#1);
            FOR i := INT#1 TO INT#105 DO
                r17.Scan();
            END_FOR;
            Equal(actual := r17.net.SentOnceCount, expected := UDINT#2);                 // once more after 1 s
        END_METHOD

        {Test}
        METHOD PUBLIC a_frame_torn_by_a_lost_connection_is_not_joined_to_the_next
            VAR_TEMP
                i : INT;
            END_VAR
            r18.ReachCyclic();
            FOR i := INT#0 TO INT#29 DO
                r18.body[i] := BYTE#1;
            END_FOR;
            r18.GatewayPacks(frameType := BYTE#7, length := UDINT#30);             // a long frame (44 bytes) ...
            r18.GatewayInjects(offset := INT#0, count := INT#12);                   // ... of which 12 arrive, then the link drops
            r18.Scan();
            r18.net.Up := FALSE;
            r18.Scan();
            r18.net.Up := TRUE;
            r18.Scan();                                                              // a new connection: Checking
            r18.GatewayAnswersCheck(verdict := BYTE#1);                              // 31 bytes: too few to "complete" the torn one
            r18.Scan();
            Equal(actual := r18.client.State = FieldbusState#Holding, expected := TRUE);  // the verdict was found at once
        END_METHOD

        {Test}
        METHOD PUBLIC two_images_in_a_scan_count_the_older_as_skipped
            r19.ReachCyclic();
            r19.SendImage(a := BYTE#1);
            r19.SendImage(a := BYTE#2);
            r19.Scan();
            Equal(actual := r19.client.InputPayload[0], expected := BYTE#2);
            Equal(actual := r19.client.SkippedInputFrames, expected := UDINT#1);
            Equal(actual := r19.client.InputFrames, expected := UDINT#1);
        END_METHOD

        {Test}
        METHOD PUBLIC a_wrong_contract_is_refused_before_anything_runs
            VAR_TEMP
                status : Status;
            END_VAR
            status := r20.client.ConfigureSession(transport := r20.net, nodeId := BYTE#1, inputsFingerprint := DWORD#1,
                                              inputsSize := UDINT#5000, outputsFingerprint := DWORD#2,
                                              outputsSize := UDINT#2);
            Equal(actual := status = Status#Invalid, expected := TRUE);               // an image over 4096 bytes
            status := r20.client.ConfigureSession(transport := r20.net, nodeId := BYTE#1, inputsFingerprint := DWORD#1,
                                              inputsSize := UDINT#4, outputsFingerprint := DWORD#2,
                                              outputsSize := UDINT#2);
            Equal(actual := status = Status#Ok, expected := TRUE);
            status := r20.client.ConfigureSession(transport := r20.net, nodeId := BYTE#1, inputsFingerprint := DWORD#1,
                                              inputsSize := UDINT#4, outputsFingerprint := DWORD#2,
                                              outputsSize := UDINT#2);
            Equal(actual := status = Status#Busy, expected := TRUE);                  // once
        END_METHOD

        // ---- why the link is not up (Fault), Enable, serializer checks -----------------------------------------

        {Test}
        METHOD PUBLIC the_fault_names_each_step_of_the_session
            Equal(actual := r21.client.Fault = FieldbusFault#NotConfigured, expected := TRUE);
            r21.Boot();
            r21.net.Up := FALSE;
            r21.Scan();
            Equal(actual := r21.client.Fault = FieldbusFault#NoConnection, expected := TRUE);
            r21.net.Up := TRUE;
            r21.Scan();
            Equal(actual := r21.client.Fault = FieldbusFault#CheckPending, expected := TRUE);
            r21.GatewayAnswersCheck(verdict := BYTE#2);
            r21.Scan();
            Equal(actual := r21.client.Fault = FieldbusFault#NoSimulation, expected := TRUE);
            r21.GatewayAnswersCheck(verdict := BYTE#0);
            r21.Scan();
            Equal(actual := r21.client.Fault = FieldbusFault#LayoutMismatch, expected := TRUE);
        END_METHOD

        {Test}
        METHOD PUBLIC the_fault_goes_through_hold_to_none_and_to_input_timeout
            VAR_TEMP
                i : INT;
            END_VAR
            r22.Boot();
            r22.Scan();
            r22.GatewayAnswersCheck(verdict := BYTE#1);
            r22.Scan();
            Equal(actual := r22.client.Fault = FieldbusFault#HoldPending, expected := TRUE);
            r22.body[0] := BYTE#16#AA;
            r22.body[1] := BYTE#16#BB;
            r22.GatewaySends(frameType := BYTE#13, length := UDINT#2);
            r22.Scan();
            r22.SendImage(a := BYTE#1);
            r22.Scan();
            Equal(actual := r22.client.Fault = FieldbusFault#None, expected := TRUE);
            Equal(actual := r22.client.LinkOk, expected := TRUE);
            FOR i := INT#1 TO INT#110 DO
                r22.Scan();
            END_FOR;
            Equal(actual := r22.client.Fault = FieldbusFault#InputTimeout, expected := TRUE);
            Equal(actual := r22.client.FaultChanges > UDINT#4, expected := TRUE);
            Equal(actual := r22.client.FaultSince_ns > LINT#0, expected := TRUE);
        END_METHOD

        {Test}
        METHOD PUBLIC disable_closes_the_connection_and_enable_opens_it_again
            r23.ReachCyclic();
            r23.client.Enable := FALSE;
            r23.Scan();
            Equal(actual := r23.net.IsEnabled, expected := FALSE);
            Equal(actual := r23.client.Fault = FieldbusFault#Disabled, expected := TRUE);
            Equal(actual := r23.client.State = FieldbusState#Disconnected, expected := TRUE);
            Equal(actual := r23.client.LinkOk, expected := FALSE);
            r23.Scan();
            r23.net.Inject(bytes := r23.peer.PackedBuffer, length := INT#10);                  // nothing reaches a closed link
            Equal(actual := r23.net.Dropped > UDINT#0, expected := TRUE);
            r23.client.Enable := TRUE;
            r23.Scan();
            Equal(actual := r23.net.IsEnabled, expected := TRUE);
            r23.Scan();
            Equal(actual := r23.client.State = FieldbusState#Checking, expected := TRUE);  // a fresh session
            Equal(actual := r23.net.LastSent[5], expected := BYTE#7);
        END_METHOD

        {Test}
        METHOD PUBLIC serializer_results_are_checked_against_the_contract
            Equal(actual := r24.client.CheckSerialized(used := UDINT#25, expected := UDINT#25), expected := TRUE);
            Equal(actual := r24.client.SerdeErrors, expected := UDINT#0);
            Equal(actual := r24.client.CheckSerialized(used := UDINT#0, expected := UDINT#25), expected := FALSE);   // too short a buffer
            Equal(actual := r24.client.SerdeErrors, expected := UDINT#1);
        END_METHOD

        {Test}
        METHOD PUBLIC the_footprint_is_reported
            r25.Boot();
            Equal(actual := r25.client.FootprintBytes() > UDINT#30000, expected := TRUE);
        END_METHOD

        {Test}
        METHOD PUBLIC an_unanswered_hold_is_asked_again_every_second
            VAR_TEMP
                i : INT;
            END_VAR
            r26.Boot();
            r26.Scan();
            r26.GatewayAnswersCheck(verdict := BYTE#1);
            r26.Scan();                                                              // Holding: the first HOLD
            Equal(actual := r26.net.SentOnceCount, expected := UDINT#2);              // check + hold
            FOR i := INT#1 TO INT#105 DO
                r26.Scan();
            END_FOR;
            Equal(actual := r26.client.State = FieldbusState#Holding, expected := TRUE);   // never answered: still asking
            Equal(actual := r26.client.Fault = FieldbusFault#HoldPending, expected := TRUE);
            Equal(actual := r26.net.SentOnceCount, expected := UDINT#3);              // one more HOLD after 1 s
            Equal(actual := r26.net.LastSent[5], expected := BYTE#13);
        END_METHOD

        {Test}
        METHOD PUBLIC resync_goes_back_to_hold_and_the_answer_returns_to_cyclic
            r27.ReachCyclic();
            r27.client.Resync();
            Equal(actual := r27.client.State = FieldbusState#Holding, expected := TRUE);
            Equal(actual := r27.client.LinkOk, expected := FALSE);
            r27.Scan();
            Equal(actual := r27.net.LastSent[5], expected := BYTE#13);                // HOLD again
            r27.body[0] := BYTE#16#CC;
            r27.body[1] := BYTE#16#DD;
            r27.GatewaySends(frameType := BYTE#13, length := UDINT#2);
            r27.Scan();
            Equal(actual := r27.client.State = FieldbusState#Cyclic, expected := TRUE);
            Equal(actual := r27.client.HoldPayload[0], expected := BYTE#16#CC);       // the new image
        END_METHOD

        {Test}
        METHOD PUBLIC a_changed_layout_is_taken_over_by_a_configured_client_and_checked_again
            VAR_TEMP
                st : Status;
            END_VAR
            r30.ReachCyclic();
            Equal(actual := r30.client.State = FieldbusState#Cyclic, expected := TRUE);
            st := r30.client.ConfigureSession(transport := r30.net, nodeId := BYTE#1,
                                              inputsFingerprint := DWORD#16#11223344, inputsSize := UDINT#4,
                                              outputsFingerprint := DWORD#16#55667788, outputsSize := UDINT#2);
            Equal(actual := st = Status#Busy, expected := TRUE);                        // the same layout: nothing changes
            Equal(actual := r30.client.State = FieldbusState#Cyclic, expected := TRUE);
            st := r30.client.ConfigureSession(transport := r30.net, nodeId := BYTE#1,
                                              inputsFingerprint := DWORD#16#11223344, inputsSize := UDINT#4,
                                              outputsFingerprint := DWORD#16#99999999, outputsSize := UDINT#2);
            Equal(actual := st = Status#Ok, expected := TRUE);                          // another layout: taken over
            Equal(actual := r30.client.State = FieldbusState#Disconnected, expected := TRUE);
            r30.Scan();                                                                 // the connection is there, the session is not
            Equal(actual := r30.client.State = FieldbusState#Checking, expected := TRUE);
        END_METHOD

        {Test}
        METHOD PUBLIC send_before_configure_does_nothing
            unconfigured.Send(payloadLength := UDINT#4);                               // no transport yet: no runtime error
            Equal(actual := unconfigured.OutputFrames, expected := UDINT#0);
        END_METHOD

        {Test}
        METHOD PUBLIC the_scan_flushes_its_output_to_the_transport_at_its_end
            r29.Boot();
            r29.Scan();
            Equal(actual := r29.net.Flushes, expected := UDINT#1);                     // one Flush after the Send of the scan
            r29.Scan();
            Equal(actual := r29.net.Flushes, expected := UDINT#2);
        END_METHOD

        {Test}
        METHOD PUBLIC the_state_and_fault_have_numbers_for_a_debug_field
            r28.Boot();
            r28.Scan();
            Equal(actual := r28.client.State = FieldbusState#Checking, expected := TRUE);
            Equal(actual := r28.client.StateCode(), expected := UDINT#1);              // Checking
            Equal(actual := r28.client.FaultCode(), expected := UDINT#4);              // CheckPending
        END_METHOD
    END_CLASS

END_NAMESPACE
