USING System.Math;

NAMESPACE AxDev.Algorithm

    /// Binary search for key in the sorted keys[0 .. count - 1] (offsets from
    /// the array's lower bound): its position, or -(insertion position) - 1
    /// when absent (so the result is >= 0 exactly when found). O(log count).
    /// count is clamped to what the array holds: a wrong count never reads
    /// outside it (an index out of range can stop the PLC).
    FUNCTION BinarySearchUdint : DINT
        VAR_IN_OUT
            keys : ARRAY[*] OF UDINT;
        END_VAR
        VAR_INPUT
            count : DINT;
            key : UDINT;
        END_VAR
        VAR_TEMP
            lo, hi, mid, base : DINT;
            v : UDINT;
        END_VAR
        base := LOWER_BOUND(keys, 1);
        lo := DINT#0;
        hi := MIN(count, UPPER_BOUND(keys, 1) - base + DINT#1) - DINT#1;
        WHILE lo <= hi DO                                     // halves each pass: at most 32 passes
            mid := lo + (hi - lo) / DINT#2;
            v := keys[base + mid];
            IF v = key THEN
                BinarySearchUdint := mid;
                RETURN;
            ELSIF v < key THEN
                lo := mid + DINT#1;
            ELSE
                hi := mid - DINT#1;
            END_IF;
        END_WHILE;
        BinarySearchUdint := -lo - DINT#1;
    END_FUNCTION

END_NAMESPACE
