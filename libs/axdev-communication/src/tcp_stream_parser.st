NAMESPACE AxDev.Communication

    /// Turns a TCP byte stream into frames, found by an IFrameCodec: Execute
    /// with each received chunk (keeps the last frame), or Append it and
    /// call NextFrame until FALSE (one frame each). A chunk that does not
    /// fit is refused and counted (OverflowCount); NextFrame drops at most
    /// MAX_DISCARDS_PER_CALL bytes of garbage per call.
    CLASS FINAL TcpStreamParser

        VAR CONSTANT PUBLIC
            MAX_DISCARDS_PER_CALL : INT := INT#64;      // garbage / rejected bytes dropped per NextFrame call, at most
            BUFFER_CAPACITY : INT := INT#16384;         // bytes of stream buffered: >= a scan's receive (4110)
                                                        // + a partial frame (4109), with room (docs/frame-size.md)
            PAYLOAD_CAPACITY : INT := INT#4096;         // bytes of the largest payload extracted
        END_VAR

        VAR PRIVATE
            codec : IFrameCodec;
            IsConfigured : BOOL := FALSE;
            // Persistent internal stream buffer
            Buffer : ARRAY[0..BUFFER_CAPACITY - INT#1] OF BYTE;
            BufferLength : INT := INT#0; // Tracks current number of valid bytes in Buffer
        END_VAR

        VAR PUBLIC
            // Output / Export data interface
            PayloadReady : BOOL := FALSE;
            PayloadReadyCount : INT := INT#0;

            ExtractedPayload : ARRAY[0..PAYLOAD_CAPACITY - INT#1] OF BYTE;
            ExtractedLength : INT := INT#0;

            OverflowCount : UDINT := UDINT#0;       // chunks refused: they did not fit in the stream buffer
            BadChunkCount : UDINT := UDINT#0;       // chunks refused: RxCount beyond RxTemp (or negative)
            RejectedFrameCount : UDINT := UDINT#0;  // codec answers that failed the size checks (one byte dropped each)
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

            PayloadReady := FALSE; // Reset flag every cycle

            IF NOT IsConfigured THEN
                RETURN;
            END_IF;

            // 1. APPEND NEW NETWORK DATA TO STREAM BUFFER. A count beyond the
            // caller's array (or negative) is refused and counted, never read.
            IF RxCount < INT#0 OR TO_DINT(RxCount) > UPPER_BOUND(RxTemp, 1) - LOWER_BOUND(RxTemp, 1) + DINT#1 THEN
                BadChunkCount := BadChunkCount + UDINT#1;
                RETURN;
            END_IF;
            IF RxCount > INT#0 THEN
                IF BufferLength + RxCount <= BUFFER_CAPACITY THEN
                    // srcOffset is relative to RxTemp's lower bound (CopyBytes
                    // adds it), so 0 for any array, not only [0..n].
                    CopyBytes(source := RxTemp, dest := Buffer, srcOffset := UDINT#0, dstOffset := TO_UDINT(BufferLength), count := TO_UDINT(RxCount));
                    BufferLength := BufferLength + RxCount;
                ELSE
                    // Doesn't fit: refuse this chunk (counted) and keep the
                    // buffered frames. The codec resyncs on the gap it leaves.
                    OverflowCount := OverflowCount + UDINT#1;
                    IF BufferLength >= BUFFER_CAPACITY THEN
                        // Full, yet the codec found no frame in it: nothing
                        // could ever complete, so drop it rather than stall.
                        BufferLength := INT#0;
                    END_IF;
                END_IF;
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

            // 2. PARSING LOOP: ask the codec whether a complete frame sits at
            // the front of Buffer, and act on its answer - the framing
            // knowledge lives entirely in whichever IFrameCodec was Configure()'d.
            // Bounded per call: each pass extracts a frame (and returns), or
            // drops at least one byte; after MAX_DISCARDS_PER_CALL drops the
            // rest waits for the next call (each drop slides the buffer, so an
            // unbounded run over a full buffer of garbage would cost
            // O(BUFFER_CAPACITY^2) in one scan).
            discards := INT#0;
            WHILE BufferLength > INT#0 AND discards < MAX_DISCARDS_PER_CALL DO
                discards := discards + INT#1;

                codec.TryExtract(
                    Buffer := Buffer,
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
                    IF skipCount >= BufferLength THEN
                        BufferLength := INT#0;
                    ELSE
                        TcpBlockMove(source := Buffer, dest := Buffer, srcOffset := TO_UDINT(skipCount), dstOffset := UDINT#0, count := TO_UDINT(BufferLength - skipCount));
                        BufferLength := BufferLength - skipCount;
                    END_IF;
                    CONTINUE; // re-examine the trimmed buffer
                END_IF;

                // Defensive re-check against THIS parser's own buffer
                // capacities - never trust a plugged-in codec's reported sizes
                // blindly, whichever concrete IFrameCodec it happens to be.
                IF frameSize <= INT#0 OR frameSize > BufferLength OR payloadLength < INT#0
                   OR payloadLength > PAYLOAD_CAPACITY OR payloadOffset < INT#0
                   OR (payloadOffset + payloadLength) > frameSize THEN
                    // Count it and drop one byte, so the codec looks for the
                    // next frame start instead of the whole buffer being lost.
                    RejectedFrameCount := RejectedFrameCount + UDINT#1;
                    IF BufferLength > INT#1 THEN
                        TcpBlockMove(source := Buffer, dest := Buffer, srcOffset := UDINT#1, dstOffset := UDINT#0, count := TO_UDINT(BufferLength - INT#1));
                    END_IF;
                    BufferLength := BufferLength - INT#1;
                    CONTINUE;
                END_IF;

                // 3. EXTRACT PAYLOAD
                IF payloadLength > INT#0 THEN
                    CopyBytes(source := Buffer, dest := ExtractedPayload, srcOffset := TO_UDINT(payloadOffset), dstOffset := UDINT#0, count := TO_UDINT(payloadLength));
                END_IF;
                ExtractedLength := payloadLength;
                PayloadReady := TRUE;
                PayloadReadyCount := PayloadReadyCount + INT#1;

                // 4. SLIDE STREAM BUFFER AHEAD
                BufferLength := BufferLength - frameSize;
                IF BufferLength > INT#0 THEN
                    TcpBlockMove(source := Buffer, dest := Buffer, srcOffset := TO_UDINT(frameSize), dstOffset := UDINT#0, count := TO_UDINT(BufferLength));
                END_IF;

                // One frame per call: the caller handles it (with the codec's
                // header fields for it) before asking for the next.
                NextFrame := TRUE;
                RETURN;
            END_WHILE;
        END_METHOD
    END_CLASS

END_NAMESPACE
