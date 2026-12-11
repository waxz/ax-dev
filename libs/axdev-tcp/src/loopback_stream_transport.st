NAMESPACE AxDev.Communication

    /// An IStreamTransport for tests: no network, no PLC. The test plays the peer.
    ///
    ///   t.Up := TRUE;                       // the connection is there
    ///   t.Inject(bytes := frame, length := n);   // the peer sends these bytes (as one chunk, or as pieces)
    ///   session.Receive(now_ns := ...);     // the session's scan: Run delivers the chunk, FeedParser appends it
    ///   ... t.LastSent / t.SentOnceCount / t.SentCyclicCount ...   // what the session sent
    ///
    /// Like TcpClient: one received chunk per scan (bytes injected between two Runs arrive together), nothing
    /// arrives while the connection is down (and what was pending is lost), a frame queued while down is not sent.
    CLASS PUBLIC FINAL LoopbackStreamTransport IMPLEMENTS IStreamTransport
        VAR CONSTANT PUBLIC
            CAPACITY : INT := INT#4110;             // the largest chunk / frame, as TcpClient
        END_VAR

        VAR PUBLIC
            Up : BOOL := FALSE;                     // the network: set it as it would be (Connected() also needs IsEnabled)
            IsEnabled : BOOL := TRUE;               // SetEnabled
            // what the session sent
            LastSent : ARRAY[0..4109] OF BYTE;      // the last frame queued (cyclic or once)
            LastSentLength : UDINT := UDINT#0;
            LastSentOnce : BOOL := FALSE;           // ... and whether it was a once-frame
            SentCyclicCount : UDINT := UDINT#0;     // QueueSend calls
            Flushes : UDINT := UDINT#0;             // Flush calls (a session calls it after queueing, once a scan)
            SentOnceCount : UDINT := UDINT#0;       // QueueSendOnce calls
            RunCount : UDINT := UDINT#0;
            Dropped : UDINT := UDINT#0;             // bytes injected that did not fit, or while down
        END_VAR

        VAR PRIVATE
            _pending : ARRAY[0..4109] OF BYTE;      // injected since the last Run
            _pendingLength : INT := INT#0;
            _chunk : ARRAY[0..4109] OF BYTE;        // this scan's chunk (what Run delivered)
            _chunkLength : INT := INT#0;
            _now_ns : LINT := LINT#0;
            _upSince_ns : LINT := LINT#0;
            _wasUp : BOOL := FALSE;
        END_VAR

        /// The peer sends length bytes of bytes[0..]. They arrive with the next Run, together with anything else
        /// injected before it; more than CAPACITY in one scan does not fit (the rest is dropped, counted).
        METHOD PUBLIC Inject
            VAR_IN_OUT
                bytes : ARRAY[*] OF BYTE;
            END_VAR
            VAR_INPUT
                length : INT;
            END_VAR
            VAR_TEMP
                take : INT;
            END_VAR
            IF length <= INT#0 THEN
                RETURN;
            END_IF;
            IF NOT Up OR NOT IsEnabled THEN
                Dropped := Dropped + TO_UDINT(length);
                RETURN;
            END_IF;
            take := length;
            IF _pendingLength + take > CAPACITY THEN
                take := CAPACITY - _pendingLength;
                Dropped := Dropped + TO_UDINT(length - take);
            END_IF;
            IF take > INT#0 THEN
                IF CopyBytes(source := bytes, dest := _pending, srcOffset := UDINT#0,
                             dstOffset := TO_UDINT(_pendingLength), count := TO_UDINT(take)) = WORD#16#0000 THEN
                    _pendingLength := _pendingLength + take;
                END_IF;
            END_IF;
        END_METHOD

        /// Nothing to send (a frame is recorded when it is queued): the call is counted.
        METHOD PUBLIC Flush
            Flushes := Flushes + UDINT#1;
        END_METHOD

        METHOD PUBLIC Run
            RunCount := RunCount + UDINT#1;
            IF Up AND IsEnabled AND NOT _wasUp THEN
                _upSince_ns := _now_ns;
            END_IF;
            IF NOT (Up AND IsEnabled) THEN
                _pendingLength := INT#0;            // a lost connection takes the bytes in flight with it
                _chunkLength := INT#0;
            ELSE
                _chunkLength := _pendingLength;
                IF _chunkLength > INT#0 THEN
                    CopyBytes(source := _pending, dest := _chunk, srcOffset := UDINT#0, dstOffset := UDINT#0,
                              count := TO_UDINT(_chunkLength));
                END_IF;
                _pendingLength := INT#0;
            END_IF;
            _wasUp := Up AND IsEnabled;
        END_METHOD

        METHOD PUBLIC FeedParser
            VAR_IN_OUT
                parser : TcpStreamParser;
            END_VAR
            IF _chunkLength > INT#0 THEN
                parser.Append(RxTemp := _chunk, RxCount := _chunkLength);
            END_IF;
        END_METHOD

        METHOD PUBLIC Connected : BOOL
            Connected := Up AND IsEnabled;
        END_METHOD

        METHOD PUBLIC IsSending : BOOL
            IsSending := FALSE;
        END_METHOD

        METHOD PUBLIC SendsDone : UDINT
            SendsDone := SentCyclicCount + SentOnceCount;
        END_METHOD

        METHOD PUBLIC SendFailed : BOOL
            SendFailed := FALSE;
        END_METHOD

        METHOD PUBLIC QueueSend
            VAR_INPUT
                dataLength : UDINT;
            END_VAR
            VAR_IN_OUT
                data : ARRAY[*] OF BYTE;
            END_VAR
            IF THIS.Keep(dataLength := dataLength, data := data, once := FALSE) THEN
                SentCyclicCount := SentCyclicCount + UDINT#1;
            END_IF;
        END_METHOD

        METHOD PUBLIC QueueSendOnce
            VAR_INPUT
                dataLength : UDINT;
            END_VAR
            VAR_IN_OUT
                data : ARRAY[*] OF BYTE;
            END_VAR
            IF THIS.Keep(dataLength := dataLength, data := data, once := TRUE) THEN
                SentOnceCount := SentOnceCount + UDINT#1;
            END_IF;
        END_METHOD

        METHOD PUBLIC SetEnabled
            VAR_INPUT
                enabled : BOOL;
            END_VAR
            IsEnabled := enabled;
        END_METHOD

        METHOD PUBLIC SetClock
            VAR_INPUT
                now_ns : LINT;
            END_VAR
            _now_ns := now_ns;
        END_METHOD

        METHOD PUBLIC ConnectedForNs : LINT
            IF Up AND IsEnabled THEN
                ConnectedForNs := _now_ns - _upSince_ns;
            ELSE
                ConnectedForNs := LINT#0;
            END_IF;
        END_METHOD

        METHOD PUBLIC FootprintBytes : UDINT
            FootprintBytes := UDINT#3 * TO_UDINT(CAPACITY);
        END_METHOD

        METHOD PRIVATE Keep : BOOL
            VAR_INPUT
                dataLength : UDINT;
                once : BOOL;
            END_VAR
            VAR_IN_OUT
                data : ARRAY[*] OF BYTE;
            END_VAR
            Keep := FALSE;
            IF NOT (Up AND IsEnabled) OR dataLength = UDINT#0 OR dataLength > TO_UDINT(CAPACITY) THEN
                RETURN;
            END_IF;
            IF CopyBytes(source := data, dest := LastSent, srcOffset := UDINT#0, dstOffset := UDINT#0,
                         count := dataLength) = WORD#16#0000 THEN
                LastSentLength := dataLength;
                LastSentOnce := once;
                Keep := TRUE;
            END_IF;
        END_METHOD
    END_CLASS

END_NAMESPACE
