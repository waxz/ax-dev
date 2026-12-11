USING System.Serialization;
USING AxDev.Types;              // Status
USING AxDev.Communication;      // TcpClient, TcpStreamParser, CopyBytes
USING AxDev.SimExchange;        // MagicFrameCodec

// AxDev.FieldbusLink: the PLC's side of robotnode's fieldbus gateway.
//
// The gateway serves one TCP port per channel; each channel has an input image (simulation -> PLC) and an output
// image (PLC -> simulation). Frames: magic 12 34 56 78, node id, frame type, length (u32 LE), payload, magic (the
// MagicFrameCodec). The session, which FieldbusClient runs for you:
//
//   connect -> LAYOUT_CHECK (our four layout values; the answer's verdict 1 = both match) -> HOLD (the outputs
//   that keep the line as it is) -> every cycle: the input IO frame in, the whole output IO frame out.
//
// The payloads are raw bytes. What is in them (the Inputs and Outputs STRUCTs, their serializers, the layout
// fingerprints and sizes) depends on the channel and is generated: `python -m robotnode.fieldbus.st_export
// PROJECT --channel NAME -o plc.st`. This class never looks inside an image: it hands you InputPayload and takes
// OutputPayload, and your code calls the generated DeserializeFromBytes / SerializeToBytes.
NAMESPACE AxDev.FieldbusLink

    TYPE
        /// Where the session is. Disconnected -> Checking -> Holding -> Cyclic; LayoutMismatch when the gateway's
        /// layout is not the one this code was generated for (regenerate it; the check is repeated every 5 s).
        FieldbusState : (
            Disconnected,           // no TCP connection
            Checking,               // connected: asking LAYOUT_CHECK (until the verdict is 1)
            LayoutMismatch,         // the verdict was 0: this program and the gateway's config differ
            Holding,                // layout matches: asking HOLD (the first output image)
            Cyclic                  // outputs are sent every cycle
        ) := Disconnected;

        /// Why the link is not up: ONE value for a monitor to show (None = LinkOk). The first that applies, top down.
        FieldbusFault : (
            None,                   // cyclic, and input images arriving
            NotConfigured,          // Configure / ConfigureSession was not called (or refused its values)
            Disabled,               // Enable is FALSE: closed on purpose
            NoConnection,           // no TCP connection (the gateway is down or unreachable)
            CheckPending,           // connected, the layout check is not answered yet
            LayoutMismatch,         // the gateway's layout is not this program's (regenerate the ST)
            NoSimulation,           // the gateway has no simulation running (verdict 2)
            HoldPending,            // layout matches, HOLD is not answered yet
            InputTimeout            // cyclic, but no input image for INPUT_TIMEOUT_NS (a paused or stalled simulation)
        ) := NotConfigured;
    END_TYPE

    CLASS PUBLIC FINAL FieldbusClient
        VAR CONSTANT PUBLIC
            PAYLOAD_CAPACITY : INT := INT#4096;          // = MagicFrameCodec.MAX_PAYLOAD_LENGTH (docs/frame-size.md)
            MAX_FRAMES_PER_SCAN : INT := INT#16;         // bounded work a scan; the rest waits in the parser
            FRAME_IO : BYTE := BYTE#16#01;               // the image: inputs from the gateway, outputs from us
            FRAME_LAYOUT_CHECK : BYTE := BYTE#16#07;     // u32 fingerprint, u32 size (inputs, outputs); answer +verdict
            FRAME_TEXT : BYTE := BYTE#16#09;             // UTF-8: why the gateway refused an image
            FRAME_HOLD : BYTE := BYTE#16#0D;             // empty asks; the answer is the output image as the line is
            REQUEST_PERIOD_NS : LINT := LINT#1000000000;   // a request (check, HOLD) is repeated every second
            MISMATCH_PERIOD_NS : LINT := LINT#5000000000;  // after verdict 0: every 5 s
            INPUT_TIMEOUT_NS : LINT := LINT#1000000000;    // no input frame for 1 s: LinkOk is FALSE
        END_VAR

        VAR PUBLIC
            Enable : BOOL := TRUE;                   // FALSE closes the connection and keeps it closed; TRUE opens it
            Fault : FieldbusFault := FieldbusFault#NotConfigured;   // why LinkOk is FALSE (None when it is TRUE)
            FaultSince_ns : LINT := LINT#0;          // when Fault took its present value
            FaultChanges : UDINT := UDINT#0;
            SerdeErrors : UDINT := UDINT#0;          // CheckSerialized: a generated (de)serializer did not use the whole image
            State : FieldbusState := FieldbusState#Disconnected;
            LinkOk : BOOL := FALSE;         // Cyclic, and input frames arriving
            // The input image: valid when NewInput (this scan), and kept until the next one.
            NewInput : BOOL := FALSE;
            InputPayload : ARRAY[0..4095] OF BYTE;
            InputLength : UDINT := UDINT#0;
            // The HOLD answer, once per connection: apply it to your outputs when HoldNew, before the logic.
            HoldNew : BOOL := FALSE;
            HoldPayload : ARRAY[0..4095] OF BYTE;
            HoldLength : UDINT := UDINT#0;
            // The output image: serialize into it, then Send(payloadLength := ...).
            OutputPayload : ARRAY[0..4095] OF BYTE;
            // The gateway's last TEXT frame (UTF-8, cut at 128 bytes): why it refused an image.
            LastText : ARRAY[0..127] OF BYTE;
            LastTextLength : INT := INT#0;
            // counters (monitor them)
            InputFrames : UDINT := UDINT#0;
            InputSizeErrors : UDINT := UDINT#0;      // an IO frame of another size than the contract's
            OutputFrames : UDINT := UDINT#0;
            LayoutMismatches : UDINT := UDINT#0;     // verdict 0 answers
            LastVerdict : BYTE := BYTE#16#FF;        // 1 match, 0 differ, 2 the simulation is not running; FF none yet
            TextFrames : UDINT := UDINT#0;
            OtherFrames : UDINT := UDINT#0;
            Reconnects : UDINT := UDINT#0;
            // The exchange is an I/O image, not a message queue: with LatestOnly (the default) only the newest input
            // frame of a scan is copied and used; the older ones are counted in SkippedInputFrames and cost no copy.
            // FALSE copies every frame (the last one still wins: NewInput is once per scan). InputFrames counts the
            // images delivered (one per scan with LatestOnly); InputFrames + SkippedInputFrames is what arrived.
            LatestOnly : BOOL := TRUE;
            SkippedInputFrames : UDINT := UDINT#0;

            // timing metrics, nanoseconds (TimingStat: Last / Min / Max / Mean / Count); the monitor shows them as is
            /// TRUE: the receive job is started again in the scan that took data, so input images reach the program every
            /// scan, not every other one (TcpClient.ReceiveEveryScan). FALSE: one call a scan, as before.
            FastReceive : BOOL := TRUE;
            /// A measuring aid: the receive job is called twice in a scan that had no data (TcpClient.ReceivePollTwice).
            PollReceiveTwice : BOOL := FALSE;
            ScanPeriod : TimingStat;                 // time between Receive calls: the program's real cycle
            InputPeriod : TimingStat;                // time between input frames: the gateway's cycle as seen here
            LoopLatency : TimingStat;                // an output image sent -> the next input frame back (round trip)
            RequestLatency : TimingStat;             // a layout check / HOLD request -> its answer
            SimDelay : TimingStat;                   // the input image's age above the best seen (NoteSimClock), ns
            SimDelayReady : BOOL := FALSE;           // the clock rate is known: SimDelay is filling
            ClockDrift_ppm : LREAL := LREAL#0.0;     // the simulator clock vs this PLC's (simulation speed, 10000 = 1 %)
            ClockOffset_ns : LINT := LINT#0;         // PLC clock - simulator clock at the best delay (offset + that delay)
            ConnectedFor_ns : LINT := LINT#0;        // how long this connection has been up
        END_VAR

        VAR PRIVATE
            _tcp : TcpClient;                        // the TCP transport Configure() makes (not used by ConfigureSession)
            _transport : IStreamTransport;           // what the session runs on: _tcp, or a test's LoopbackStreamTransport
            _parser : TcpStreamParser;
            _codec : MagicFrameCodec;
            _configured : BOOL := FALSE;
            _node : BYTE := BYTE#1;
            _inFingerprint : DWORD;
            _outFingerprint : DWORD;
            _inSize : UDINT := UDINT#0;
            _outSize : UDINT := UDINT#0;
            _request : ARRAY[0..15] OF BYTE;
            _n : UDINT;
            _now_ns : LINT := LINT#0;
            _nextRequest_ns : LINT := LINT#0;
            _lastInput_ns : LINT := LINT#0;
            _inputsThisConnection : UDINT := UDINT#0;
            _wasConnected : BOOL := FALSE;
            _ioStart : INT := INT#0;                 // where that frame's payload sits in the parser's buffer
            _delayEstimator : ClockDelayEstimator;
            _transportEnabled : BOOL := TRUE;
            _ioPending : BOOL := FALSE;              // an input frame of this scan is waiting in the parser buffer
            _prevScan_ns : LINT := LINT#0;
            _prevInput_ns : LINT := LINT#0;
            _outputSent_ns : LINT := LINT#0;
            _outputPending : BOOL := FALSE;
            _requestSent_ns : LINT := LINT#0;
            _requestPending : BOOL := FALSE;
        END_VAR

        /// Once (the program's first scan; later calls return Busy and change nothing): the gateway's address, this
        /// client's node id and the channel's four layout values. Take the last five from the generated
        /// FieldbusContract (PORT, NODE, INPUTS_FINGERPRINT, INPUTS_SIZE, OUTPUTS_FINGERPRINT, OUTPUTS_SIZE).
        METHOD PUBLIC Configure : Status
            VAR_INPUT
                remoteAddress : Siemens.Simatic.Communication.IPConfiguration.IPv4;
                remotePort : UINT;
                connectionId : WORD := WORD#1;
                hardwareId : UINT := UINT#64;
                nodeId : BYTE := BYTE#1;
                inputsFingerprint : DWORD;
                inputsSize : UDINT;
                outputsFingerprint : DWORD;
                outputsSize : UDINT;
                silentTimeout : TIME := T#0S;  // no bytes at all for this long: drop and reconnect (0: off; the
                                               // gateway is silent while the simulation is paused, so keep it long)
            END_VAR
            VAR_TEMP
                result : Status;
            END_VAR
            IF _configured THEN
                // Called again (a program loaded into a RUNNING CPU keeps this instance, with the layout of the old
                // program): a changed layout is taken over, anything else is as before.
                Configure := THIS.TakeOverLayout(inputsFingerprint := inputsFingerprint, inputsSize := inputsSize,
                                                 outputsFingerprint := outputsFingerprint, outputsSize := outputsSize);
                RETURN;
            END_IF;
            IF inputsSize > UDINT#4096 OR outputsSize > UDINT#4096 OR outputsSize = UDINT#0 THEN
                Configure := Status#Invalid;       // an image must fit a frame (4096 bytes)
                RETURN;
            END_IF;
            result := _tcp.Configure(remoteAddress := remoteAddress, remotePort := remotePort,
                                     connectionID := connectionId, hardwareID := hardwareId, period := T#1MS,   // (the send timer only
                                     // rate-limits: an exchange is two scans at the least, TcpSend's rising edge; 10 ms made a
                                     // 10 ms task slip to three scans whenever its jitter made a scan 9.9 ms)
                                     rxTimeout := silentTimeout, retryDelay := T#1S, retryDelayMax := T#8S);
            IF result <> Status#Ok THEN
                Configure := result;
                RETURN;
            END_IF;
            Configure := THIS.ConfigureSession(transport := _tcp, nodeId := nodeId,
                                               inputsFingerprint := inputsFingerprint, inputsSize := inputsSize,
                                               outputsFingerprint := outputsFingerprint, outputsSize := outputsSize);
        END_METHOD

        /// Once: the session on ANY IStreamTransport (a TcpClient you configured yourself, a LoopbackStreamTransport
        /// in a test). Configure() is this plus a TcpClient it makes and configures for you.
        METHOD PUBLIC ConfigureSession : Status
            VAR_INPUT
                transport : IStreamTransport;
                nodeId : BYTE := BYTE#1;
                inputsFingerprint : DWORD;
                inputsSize : UDINT;
                outputsFingerprint : DWORD;
                outputsSize : UDINT;
            END_VAR
            IF _configured THEN
                ConfigureSession := THIS.TakeOverLayout(inputsFingerprint := inputsFingerprint, inputsSize := inputsSize,
                                                        outputsFingerprint := outputsFingerprint,
                                                        outputsSize := outputsSize);
                RETURN;
            END_IF;
            IF inputsSize > UDINT#4096 OR outputsSize > UDINT#4096 OR outputsSize = UDINT#0 THEN
                ConfigureSession := Status#Invalid;
                RETURN;
            END_IF;
            _transport := transport;
            _node := nodeId;
            _inFingerprint := inputsFingerprint;
            _inSize := inputsSize;
            _outFingerprint := outputsFingerprint;
            _outSize := outputsSize;
            _configured := TRUE;
            ConfigureSession := Status#Ok;
        END_METHOD

        /// Already configured: Busy when the layout is the same as the one held. A different layout (the program was
        /// replaced in a running CPU, which keeps this instance and its old fingerprints: the gateway would refuse the
        /// old layout for ever, until a cold start) is taken over, and the session starts again with a new check on the
        /// connection: Ok.
        METHOD PRIVATE TakeOverLayout : Status
            VAR_INPUT
                inputsFingerprint : DWORD;
                inputsSize : UDINT;
                outputsFingerprint : DWORD;
                outputsSize : UDINT;
            END_VAR
            IF inputsSize > UDINT#4096 OR outputsSize > UDINT#4096 OR outputsSize = UDINT#0 THEN
                TakeOverLayout := Status#Invalid;
                RETURN;
            END_IF;
            IF _inFingerprint = inputsFingerprint AND _inSize = inputsSize
               AND _outFingerprint = outputsFingerprint AND _outSize = outputsSize THEN
                TakeOverLayout := Status#Busy;
                RETURN;
            END_IF;
            _inFingerprint := inputsFingerprint;
            _inSize := inputsSize;
            _outFingerprint := outputsFingerprint;
            _outSize := outputsSize;
            _wasConnected := FALSE;                 // Receive sees a connection without a session: Checking, a check at once
            State := FieldbusState#Disconnected;
            LinkOk := FALSE;
            _outputPending := FALSE;
            _requestPending := FALSE;
            _inputsThisConnection := UDINT#0;
            TakeOverLayout := Status#Ok;
        END_METHOD

        /// Every scan, first: runs the connection, takes this scan's frames, moves the session on, and says why the
        /// link is not up (Fault).
        METHOD PUBLIC Receive
            VAR_INPUT
                now_ns : LINT;                 // this scan's time (any monotonic clock, ns)
            END_VAR
            IF _configured AND Enable <> _transportEnabled THEN
                _transport.SetEnabled(enabled := Enable);       // close / open the connection
                _transportEnabled := Enable;
            END_IF;
            THIS.ReceiveScan(now_ns := now_ns);
            THIS.UpdateFault(now_ns := now_ns);
        END_METHOD

        METHOD PRIVATE UpdateFault
            VAR_INPUT
                now_ns : LINT;
            END_VAR
            VAR_TEMP
                newFault : FieldbusFault;
            END_VAR
            IF NOT _configured THEN
                newFault := FieldbusFault#NotConfigured;
            ELSIF NOT Enable THEN
                newFault := FieldbusFault#Disabled;
            ELSIF NOT _transport.Connected() THEN
                newFault := FieldbusFault#NoConnection;
            ELSIF State = FieldbusState#LayoutMismatch THEN
                newFault := FieldbusFault#LayoutMismatch;
            ELSIF State = FieldbusState#Checking AND LastVerdict = BYTE#2 THEN
                newFault := FieldbusFault#NoSimulation;
            ELSIF State = FieldbusState#Checking THEN
                newFault := FieldbusFault#CheckPending;
            ELSIF State = FieldbusState#Holding THEN
                newFault := FieldbusFault#HoldPending;
            ELSIF NOT LinkOk THEN
                newFault := FieldbusFault#InputTimeout;
            ELSE
                newFault := FieldbusFault#None;
            END_IF;
            IF newFault <> Fault THEN
                Fault := newFault;
                FaultSince_ns := now_ns;
                FaultChanges := FaultChanges + UDINT#1;
            END_IF;
        END_METHOD

        /// Checks what a generated DeserializeFromBytes / SerializeToBytes returned: it returns the end offset, or its
        /// start when the buffer was too short (then it did nothing). Pass its result and the contract's size
        /// (INPUTS_SIZE / OUTPUTS_SIZE); FALSE and SerdeErrors when they differ - a layout bug is then a counter, not
        /// silently stale data.
        METHOD PUBLIC CheckSerialized : BOOL
            VAR_INPUT
                used : UDINT;
                expected : UDINT;
            END_VAR
            CheckSerialized := used = expected;
            IF used <> expected THEN
                SerdeErrors := SerdeErrors + UDINT#1;
            END_IF;
        END_METHOD

        METHOD PRIVATE ReceiveScan
            VAR_INPUT
                now_ns : LINT;                 // this scan's time (any monotonic clock, ns)
            END_VAR
            VAR_TEMP
                k : INT;
                frameType : BYTE;
            END_VAR
            IF _prevScan_ns > LINT#0 THEN
                ScanPeriod.Add(sample := now_ns - _prevScan_ns);
            END_IF;
            _prevScan_ns := now_ns;
            _now_ns := now_ns;
            NewInput := FALSE;
            HoldNew := FALSE;
            IF NOT _configured THEN
                RETURN;
            END_IF;
            _transport.SetClock(now_ns := now_ns);
            _parser.Configure(frameCodec := _codec);
            _tcp.ReceivePollTwice := PollReceiveTwice;
            _tcp.ReceiveEveryScan := FastReceive;       // (only a TcpClient reads it)
            _transport.Run();
            IF NOT _transport.Connected() THEN
                IF _wasConnected THEN
                    Reconnects := Reconnects + UDINT#1;
                END_IF;
                _wasConnected := FALSE;
                _outputPending := FALSE;
                _requestPending := FALSE;
                _prevInput_ns := LINT#0;       // the gap of an outage is not the gateway's cycle
                _parser.Reset();               // the torn frame of the old connection is not joined to the new one
                // everything of the last connection forgotten: no belt runs on an old image
                State := FieldbusState#Disconnected;
                LinkOk := FALSE;
                _inputsThisConnection := UDINT#0;
            ELSIF NOT _wasConnected THEN
                _wasConnected := TRUE;
                State := FieldbusState#Checking;
                _nextRequest_ns := now_ns;     // ask at once
            END_IF;
            _transport.FeedParser(parser := _parser);
            _ioPending := FALSE;
            _parser.DeferCopy := LatestOnly;
            IF LatestOnly AND State = FieldbusState#Cyclic THEN
                // cyclic: the gateway sends input images (all the same size); jump to the newest without parsing the
                // older ones. Control frames are not expected now; any other frame falls back to one-by-one.
                SkippedInputFrames := SkippedInputFrames
                                      + TO_UDINT(_parser.SkipAhead(frameBytes := _codec.HEADER_SIZE + _codec.TRAILER_SIZE
                                                                                 + TO_INT(_inSize)));
            END_IF;
            FOR k := INT#1 TO MAX_FRAMES_PER_SCAN DO
                IF NOT _parser.NextFrame() THEN
                    EXIT;
                END_IF;
                IF NOT _transport.Connected() THEN
                    EXIT;                      // bytes of a connection that is gone
                END_IF;
                frameType := _codec.ReceivedFrameType;
                IF frameType = FRAME_IO AND LatestOnly THEN
                    // no copy yet: only the newest frame's position is kept (the next Append is next scan)
                    IF TO_UDINT(_parser.ExtractedLength) = _inSize THEN
                        IF _ioPending THEN
                            SkippedInputFrames := SkippedInputFrames + UDINT#1;
                        END_IF;
                        _ioPending := TRUE;
                        _ioStart := _parser.FrameStart;
                    ELSE
                        InputSizeErrors := InputSizeErrors + UDINT#1;
                    END_IF;
                    CONTINUE;
                END_IF;
                IF LatestOnly AND NOT _parser.LoadPayload() THEN
                    CONTINUE;                  // a payload that could not be copied is not a frame (CopyFailures)
                END_IF;
                IF frameType = FRAME_IO THEN
                    THIS.TakeInput();
                ELSIF frameType = FRAME_LAYOUT_CHECK THEN
                    THIS.TakeVerdict();
                ELSIF frameType = FRAME_HOLD THEN
                    THIS.TakeHold();
                ELSIF frameType = FRAME_TEXT THEN
                    THIS.TakeText();
                ELSE
                    OtherFrames := OtherFrames + UDINT#1;
                END_IF;
            END_FOR;
            IF _ioPending AND _transport.Connected() THEN
                // the newest input image, once: straight from the stream buffer into InputPayload
                IF _parser.CopyRange(start := _ioStart, length := TO_INT(_inSize), dest := InputPayload) THEN
                    InputLength := _inSize;
                    NewInput := TRUE;
                    InputFrames := InputFrames + UDINT#1;
                END_IF;
            END_IF;
            IF NewInput THEN
                _inputsThisConnection := _inputsThisConnection + UDINT#1;
                _lastInput_ns := now_ns;
                IF _prevInput_ns > LINT#0 THEN
                    InputPeriod.Add(sample := now_ns - _prevInput_ns);
                END_IF;
                _prevInput_ns := now_ns;
                IF _outputPending THEN
                    LoopLatency.Add(sample := now_ns - _outputSent_ns);
                    _outputPending := FALSE;
                END_IF;
            END_IF;
            ConnectedFor_ns := _transport.ConnectedForNs();
            LinkOk := State = FieldbusState#Cyclic AND _inputsThisConnection > UDINT#0
                      AND now_ns - _lastInput_ns <= INPUT_TIMEOUT_NS;
        END_METHOD

        /// Every scan, last: the check or HOLD request while the session is not cyclic (repeated until answered),
        /// then, once Cyclic, the output image OutputPayload (payloadLength = the contract's OUTPUTS_SIZE: the
        /// return of SerializeToBytes). Send it every scan even when nothing changed: it is the gateway's watchdog.
        METHOD PUBLIC Send
            VAR_INPUT
                payloadLength : UDINT;
            END_VAR
            // Two tests, not one OR: ST need not stop at the first operand, and before Configure the transport is not set
            // (a call on it is a runtime error: the CPU stops). A program that calls Send before its Configure ran
            // (another program, another task, run first) must not stop the CPU.
            IF NOT _configured THEN
                RETURN;
            END_IF;
            IF NOT _transport.Connected() THEN
                RETURN;
            END_IF;
            IF State = FieldbusState#Checking OR State = FieldbusState#LayoutMismatch THEN
                IF _now_ns >= _nextRequest_ns THEN
                    THIS.SendLayoutCheck();
                    _requestSent_ns := _now_ns;
                    _requestPending := TRUE;
                    IF State = FieldbusState#LayoutMismatch THEN
                        _nextRequest_ns := _now_ns + MISMATCH_PERIOD_NS;
                    ELSE
                        _nextRequest_ns := _now_ns + REQUEST_PERIOD_NS;
                    END_IF;
                END_IF;
            ELSIF State = FieldbusState#Holding THEN
                IF _now_ns >= _nextRequest_ns THEN
                    _codec.SendNodeId := _node;
                    _codec.SendFrameType := FRAME_HOLD;
                    _codec.Pack(payload := _request, payloadLength := UDINT#0);
                    _transport.QueueSendOnce(dataLength := _codec.PackedLength, data := _codec.PackedBuffer);   // a request: once
                    _requestSent_ns := _now_ns;
                    _requestPending := TRUE;
                    _nextRequest_ns := _now_ns + REQUEST_PERIOD_NS;
                END_IF;
            ELSIF State = FieldbusState#Cyclic THEN
                IF payloadLength = _outSize THEN
                    _codec.SendNodeId := _node;
                    _codec.SendFrameType := FRAME_IO;
                    _codec.Pack(payload := OutputPayload, payloadLength := payloadLength);
                    _transport.QueueSend(dataLength := _codec.PackedLength, data := _codec.PackedBuffer);
                    OutputFrames := OutputFrames + UDINT#1;
                    IF NOT _outputPending THEN
                        _outputSent_ns := _now_ns;      // the oldest unanswered image: the round trip it started
                        _outputPending := TRUE;
                    END_IF;
                END_IF;
            END_IF;
            _transport.Flush();                         // the queued frame goes to the send job now, not at the next scan's Run
        END_METHOD

        /// How long the TCP send job took for the last output frame (started -> reported done), in us; 0 on a session
        /// that is not on a TcpClient. A debug figure: see TcpClient.SendLatencyNs.
        METHOD PUBLIC SendLatencyUs : UDINT
            SendLatencyUs := TO_UDINT(_tcp.SendLatencyNs / LINT#1000);
        END_METHOD

        /// Receive diagnostics (a TcpClient): scans from the receive job's restart to its data (the last), and how often a
        /// second call in the same scan found data the first did not (PollReceiveTwice).
        METHOD PUBLIC RxWaitScans : UDINT
            RxWaitScans := _tcp.RxWaitScans;
        END_METHOD

        METHOD PUBLIC RxLateHits : UDINT
            RxLateHits := _tcp.ReceiveLateHits;
        END_METHOD

        METHOD PUBLIC SendLatencyMaxUs : UDINT
            SendLatencyMaxUs := TO_UDINT(_tcp.SendLatencyMaxNs / LINT#1000);
        END_METHOD

        /// The simulation restarted (its clock went back): drop what you remember and ask HOLD again.
        /// The state as a number (the order of FieldbusState, 0 Disconnected .. 4 Cyclic): for a debug field the
        /// program reports to the gateway (an enumeration has no TO_UDINT).
        METHOD PUBLIC StateCode : UDINT
            StateCode := UDINT#0;
            IF State = FieldbusState#Checking THEN
                StateCode := UDINT#1;
            ELSIF State = FieldbusState#LayoutMismatch THEN
                StateCode := UDINT#2;
            ELSIF State = FieldbusState#Holding THEN
                StateCode := UDINT#3;
            ELSIF State = FieldbusState#Cyclic THEN
                StateCode := UDINT#4;
            END_IF;
        END_METHOD

        /// The fault as a number (the order of FieldbusFault, 0 None .. 8 InputTimeout).
        METHOD PUBLIC FaultCode : UDINT
            FaultCode := UDINT#0;
            IF Fault = FieldbusFault#NotConfigured THEN
                FaultCode := UDINT#1;
            ELSIF Fault = FieldbusFault#Disabled THEN
                FaultCode := UDINT#2;
            ELSIF Fault = FieldbusFault#NoConnection THEN
                FaultCode := UDINT#3;
            ELSIF Fault = FieldbusFault#CheckPending THEN
                FaultCode := UDINT#4;
            ELSIF Fault = FieldbusFault#LayoutMismatch THEN
                FaultCode := UDINT#5;
            ELSIF Fault = FieldbusFault#NoSimulation THEN
                FaultCode := UDINT#6;
            ELSIF Fault = FieldbusFault#HoldPending THEN
                FaultCode := UDINT#7;
            ELSIF Fault = FieldbusFault#InputTimeout THEN
                FaultCode := UDINT#8;
            END_IF;
        END_METHOD

        /// The memory this client holds, in bytes (the TCP client's buffers, the parser, the image buffers).
        METHOD PUBLIC FootprintBytes : UDINT
            FootprintBytes := _parser.FootprintBytes() + UDINT#3 * UDINT#4096 + UDINT#512 + UDINT#1024;   // + the transport:
            IF _configured THEN
                FootprintBytes := FootprintBytes + _transport.FootprintBytes();
            END_IF;
        END_METHOD

        /// Clears the timing statistics and the peaks (a new measuring window); the fault counters stay.
        METHOD PUBLIC ResetMetrics
            THIS.ResetTiming();
            RequestLatency.Reset();
            _tcp.ConnectTime.Reset();
            _parser.ResetMetrics();
        END_METHOD

        /// The cyclic exchange's timing statistics (done by itself when the session turns cyclic).
        METHOD PUBLIC ResetTiming
            ScanPeriod.Reset();
            InputPeriod.Reset();
            LoopLatency.Reset();
            SimDelay.Reset();
            _delayEstimator.Restart();
            SimDelayReady := FALSE;
            _prevScan_ns := LINT#0;
            _prevInput_ns := LINT#0;
            _outputPending := FALSE;
        END_METHOD

        /// How old the input image is when the program sees it - the simulator to the PLC. Call it on NewInput with the
        /// simulator's time stamp from the image (the layout's clock signal, ns). The two clocks differ by an unknown
        /// offset and run at slightly different rates, so only the delay ABOVE the best seen is known (SimDelay):
        /// the queueing, the receive cycle, the network's jitter (ClockDelayEstimator follows the rate difference,
        /// ClockDrift_ppm). The wire delay itself is half the round trip the gateway reports. SimDelay fills about
        /// 20 s after the session turns cyclic (SimDelayReady), before that the drift is not known.
        METHOD PUBLIC NoteSimClock
            VAR_INPUT
                simTime_ns : LINT;
            END_VAR
            VAR_TEMP
                delay : LINT;
            END_VAR
            delay := _delayEstimator.Add(local := _now_ns, remote := simTime_ns);
            ClockOffset_ns := _delayEstimator.Baseline;
            ClockDrift_ppm := _delayEstimator.DriftPpm;
            SimDelayReady := _delayEstimator.Ready;
            IF SimDelayReady THEN
                SimDelay.Add(sample := delay);
            END_IF;
        END_METHOD

        METHOD PUBLIC Resync
            IF State = FieldbusState#Cyclic THEN
                State := FieldbusState#Holding;
                _nextRequest_ns := _now_ns;
                _inputsThisConnection := UDINT#0;
                LinkOk := FALSE;
            END_IF;
        END_METHOD

        // ---- frames -------------------------------------------------------------------------------------------

        METHOD PRIVATE TakeInput
            IF TO_UDINT(_parser.ExtractedLength) = _inSize THEN
                IF CopyBytes(source := _parser.ExtractedPayload, dest := InputPayload, srcOffset := UDINT#0,
                             dstOffset := UDINT#0, count := _inSize) = WORD#16#0000 THEN
                    InputLength := _inSize;
                    NewInput := TRUE;
                    InputFrames := InputFrames + UDINT#1;
                END_IF;
            ELSE
                InputSizeErrors := InputSizeErrors + UDINT#1;
            END_IF;
        END_METHOD

        /// The answer: our four values back and the verdict byte (17 bytes).
        METHOD PRIVATE RequestAnswered
            IF _requestPending THEN
                RequestLatency.Add(sample := _now_ns - _requestSent_ns);
                _requestPending := FALSE;
            END_IF;
        END_METHOD

        METHOD PRIVATE TakeVerdict
            IF _parser.ExtractedLength = INT#17 THEN
                LastVerdict := _parser.ExtractedPayload[16];
                THIS.RequestAnswered();
                IF LastVerdict = BYTE#1 THEN
                    IF State = FieldbusState#Checking OR State = FieldbusState#LayoutMismatch THEN
                        State := FieldbusState#Holding;
                        _nextRequest_ns := _now_ns;       // ask HOLD at once
                    END_IF;
                ELSIF LastVerdict = BYTE#0 THEN
                    LayoutMismatches := LayoutMismatches + UDINT#1;
                    IF State = FieldbusState#Checking THEN
                        State := FieldbusState#LayoutMismatch;
                    END_IF;
                    _nextRequest_ns := _now_ns + MISMATCH_PERIOD_NS;
                END_IF;
                // verdict 2: the simulation is not running yet; Send asks again after REQUEST_PERIOD_NS
            END_IF;
        END_METHOD

        /// The line as it is: the first output image. An empty answer: not known yet, asked again.
        METHOD PRIVATE TakeHold
            IF State = FieldbusState#Holding AND TO_UDINT(_parser.ExtractedLength) = _outSize THEN
                IF CopyBytes(source := _parser.ExtractedPayload, dest := HoldPayload, srcOffset := UDINT#0,
                             dstOffset := UDINT#0, count := _outSize) = WORD#16#0000 THEN
                    HoldLength := _outSize;
                    THIS.RequestAnswered();
                    HoldNew := TRUE;
                    State := FieldbusState#Cyclic;
                    THIS.ResetTiming();               // the connect handshake is not the cyclic exchange's timing
                END_IF;
            END_IF;
        END_METHOD

        METHOD PRIVATE TakeText
            VAR_TEMP
                n : INT;
            END_VAR
            TextFrames := TextFrames + UDINT#1;
            n := _parser.ExtractedLength;
            IF n > INT#128 THEN
                n := INT#128;
            END_IF;
            IF n > INT#0 THEN
                IF CopyBytes(source := _parser.ExtractedPayload, dest := LastText, srcOffset := UDINT#0,
                             dstOffset := UDINT#0, count := TO_UDINT(n)) = WORD#16#0000 THEN
                    LastTextLength := n;
                END_IF;
            END_IF;
        END_METHOD

        /// u32 fingerprint, u32 size (inputs), u32 fingerprint, u32 size (outputs), little-endian: 16 bytes.
        METHOD PRIVATE SendLayoutCheck
            _n := Serialize(UDINT#0, _inFingerprint, _request, Endianness#Little);
            _n := Serialize(UDINT#4, _inSize, _request, Endianness#Little);
            _n := Serialize(UDINT#8, _outFingerprint, _request, Endianness#Little);
            _n := Serialize(UDINT#12, _outSize, _request, Endianness#Little);
            _codec.SendNodeId := _node;
            _codec.SendFrameType := FRAME_LAYOUT_CHECK;
            _codec.Pack(payload := _request, payloadLength := UDINT#16);
            _transport.QueueSendOnce(dataLength := _codec.PackedLength, data := _codec.PackedBuffer);
        END_METHOD
    END_CLASS

END_NAMESPACE
