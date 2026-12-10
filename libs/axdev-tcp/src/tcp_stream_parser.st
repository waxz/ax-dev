USING System.Math;          // MIN

NAMESPACE AxDev.Communication

    /// Turns a TCP byte stream into frames, found by an IFrameCodec: Execute
    /// with each received chunk (keeps the last frame), or Append it and
    /// call NextFrame until FALSE (one frame each).
    ///
    /// The unread bytes are Buffer[Head..Head+BufferLength-1]: a frame or a
    /// skip only moves Head (nothing is copied), and the unread bytes are
    /// moved to the front at most once per Append, when the chunk would not
    /// fit behind them. A chunk that still does not fit pushes the OLDEST
    /// bytes out (OverflowCount, DroppedBytes): the newest data wins and the
    /// codec resyncs on the cut. NextFrame asks the codec at most
    /// MAX_DISCARDS_PER_CALL times per call.
    CLASS FINAL TcpStreamParser

        VAR CONSTANT PUBLIC
            MAX_DISCARDS_PER_CALL : INT := INT#64;      // codec answers that drop bytes, per NextFrame call, at most
            BUFFER_CAPACITY : INT := INT#16384;         // bytes of stream buffered: >= a scan's receive (4110)
                                                        // + a partial frame (4109), with room (docs/frame-size.md)
            PAYLOAD_CAPACITY : INT := INT#4096;         // bytes of the largest payload extracted
        END_VAR

        VAR PRIVATE
            codec : IFrameCodec;
            IsConfigured : BOOL := FALSE;
            // Persistent internal stream buffer
            Buffer : ARRAY[0..BUFFER_CAPACITY - INT#1] OF BYTE;
            Head : INT := INT#0;            // the first unread byte
            BufferLength : INT := INT#0;    // unread bytes, from Head
        END_VAR

        VAR PUBLIC
            // Output / Export data interface
            PayloadReady : BOOL := FALSE;
            PayloadReadyCount : UDINT := UDINT#0;

            ExtractedPayload : ARRAY[0..PAYLOAD_CAPACITY - INT#1] OF BYTE;
            ExtractedLength : INT := INT#0;

            OverflowCount : UDINT := UDINT#0;       // chunks that did not fit: the oldest bytes were dropped
            DroppedBytes : UDINT := UDINT#0;        // bytes dropped for room (unread ones, or a chunk's own head)
            BadChunkCount : UDINT := UDINT#0;       // chunks refused: RxCount beyond RxTemp (or negative)
            RejectedFrameCount : UDINT := UDINT#0;  // codec answers that failed the size checks (one byte dropped each)
            Resets : UDINT := UDINT#0;              // Reset calls that dropped buffered bytes (a lost connection)
            // Latest-frame reading (I/O mapping, not a message queue): with DeferCopy a found frame is NOT copied into
            // ExtractedPayload; FrameStart / FrameLength say where its payload sits in the stream buffer, and the
            // caller copies only the frame it keeps (CopyFrame, or LoadPayload for ExtractedPayload). The position
            // is valid until the next Append / Reset. Skipping the copy of every superseded frame is the saving.
            DeferCopy : BOOL := FALSE;
            FrameStart : INT := INT#0;              // the last found frame's payload: index in the stream buffer
            FrameLength : INT := INT#0;
            SkippedAhead : LINT := LINT#0;          // frames passed over unparsed by SkipAhead
            CopyFailures : UDINT := UDINT#0;        // block copies that failed (nothing was taken from the bad copy)

            // ---- metrics (Execute / Append / NextFrame; read them in a monitor, ResetMetrics clears the peaks) ----
            BytesAppended : LINT := LINT#0;         // stream bytes accepted (LINT: a UDINT would wrap in hours)
            PeakBuffered : INT := INT#0;            // the most unread bytes ever held: the buffer's real use
            Compactions : UDINT := UDINT#0;         // unread bytes moved to the front (the costly path: a byte loop)
            CompactedBytes : LINT := LINT#0;        // ... and how many bytes that moved in all
        END_VAR

        /// Wires the frame codec this parser delegates boundary-detection to,
        /// e.g. Configure(frameCodec := myFrameCodec). Must be
        /// called once before the first Execute() - Execute() is a no-op until
        /// then, same "guard until configured" shape as TcpClient.Configure/Run.
        METHOD PUBLIC Configure
            VAR_INPUT
                frameCodec : IFrameCodec;
            END_VAR

            IF NOT IsConfigured THEN
                codec := frameCodec;
                IsConfigured := TRUE;
            END_IF;
        END_METHOD

        /// Appends this scan's received bytes and extracts EVERY complete frame
        /// in them; ExtractedPayload / ExtractedLength (and the codec's header
        /// fields) hold the LAST one. A receiver that must see each frame - e.g.
        /// one that checks a frame type, because a read can hold several kinds
        /// of frame - calls Append() and then NextFrame() in a loop instead.
        METHOD PUBLIC Execute
            VAR_IN_OUT
                // Dynamic bounds array to safely read variable network chunk sizes
                RxTemp : ARRAY[*] OF BYTE;
                RxCount : INT;
            END_VAR

            VAR_TEMP
                got : BOOL;
            END_VAR

            THIS.Append(RxTemp := RxTemp, RxCount := RxCount);
            got := FALSE;
            WHILE THIS.NextFrame() DO
                got := TRUE;
            END_WHILE;
            PayloadReady := got;
        END_METHOD

        /// Appends this scan's received bytes to the stream buffer (no
        /// extraction - see NextFrame()).
        METHOD PUBLIC Append
            VAR_IN_OUT
                RxTemp : ARRAY[*] OF BYTE;
                RxCount : INT;
            END_VAR
            VAR_TEMP
                take : DINT;        // bytes of the chunk kept: its last BUFFER_CAPACITY at most
                excess : DINT;      // unread bytes pushed out to make room
            END_VAR

            PayloadReady := FALSE; // Reset flag every cycle

            IF NOT IsConfigured THEN
                RETURN;
            END_IF;

            // A count beyond the caller's array (or negative) is refused and
            // counted, never read.
            IF RxCount < INT#0 OR TO_DINT(RxCount) > UPPER_BOUND(RxTemp, 1) - LOWER_BOUND(RxTemp, 1) + DINT#1 THEN
                BadChunkCount := BadChunkCount + UDINT#1;
                RETURN;
            END_IF;
            IF RxCount = INT#0 THEN
                RETURN;
            END_IF;

            // Sizes added as DINT: an INT sum of two large counts would wrap.
            take := MIN(TO_DINT(RxCount), TO_DINT(BUFFER_CAPACITY));
            excess := TO_DINT(BufferLength) + take - TO_DINT(BUFFER_CAPACITY);
            IF excess > DINT#0 OR TO_DINT(RxCount) > take THEN
                // No room for the whole chunk: the oldest bytes go - the
                // unread ones first, then the chunk's own head when the chunk
                // alone is larger than the buffer.
                OverflowCount := OverflowCount + UDINT#1;
                DroppedBytes := DroppedBytes + TO_UDINT(TO_DINT(RxCount) - take);
                IF excess > DINT#0 THEN
                    DroppedBytes := DroppedBytes + TO_UDINT(excess);
                    THIS.Consume(count := TO_INT(excess));
                END_IF;
            END_IF;

            // No room behind the unread bytes: move them to the front, once.
            IF TO_DINT(Head) + TO_DINT(BufferLength) + take > TO_DINT(BUFFER_CAPACITY) THEN
                TcpBlockMove(source := Buffer, dest := Buffer, srcOffset := TO_UDINT(Head), dstOffset := UDINT#0,
                             count := TO_UDINT(BufferLength));
                Head := INT#0;
                Compactions := Compactions + UDINT#1;
                CompactedBytes := CompactedBytes + TO_LINT(BufferLength);
            END_IF;
            // Offsets count from each array's lower bound (CopyBytes adds it). A failed copy is never taken as data.
            IF CopyBytes(source := RxTemp, dest := Buffer, srcOffset := TO_UDINT(TO_DINT(RxCount) - take),
                         dstOffset := TO_UDINT(Head + BufferLength), count := TO_UDINT(take)) <> WORD#16#0000 THEN
                CopyFailures := CopyFailures + UDINT#1;
                RETURN;
            END_IF;
            BufferLength := BufferLength + TO_INT(take);
            BytesAppended := BytesAppended + TO_LINT(take);
            IF BufferLength > PeakBuffered THEN
                PeakBuffered := BufferLength;
            END_IF;
        END_METHOD

        /// Forgets everything buffered: call it when the connection is lost or made again, so the first bytes of the
        /// new stream are never joined to the torn frame of the old one (the codec would have to resync on them).
        /// Counters stay; Resets counts the calls that dropped bytes.
        METHOD PUBLIC Reset
            IF BufferLength > INT#0 THEN
                DroppedBytes := DroppedBytes + TO_UDINT(BufferLength);
                Resets := Resets + UDINT#1;
            END_IF;
            Head := INT#0;
            BufferLength := INT#0;
            PayloadReady := FALSE;
            ExtractedLength := INT#0;
        END_METHOD

        /// A steady stream of frames that are ALL frameBytes long (an I/O image every cycle): jumps to the newest
        /// complete frame without parsing the ones before it, and returns how many it passed over. Only when the
        /// first and the newest frame both validate through the codec (found, exactly frameBytes long): a stream that
        /// is not in step, or holds other frames, falls back to NextFrame one by one (0 returned, nothing dropped).
        /// Frames passed over are LOST: use it only where the newest one is the only one that matters.
        METHOD PUBLIC SkipAhead : INT
            VAR_INPUT
                frameBytes : INT;
            END_VAR
            VAR_TEMP
                found : BOOL;
                skipCount : INT;
                frameSize : INT;
                payloadOffset : INT;
                payloadLength : INT;
                frames : INT;
                jump : INT;
            END_VAR
            SkipAhead := INT#0;
            IF NOT IsConfigured OR frameBytes <= INT#0 THEN
                RETURN;
            END_IF;
            frames := BufferLength / frameBytes;
            IF frames < INT#3 THEN
                RETURN;                     // one or two frames: parsing them is as cheap as checking
            END_IF;
            jump := (frames - INT#1) * frameBytes;       // the newest complete frame starts here (from Head)
            codec.TryExtract(Buffer := Buffer, Start := Head, BufferLength := BufferLength, Found => found,
                             SkipCount => skipCount, FrameSize => frameSize, PayloadOffset => payloadOffset,
                             PayloadLength => payloadLength);
            IF NOT found OR frameSize <> frameBytes THEN
                RETURN;                     // not aligned at the front
            END_IF;
            codec.TryExtract(Buffer := Buffer, Start := Head + jump, BufferLength := BufferLength - jump, Found => found,
                             SkipCount => skipCount, FrameSize => frameSize, PayloadOffset => payloadOffset,
                             PayloadLength => payloadLength);
            IF NOT found OR frameSize <> frameBytes THEN
                RETURN;                     // not aligned at the newest one: parse one by one
            END_IF;
            THIS.Consume(count := jump);
            SkippedAhead := SkippedAhead + TO_LINT(frames - INT#1);
            SkipAhead := frames - INT#1;
        END_METHOD

        /// DeferCopy mode: copies the last found frame's payload to the front of dest (TRUE when done). Call it before
        /// the next Append / Reset; the bytes are still in the stream buffer until then.
        METHOD PUBLIC CopyFrame : BOOL
            VAR_IN_OUT
                dest : ARRAY[*] OF BYTE;
            END_VAR
            CopyFrame := THIS.CopyRange(start := FrameStart, length := FrameLength, dest := dest);
        END_METHOD

        /// DeferCopy mode: a frame remembered earlier in the same scan (its FrameStart / FrameLength) into dest.
        METHOD PUBLIC CopyRange : BOOL
            VAR_INPUT
                start : INT;
                length : INT;
            END_VAR
            VAR_IN_OUT
                dest : ARRAY[*] OF BYTE;
            END_VAR
            CopyRange := FALSE;
            IF length < INT#0 OR start < INT#0 OR start > BUFFER_CAPACITY - length THEN
                RETURN;                         // not a range of the stream buffer
            END_IF;
            IF length = INT#0 THEN
                CopyRange := TRUE;
                RETURN;
            END_IF;
            IF CopyBytes(source := Buffer, dest := dest, srcOffset := TO_UDINT(start), dstOffset := UDINT#0,
                         count := TO_UDINT(length)) = WORD#16#0000 THEN
                CopyRange := TRUE;
            ELSE
                CopyFailures := CopyFailures + UDINT#1;
            END_IF;
        END_METHOD

        /// DeferCopy mode: the last found frame into ExtractedPayload (what NextFrame does by itself otherwise).
        METHOD PUBLIC LoadPayload : BOOL
            LoadPayload := THIS.CopyFrame(dest := ExtractedPayload);
        END_METHOD

        /// The memory this parser holds, in bytes: the stream buffer, the extracted payload and its fields.
        METHOD PUBLIC FootprintBytes : UDINT
            FootprintBytes := TO_UDINT(BUFFER_CAPACITY) + TO_UDINT(PAYLOAD_CAPACITY) + UDINT#64;
        END_METHOD

        /// The stream buffer's use at its highest, in percent: near 100 means the parser is being outrun (raise
        /// the scan rate, or the capacity - docs/frame-size.md).
        METHOD PUBLIC PeakUsePercent : INT
            PeakUsePercent := TO_INT(TO_DINT(PeakBuffered) * DINT#100 / TO_DINT(BUFFER_CAPACITY));
        END_METHOD

        /// Clears the peaks and the byte counters (not the fault counters): a new measuring window.
        METHOD PUBLIC ResetMetrics
            PeakBuffered := BufferLength;
            BytesAppended := LINT#0;
            CompactedBytes := LINT#0;
            Compactions := UDINT#0;
        END_METHOD

        /// Unread bytes in the stream buffer (a partial frame waiting for the rest, or a backlog).
        METHOD PUBLIC Buffered : INT
            Buffered := BufferLength;
        END_METHOD

        /// Drops count unread bytes (all of them when count >= BufferLength).
        METHOD PRIVATE Consume
            VAR_INPUT
                count : INT;
            END_VAR
            IF count >= BufferLength THEN
                Head := INT#0;              // empty: the next chunk starts at the front
                BufferLength := INT#0;
            ELSIF count > INT#0 THEN
                Head := Head + count;
                BufferLength := BufferLength - count;
            END_IF;
        END_METHOD

        /// Extracts the NEXT complete frame from the stream buffer, if there is
        /// one: TRUE, with ExtractedPayload / ExtractedLength / PayloadReady and
        /// the codec's header fields describing exactly this frame;
        /// FALSE when no complete frame is buffered (yet). Garbage and rejected
        /// false-positive headers in front of it are dropped on the way. Call it
        /// in a loop after Append() to handle each frame of a read in turn.
        METHOD PUBLIC NextFrame : BOOL
            VAR_TEMP
                found : BOOL;
                skipCount : INT;
                frameSize : INT;
                payloadOffset : INT;
                payloadLength : INT;
                discards : INT;
            END_VAR

            NextFrame := FALSE;
            PayloadReady := FALSE;

            IF NOT IsConfigured THEN
                RETURN;
            END_IF;

            // Ask the codec whether a complete frame starts at Head, and act
            // on its answer - the framing knowledge lives entirely in the
            // configured IFrameCodec. Bounded per call: each pass extracts a
            // frame (and returns) or drops at least one byte (Head moves,
            // nothing is copied); after MAX_DISCARDS_PER_CALL drops the rest
            // waits for the next call.
            discards := INT#0;
            WHILE BufferLength > INT#0 AND discards < MAX_DISCARDS_PER_CALL DO
                discards := discards + INT#1;

                codec.TryExtract(
                    Buffer := Buffer,
                    Start := Head,
                    BufferLength := BufferLength,
                    Found => found,
                    SkipCount => skipCount,
                    FrameSize => frameSize,
                    PayloadOffset => payloadOffset,
                    PayloadLength => payloadLength
                );

                IF NOT found THEN
                    IF skipCount <= INT#0 THEN
                        EXIT; // Not enough data yet - wait for the next cycle
                    END_IF;
                    THIS.Consume(count := skipCount);
                    CONTINUE; // re-examine what is left
                END_IF;

                // Defensive re-check against THIS parser's own buffer
                // capacities - never trust a plugged-in codec's reported sizes
                // blindly, whichever concrete IFrameCodec it happens to be.
                // (Compared without adding, so no INT sum can wrap.)
                IF frameSize <= INT#0 OR frameSize > BufferLength OR payloadLength < INT#0
                   OR payloadLength > PAYLOAD_CAPACITY OR payloadOffset < INT#0
                   OR payloadOffset > frameSize - payloadLength THEN
                    // Count it and drop one byte, so the codec looks for the
                    // next frame start instead of the whole buffer being lost.
                    RejectedFrameCount := RejectedFrameCount + UDINT#1;
                    THIS.Consume(count := INT#1);
                    CONTINUE;
                END_IF;

                FrameStart := Head + payloadOffset;
                FrameLength := payloadLength;
                IF payloadLength > INT#0 AND NOT DeferCopy THEN
                    IF CopyBytes(source := Buffer, dest := ExtractedPayload, srcOffset := TO_UDINT(Head + payloadOffset),
                                 dstOffset := UDINT#0, count := TO_UDINT(payloadLength)) <> WORD#16#0000 THEN
                        // never hand out a frame whose payload is not the frame's: drop it, count it
                        CopyFailures := CopyFailures + UDINT#1;
                        THIS.Consume(count := frameSize);
                        CONTINUE;
                    END_IF;
                END_IF;
                ExtractedLength := payloadLength;
                PayloadReady := TRUE;
                PayloadReadyCount := PayloadReadyCount + UDINT#1;
                THIS.Consume(count := frameSize);

                // One frame per call: the caller handles it (with the codec's
                // header fields for it) before asking for the next.
                NextFrame := TRUE;
                RETURN;
            END_WHILE;
        END_METHOD
    END_CLASS

END_NAMESPACE
