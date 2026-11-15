USING System.Serialization;
USING AxDev.Communication;     // TcpClient, TcpStreamParser, SoloSendState
USING AxDev.SimExchange;       // MagicFrameCodec

// The TCP exchange with the conveyor simulator for merge_demo.json (plan step
// 2b.3), as the simulator exchange test does it (tests/sim-exchange), in one
// class:
//
//   receive   TcpClient -> TcpStreamParser (MagicFrameCodec frames) -> by type:
//             IO_MAPPING of the input size -> In (Plant_Input);
//             LAYOUT_CHECK -> the simulator's answer to our fingerprints
//   send      once per connection the layout check; once it matched, Out
//             (Plant_Output) every scan
//
// plant_io.st (Plant_Input, Plant_Output, their serializers, Plant_Tags,
// ReadTags / WriteTags, SimIoContract) is generated from the layout, never
// edited: in the simulator's folder, `python st_export.py merge_demo.json`.
NAMESPACE AxDev.Tests.PlantDemo

    CLASS PUBLIC FINAL PlantLink
        VAR CONSTANT PUBLIC
            MAX_FRAMES_PER_SCAN : INT := INT#16;        // bounded work per scan; the rest waits in the parser
            INPUT_TIMEOUT_NS : LINT := LINT#1000000000; // no input frame for 1 s: the link is lost
        END_VAR
        VAR PUBLIC
            // settings (Configure)
            SimulatorIp : Siemens.Simatic.Communication.IPConfiguration.IPv4 := [BYTE#192, BYTE#168, BYTE#10, BYTE#11];
            SimulatorPort : UINT := UINT#5001;
            ConnectionId : WORD := WORD#3;
            HardwareId : UINT := UINT#64;
            // the images
            In : Plant_Input;                           // the latest input image (all clear without a link)
            Out : Plant_Output;                         // sent every scan once the layout matched
            // state
            LinkOk : BOOL := FALSE;                     // connected, and input frames arriving
            LayoutChecked : BOOL := FALSE;              // the simulator answered our layout check
            LayoutOk : BOOL := FALSE;                   // ... and both sides use this layout
            NewInput : BOOL := FALSE;                   // an input image arrived this scan
            // counters
            InputFrames : UDINT := UDINT#0;
            InputSizeErrors : UDINT := UDINT#0;         // IO_MAPPING frames of another size (another layout)
            LayoutMismatches : UDINT := UDINT#0;
            OtherFrames : UDINT := UDINT#0;             // frames of another type (not the input image)
            OutputFrames : UDINT := UDINT#0;
        END_VAR
        VAR PRIVATE
            _tcp : TcpClient;
            _parser : TcpStreamParser;
            _codec : MagicFrameCodec;
            _contract : SimIoContract;
            _scratch : Plant_Input;
            _empty : Plant_Input;
            _outBuffer : ARRAY[0..4095] OF BYTE;          // the output payload: up to 4096 (docs/frame-size.md)
            _outLength : UDINT;
            _checkState : SoloSendState := SoloSendState#ToSend;
            _checkSendDone : UDINT;
            _checkBuffer : ARRAY[0..12] OF BYTE;
            _checkLength : UDINT;
            _inFingerprint, _outFingerprint : DWORD;
            _inSize, _outSize : UINT;
            _inputsThisConnection : UDINT := UDINT#0;
            _lastInput_ns : LINT := LINT#0;
        END_VAR

        /// Every scan, first: connect / reconnect, take this scan's frames.
        METHOD PUBLIC Receive
            VAR_INPUT
                now_ns : LINT;
            END_VAR
            VAR_TEMP
                k : INT;
            END_VAR
            _tcp.Configure(remoteAddress := SimulatorIp, remotePort := SimulatorPort, connectionID := ConnectionId,
                           hardwareID := HardwareId, period := T#10MS);
            _parser.Configure(frameCodec := _codec);
            _tcp.Run();
            IF NOT _tcp.IsConnected THEN
                // everything of the last connection forgotten: no belt runs on an old image
                _checkState := SoloSendState#ToSend;
                LayoutChecked := FALSE;
                LayoutOk := FALSE;
                _inputsThisConnection := UDINT#0;
                In := _empty;
            END_IF;
            NewInput := FALSE;
            _parser.Append(RxTemp := _tcp.ReceiveBuffer, RxCount := _tcp.ReceiveLength);
            FOR k := INT#1 TO MAX_FRAMES_PER_SCAN DO
                IF NOT _parser.NextFrame() THEN
                    EXIT;
                END_IF;
                IF _codec.ReceivedFrameType = _contract.FRAME_TYPE_IO_MAPPING THEN
                    IF TO_UDINT(_parser.ExtractedLength) = _contract.PLANT_INPUT_SIZE THEN
                        DeserializeFromBytes(startOffset := UDINT#0, source := _parser.ExtractedPayload,
                                             value := _scratch);
                        In := _scratch;
                        NewInput := TRUE;
                        InputFrames := InputFrames + UDINT#1;
                    ELSE
                        InputSizeErrors := InputSizeErrors + UDINT#1;
                    END_IF;
                ELSIF _codec.ReceivedFrameType = _contract.FRAME_TYPE_LAYOUT_CHECK THEN
                    IF _parser.ExtractedLength = 13 THEN
                        LayoutChecked := TRUE;
                        LayoutOk := _parser.ExtractedPayload[12] = BYTE#1;
                        IF NOT LayoutOk THEN
                            LayoutMismatches := LayoutMismatches + UDINT#1;
                        END_IF;
                    END_IF;
                ELSE
                    OtherFrames := OtherFrames + UDINT#1;
                END_IF;
            END_FOR;
            IF NewInput THEN
                _inputsThisConnection := _inputsThisConnection + UDINT#1;
                _lastInput_ns := now_ns;
            END_IF;
            LinkOk := _tcp.IsConnected AND LayoutOk AND _inputsThisConnection > UDINT#0
                      AND now_ns - _lastInput_ns <= INPUT_TIMEOUT_NS;
        END_METHOD

        /// Every scan, last: the layout check once per connection, then Out.
        METHOD PUBLIC Send
            IF _tcp.IsConnected AND _checkState = SoloSendState#ToSend AND NOT _tcp.IsSending() THEN
                _inFingerprint := _contract.PLANT_INPUT_FINGERPRINT;
                _inSize := TO_UINT(_contract.PLANT_INPUT_SIZE);
                _outFingerprint := _contract.PLANT_OUTPUT_FINGERPRINT;
                _outSize := TO_UINT(_contract.PLANT_OUTPUT_SIZE);
                _checkLength := Serialize(UDINT#0, _inFingerprint, _checkBuffer, Endianness#Little);
                _checkLength := Serialize(UDINT#4, _inSize, _checkBuffer, Endianness#Little);
                _checkLength := Serialize(UDINT#6, _outFingerprint, _checkBuffer, Endianness#Little);
                _checkLength := Serialize(UDINT#10, _outSize, _checkBuffer, Endianness#Little);
                _checkBuffer[12] := BYTE#0;                     // a request
                _codec.SendFrameType := _contract.FRAME_TYPE_LAYOUT_CHECK;
                _codec.Pack(payload := _checkBuffer, payloadLength := UDINT#13);
                _tcp.QueueSend(dataLength := _codec.PackedLength, data := _codec.PackedBuffer);
                _checkSendDone := _tcp.SendDoneCount;
                _checkState := SoloSendState#Sending;
            ELSIF _checkState = SoloSendState#Sending THEN
                IF _tcp.SendDoneCount <> _checkSendDone THEN
                    _checkState := SoloSendState#Sent;
                ELSIF _tcp.SendError THEN
                    _checkState := SoloSendState#ToSend;
                END_IF;
            END_IF;
            // only to a peer of this layout: another one would read these bytes as other commands
            IF _checkState = SoloSendState#Sent AND LayoutChecked AND LayoutOk THEN
                _outLength := SerializeToBytes(startOffset := UDINT#0, value := Out, dest := _outBuffer);
                _codec.SendFrameType := _contract.FRAME_TYPE_IO_MAPPING;
                _codec.Pack(payload := _outBuffer, payloadLength := _outLength);
                _tcp.QueueSend(dataLength := _codec.PackedLength, data := _codec.PackedBuffer);
                OutputFrames := OutputFrames + UDINT#1;
            END_IF;
        END_METHOD
    END_CLASS

    /// The link's heartbeat, both ways (the layout's LinkWatchdog): Update
    /// once a scan counts ours up (Out: to the simulator's plcHeartbeat - the
    /// simulator stops our commands when it stands still) and watches the
    /// simulator's (its simHeartbeat, +1 every simulation step): PeerAlive
    /// while it moved within Timeout_ns. It stands still while the simulation
    /// is paused or stalls, even though frames keep coming: the plant is not
    /// moving then, and the line holds instead of timing jams on it.
    CLASS PUBLIC FINAL SimHeartbeat
        VAR PUBLIC
            Timeout_ns : LINT := LINT#500000000;        // 0.5 s: the simulation steps every 4 ms
            Out : UINT := UINT#0;                       // our heartbeat, +1 a scan (wraps)
            PeerAlive : BOOL := FALSE;                  // the simulator's moved within Timeout_ns
            Stalls : UDINT := UDINT#0;                  // how often it stood still
        END_VAR
        VAR PRIVATE
            _last : UINT := UINT#0;
            _since_ns : LINT := LINT#0;
            _seen : BOOL := FALSE;
        END_VAR

        METHOD PUBLIC Update : BOOL
            VAR_INPUT
                now_ns : LINT;
                peer : UINT;                            // the simulator's heartbeat, this scan
            END_VAR
            VAR_TEMP
                alive : BOOL;
            END_VAR
            Out := Out + UINT#1;
            IF NOT _seen OR peer <> _last THEN
                _seen := TRUE;
                _last := peer;
                _since_ns := now_ns;
            END_IF;
            alive := _seen AND now_ns - _since_ns <= Timeout_ns;
            IF PeerAlive AND NOT alive THEN
                Stalls := Stalls + UDINT#1;
            END_IF;
            PeerAlive := alive;
            Update := alive;
        END_METHOD
    END_CLASS

END_NAMESPACE
