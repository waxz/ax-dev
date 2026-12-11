USING Siemens.Simatic.Communication.OUC;
USING System;
USING System.Serialization; // For handling byte-to-integer conversions
USING AxDev.Types;          // Status


// A generic TCP client library: no wire protocol, no application.
//
//   TcpClient         one OUC connection: connect / reconnect, a send
//                     mailbox (plus a lower-priority second one), receive
//   IFrameCodec       the contract a wire protocol implements: Pack() a
//                     payload into a frame, TryExtract() one frame from the
//                     front of a byte stream
//   TcpStreamParser   reassembles frames from the received byte stream with
//                     any IFrameCodec, one frame per NextFrame() call
//
// A new wire protocol is one new IFrameCodec (TryExtract: is there a frame
// at Start, and where; Pack: frame a payload); nothing here changes.
//
// A peer's framing (magic marker, length prefix, delimiter, ...) and what
// its payloads mean belong elsewhere: the library axdev-sim-exchange is
// the conveyor simulator's, a custom design built on this library.
NAMESPACE AxDev.Communication

TYPE
    /// A TcpClient's connection, one state (TcpClient.Connection):
    ///   Connecting --Connect done--> Connected --link lost--> Dropping
    ///   Dropping --Disconnect done (or already gone)--> Connecting
    ///   Connecting --Connect failed--> RetryWait --retryDelay--> Connecting
    ///   SetEnabled(FALSE): Connected --> Dropping --> Closed; RetryWait / Connecting --> Closed; SetEnabled(TRUE): Closed --> Connecting
    TcpConnectionState : (
        Connecting,             // Connect runs (or is about to)
        RetryWait,              // the last Connect failed: wait retryDelay
        Connected,              // send and receive run
        Dropping,               // the link was lost (or closed): Disconnect runs first
        Closed                  // SetEnabled(FALSE): no connection, no attempts
    ) := Connecting;

    /// A frame that must go out alone, once per connection (a field list,
    /// a layout check): queued with nothing in flight, so the next completed
    /// send is this frame.
    ///   ToSend --queued--> Sending --sent--> Sent; Sending --send error--> ToSend
    ///   any --connection lost--> ToSend
    SoloSendState : (
        ToSend,
        Sending,
        Sent
    ) := ToSend;
END_TYPE

/// Copies count bytes from one array to ANOTHER, offsets counted from each
/// array's lower bound, as one block (System.Data.Operations.CopyArray, not
/// a loop): 16#0000, or CopyArray's error (nothing copied) when it would
/// not fit. Within one array (overlapping) use TcpBlockMove.
FUNCTION CopyBytes : WORD
    VAR_IN_OUT
        source : ARRAY[*] OF BYTE;
        dest : ARRAY[*] OF BYTE;
    END_VAR
    VAR_INPUT
        srcOffset : UDINT;
        dstOffset : UDINT;
        count : UDINT;
    END_VAR
    CopyBytes := WORD#16#0000;
    IF count = UDINT#0 THEN
        RETURN;
    END_IF;
    // Positional: with named arguments (srcArray := ...) the call is
    // reported ambiguous (AX 2510, system-data 10.4).
    CopyBytes := System.Data.Operations.CopyArray(source, LOWER_BOUND(source, 1) + TO_DINT(srcOffset),
                                                   LOWER_BOUND(dest, 1) + TO_DINT(dstOffset), count, dest);
END_FUNCTION

/// Moves count bytes forward WITHIN one array (or between two), offsets from
/// each lower bound, element by element from the front: safe when dest is
/// the same array and dstOffset <= srcOffset (the stream parser sliding its
/// buffer), which CopyArray does not document.
FUNCTION TcpBlockMove
    VAR_IN_OUT
        source : ARRAY[*] OF BYTE;
        dest : ARRAY[*] OF BYTE;
    END_VAR
    VAR_INPUT
        srcOffset : UDINT;
        dstOffset : UDINT;
        count : UDINT;
    END_VAR
    VAR_TEMP
        I : UDINT;
        srcIdx : DINT;
        dstIdx : DINT;
    END_VAR

    IF count = UDINT#0 THEN
        RETURN;
    END_IF;

    srcIdx := LOWER_BOUND(source, 1) + TO_DINT(srcOffset);
    dstIdx := LOWER_BOUND(dest, 1) + TO_DINT(dstOffset);

    FOR I := UDINT#0 TO count - UDINT#1 DO
        dest[dstIdx] := source[srcIdx];
        srcIdx := srcIdx + DINT#1;
        dstIdx := dstIdx + DINT#1;
    END_FOR;
END_FUNCTION

