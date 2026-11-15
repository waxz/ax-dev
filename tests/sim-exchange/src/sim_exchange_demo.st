USING System.Serialization;
USING AxDev.Communication;     // TcpClient, TcpStreamParser (the generic TCP library)
USING AxDev.SimExchange;   // MagicFrameCodec (the simulator's framing)
USING AxDev.Tests.SimExchange.Io;           // Sim_Input, Sim_Output, SimIoContract (generated: sim_io.st)

// A complete exchange with the conveyor simulator, end to end:
//
//   receive   TcpClient.ReceiveBuffer -> TcpStreamParser.Append / NextFrame
//             (MagicFrameCodec finds the frames) -> by frame type:
//             IO_MAPPING -> DeserializeFromBytes -> simIn : Sim_Input
//             LAYOUT_CHECK -> the simulator's answer to our layout check
//   logic     three stations: start / stop buttons, belts, lamps
//   send      simOut : Sim_Output -> SerializeToBytes -> MagicFrameCodec.Pack
//             -> TcpClient.QueueSend, every scan
//   report    the stations' state to plc_foxglove_bridge.py every 100 ms, as a
//             record: field list once per connection, then values only
//             (RecordWriter, FoxgloveReporter), when ReportToBridge
//
// sim_io.st is generated from the simulator's layout station_1.json; after
// changing that layout, regenerate it (the layout check below reports a
// stale one):
//
//   python tools/generate_st_serde.py --sim-config <python_sim>\station_1.json
//       --frames Sim_Input,Sim_Output --namespace AxDev.Tests.SimExchange.Io -o tests/sim-exchange/src/sim_io.st
//
// To run it: the simulator listens on its layout's tcpPort (5001); this test
// app (tests/sim-exchange, CONFIGURATION SimExchangeTest in config.st) is
// loaded on its own - on PLCSIM / a PLC, or in Python with tools/st_sim.py
// --run (docs/testing.md OFF-05).

NAMESPACE AxDev.Tests.SimExchange

/// One station (one line of the layout, with its START / STOP / RESET
/// buttons and AUTO / MANUAL / ERROR lamps): start runs its belts, stop (or a
/// lost link) stops them. Its sensor blocked for JAM_TIME while running is a
/// jam: the station stops with Error set, until RESET; start is refused
/// meanwhile.
CLASS FINAL StationLogic
    VAR CONSTANT PUBLIC
        JAM_TIME : TIME := T#10S;
    END_VAR
    VAR PUBLIC
        Running : BOOL := FALSE;
        Error : BOOL := FALSE;
    END_VAR
    VAR PRIVATE
        jamTimer : IEC.TON;
    END_VAR

    METHOD PUBLIC Run
        VAR_INPUT
            start : BOOL;
            stop : BOOL;
            reset : BOOL;
            blocked : BOOL;                 // the station's sensor
            linkOk : BOOL;
        END_VAR

        jamTimer(IN := Running AND blocked, PT := JAM_TIME);
        IF jamTimer.Q THEN
            Error := TRUE;
        ELSIF reset THEN
            Error := FALSE;
        END_IF;

        IF stop OR Error OR NOT linkOk THEN
            Running := FALSE;
        ELSIF start THEN
            Running := TRUE;
        END_IF;
    END_METHOD
END_CLASS

