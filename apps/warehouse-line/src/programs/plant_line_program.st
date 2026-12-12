USING System.Serialization;           // Serialize (the layout check)
USING AxDev.Types;                    // Status
USING AxDev.Schedule;                 // HighResClock
USING AxDev.Communication;            // TcpClient, TcpStreamParser, LinkWatchdog, SoloSendState
USING AxDev.SimExchange;              // MagicFrameCodec (the simulator's framing)
USING AxDev.WarehouseLine.Plant.Io;   // SimIoContract (generated)

NAMESPACE AxDev.WarehouseLine

    /// The plant of complete_plant.json run from the conveyor simulator over
    /// TCP (its exchange: port 5001, little-endian, MagicFrameCodec frames):
    /// each input frame (IO_MAPPING) into PlantFrames' tags, a scan of the
    /// plant on the simulator's clock, the output frame back. Once per
    /// connection the layout check goes first (the frames' fingerprints).
    ///
    /// A software interlock: while the link is not OK (connected and input
    /// frames arriving, LinkWatchdog: 1 s), the plant sees its STOP pressed,
    /// so the line stops and needs START again. The safety circuits are
    /// the plant's (the simulator's safety relay), not this program's.
    PROGRAM PlantLine
        VAR CONSTANT
            MAX_FRAMES_PER_SCAN : INT := 16;    // bounded work per scan; the rest waits in the parser
        END_VAR
        VAR
            client : TcpClient;
            parser : TcpStreamParser;
            codec : MagicFrameCodec;
            contract : SimIoContract;
            clock : HighResClock;
            watchdog : LinkWatchdog;
            // The simulator's PC (the same address as tests/sim-exchange).
            simulatorIp : Siemens.Simatic.Communication.IPConfiguration.IPv4 := [BYTE#192, BYTE#168, BYTE#10, BYTE#11];

            Frames : PlantFrames;               // the plant and its tag image
            LinkOk : BOOL := FALSE;
            LayoutChecked : BOOL := FALSE;      // the simulator answered the layout check
            LayoutOk : BOOL := FALSE;           // ... both sides use this layout
            LayoutMismatches : UDINT := UDINT#0;  // answers saying the layouts differ (then nothing is sent)
            OutputFrames : UDINT := UDINT#0;
            OtherFrames : UDINT := UDINT#0;     // frame types this program does not use

            checkState : SoloSendState := SoloSendState#ToSend;
            checkSendDone : UDINT;
            checkBuffer : ARRAY[0..12] OF BYTE;
            checkLength : UDINT;
            inFingerprint, outFingerprint : DWORD;
            inSize, outSize : UINT;
            outBuffer : ARRAY[0..4095] OF BYTE;           // the output payload: up to 4096 (docs/frame-size.md)
            outLength : UDINT;
        END_VAR
        VAR_TEMP
            k : INT;
            newInput : BOOL;
            now : LINT;
        END_VAR

        // The connection: configured once, run every scan.
        client.Configure(remoteAddress := simulatorIp, remotePort := UINT#5001, connectionID := WORD#5,
                         hardwareID := UINT#64, period := T#10MS);
        parser.Configure(frameCodec := codec);
        client.Run();
        IF NOT client.IsConnected THEN
            checkState := SoloSendState#ToSend;
            LayoutChecked := FALSE;
            LayoutOk := FALSE;
        END_IF;

        // Receive: each complete frame, by its type.
        newInput := FALSE;
        parser.Append(RxTemp := client.ReceiveBuffer, RxCount := client.ReceiveLength);
        FOR k := 1 TO MAX_FRAMES_PER_SCAN DO
            IF NOT parser.NextFrame() THEN
                EXIT;
            END_IF;
            IF codec.ReceivedFrameType = contract.FRAME_TYPE_IO_MAPPING THEN
                IF Frames.TakeInput(payload := parser.ExtractedPayload,
                                    length := TO_UDINT(parser.ExtractedLength)) = Status#Ok THEN
                    newInput := TRUE;
                END_IF;
            ELSIF codec.ReceivedFrameType = contract.FRAME_TYPE_LAYOUT_CHECK THEN
                IF parser.ExtractedLength = 13 THEN
                    LayoutChecked := TRUE;
                    LayoutOk := parser.ExtractedPayload[12] = BYTE#1;
                    IF NOT LayoutOk THEN
                        LayoutMismatches := LayoutMismatches + UDINT#1;
                    END_IF;
                END_IF;
            ELSE
                OtherFrames := OtherFrames + UDINT#1;
            END_IF;
        END_FOR;

        // The plant, on the simulator's clock. It is scanned whenever it has
        // had input, but with STOP held unless the link is OK and the
        // simulator has confirmed the layout (another layout's frames of the
        // same size would mean other signals): a lost link or a reconnect
        // stops the line, and only a new START runs it again (S2, S3). The
        // outputs go out only when both are confirmed (below).
        now := clock.NowNs();
        LinkOk := watchdog.Update(connected := client.IsConnected, received := newInput, now_ns := now);
        IF Frames.HaveInput THEN
            IF NOT (LinkOk AND LayoutChecked AND LayoutOk) THEN
                Frames.Tags.op_panel_stop := TRUE;      // STOP pressed (buttons arrive as TRUE = pressed)
            END_IF;
            Frames.Scan(now_ns := Frames.Tags.clock);
        END_IF;

        // Send: the layout check once per connection, alone; then the output frame.
        IF client.IsConnected AND checkState = SoloSendState#ToSend AND NOT client.IsSending() THEN
            inFingerprint := contract.SIM_INPUT_FINGERPRINT;     // Serialize takes variables
            inSize := TO_UINT(contract.SIM_INPUT_SIZE);
            outFingerprint := contract.SIM_OUTPUT_FINGERPRINT;
            outSize := TO_UINT(contract.SIM_OUTPUT_SIZE);
            checkLength := Serialize(UDINT#0, inFingerprint, checkBuffer, Endianness#Little);
            checkLength := Serialize(UDINT#4, inSize, checkBuffer, Endianness#Little);
            checkLength := Serialize(UDINT#6, outFingerprint, checkBuffer, Endianness#Little);
            checkLength := Serialize(UDINT#10, outSize, checkBuffer, Endianness#Little);
            checkBuffer[12] := BYTE#0;                           // a request
            codec.SendFrameType := contract.FRAME_TYPE_LAYOUT_CHECK;
            codec.Pack(payload := checkBuffer, payloadLength := UDINT#13);
            client.QueueSend(dataLength := codec.PackedLength, data := codec.PackedBuffer);
            checkSendDone := client.SendDoneCount;
            checkState := SoloSendState#Sending;
        ELSIF checkState = SoloSendState#Sending THEN
            IF client.SendDoneCount <> checkSendDone THEN
                checkState := SoloSendState#Sent;
            ELSIF client.SendError THEN
                checkState := SoloSendState#ToSend;
            END_IF;
        END_IF;
        IF checkState = SoloSendState#Sent AND Frames.HaveInput AND LayoutChecked AND LayoutOk THEN
            outLength := Frames.MakeOutput(buffer := outBuffer);
            codec.SendFrameType := contract.FRAME_TYPE_IO_MAPPING;
            codec.Pack(payload := outBuffer, payloadLength := outLength);
            client.QueueSend(dataLength := codec.PackedLength, data := codec.PackedBuffer);
            OutputFrames := OutputFrames + UDINT#1;
        END_IF;
    END_PROGRAM

END_NAMESPACE
