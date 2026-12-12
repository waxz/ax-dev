USING System.Math;          // MIN

NAMESPACE AxDev.SimExchange

    /// Small reusable helper for the 4-byte magic-marker MagicFrameCodec below
    /// scans for/matches against - kept separate from the pack/unpack
    /// orchestration logic so each piece stays single-purpose.
    CLASS FINAL MagicMatcher
        VAR PRIVATE
            _marker_bytes : ARRAY[0..3] OF BYTE := [BYTE#16#12, BYTE#16#34, BYTE#16#56, BYTE#16#78];
        END_VAR

        /// Scans Buffer[Start..Start+BufferLength-4] for the earliest occurrence
        /// of the magic marker - used to (re)align on a candidate frame
        /// boundary after garbage/partial data. MarkerIndex counts from Start.
        METHOD PUBLIC Check
            VAR_IN_OUT
                Buffer : ARRAY[*] OF BYTE;
                MagicFound : BOOL;
                MarkerIndex : Int;
            END_VAR
            VAR_INPUT
                BufferLength : Int;
                Start : INT := INT#0;           // where the scan begins, from the array's lower bound
            END_VAR
            VAR_TEMP
                i : INT;
                base : DINT;
                last : DINT;                    // the last offset a whole marker fits at
            END_VAR

            // Offsets count from the array's lower bound (an ARRAY[*] need not
            // start at 0), and never past its end, whatever BufferLength says.
            MagicFound := FALSE;
            IF Start < INT#0 THEN
                RETURN;
            END_IF;
            base := LOWER_BOUND(Buffer, 1) + TO_DINT(Start);
            last := MIN(TO_DINT(BufferLength), UPPER_BOUND(Buffer, 1) - base + DINT#1) - DINT#4;
            FOR i := INT#0 TO TO_INT(last) DO
                IF Buffer[base + i] = _marker_bytes[0] AND Buffer[base + i + 1] = _marker_bytes[1]
                   AND Buffer[base + i + 2] = _marker_bytes[2] AND Buffer[base + i + 3] = _marker_bytes[3] THEN
                    MagicFound := TRUE;
                    MarkerIndex := i;
                    EXIT; // Found the earliest marker, break FOR loop
                END_IF;
            END_FOR;
        END_METHOD

        /// Checks whether the 4 bytes starting at `offset` match the magic
        /// marker exactly - no scanning. Caller must ensure offset+3 is within
        /// Buffer's currently-valid length before calling.
        METHOD PUBLIC MatchesAt : BOOL
            VAR_IN_OUT
                Buffer : ARRAY[*] OF BYTE;
            END_VAR
            VAR_INPUT
                offset : Int;
            END_VAR

            VAR_TEMP
                pos : DINT;
            END_VAR

            // Offset from the array's lower bound; FALSE (not a match) when the
            // four bytes would not fit in the array.
            pos := LOWER_BOUND(Buffer, 1) + TO_DINT(offset);
            IF offset < INT#0 OR pos + DINT#3 > UPPER_BOUND(Buffer, 1) THEN
                MatchesAt := FALSE;
                RETURN;
            END_IF;
            MatchesAt := (
                Buffer[pos] = _marker_bytes[0]
                AND Buffer[pos + 1] = _marker_bytes[1]
                AND Buffer[pos + 2] = _marker_bytes[2]
                AND Buffer[pos + 3] = _marker_bytes[3]
            );
        END_METHOD
    END_CLASS

END_NAMESPACE