PROGRAM SimExchangeDemo
    VAR CONSTANT
        MAX_FRAMES_PER_SCAN : INT := 16;        // bounded work per scan; the rest waits in the parser
        BELT_SPEED : REAL := REAL#0.5;          // m/s while a station runs
        INPUT_TIMEOUT : TIME := T#1S;           // no input frame for this long: the link counts as lost
    END_VAR

    VAR
        // The generic library and the simulator's framing.
        tcpClient : TcpClient;
        parser : TcpStreamParser;
        codec : MagicFrameCodec;
        contract : SimIoContract;               // frame types, sizes, fingerprints (generated)
        simulatorIp : Siemens.Simatic.Communication.IPConfiguration.IPv4 := [BYTE#192, BYTE#168, BYTE#10, BYTE#11];

        // Monitoring: the stations' state as a record to plc_foxglove_bridge.py,
        // here on the simulator's PC (its default --listen port 5002).
        ReportToBridge : BOOL := TRUE;
        reporter : FoxgloveReporter;
        bridge : TcpClient;                     // the reporter's connection
        rec : RecordWriter;
        bridgeIp : Siemens.Simatic.Communication.IPConfiguration.IPv4 := [BYTE#192, BYTE#168, BYTE#10, BYTE#11];

        // The messages (generated STRUCTs).
        simIn : Sim_Input;                      // the latest input image from the simulator
        simOut : Sim_Output;                    // the commands sent every scan
        inScratch : Sim_Input;
        outBuffer : ARRAY[0..4095] OF BYTE;           // the output payload: up to 4096 (docs/frame-size.md)
        outLength : UDINT;

        // Layout check: once per connection, send our frames' fingerprints;
        // the simulator answers match (1) or mismatch (2).
        checkState : SoloSendState := SoloSendState#ToSend;
        checkSendDone : UDINT;
        checkBuffer : ARRAY[0..12] OF BYTE;
        checkLength : UDINT;
        inFingerprint, outFingerprint : DWORD;
        inSize, outSize : UINT;
        LayoutChecked : BOOL := FALSE;          // the simulator answered
        LayoutOk : BOOL := FALSE;               // ... and both sides use the same layout

        // The stations.
        station1, station2, station3 : StationLogic;
        inputTimer : IEC.TON;
        LinkOk : BOOL := FALSE;                 // connected and input frames arriving

        // Diagnostics for the monitor.
        InputFrameCount : UDINT := UDINT#0;     // input images taken
        InputSizeErrorCount : UDINT := UDINT#0; // IO_MAPPING frames of another size (another layout)
        LayoutMismatches : UDINT := UDINT#0;    // layout check answers: the layouts differ
        inputsThisConnection : UDINT := UDINT#0;  // input images taken since this connection was made
        emptyIn : Sim_Input;                    // an all-clear image: simIn on a lost link
        OtherFrameCount : UDINT := UDINT#0;     // frames of another type (not the input image)
        OutputFrameCount : UDINT := UDINT#0;
    END_VAR

    VAR_TEMP
        frameIdx : INT;
        newInput : BOOL;
    END_VAR

    // ------------------------------------------------------------------
    // Connection: configured once, then Run() every scan (connect,
    // reconnect after a lost link, send, receive).
    // ------------------------------------------------------------------
    tcpClient.Configure(
        remoteAddress := simulatorIp,
        remotePort := UINT#5001,
        connectionID := WORD#3,
        hardwareID := UINT#64,
        period := T#10MS
    );
    parser.Configure(frameCodec := codec);
    tcpClient.Run();

    // Not connected: everything of the last connection is forgotten - the
    // layout check, and the input image, so after a reconnect no station
    // runs on an old image (a START held in it would restart it) until a
    // new input frame has arrived on this connection.
    IF NOT tcpClient.IsConnected THEN
        checkState := SoloSendState#ToSend;
        LayoutChecked := FALSE;
        LayoutOk := FALSE;
        inputsThisConnection := UDINT#0;
        simIn := emptyIn;
    END_IF;

    // ------------------------------------------------------------------
    // Receive: this scan's bytes, then each complete frame by its type.
    // ------------------------------------------------------------------
    newInput := FALSE;
    parser.Append(RxTemp := tcpClient.ReceiveBuffer, RxCount := tcpClient.ReceiveLength);
    FOR frameIdx := 1 TO MAX_FRAMES_PER_SCAN DO
        IF NOT parser.NextFrame() THEN
            EXIT;
        END_IF;

        IF codec.ReceivedFrameType = contract.FRAME_TYPE_IO_MAPPING THEN
            // Only a frame of exactly this layout's input size is the input image.
            IF TO_UDINT(parser.ExtractedLength) = contract.SIM_INPUT_SIZE THEN
                AxDev.Tests.SimExchange.Io.DeserializeFromBytes(startOffset := UDINT#0, source := parser.ExtractedPayload,
                                                value := inScratch);
                simIn := inScratch;
                newInput := TRUE;
                InputFrameCount := InputFrameCount + UDINT#1;
            ELSE
                InputSizeErrorCount := InputSizeErrorCount + UDINT#1;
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
            OtherFrameCount := OtherFrameCount + UDINT#1;
        END_IF;
    END_FOR;

    // The link is ok while input frames keep arriving (the simulator sends
    // one every few ms while it runs).
    inputTimer(IN := tcpClient.IsConnected AND NOT newInput, PT := INPUT_TIMEOUT);
    IF newInput THEN
        inputsThisConnection := inputsThisConnection + UDINT#1;
    END_IF;
    LinkOk := tcpClient.IsConnected AND inputsThisConnection > UDINT#0 AND NOT inputTimer.Q;

    // ------------------------------------------------------------------
    // Logic: button_1_<n>_1 / _2 / _3 START / STOP / RESET station n.
    // Lamps: led_1_<n>_1 AUTO (running), led_1_<n>_2 MANUAL (stopped),
    // led_1_<n>_3 ERROR (a jam at the station's sensor).
    // ------------------------------------------------------------------
    // A laser banner is an ARRAY OF BYTE (beam i = bit i MOD 8 of byte i DIV 8): AnyBeamBlocked.
    station1.Run(start := simIn.button_1_1_1, stop := simIn.button_1_1_2, reset := simIn.button_1_1_3,
                 blocked := simIn.sensor_1_1_1, linkOk := LinkOk);
    station2.Run(start := simIn.button_1_2_1, stop := simIn.button_1_2_2, reset := simIn.button_1_2_3,
                 blocked := AnyBeamBlocked(beams := simIn.sensor_1_2_1), linkOk := LinkOk);
    station3.Run(start := simIn.button_1_3_1, stop := simIn.button_1_3_2, reset := simIn.button_1_3_3,
                 blocked := AnyBeamBlocked(beams := simIn.sensor_1_3_1), linkOk := LinkOk);

    simOut.led_1_1_1 := station1.Running;               // AUTO
    simOut.led_1_1_2 := NOT station1.Running;           // MANUAL
    simOut.led_1_1_3 := station1.Error;                 // ERROR
    simOut.led_1_2_1 := station2.Running;
    simOut.led_1_2_2 := NOT station2.Running;
    simOut.led_1_2_3 := station2.Error;
    simOut.led_1_3_1 := station3.Running;
    simOut.led_1_3_2 := NOT station3.Running;
    simOut.led_1_3_3 := station3.Error;

    SetBelt(speed := BELT_SPEED, running := station1.Running, belt := simOut.belt_1_1_1);
    SetBelt(speed := BELT_SPEED, running := station1.Running, belt := simOut.belt_1_1_2);
    SetBelt(speed := BELT_SPEED, running := station1.Running, belt := simOut.belt_1_1_3);
    SetBelt(speed := BELT_SPEED, running := station1.Running, belt := simOut.belt_1_1_4);
    SetBelt(speed := BELT_SPEED, running := station1.Running, belt := simOut.belt_1_1_5);
    SetBelt(speed := BELT_SPEED, running := station2.Running, belt := simOut.belt_1_2_1);
    SetBelt(speed := BELT_SPEED, running := station2.Running, belt := simOut.belt_1_2_2);
    SetBelt(speed := BELT_SPEED, running := station2.Running, belt := simOut.belt_1_2_3);
    SetBelt(speed := BELT_SPEED, running := station2.Running, belt := simOut.belt_1_2_4);
    SetBelt(speed := BELT_SPEED, running := station2.Running, belt := simOut.belt_1_2_5);
    SetBelt(speed := BELT_SPEED, running := station3.Running, belt := simOut.belt_1_3_1);
    SetBelt(speed := BELT_SPEED, running := station3.Running, belt := simOut.belt_1_3_2);
    SetBelt(speed := BELT_SPEED, running := station3.Running, belt := simOut.belt_1_3_3);
    SetBelt(speed := BELT_SPEED, running := station3.Running, belt := simOut.belt_1_3_4);
    SetBelt(speed := BELT_SPEED, running := station3.Running, belt := simOut.belt_1_3_5);

    // ------------------------------------------------------------------
    // Send. First, once per connection, the layout check - alone in the
    // send mailbox until it has gone out (an output frame queued after it
    // would replace it). Then the output frame every scan.
    // ------------------------------------------------------------------
    IF tcpClient.IsConnected AND checkState = SoloSendState#ToSend AND NOT tcpClient.IsSending() THEN
        // Serialize takes variables: copy the generated constants first.
        inFingerprint := contract.SIM_INPUT_FINGERPRINT;
        inSize := TO_UINT(contract.SIM_INPUT_SIZE);
        outFingerprint := contract.SIM_OUTPUT_FINGERPRINT;
        outSize := TO_UINT(contract.SIM_OUTPUT_SIZE);
        checkLength := Serialize(UDINT#0, inFingerprint, checkBuffer, Endianness#Little);
        checkLength := Serialize(UDINT#4, inSize, checkBuffer, Endianness#Little);
        checkLength := Serialize(UDINT#6, outFingerprint, checkBuffer, Endianness#Little);
        checkLength := Serialize(UDINT#10, outSize, checkBuffer, Endianness#Little);
        checkBuffer[12] := BYTE#0;                          // a request
        codec.SendFrameType := contract.FRAME_TYPE_LAYOUT_CHECK;
        codec.Pack(payload := checkBuffer, payloadLength := UDINT#13);
        tcpClient.QueueSend(dataLength := codec.PackedLength, data := codec.PackedBuffer);
        checkSendDone := tcpClient.SendDoneCount;           // nothing in flight: the next done is this frame
        checkState := SoloSendState#Sending;
    ELSIF checkState = SoloSendState#Sending THEN
        IF tcpClient.SendDoneCount <> checkSendDone THEN
            checkState := SoloSendState#Sent;
        ELSIF tcpClient.SendError THEN
            checkState := SoloSendState#ToSend;             // try again
        END_IF;
    END_IF;

    // Once the simulator has confirmed the layout: the mailbox holds output
    // frames (TcpClient sends the latest one every period). Never before -
    // a peer of another layout would read these bytes as other commands.
    IF checkState = SoloSendState#Sent AND LayoutChecked AND LayoutOk THEN
        outLength := AxDev.Tests.SimExchange.Io.SerializeToBytes(startOffset := UDINT#0, value := simOut, dest := outBuffer);
        codec.SendFrameType := contract.FRAME_TYPE_IO_MAPPING;
        codec.Pack(payload := outBuffer, payloadLength := outLength);
        tcpClient.QueueSend(dataLength := codec.PackedLength, data := codec.PackedBuffer);
        OutputFrameCount := OutputFrameCount + UDINT#1;
    END_IF;

    // ------------------------------------------------------------------
    // Report to the Foxglove bridge: the stations as a record, which the
    // bridge publishes as JSON on /plc/json/stations, e.g.
    //   {"link_ok":true,"layout_ok":true,"input_frames":1198,"output_frames":1096,
    //    "belt_speed":0.5,"stations":[{"running":true,"error":false,"blocked":false},...]}
    // Same fields in the same order every time.
    // ------------------------------------------------------------------
    // The bridge's TcpClient, once configured, runs every scan whatever
    // ReportToBridge says (its OUC blocks must not freeze halfway); only the
    // reporting follows the switch.
    IF ReportToBridge THEN
        bridge.Configure(remoteAddress := bridgeIp, remotePort := UINT#5002, connectionID := WORD#4,
                         period := T#100MS);
    END_IF;
    bridge.Run();
    IF ReportToBridge THEN
        reporter.Configure(transport := bridge, sendPeriod := T#100MS);
        reporter.Run();
        IF reporter.Due THEN
            rec.Begin(topic := 'stations', withFieldList := reporter.FieldListDue);
            rec.AddBool('link_ok', LinkOk);
            rec.AddBool('layout_ok', LayoutOk);
            rec.AddUdint('input_frames', InputFrameCount);
            rec.AddUdint('output_frames', OutputFrameCount);
            rec.AddReal('belt_speed', BELT_SPEED);
            rec.AddBool('stations.0.running', station1.Running);
            rec.AddBool('stations.0.error', station1.Error);
            rec.AddBool('stations.0.blocked', simIn.sensor_1_1_1);
            rec.AddBool('stations.1.running', station2.Running);
            rec.AddBool('stations.1.error', station2.Error);
            rec.AddBool('stations.1.blocked', AnyBeamBlocked(beams := simIn.sensor_1_2_1));
            rec.AddBool('stations.2.running', station3.Running);
            rec.AddBool('stations.2.error', station3.Error);
            rec.AddBool('stations.2.blocked', AnyBeamBlocked(beams := simIn.sensor_1_3_1));
            IF rec.Finish() THEN
                reporter.Send(fieldList := rec.Schema, fieldListLength := rec.SchemaLength,
                              values := rec.Values, valuesLength := rec.ValuesLength);
            END_IF;
        END_IF;
    END_IF;
END_PROGRAM

/// A belt's command: speed along the belt while running, else stopped.
FUNCTION SetBelt
    VAR_INPUT
        speed : REAL;
        running : BOOL;
    END_VAR
    VAR_IN_OUT
        belt : BeltDrive_Command;
    END_VAR

    IF running THEN
        belt.speed := speed;
    ELSE
        belt.speed := REAL#0.0;
    END_IF;
    belt.directionAngle := REAL#0.0;
END_FUNCTION

END_NAMESPACE