/// Owns exactly ONE OUC connection and ONE `sendJob : TcpSend` instance (see
/// VAR PRIVATE below) - Siemens OUC doesn't support two send blocks driving
/// the same connectionID concurrently. QueueSend() feeds the primary
/// channel that instance transmits; QueueMetricSend() feeds a second,
/// lower-priority mailbox that Run() only ever copies into the SAME
/// transmit buffer (never a second `send` call) when the primary has
/// nothing due that scan - see Run()'s arbitration for the priority rule.
CLASS FINAL TcpClient IMPLEMENTS IStreamTransport, ITransport
    VAR CONSTANT PUBLIC
        // The largest message QueueSend() takes - a whole frame, as packed
        // by the application's codec.
        // 4110 = a 4096-byte payload + the frame's 14 (docs/frame-size.md:
        // every size that must change together, to go bigger).
        MAX_SEND_LENGTH : UINT := UINT#4110;
        // Up to one whole frame (4110 bytes) per scan: room to catch up after a slow scan when
        // the peer sends often. TcpStreamParser's 16384-byte buffer holds
        // this plus a partial frame.
        MAX_RECEIVE_LENGTH : UINT := UINT#4110;
    END_VAR

    VAR PUBLIC
        IsConfigured : BOOL := FALSE;
        Connection : TcpConnectionState := TcpConnectionState#Connecting;
        IsConnected : BOOL := FALSE;    // Connection = Connected

        ConnectDone, ConnectError, ConnectBusy : BOOL;
        ConnectStatus, LastConnectStatus : WORD;
        ConnectAttemptCount, ConnectDoneCount, ConnectErrorCount : UDINT;

        SendDone, SendError, SendBusy : BOOL;
        SendLatencyNs : LINT := LINT#0;         // the last primary send: job started -> reported done (see NoteSendDone)
        SendLatencyMaxNs : LINT := LINT#0;      // ... the longest since start
        PrimarySendsDone : UDINT := UDINT#0;    // primary (QueueSend) frames sent: ITransport.SendsDone
        SendStatus, LastSendStatus : WORD;
        SendDoneCount, SendErrorCount, DroppedSendCount : UDINT;
        // QueueMetricSend()'s own drop counter - kept separate from
        // DroppedSendCount so a caller can tell "my periodic report is
        // being starved" apart from "my primary send is".
        DroppedMetricSendCount : UDINT := UDINT#0;

        // A silent peer (cable pulled, peer gone without a reset): see Configure's rxTimeout.
        SilentDropCount : UDINT := UDINT#0;

        // ---- metrics (they need the clock: call SetClock(now_ns) before Run; without it they stay 0) ----
        ConnectTime : TimingStat;               // from a connect attempt to its Done (ns): the peer's / network's speed
        UptimeNs : LINT := LINT#0;              // how long the current connection has been up (0 when down)
        LongestUptimeNs : LINT := LINT#0;
        SinceReceiveNs : LINT := LINT#0;        // how long since bytes last arrived (the silence the rxTimeout watches)
        ReceivedBytes : LINT := LINT#0;         // stream bytes received since start
        RetryDelayNow : TIME := T#2S;           // the wait before the next connect attempt (grows to retryDelayMax)

        ReceiveNewData, ReceiveError, ReceiveBusy : BOOL;
        ReceiveStatus, LastReceiveStatus : WORD;
        ReceiveLength :INT;
        /// TRUE: the receive job is called a second time in the scan that took data (in FeedParser, once the bytes are in
        /// the parser), so its next receive starts at once. With one call a scan, a receive job that restarts only on
        /// the call after its NewData took data every OTHER scan at the most (the input image reached the program every
        /// second scan: a 10 ms task saw the simulation's images every 20 ms). Default FALSE: the old calling.
        ReceiveEveryScan : BOOL := FALSE;
        RearmCount : UDINT;                     // receives started by that second call
        /// TRUE: the receive job is also called at the END of the scan (in Flush), after the program ran. If the CPU hands
        /// received data over as it arrives, a call there finds data that came in during the scan (ReceiveLateHits, about
        /// the share of the scan the program took); if it hands data over only at the scan's start, it never does. What it
        /// finds is kept for the next FeedParser. (The back-to-back second call at the scan's start proved nothing: it
        /// is microseconds after the first.) A measuring aid, FALSE by default.
        ReceivePollTwice : BOOL := FALSE;
        ReceiveLateHits : UDINT;                // data found by that call at the end of the scan
        pendLen : INT;                          // ... kept for the next FeedParser
        pendBuf : ARRAY [0..MAX_RECEIVE_LENGTH - UINT#1] OF BYTE;
        RxWaitScans : UDINT;                    // scans from the receive job being started again to its data (the last)
        RxWaitMaxScans : UDINT;
        rxScan : UDINT;                         // scans run
        rearmScan : UDINT;                      // the scan the receive job was started again in (FeedParser)
        ReceiveCount, ReceiveErrorCount : UDINT;
        ReceiveBuffer : ARRAY [0..MAX_RECEIVE_LENGTH - UINT#1] OF BYTE;

        // A lost link (the peer closed it or restarted, a cable): the
        // connection is dropped with Disconnect and set up again by Connect.
        LinkLostCount : UDINT := UDINT#0;
        DisconnectDone, DisconnectBusy, DisconnectError : BOOL;
        DisconnectStatus : WORD;
    END_VAR

    VAR PRIVATE
        // The OUC blocks' execute inputs: driven here only (a caller writing
        // them would break the edge each block needs).
        ConnectExecute : BOOL;
        SendExecute : BOOL;
        config : ConnectionConfiguration;
        connectJob : Connect;
        disconnectJob : Disconnect;
        sendJob : TcpSend;
        receiveJob : TcpReceive;
        sendTimer : IEC.TON;
        sendStartNs : LINT := LINT#0;           // when the primary send in flight was started (0: none being timed)
        flushMode : BOOL := FALSE;              // Flush has been used: the primary frame goes out from it
        inFlush : BOOL := FALSE;
        primaryFresh : BOOL := FALSE;           // a frame was queued and has not gone out yet
        sendPeriod : TIME := T#1S;
        sendBuffer : ARRAY [0..MAX_SEND_LENGTH - UINT#1] OF BYTE;   // what `send` transmits (filled at send time)
        sendLength : UDINT := UDINT#0;
        // The primary mailbox (QueueSend): its own buffer, copied into
        // sendBuffer only when it goes out - so a metric frame in sendBuffer
        // is never re-sent as primary data.
        primaryBuffer : ARRAY [0..MAX_SEND_LENGTH - UINT#1] OF BYTE;
        primaryLength : UDINT := UDINT#0;
        primaryInFlight : BOOL := FALSE;        // the send in progress is the primary's
        sendQueued : BOOL := FALSE;
        prevConnectExecute : BOOL := FALSE;
        closeRequested : BOOL := FALSE;         // SetEnabled(FALSE): the connection is to be closed and kept closed
        clockNs : LINT := LINT#0;
        connectStartNs : LINT := LINT#0;
        connectTiming : BOOL := FALSE;          // a connect attempt is being timed (the clock may legitimately read 0)
        connectedAtNs : LINT := LINT#0;
        lastRxNs : LINT := LINT#0;
        retryTimer : IEC.TON;
        retryFirst : TIME := T#2S;              // the first wait after a failed connect
        retryCap : TIME := T#2S;                // each further failure doubles the wait up to this (= retryFirst: fixed)
        rxLimit : TIME := T#0S;                 // no bytes for this long while connected: drop and reconnect (0: off)
        rxTimer : IEC.TON;
        oneShot : BOOL := FALSE;                // the primary mailbox holds a frame to send once, not every period

        // Second, lower-priority mailbox - e.g. a periodic metrics report
        // (see QueueMetricSend()) - sharing the ONE physical transmit slot
        // (sendBuffer) and the ONE `sendJob : TcpSend` instance above with the
        // primary channel instead of getting a TcpSend of its own. Two
        // TcpSend instances driving the same OUC connectionID at once is
        // not a supported pattern, so Run() below only ever lets one
        // channel's bytes reach `send` in a given scan - see its priority
        // arbitration (primary wins whenever both are due the same cycle).
        metricSendBuffer : ARRAY [0..MAX_SEND_LENGTH - UINT#1] OF BYTE;
        metricSendLength : UDINT := UDINT#0;
        metricSendQueued : BOOL := FALSE;
        metricSendTimer : IEC.TON;
        metricSendPeriod : TIME := T#2S;
    END_VAR

    /// Once: Ok; Busy when already configured (the first settings stay);
    /// Invalid (nothing set, the client stays idle) for port 0, connection
    /// id 0, or a period <= 0.
    METHOD PUBLIC Configure : Status
        VAR_INPUT
            remoteAddress : Siemens.Simatic.Communication.IPConfiguration.IPv4;
            remotePort : UINT;
            connectionID : WORD := WORD#1;
            hardwareID : UINT := UINT#64;
            period : TIME := T#1S;
            metricPeriod : TIME := T#2S;
            // optional (the defaults are the old behaviour):
            rxTimeout : TIME := T#0S;           // a silent peer for this long: the link is dropped and made again
            retryDelay : TIME := T#2S;          // the wait after a failed connect ...
            retryDelayMax : TIME := T#0S;       // ... doubling up to this (0: no backoff, always retryDelay)
        END_VAR

        IF IsConfigured THEN
            Configure := Status#Busy;
            RETURN;
        END_IF;
        IF remotePort = UINT#0 OR connectionID = WORD#0 OR period <= T#0S OR metricPeriod <= T#0S
           OR rxTimeout < T#0S OR retryDelay <= T#0S OR retryDelayMax < T#0S THEN
            Configure := Status#Invalid;
            RETURN;
        END_IF;
        Configure := Status#Ok;
        IF NOT IsConfigured THEN
            config.HardwareID := hardwareID;
            config.ConnectionID := connectionID;
            config.RemoteAddress := remoteAddress;
            config.RemotePort := remotePort;
            sendPeriod := period;
            metricSendPeriod := metricPeriod;
            rxLimit := rxTimeout;
            retryFirst := retryDelay;
            IF retryDelayMax > retryDelay THEN
                retryCap := retryDelayMax;
            ELSE
                retryCap := retryDelay;
            END_IF;
            RetryDelayNow := retryDelay;
            connectStartNs := clockNs;                  // the first connect attempt starts now
            connectTiming := TRUE;
            IsConfigured := TRUE;
        END_IF;
    END_METHOD

    /// A send is starting or in flight: what is queued now goes out after
    /// it (a frame that must go alone waits until this is FALSE).
    METHOD PUBLIC IsSending : BOOL
        IsSending := SendBusy OR SendExecute;
    END_METHOD

    /// Both mailboxes emptied: a frame queued for one connection is never
    /// sent on the next (a stale output image could restart a peer's belts).
    METHOD PRIVATE ClearMailboxes
        sendQueued := FALSE;
        oneShot := FALSE;
        primaryLength := UDINT#0;
        metricSendQueued := FALSE;
        metricSendLength := UDINT#0;
    END_METHOD

    /// ITransport: Connected = IsConnected, SendsDone = SendDoneCount,
    /// SendFailed = SendError (the fields stay for the monitor).
    METHOD PUBLIC Connected : BOOL
        Connected := IsConnected;
    END_METHOD

    /// Primary sends only: a caller waiting for its own (primary) frame to go
    /// out is never misled by a metric send.
    METHOD PUBLIC SendsDone : UDINT
        SendsDone := PrimarySendsDone;
    END_METHOD

    METHOD PUBLIC SendFailed : BOOL
        SendFailed := SendError;
    END_METHOD

    /// Cyclic: the frame is re-sent every period (Configure) until replaced: the latest wins. Cyclic I/O.
    METHOD PUBLIC QueueSend
        VAR_INPUT
            dataLength : UDINT;
        END_VAR
        VAR_IN_OUT
            data : ARRAY[*] OF BYTE;
        END_VAR
        THIS.Queue(dataLength := dataLength, once := FALSE, data := data);
    END_METHOD

    /// One-shot: the frame is sent once (after the period since the last send) and the mailbox is empty again: a
    /// request, a command, a login - anything that must not repeat. A second call before it went out replaces it.
    METHOD PUBLIC QueueSendOnce
        VAR_INPUT
            dataLength : UDINT;
        END_VAR
        VAR_IN_OUT
            data : ARRAY[*] OF BYTE;
        END_VAR
        THIS.Queue(dataLength := dataLength, once := TRUE, data := data);
    END_METHOD

    METHOD PRIVATE Queue
        VAR_INPUT
            dataLength : UDINT;
            once : BOOL;
        END_VAR
        VAR_IN_OUT
            data : ARRAY[*] OF BYTE;
        END_VAR

        // Raw send - TcpClient has no framing/protocol knowledge of its
        // own (not every TCP peer uses the same wire format, or any
        // framing at all). A caller that needs a framed format packs the
        // bytes with its IFrameCodec first, then passes the already-packed
        // buffer straight through here.
        //
        // This is the PRIMARY channel - see QueueMetricSend() for a
        // second, lower-priority one sharing the same connection.
        // Refused (counted, the mailbox unchanged) when empty (e.g. a frame
        // the codec refused to pack), or longer than MAX_SEND_LENGTH or than
        // data itself. Accepted while a send is in
        // flight: the mailbox has its own buffer, and the latest one wins.
        IF dataLength = UDINT#0 OR dataLength > TO_UDINT(MAX_SEND_LENGTH)
           OR TO_DINT(dataLength) > UPPER_BOUND(data, 1) - LOWER_BOUND(data, 1) + DINT#1 THEN
            DroppedSendCount := DroppedSendCount + UDINT#1;
            RETURN;
        END_IF;
        IF CopyBytes(source := data, dest := primaryBuffer, srcOffset := UDINT#0, dstOffset := UDINT#0,
                     count := dataLength) <> WORD#16#0000 THEN
            DroppedSendCount := DroppedSendCount + UDINT#1;
            RETURN;
        END_IF;
        primaryLength := dataLength;
        oneShot := once;
        sendQueued := TRUE;
        primaryFresh := TRUE;
    END_METHOD

    METHOD PUBLIC QueueMetricSend
        VAR_INPUT
            dataLength : UDINT;
        END_VAR
        VAR_IN_OUT
            data : ARRAY[*] OF BYTE;
        END_VAR

        // Same "raw, already-framed bytes" contract as QueueSend - a
        // second, lower-priority mailbox for something periodic (a metrics
        // report) that shouldn't need its own TcpSend/connection. Run()
        // decides when (if ever, this scan) it actually reaches the wire;
        // calling this every scan just keeps the mailbox holding the
        // latest value, same "overwrite with the freshest" idiom QueueSend
        // itself uses.
        IF dataLength = UDINT#0 OR dataLength > TO_UDINT(MAX_SEND_LENGTH)
           OR TO_DINT(dataLength) > UPPER_BOUND(data, 1) - LOWER_BOUND(data, 1) + DINT#1 THEN
            DroppedMetricSendCount := DroppedMetricSendCount + UDINT#1;
            RETURN;
        END_IF;
        IF CopyBytes(source := data, dest := metricSendBuffer, srcOffset := UDINT#0, dstOffset := UDINT#0,
                     count := dataLength) <> WORD#16#0000 THEN
            DroppedMetricSendCount := DroppedMetricSendCount + UDINT#1;
            RETURN;
        END_IF;
        metricSendLength := dataLength;
        metricSendQueued := TRUE;
    END_METHOD

    /// The scan's time (any monotonic clock, ns; AxDev HighResClock.NowNs()), before Run. Optional.
    METHOD PUBLIC SetClock
        VAR_INPUT
            now_ns : LINT;
        END_VAR
        clockNs := now_ns;
    END_METHOD

    /// IStreamTransport: this scan's received bytes into the parser's stream buffer.
    METHOD PUBLIC FeedParser
        VAR_IN_OUT
            parser : TcpStreamParser;
        END_VAR
        VAR_TEMP
            reNew, reBusy, reError : BOOL;
            reLen : udint;
            reLen2 : INT;
            reStatus : WORD;
        END_VAR
        IF pendLen > INT#0 THEN
            parser.Append(RxTemp := pendBuf, RxCount := pendLen);       // what the end-of-scan call took, before this scan's
            pendLen := INT#0;
        END_IF;
        IF ReceiveNewData AND ReceiveLength > INT#0 THEN
            parser.Append(RxTemp := ReceiveBuffer, RxCount := ReceiveLength);
            IF ReceiveEveryScan AND IsConnected THEN
                // the bytes are in the parser: the buffer is free, the receive job is started again now
                receiveJob(
                    enable := IsConnected,
                    connectionID := config.ConnectionID,
                    adhocMode := TRUE,
                    data := ReceiveBuffer,
                    length := MAX_RECEIVE_LENGTH,
                    newDataReceived => reNew,
                    receivedLength => reLen,
                    busy => reBusy,
                    error => reError,
                    status => reStatus
                );
                RearmCount := RearmCount + UDINT#1;
                rearmScan := rxScan;
                IF reNew AND reLen > UDINT#0 THEN        // done within that call: taken like the first
                    reLen2 := TO_INT(reLen);
                    parser.Append(RxTemp := ReceiveBuffer, RxCount := reLen2);
                    ReceiveCount := ReceiveCount + UDINT#1;
                    ReceivedBytes := ReceivedBytes + TO_LINT(reLen);
                    lastRxNs := clockNs;
                END_IF;
                IF reError THEN
                    ReceiveErrorCount := ReceiveErrorCount + UDINT#1;
                END_IF;
            END_IF;
        END_IF;
    END_METHOD

    /// IStreamTransport: FALSE closes the connection and keeps it closed (a deliberate close is not a LinkLostCount);
    /// TRUE connects again, at once. Takes effect in the next Run.
    METHOD PUBLIC SetEnabled
        VAR_INPUT
            enabled : BOOL;
        END_VAR
        closeRequested := NOT enabled;
        IF enabled AND Connection = TcpConnectionState#Closed THEN
            Connection := TcpConnectionState#Connecting;
            RetryDelayNow := retryFirst;
            connectStartNs := clockNs;
            connectTiming := TRUE;
        END_IF;
    END_METHOD

    /// IStreamTransport: how long the current connection has been up (UptimeNs).
    METHOD PUBLIC ConnectedForNs : LINT
        ConnectedForNs := UptimeNs;
    END_METHOD

    /// The memory this client holds, in bytes: its send / receive / mailbox buffers.
    METHOD PUBLIC FootprintBytes : UDINT
        FootprintBytes := UDINT#6 * TO_UDINT(MAX_SEND_LENGTH) + UDINT#128;
    END_METHOD

    /// A primary frame's send job finished: the time since it was started (as seen at a scan: the job reports done to a
    /// call, so the figure is a whole number of calls late at the most; a debug measure of how long OUC takes to send).
    METHOD PRIVATE NoteSendDone
        IF sendStartNs > LINT#0 AND clockNs >= sendStartNs THEN
            SendLatencyNs := clockNs - sendStartNs;
            IF SendLatencyNs > SendLatencyMaxNs THEN
                SendLatencyMaxNs := SendLatencyNs;
            END_IF;
            sendStartNs := LINT#0;
        END_IF;
    END_METHOD

    /// The transmit slot: the service of the send job and the choice of what goes next (the primary channel, else the
    /// metric one). Run calls it every scan; Flush calls it again at the end of the scan.
    METHOD PRIVATE ServiceSend
        VAR_TEMP
            primaryOk : BOOL;
        END_VAR
        // After a Flush has been used, the primary frame goes out from Flush (the scan's fresh output, at its end), not
        // from Run at the next scan's start with the same frame again.
        primaryOk := NOT flushMode OR (inFlush AND primaryFresh);
        // Priority arbitration for the ONE physical transmit slot
        // (sendBuffer) / ONE `send` FB instance: the primary channel
        // (QueueSend) always wins when both are due the same scan: a
        // metric report can wait up to one metricSendPeriod, station I/O
        // never should. Only when the primary has nothing due THIS scan
        // is the metric mailbox copied into sendBuffer and sent instead -
        // see the class doc comment above for why there's only ever one
        // sendJob() call here, never two. TcpSend starts on a rising edge of
        // execute, so after a scan with SendExecute TRUE one scan stays low.
        // Every scan can start a send. `sendJob.busy` read here is last scan's call output, so a job that finished
        // since still looks busy: when last scan started one (SendExecute), the job is first called again with the
        // same execute (a service call: busy and done are now current). If it is done, one call with execute FALSE
        // makes the falling edge, and the call below raises it again in this same scan.
        IF SendExecute AND IsConnected THEN
            sendJob(
                execute := TRUE,
                connectionID := config.ConnectionID,
                length := sendLength,
                data := sendBuffer,
                done => SendDone,
                busy => SendBusy,
                error => SendError,
                status => SendStatus
            );
            IF SendDone THEN
                SendDoneCount := SendDoneCount + UDINT#1;
                IF primaryInFlight THEN
                    PrimarySendsDone := PrimarySendsDone + UDINT#1;
                    THIS.NoteSendDone();
                END_IF;
            END_IF;
            IF SendError THEN
                SendErrorCount := SendErrorCount + UDINT#1;
            END_IF;
            IF NOT sendJob.busy THEN
                sendJob(
                    execute := FALSE,
                    connectionID := config.ConnectionID,
                    length := sendLength,
                    data := sendBuffer,
                    done => SendDone,
                    busy => SendBusy,
                    error => SendError,
                    status => SendStatus
                );
                SendExecute := FALSE;
            END_IF;
        END_IF;
        IF NOT IsConnected OR sendJob.busy OR SendExecute THEN
            SendExecute := FALSE;
        ELSIF sendQueued AND primaryOk AND (sendTimer.Q OR sendPeriod <= T#1MS) THEN   // a period of 1 ms or less: every scan (a TON that
            // was just reset only starts on the next call and reports Q a call after that: two scans at the least)
            CopyBytes(source := primaryBuffer, dest := sendBuffer, srcOffset := UDINT#0, dstOffset := UDINT#0,
                      count := primaryLength);
            sendLength := primaryLength;
            primaryInFlight := TRUE;
            primaryFresh := FALSE;
            sendStartNs := clockNs;             // (the job's rising edge is the call below, in this same scan)
            SendExecute := TRUE;
            IF oneShot THEN
                sendQueued := FALSE;            // QueueSendOnce: this frame goes out once, not every period
                oneShot := FALSE;
            END_IF;
            sendTimer(IN := FALSE); // the next period starts now
        ELSIF metricSendQueued AND metricSendTimer.Q THEN
            CopyBytes(
                source := metricSendBuffer,
                dest := sendBuffer,
                srcOffset := UDINT#0,
                dstOffset := UDINT#0,
                count := metricSendLength
            );
            sendLength := metricSendLength;
            primaryInFlight := FALSE;
            SendExecute := TRUE;
            metricSendTimer(IN := FALSE);
        ELSE
            SendExecute := FALSE;
        END_IF;

        sendJob(
            execute := SendExecute,
            connectionID := config.ConnectionID,
            length := sendLength,
            data := sendBuffer,
            done => SendDone,
            busy => SendBusy,
            error => SendError,
            status => SendStatus
        );

        IF SendStatus <> WORD#16#7000 THEN
            LastSendStatus := SendStatus;
        END_IF;

        IF SendDone THEN
            SendDoneCount := SendDoneCount + UDINT#1;
            IF primaryInFlight THEN
                PrimarySendsDone := PrimarySendsDone + UDINT#1;
                THIS.NoteSendDone();
            END_IF;
        END_IF;

        IF SendError THEN
            SendErrorCount := SendErrorCount + UDINT#1;
        END_IF;
    END_METHOD

    /// Sends this scan's output now: the frame queued by QueueSend / QueueSendOnce goes to the send job at the END of the
    /// scan, not at the start of the next (Run), which made every output wait one scan. Call it after the Queue call;
    /// the connection and the receive stay in Run. Once used, Run no longer sends the primary frame itself.
    METHOD PUBLIC Flush
        VAR_TEMP
            fNew, fBusy, fErr : BOOL;
            fLen : udint;
            fStatus : WORD;
        END_VAR
        flushMode := TRUE;
        inFlush := TRUE;
        THIS.ServiceSend();
        inFlush := FALSE;
        IF ReceivePollTwice AND IsConnected AND pendLen = INT#0 THEN
            // the receive job once more, after the program: does the CPU hand over what arrived during the scan?
            receiveJob(
                enable := IsConnected,
                connectionID := config.ConnectionID,
                adhocMode := TRUE,
                data := ReceiveBuffer,
                length := MAX_RECEIVE_LENGTH,
                newDataReceived => fNew,
                receivedLength => fLen,
                busy => fBusy,
                error => fErr,
                status => fStatus
            );
            IF fNew AND fLen > UDINT#0 THEN
                ReceiveLateHits := ReceiveLateHits + UDINT#1;
                rearmScan := rxScan;            // the job was satisfied in this scan (started again by the next scan's call): a
                                                // wait counts from here, not from the last data that came through FeedParser
                CopyBytes(source := ReceiveBuffer, dest := pendBuf, srcOffset := UDINT#0, dstOffset := UDINT#0, count := fLen);
                pendLen := TO_INT(fLen);
            END_IF;
        END_IF;
    END_METHOD

    METHOD PUBLIC Run 

        VAR_TEMP
            recv_len : udint;
            END_VAR

        rxScan := rxScan + UDINT#1;

        // The connection is one state, Connection (TcpConnectionState). The
        // OUC blocks are called every scan; the state only gives their
        // execute inputs, and each block's outcome moves it right after the
        // block's call, so the blocks after it see the new state that scan.
        //
        // RetryWait: a failed Connect (refused, unreachable, timeout) waits
        // retryDelay. The timer is called every scan: an IEC timer only runs
        // while it is called (called only on ConnectError, which is TRUE for
        // one call, it never reached Q and the client never retried).
        retryTimer(IN := Connection = TcpConnectionState#RetryWait, PT := RetryDelayNow);
        IF Connection = TcpConnectionState#RetryWait AND retryTimer.Q THEN
            Connection := TcpConnectionState#Connecting;
            connectStartNs := clockNs;
            connectTiming := TRUE;
            // the next failure waits twice as long (up to retryCap): a peer that is down is not hammered
            IF RetryDelayNow + RetryDelayNow <= retryCap THEN
                RetryDelayNow := RetryDelayNow + RetryDelayNow;
            ELSE
                RetryDelayNow := retryCap;
            END_IF;
        END_IF;

        // A close was asked for: an established connection is dropped (Disconnect), one that is only waiting or about
        // to connect is not made (a Connect already running is let finish, then dropped).
        IF closeRequested THEN
            IF Connection = TcpConnectionState#Connected THEN
                Connection := TcpConnectionState#Dropping;
                IsConnected := FALSE;
                UptimeNs := LINT#0;
                THIS.ClearMailboxes();
            ELSIF Connection = TcpConnectionState#RetryWait
                  OR (Connection = TcpConnectionState#Connecting AND NOT connectJob.busy) THEN
                Connection := TcpConnectionState#Closed;
            END_IF;
        END_IF;

        // Only while Connecting: not in RetryWait, nor while a lost
        // connection is being dropped (Connect with the same connectionID
        // needs the old one gone first).
        ConnectExecute := Connection = TcpConnectionState#Connecting AND NOT connectJob.busy;

        IF NOT IsConfigured THEN
            RETURN;
        END_IF;

        IF ConnectExecute AND NOT prevConnectExecute THEN
            ConnectAttemptCount := ConnectAttemptCount + UDINT#1;
        END_IF;
        prevConnectExecute := ConnectExecute;

        connectJob(
            execute := ConnectExecute,
            connectionID := config.ConnectionID,
            connectionConfiguration := config,
            done => ConnectDone,
            busy => ConnectBusy,
            error => ConnectError,
            status => ConnectStatus
        );

        IF ConnectStatus <> WORD#16#7000 THEN
            LastConnectStatus := ConnectStatus;
        END_IF;

        IF ConnectDone THEN
            ConnectDoneCount := ConnectDoneCount + UDINT#1;
            IF Connection = TcpConnectionState#Connecting THEN
                Connection := TcpConnectionState#Connected;
                IF connectTiming THEN
                    ConnectTime.Add(sample := clockNs - connectStartNs);
                    connectTiming := FALSE;
                END_IF;
                connectedAtNs := clockNs;
                lastRxNs := clockNs;
                RetryDelayNow := retryFirst;    // a good connection: the next outage starts the waits again
                THIS.ClearMailboxes();          // nothing queued before this connection is sent on it
            END_IF;
        END_IF;

        IF ConnectError THEN
            ConnectErrorCount := ConnectErrorCount + UDINT#1;
            IF Connection = TcpConnectionState#Connecting THEN
                Connection := TcpConnectionState#RetryWait;
            END_IF;
        END_IF;
        IsConnected := Connection = TcpConnectionState#Connected;

        // The send periods run from the last send of each channel (the timers
        // are restarted below when their channel sends). Before, each timer
        // only restarted after a scan with IN low following Q, so a period
        // of one scan really took about three.
        sendTimer(IN := IsConnected AND sendQueued, PT := sendPeriod);
        metricSendTimer(IN := IsConnected AND metricSendQueued, PT := metricSendPeriod);

        THIS.ServiceSend();

        receiveJob(
            enable := IsConnected,
            connectionID := config.ConnectionID,
            adhocMode := TRUE,
            data := ReceiveBuffer,
            length := MAX_RECEIVE_LENGTH,

            newDataReceived => ReceiveNewData,
            receivedLength =>  recv_len,
            busy => ReceiveBusy,
            error => ReceiveError,
            status => ReceiveStatus
        );

        IF ReceiveNewData AND rearmScan > UDINT#0 THEN
            RxWaitScans := rxScan - rearmScan;
            IF RxWaitScans > RxWaitMaxScans THEN
                RxWaitMaxScans := RxWaitScans;
            END_IF;
        END_IF;

        IF ReceiveNewData THEN
            ReceiveLength := TO_INT(recv_len);
        ELSE
            ReceiveLength := INT#0;
        END_IF;

        IF ReceiveStatus <> WORD#16#7000 THEN
            LastReceiveStatus := ReceiveStatus;
        END_IF;

        IF ReceiveNewData THEN
            ReceiveCount := ReceiveCount + UDINT#1;
        END_IF;

        IF ReceiveError THEN
            ReceiveErrorCount := ReceiveErrorCount + UDINT#1;
        END_IF;

        // A silent peer: no bytes for rxLimit while connected. A cable pulled or a peer that vanished sends no reset,
        // so no send / receive error would ever say the link is gone. (Called every scan; reset by any received data.)
        IF ReceiveNewData THEN
            lastRxNs := clockNs;
            ReceivedBytes := ReceivedBytes + TO_LINT(recv_len);
        END_IF;
        IF IsConnected AND clockNs > LINT#0 THEN
            UptimeNs := clockNs - connectedAtNs;
            IF UptimeNs > LongestUptimeNs THEN
                LongestUptimeNs := UptimeNs;
            END_IF;
            SinceReceiveNs := clockNs - lastRxNs;
        END_IF;
        rxTimer(IN := IsConnected AND rxLimit > T#0S AND NOT ReceiveNewData, PT := rxLimit);

        // A lost link: send / receive report the connection gone (16#80A1
        // communication error: not established / terminated, 16#80C5 the
        // partner terminated it). The connection is dropped (Disconnect) and
        // Connect runs again, so a restarted peer is reconnected.
        IF Connection = TcpConnectionState#Connected AND rxLimit > T#0S AND rxTimer.Q THEN
            SilentDropCount := SilentDropCount + UDINT#1;
        END_IF;
        IF Connection = TcpConnectionState#Connected
           AND ((SendError AND (SendStatus = WORD#16#80A1 OR SendStatus = WORD#16#80C5))
                OR (ReceiveError AND (ReceiveStatus = WORD#16#80A1 OR ReceiveStatus = WORD#16#80C5))
                OR (rxLimit > T#0S AND rxTimer.Q)) THEN
            Connection := TcpConnectionState#Dropping;
            IsConnected := FALSE;
            LinkLostCount := LinkLostCount + UDINT#1;
            UptimeNs := LINT#0;
            THIS.ClearMailboxes();              // never replay a frame of the lost connection
        END_IF;

        disconnectJob(
            execute := Connection = TcpConnectionState#Dropping AND NOT disconnectJob.busy,
            connectionID := config.ConnectionID,
            done => DisconnectDone,
            busy => DisconnectBusy,
            error => DisconnectError,
            status => DisconnectStatus
        );

        // Dropped - or already gone (16#80A3 NotConnected is an error here
        // but means the same): Connect may set it up again.
        IF Connection = TcpConnectionState#Dropping AND (DisconnectDone OR DisconnectError) THEN
            IF closeRequested THEN
                Connection := TcpConnectionState#Closed;
            ELSE
                Connection := TcpConnectionState#Connecting;
                connectStartNs := clockNs;
                connectTiming := TRUE;
            END_IF;
        END_IF;
    END_METHOD
END_CLASS


/// Pluggable frame pack/unpack contract. A TCP byte stream has no message
/// boundaries of its own - different protocols mark them differently (a
/// magic marker + length prefix, a bare length prefix, a delimiter byte,
/// fixed-size messages, ...). TcpStreamParser below only needs to ask "is
/// there one complete frame at the front of this buffer, and if so where",
/// and TcpClient.QueueSend only needs already-packed bytes to send - neither
/// needs to know WHICH scheme answers those questions. Implement this once
/// per wire protocol (MagicFrameCodec in the library axdev-sim-exchange is
/// the conveyor simulator's) and any TcpClient/TcpStreamParser pair can use it
/// via TcpStreamParser.Configure(). Header fields a protocol carries besides
/// the payload (a node id, a frame type, ...) are the codec's own public
/// members, set before Pack() and read after a frame is extracted.
INTERFACE IFrameCodec
    /// Wraps payload[0..payloadLength-1] for sending. The framed bytes land
    /// in the implementing class's own PackedBuffer/PackedLength fields
    /// (not part of this interface - each codec sizes/names them as it
    /// needs) rather than through an out-parameter array, mirroring how
    /// TcpStreamParser itself exposes ExtractedPayload/ExtractedLength.
    METHOD Pack
        VAR_IN_OUT
            payload : ARRAY[*] OF BYTE;
        END_VAR
        VAR_INPUT
            payloadLength : UDINT;
        END_VAR
    END_METHOD

    /// Looks for ONE complete, valid frame at the very front of the unread
    /// bytes Buffer[Start..Start+BufferLength-1] (offsets from the array's
    /// lower bound). Never mutates Buffer - TcpStreamParser stays the sole
    /// owner of buffer mutation, this is a pure "what should I do next"
    /// oracle. Every output counts from Start, so a codec never needs to
    /// know where in its buffer the parser is.
    ///
    ///   Found=FALSE, SkipCount=0  -> not enough bytes yet; wait for more
    ///                                 data next cycle.
    ///   Found=FALSE, SkipCount>0  -> the first SkipCount bytes are known
    ///                                 garbage/a rejected false-positive
    ///                                 frame start; caller drops them and
    ///                                 calls again. SkipCount >= BufferLength
    ///                                 means "discard everything buffered".
    ///   Found=TRUE                -> a validated frame starts at Start;
    ///                                 FrameSize is the total byte count to
    ///                                 consume for it, and its payload is at
    ///                                 Start + [PayloadOffset..+PayloadLength).
    METHOD TryExtract
        VAR_IN_OUT
            Buffer : ARRAY[*] OF BYTE;
        END_VAR
        VAR_INPUT
            Start : INT;            // the first unread byte, from the array's lower bound
            BufferLength : INT;     // unread bytes from Start
        END_VAR
        VAR_OUTPUT
            Found : BOOL;
            SkipCount : INT;
            FrameSize : INT;
            PayloadOffset : INT;
            PayloadLength : INT;
        END_VAR
    END_METHOD
END_INTERFACE


END_NAMESPACE
