USING System;
USING System.Math;          // MIN
USING AxDev.Communication;     // IFrameCodec, CopyBytes

// The conveyor simulator's wire protocol (library axdev-sim-exchange) - a
// custom design on top of the generic TCP library (library
// axdev-communication: TcpClient, IFrameCodec, TcpStreamParser), kept out
// of that library and in its own namespace. What the payloads hold (the
// I/O STRUCTs, their serializers, the frame types and sizes) depends on the
// layout and belongs to the application: generated from the simulator's
// layout JSON with the app's tools/generate_st_serde.py --sim-config.
NAMESPACE AxDev.SimExchange

/// Concrete IFrameCodec (see axdev-communication) for the conveyor simulator's
/// wire protocol, matching tcp_framed_transport.py's TcpFrameCodec on the
/// simulator side byte-for-byte:
///
///   offset 0..3   magic marker 0x12345678
///   offset 4      Node ID   (1 byte - identifies the sending node)
///   offset 5      Frame Type (1 byte - what the payload is; see
///                 FRAME_TYPE_IO_MAPPING / FRAME_TYPE_METRIC_LAYOUT_1 below)
///   offset 6..9   payload length, little-endian UDINT
///   offset 10..   the payload itself
///   then          a trailing copy of the magic marker, confirming the
///                 length field was read at a genuine frame boundary
///
/// The Node ID and Frame Type bytes were added on the simulator side after
/// this codec first shipped (multi-node / multiple metric layouts) - a
/// frame without them (the old 8-byte header) is silently misparsed by the
/// current simulator, so this is not an optional extension.
///
/// Not every TCP peer needs this exact scheme - one using a different one
/// (a bare length prefix, a delimiter byte, fixed-size messages, ...) gets
/// its own IFrameCodec implementation instead; TcpClient and
/// TcpStreamParser (axdev-communication) don't change at all either way.
CLASS FINAL MagicFrameCodec IMPLEMENTS IFrameCodec
    VAR  CONSTANT PUBLIC
        // 4 magic + 1 Node ID + 1 Frame Type + 4 length = 10. The
        // little-endian length field therefore starts at byte offset 6.
        HEADER_SIZE : INT := INT#10;
        TRAILER_SIZE : INT := INT#4;
        MAX_PAYLOAD_LENGTH : INT := INT#4096;
        // The largest frame Pack() can build: payload + 14 = 4110, as
        // TcpClient.MAX_SEND_LENGTH. Every size that must change together:
        // docs/frame-size.md.
        MAX_PACKED_LENGTH : UINT := UINT#4110;
        // FrameType values from tcp_framed_transport.py - one source of
        // truth for these so a caller (tcp_client.st) sets SendFrameType
        // from a name, never a bare byte literal. This PLC currently
        // exchanges two kinds of frame over the same connection:
        // structured station I/O (IO_MAPPING, via QueueSend) and a
        // periodic performance report (METRIC_LAYOUT_1, via
        // QueueMetricSend) - see tcp_client.st.
        FRAME_TYPE_IO_MAPPING : BYTE := BYTE#16#01;
        FRAME_TYPE_METRIC_LAYOUT_1 : BYTE := BYTE#16#02;
        // The other frame the simulator sends on this connection - not the
        // input image, so a receiver checks ReceivedFrameType before
        // deserializing a payload as input.
        FRAME_TYPE_LAYOUT_CHECK : BYTE := BYTE#16#07;
    END_VAR

    VAR PRIVATE
        matcher : MagicMatcher;
    END_VAR

    VAR PUBLIC
        // Header fields Pack() writes. Defaults match the simulator's
        // structured-I/O channel; set them before Pack() to send as a
        // different node or a different frame type.
        SendNodeId : BYTE := BYTE#16#00;
        SendFrameType : BYTE := FRAME_TYPE_IO_MAPPING;

        // Header fields read off the last frame TryExtract() accepted -
        // same "read these after the call" convention as PackedBuffer /
        // TcpStreamParser's ExtractedPayload.
        ReceivedNodeId : BYTE := BYTE#16#00;
        ReceivedFrameType : BYTE := BYTE#16#00;

        // Pack()'s output - read these after calling it, same convention
        // TcpStreamParser uses for ExtractedPayload/ExtractedLength.
        PackedBuffer : ARRAY[0..MAX_PACKED_LENGTH - UINT#1] OF BYTE;
        PackedLength : UDINT := UDINT#0;
        DroppedPackCount : UDINT := UDINT#0;
    END_VAR

    METHOD PUBLIC Pack
        VAR_IN_OUT
            payload : ARRAY[*] OF BYTE;
        END_VAR
        VAR_INPUT
            payloadLength : UDINT;
        END_VAR
        VAR_TEMP
            trailerOffset : DINT;
        END_VAR

        // +14: the 10-byte header (magic + node + frame type + length) AND
        // the 4-byte trailing copy of the magic marker both have to fit in
        // PackedBuffer alongside the payload.
        // Compared without adding (payloadLength + 14 wraps for huge values),
        // and against payload itself: a frame is never packed from bytes the
        // caller doesn't have.
        IF payloadLength > TO_UDINT(MAX_PACKED_LENGTH) - UDINT#14
           OR TO_DINT(payloadLength) > UPPER_BOUND(payload, 1) - LOWER_BOUND(payload, 1) + DINT#1 THEN
            DroppedPackCount := DroppedPackCount + UDINT#1;
            PackedLength := UDINT#0;
            RETURN;
        END_IF;

        PackedLength := payloadLength + UDINT#14;

        // Fixed magic marker 16#12345678.
        PackedBuffer[0] := BYTE#16#12;
        PackedBuffer[1] := BYTE#16#34;
        PackedBuffer[2] := BYTE#16#56;
        PackedBuffer[3] := BYTE#16#78;
        // Node ID and Frame Type, then the little-endian UDINT payload length.
        PackedBuffer[4] := SendNodeId;
        PackedBuffer[5] := SendFrameType;
        PackedBuffer[6] := TO_BYTE(TO_DWORD(payloadLength) AND DWORD#16#FF);
        PackedBuffer[7] := TO_BYTE(SHR(TO_DWORD(payloadLength), USINT#8) AND DWORD#16#FF);
        PackedBuffer[8] := TO_BYTE(SHR(TO_DWORD(payloadLength), USINT#16) AND DWORD#16#FF);
        PackedBuffer[9] := TO_BYTE(SHR(TO_DWORD(payloadLength), USINT#24) AND DWORD#16#FF);

        IF CopyBytes(source := payload, dest := PackedBuffer, srcOffset := UDINT#0, dstOffset := UDINT#10,
                     count := payloadLength) <> WORD#16#0000 THEN
            DroppedPackCount := DroppedPackCount + UDINT#1;
            PackedLength := UDINT#0;
            RETURN;
        END_IF;

        // Trailing copy of the magic marker, right after the payload -
        // lets TryExtract() below confirm the length field was read at a
        // genuine frame boundary before trusting the payload as complete.
        trailerOffset := TO_DINT(payloadLength) + DINT#10;
        PackedBuffer[trailerOffset] := BYTE#16#12;
        PackedBuffer[trailerOffset + DINT#1] := BYTE#16#34;
        PackedBuffer[trailerOffset + DINT#2] := BYTE#16#56;
        PackedBuffer[trailerOffset + DINT#3] := BYTE#16#78;
    END_METHOD

    METHOD PUBLIC TryExtract
        VAR_IN_OUT
            Buffer : ARRAY[*] OF BYTE;
        END_VAR
        VAR_INPUT
            Start : INT;                    // the first unread byte, from the array's lower bound
            BufferLength : INT;             // unread bytes from Start
        END_VAR
        VAR_OUTPUT
            Found : BOOL;
            SkipCount : INT;
            FrameSize : INT;
            PayloadOffset : INT;
            PayloadLength : INT;
        END_VAR
        VAR_TEMP
            magicFound : BOOL;
            markerIndex : INT;
            declaredLength : DINT;
            totalSize : INT;
            capacity : DINT;                // bytes from Start to the array's end
            arraySize : DINT;               // the whole array: the largest frame it can ever hold
            base : DINT;
            available : INT;                // BufferLength, never more than the array holds
        END_VAR

        Found := FALSE;
        SkipCount := INT#0;
        FrameSize := INT#0;
        PayloadOffset := INT#0;
        PayloadLength := INT#0;

        // Every index below counts from Start (itself from the array's lower
        // bound), and no length is trusted beyond the array's end.
        base := LOWER_BOUND(Buffer, 1) + TO_DINT(Start);
        capacity := UPPER_BOUND(Buffer, 1) - base + DINT#1;
        arraySize := UPPER_BOUND(Buffer, 1) - LOWER_BOUND(Buffer, 1) + DINT#1;
        IF Start < INT#0 OR capacity <= DINT#0 THEN
            RETURN; // a caller's error: nothing to read there
        END_IF;
        available := TO_INT(MIN(TO_DINT(BufferLength), capacity));

        IF available < HEADER_SIZE THEN
            RETURN; // not enough bytes yet for even the header
        END_IF;

        matcher.Check(Buffer := Buffer, MagicFound := magicFound, MarkerIndex := markerIndex, BufferLength := available,
                      Start := Start);

        IF NOT magicFound THEN
            // No marker anywhere in the buffer - it's all garbage EXCEPT
            // possibly the last 3 bytes, which could be the start of a
            // marker split across this and the next TCP segment.
            IF available > INT#3 THEN
                SkipCount := available - INT#3;
            END_IF;
            RETURN;
        END_IF;

        IF markerIndex > INT#0 THEN
            // Marker found deeper in the stream - everything before it is
            // garbage. Report it and let the caller re-ask on the aligned
            // buffer, rather than mutating Buffer here (TcpStreamParser
            // stays the sole owner of buffer mutation).
            SkipCount := markerIndex;
            RETURN;
        END_IF;

        // Length is a little-endian UDINT at offset 6 - after the 4-byte
        // magic marker and the Node ID / Frame Type bytes at 4 and 5. Read
        // little-endian explicitly (the simulator's byte order), not by the
        // library default.
        declaredLength := TO_DINT(TO_DWORD(Buffer[base + 6])
                                  OR SHL(TO_DWORD(Buffer[base + 7]), USINT#8)
                                  OR SHL(TO_DWORD(Buffer[base + 8]), USINT#16)
                                  OR SHL(TO_DWORD(Buffer[base + 9]), USINT#24));

        // Range-check the length while it is still a DINT: a corrupt or
        // false-positive header can hold any 32-bit value (read as DINT, the
        // top half is negative), and TO_INT of an out-of-range value wraps -
        // a wrapped length passed the old check and made MatchesAt() index
        // the buffer out of its bounds.
        IF declaredLength < DINT#0 OR declaredLength > TO_DINT(MAX_PAYLOAD_LENGTH) THEN
            SkipCount := INT#1; // not a real header: re-scan past it
            RETURN;
        END_IF;
        totalSize := HEADER_SIZE + TO_INT(declaredLength) + TRAILER_SIZE;   // <= 4110: fits an INT

        IF TO_DINT(totalSize) > arraySize THEN
            // A frame larger than the whole buffer can never complete (one
            // only too large for the room behind Start waits: the parser
            // moves its bytes to the front when more arrive):
            // drop this header and let the caller re-scan past it.
            SkipCount := INT#1;
            RETURN;
        END_IF;

        IF available < totalSize THEN
            RETURN; // marker aligned and valid-looking, just incomplete
        END_IF;

        IF NOT matcher.MatchesAt(Buffer := Buffer, offset := Start + HEADER_SIZE + TO_INT(declaredLength)) THEN
            // Trailing marker mismatch - this was a false-positive header
            // match (e.g. the marker bytes occurring inside unrelated
            // payload data), not a real frame. Drop one byte and let the
            // caller re-scan for the next candidate marker.
            SkipCount := INT#1;
            RETURN;
        END_IF;

        // A real, complete frame - capture its header fields only now, so
        // a rejected false-positive above never clobbers the last-good
        // values. markerIndex is 0 here (checked above), so the Node ID /
        // Frame Type bytes are at fixed offsets 4 and 5.
        ReceivedNodeId := Buffer[base + 4];
        ReceivedFrameType := Buffer[base + 5];

        Found := TRUE;
        FrameSize := totalSize;
        PayloadOffset := HEADER_SIZE;
        PayloadLength := TO_INT(declaredLength);
    END_METHOD
END_CLASS

END_NAMESPACE
