USING System.Math;          // MIN

// Ready-made IFrameCodecs for the common ways a TCP stream marks its messages, so that most protocols need no new
// code: configure one of these. A protocol none of them fits is one more class implementing IFrameCodec; the three
// below are the templates (see "Writing a codec" in README.md).
//
//   LengthPrefixCodec  [length][payload]                 binary protocols, 1, 2 or 4 length bytes, either byte order
//   DelimiterCodec     [start?][payload][end]            text / serial-style protocols (a line, STX..ETX)
//   FixedSizeCodec     [payload]                         every message the same size
//
// What they share (the IFrameCodec contract, tcp_client_lib.st):
//   TryExtract is a pure oracle: it never writes the buffer; every offset it reports counts from Start; it asks the
//   parser to wait (Found FALSE, SkipCount 0), to drop SkipCount bytes (garbage), or hands back one frame.
//   Pack writes PackedBuffer / PackedLength (what TcpClient.QueueSend takes) and counts a refusal in
//   DroppedPackCount instead of sending half a frame.
//   A frame never exceeds MAX_PAYLOAD_LENGTH (4096) bytes of payload: TcpStreamParser.PAYLOAD_CAPACITY.
NAMESPACE AxDev.Communication

    /// A length field, then that many payload bytes. PrefixSize 1, 2 or 4 bytes, little-endian unless BigEndian;
    /// IncludesPrefix when the length counts the prefix itself. A stream with a length prefix and nothing else has no
    /// marker to resync on: a length out of range (more than MaxPayload) means the stream is out of step, and
    /// everything buffered is dropped (Resyncs counts it) - the next frame is then found at the next bytes that
    /// arrive, which is right when the peer sends whole frames in separate segments and the usual case after a
    /// reconnect (TcpStreamParser.Reset).
    CLASS PUBLIC FINAL LengthPrefixCodec IMPLEMENTS IFrameCodec
        VAR CONSTANT PUBLIC
            MAX_PAYLOAD_LENGTH : INT := INT#4096;
            MAX_PACKED_LENGTH : UINT := UINT#4100;      // payload + the widest prefix (4)
        END_VAR

        VAR PUBLIC
            // settings (set before the first use)
            PrefixSize : INT := INT#2;                  // 1, 2 or 4 bytes
            BigEndian : BOOL := FALSE;
            IncludesPrefix : BOOL := FALSE;             // the length counts the prefix too
            MaxPayload : INT := INT#4096;               // longer: not a frame (at most MAX_PAYLOAD_LENGTH)

            PackedBuffer : ARRAY[0..4099] OF BYTE;      // Pack's output, with PackedLength
            PackedLength : UDINT := UDINT#0;
            DroppedPackCount : UDINT := UDINT#0;        // payloads refused (too long, or not in the array)
            Resyncs : UDINT := UDINT#0;                 // lengths out of range: the buffered bytes were dropped
        END_VAR

        METHOD PUBLIC Pack
            VAR_IN_OUT
                payload : ARRAY[*] OF BYTE;
            END_VAR
            VAR_INPUT
                payloadLength : UDINT;
            END_VAR
            VAR_TEMP
                declared : DWORD;
                fieldMax : DINT;
                k : INT;
                shift : INT;
            END_VAR
            PackedLength := UDINT#0;
            IF (PrefixSize <> INT#1 AND PrefixSize <> INT#2 AND PrefixSize <> INT#4)
               OR payloadLength > TO_UDINT(MIN(MaxPayload, MAX_PAYLOAD_LENGTH))
               OR TO_DINT(payloadLength) > UPPER_BOUND(payload, 1) - LOWER_BOUND(payload, 1) + DINT#1 THEN
                DroppedPackCount := DroppedPackCount + UDINT#1;
                RETURN;
            END_IF;
            fieldMax := DINT#2147483647;                    // what the length field can hold
            IF PrefixSize = INT#1 THEN
                fieldMax := DINT#255;
            ELSIF PrefixSize = INT#2 THEN
                fieldMax := DINT#65535;
            END_IF;
            declared := TO_DWORD(payloadLength);
            IF IncludesPrefix THEN
                declared := TO_DWORD(TO_UDINT(declared) + TO_UDINT(PrefixSize));
            END_IF;
            IF TO_DINT(declared) > fieldMax THEN
                DroppedPackCount := DroppedPackCount + UDINT#1;     // the length does not fit its field
                RETURN;
            END_IF;
            FOR k := INT#0 TO PrefixSize - INT#1 DO
                IF BigEndian THEN
                    shift := (PrefixSize - INT#1 - k) * INT#8;
                ELSE
                    shift := k * INT#8;
                END_IF;
                PackedBuffer[k] := TO_BYTE(SHR(declared, TO_USINT(shift)) AND DWORD#16#FF);
            END_FOR;
            IF CopyBytes(source := payload, dest := PackedBuffer, srcOffset := UDINT#0,
                         dstOffset := TO_UDINT(PrefixSize), count := payloadLength) <> WORD#16#0000 THEN
                DroppedPackCount := DroppedPackCount + UDINT#1;
                RETURN;
            END_IF;
            PackedLength := TO_UDINT(PrefixSize) + payloadLength;
        END_METHOD

        METHOD PUBLIC TryExtract
            VAR_IN_OUT
                Buffer : ARRAY[*] OF BYTE;
            END_VAR
            VAR_INPUT
                Start : INT;
                BufferLength : INT;
            END_VAR
            VAR_OUTPUT
                Found : BOOL;
                SkipCount : INT;
                FrameSize : INT;
                PayloadOffset : INT;
                PayloadLength : INT;
            END_VAR
            VAR_TEMP
                base : DINT;
                available : INT;
                k : INT;
                declared : DWORD;
                length : DINT;
                limit : DINT;
            END_VAR
            Found := FALSE;
            SkipCount := INT#0;
            FrameSize := INT#0;
            PayloadOffset := INT#0;
            PayloadLength := INT#0;

            base := LOWER_BOUND(Buffer, 1) + TO_DINT(Start);
            IF Start < INT#0 OR base > UPPER_BOUND(Buffer, 1)
               OR (PrefixSize <> INT#1 AND PrefixSize <> INT#2 AND PrefixSize <> INT#4) THEN
                RETURN;                                     // a caller's error, or a wrong setting: nothing to read
            END_IF;
            available := TO_INT(MIN(TO_DINT(BufferLength), UPPER_BOUND(Buffer, 1) - base + DINT#1));
            IF available < PrefixSize THEN
                RETURN;                                     // the length is not all here yet
            END_IF;

            declared := DWORD#0;
            FOR k := INT#0 TO PrefixSize - INT#1 DO
                IF BigEndian THEN
                    declared := SHL(declared, USINT#8) OR TO_DWORD(Buffer[base + TO_DINT(k)]);
                ELSE
                    declared := declared OR SHL(TO_DWORD(Buffer[base + TO_DINT(k)]), TO_USINT(k * INT#8));
                END_IF;
            END_FOR;
            // a 4-byte length can read as a huge or negative DINT: range-checked while still a DINT
            length := TO_DINT(declared);
            IF IncludesPrefix THEN
                length := length - TO_DINT(PrefixSize);
            END_IF;
            limit := TO_DINT(MIN(MaxPayload, MAX_PAYLOAD_LENGTH));
            IF length < DINT#0 OR length > limit THEN
                Resyncs := Resyncs + UDINT#1;
                SkipCount := available;                     // out of step: no marker to find the next frame by
                RETURN;
            END_IF;
            IF available < PrefixSize + TO_INT(length) THEN
                RETURN;                                     // the payload is not all here yet
            END_IF;
            Found := TRUE;
            FrameSize := PrefixSize + TO_INT(length);
            PayloadOffset := PrefixSize;
            PayloadLength := TO_INT(length);
        END_METHOD
    END_CLASS

    /// A message ended by a delimiter byte (a line: 16#0A), optionally begun by a start byte (STX 16#02 .. ETX
    /// 16#03). The delimiter and start byte are not in the payload. Without a start byte an over-long line (no end
    /// within MaxPayload bytes) is dropped whole; with one, bytes before a start are garbage and a start inside a
    /// frame restarts it. Pack refuses a payload that contains the end byte (it would end the frame early), unless
    /// CheckPayload is FALSE (a protocol that escapes it itself, or a send that must be cheap).
    CLASS PUBLIC FINAL DelimiterCodec IMPLEMENTS IFrameCodec
        VAR CONSTANT PUBLIC
            MAX_PAYLOAD_LENGTH : INT := INT#4096;
            MAX_PACKED_LENGTH : UINT := UINT#4098;      // payload + start + end
        END_VAR

        VAR PUBLIC
            EndByte : BYTE := BYTE#16#0A;
            UseStart : BOOL := FALSE;
            StartByte : BYTE := BYTE#16#02;
            MaxPayload : INT := INT#4096;
            CheckPayload : BOOL := TRUE;

            PackedBuffer : ARRAY[0..4097] OF BYTE;
            PackedLength : UDINT := UDINT#0;
            DroppedPackCount : UDINT := UDINT#0;
            Resyncs : UDINT := UDINT#0;                 // over-long frames dropped
        END_VAR

        METHOD PUBLIC Pack
            VAR_IN_OUT
                payload : ARRAY[*] OF BYTE;
            END_VAR
            VAR_INPUT
                payloadLength : UDINT;
            END_VAR
            VAR_TEMP
                payloadAt : UDINT;
                k : DINT;
                low : DINT;
            END_VAR
            PackedLength := UDINT#0;
            IF payloadLength > TO_UDINT(MIN(MaxPayload, MAX_PAYLOAD_LENGTH))
               OR TO_DINT(payloadLength) > UPPER_BOUND(payload, 1) - LOWER_BOUND(payload, 1) + DINT#1 THEN
                DroppedPackCount := DroppedPackCount + UDINT#1;
                RETURN;
            END_IF;
            low := LOWER_BOUND(payload, 1);
            IF CheckPayload THEN
                FOR k := DINT#0 TO TO_DINT(payloadLength) - DINT#1 DO
                    IF payload[low + k] = EndByte OR (UseStart AND payload[low + k] = StartByte) THEN
                        DroppedPackCount := DroppedPackCount + UDINT#1;
                        RETURN;
                    END_IF;
                END_FOR;
            END_IF;
            payloadAt := UDINT#0;
            IF UseStart THEN
                PackedBuffer[0] := StartByte;
                payloadAt := UDINT#1;
            END_IF;
            IF CopyBytes(source := payload, dest := PackedBuffer, srcOffset := UDINT#0, dstOffset := payloadAt,
                         count := payloadLength) <> WORD#16#0000 THEN
                DroppedPackCount := DroppedPackCount + UDINT#1;
                RETURN;
            END_IF;
            PackedBuffer[TO_DINT(payloadAt + payloadLength)] := EndByte;
            PackedLength := payloadAt + payloadLength + UDINT#1;
        END_METHOD

        METHOD PUBLIC TryExtract
            VAR_IN_OUT
                Buffer : ARRAY[*] OF BYTE;
            END_VAR
            VAR_INPUT
                Start : INT;
                BufferLength : INT;
            END_VAR
            VAR_OUTPUT
                Found : BOOL;
                SkipCount : INT;
                FrameSize : INT;
                PayloadOffset : INT;
                PayloadLength : INT;
            END_VAR
            VAR_TEMP
                base : DINT;
                available : INT;
                k : INT;
                first : INT;
                last : INT;
                limit : INT;
            END_VAR
            Found := FALSE;
            SkipCount := INT#0;
            FrameSize := INT#0;
            PayloadOffset := INT#0;
            PayloadLength := INT#0;

            base := LOWER_BOUND(Buffer, 1) + TO_DINT(Start);
            IF Start < INT#0 OR base > UPPER_BOUND(Buffer, 1) THEN
                RETURN;
            END_IF;
            available := TO_INT(MIN(TO_DINT(BufferLength), UPPER_BOUND(Buffer, 1) - base + DINT#1));
            IF available <= INT#0 THEN
                RETURN;
            END_IF;
            limit := MIN(MaxPayload, MAX_PAYLOAD_LENGTH);

            first := INT#0;                                 // where the payload begins
            IF UseStart THEN
                // bytes before a start are garbage; none at all: everything is
                k := INT#0;
                WHILE k < available AND Buffer[base + TO_DINT(k)] <> StartByte DO
                    k := k + INT#1;
                END_WHILE;
                IF k >= available THEN
                    SkipCount := available;
                    RETURN;
                END_IF;
                IF k > INT#0 THEN
                    SkipCount := k;
                    RETURN;
                END_IF;
                first := INT#1;
            END_IF;

            // the end byte, within MaxPayload bytes of the payload's start; a start byte first restarts the frame
            last := MIN(available, first + limit + INT#1);
            k := first;
            WHILE k < last DO
                IF Buffer[base + TO_DINT(k)] = EndByte THEN
                    Found := TRUE;
                    FrameSize := k + INT#1;
                    PayloadOffset := first;
                    PayloadLength := k - first;
                    RETURN;
                END_IF;
                IF UseStart AND Buffer[base + TO_DINT(k)] = StartByte THEN
                    SkipCount := k;                         // a new frame begins: this one was cut off
                    RETURN;
                END_IF;
                k := k + INT#1;
            END_WHILE;
            IF available > first + limit THEN
                Resyncs := Resyncs + UDINT#1;               // no end within the longest frame: not a frame
                IF UseStart THEN
                    SkipCount := INT#1;                     // look for the next start
                ELSE
                    SkipCount := available;
                END_IF;
            END_IF;
        END_METHOD
    END_CLASS

    /// Every message FrameLength bytes, no header: the whole frame is the payload.
    CLASS PUBLIC FINAL FixedSizeCodec IMPLEMENTS IFrameCodec
        VAR CONSTANT PUBLIC
            MAX_PAYLOAD_LENGTH : INT := INT#4096;
        END_VAR

        VAR PUBLIC
            FrameLength : INT := INT#16;                // 1..MAX_PAYLOAD_LENGTH

            PackedBuffer : ARRAY[0..4095] OF BYTE;
            PackedLength : UDINT := UDINT#0;
            DroppedPackCount : UDINT := UDINT#0;        // payloads of another length than FrameLength
        END_VAR

        METHOD PUBLIC Pack
            VAR_IN_OUT
                payload : ARRAY[*] OF BYTE;
            END_VAR
            VAR_INPUT
                payloadLength : UDINT;
            END_VAR
            PackedLength := UDINT#0;
            IF FrameLength < INT#1 OR FrameLength > MAX_PAYLOAD_LENGTH OR payloadLength <> TO_UDINT(FrameLength)
               OR TO_DINT(payloadLength) > UPPER_BOUND(payload, 1) - LOWER_BOUND(payload, 1) + DINT#1 THEN
                DroppedPackCount := DroppedPackCount + UDINT#1;
                RETURN;
            END_IF;
            IF CopyBytes(source := payload, dest := PackedBuffer, srcOffset := UDINT#0, dstOffset := UDINT#0,
                         count := payloadLength) <> WORD#16#0000 THEN
                DroppedPackCount := DroppedPackCount + UDINT#1;
                RETURN;
            END_IF;
            PackedLength := payloadLength;
        END_METHOD

        METHOD PUBLIC TryExtract
            VAR_IN_OUT
                Buffer : ARRAY[*] OF BYTE;
            END_VAR
            VAR_INPUT
                Start : INT;
                BufferLength : INT;
            END_VAR
            VAR_OUTPUT
                Found : BOOL;
                SkipCount : INT;
                FrameSize : INT;
                PayloadOffset : INT;
                PayloadLength : INT;
            END_VAR
            Found := FALSE;
            SkipCount := INT#0;
            FrameSize := INT#0;
            PayloadOffset := INT#0;
            PayloadLength := INT#0;
            IF FrameLength < INT#1 OR FrameLength > MAX_PAYLOAD_LENGTH OR Start < INT#0 THEN
                RETURN;
            END_IF;
            IF BufferLength < FrameLength THEN
                RETURN;
            END_IF;
            Found := TRUE;
            FrameSize := FrameLength;
            PayloadLength := FrameLength;
        END_METHOD
    END_CLASS

END_NAMESPACE
