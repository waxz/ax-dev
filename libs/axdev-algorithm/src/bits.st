USING System.Math;

NAMESPACE AxDev.Algorithm

    // Bit sets in byte arrays - bit i is bit (i MOD 8) of byte (i DIV 8) from
    // the array's lower bound, as the simulator's laser banners send their
    // beams. O(number of bytes).

    /// The number of set bits in bytes[0 .. count - 1] (all bytes when count < 0).
    FUNCTION CountBits : DINT
        VAR_IN_OUT
            bytes : ARRAY[*] OF BYTE;
        END_VAR
        VAR_INPUT
            count : DINT := DINT#-1;
        END_VAR
        VAR_OUTPUT
            clipped : BOOL;                 // count was more than the array holds: counted what it holds
        END_VAR
        VAR_TEMP
            i, last : DINT;
            b : BYTE;
            k : USINT;
        END_VAR
        CountBits := DINT#0;
        clipped := FALSE;
        last := UPPER_BOUND(bytes, 1);
        IF count >= DINT#0 THEN
            last := LOWER_BOUND(bytes, 1) + count - DINT#1;
            IF last > UPPER_BOUND(bytes, 1) THEN
                last := UPPER_BOUND(bytes, 1);
                clipped := TRUE;
            END_IF;
        END_IF;
        FOR i := LOWER_BOUND(bytes, 1) TO last DO
            b := bytes[i];
            FOR k := USINT#0 TO USINT#7 DO
                IF (SHR(b, k) AND BYTE#1) <> BYTE#0 THEN
                    CountBits := CountBits + DINT#1;
                END_IF;
            END_FOR;
        END_FOR;
    END_FUNCTION

    /// The index of the lowest set bit, or -1 when none is set.
    FUNCTION LowestSetBit : DINT
        VAR_IN_OUT
            bytes : ARRAY[*] OF BYTE;
        END_VAR
        VAR_TEMP
            i : DINT;
            k : USINT;
        END_VAR
        LowestSetBit := DINT#-1;
        FOR i := LOWER_BOUND(bytes, 1) TO UPPER_BOUND(bytes, 1) DO
            IF bytes[i] <> BYTE#0 THEN
                FOR k := USINT#0 TO USINT#7 DO
                    IF (SHR(bytes[i], k) AND BYTE#1) <> BYTE#0 THEN
                        LowestSetBit := (i - LOWER_BOUND(bytes, 1)) * DINT#8 + TO_DINT(k);
                        RETURN;
                    END_IF;
                END_FOR;
            END_IF;
        END_FOR;
    END_FUNCTION

    /// The index of the highest set bit, or -1 when none is set.
    FUNCTION HighestSetBit : DINT
        VAR_IN_OUT
            bytes : ARRAY[*] OF BYTE;
        END_VAR
        VAR_TEMP
            i : DINT;
            k : SINT;
        END_VAR
        HighestSetBit := DINT#-1;
        FOR i := UPPER_BOUND(bytes, 1) TO LOWER_BOUND(bytes, 1) BY DINT#-1 DO
            IF bytes[i] <> BYTE#0 THEN
                FOR k := SINT#7 TO SINT#0 BY SINT#-1 DO
                    IF (SHR(bytes[i], TO_USINT(k)) AND BYTE#1) <> BYTE#0 THEN
                        HighestSetBit := (i - LOWER_BOUND(bytes, 1)) * DINT#8 + TO_DINT(k);
                        RETURN;
                    END_IF;
                END_FOR;
            END_IF;
        END_FOR;
    END_FUNCTION

    /// CRC-32 (IEEE 802.3, the zip / Ethernet one) of bytes[0 .. length - 1]:
    /// 'The quick brown fox jumps over the lazy dog' gives 16#414FA339.
    /// O(8 * length), no table.
    FUNCTION Crc32 : DWORD
        VAR_IN_OUT
            bytes : ARRAY[*] OF BYTE;
        END_VAR
        VAR_INPUT
            length : DINT;
        END_VAR
        VAR_OUTPUT
            clipped : BOOL;                 // length outside 0..the array's size: hashed what it holds
        END_VAR
        VAR_TEMP
            crc : DWORD;
            i, last : DINT;
            k : INT;
        END_VAR
        crc := DWORD#16#FFFFFFFF;
        clipped := length < DINT#0 OR length > UPPER_BOUND(bytes, 1) - LOWER_BOUND(bytes, 1) + DINT#1;
        last := MIN(LOWER_BOUND(bytes, 1) + length - DINT#1, UPPER_BOUND(bytes, 1));
        FOR i := LOWER_BOUND(bytes, 1) TO last DO
            crc := crc XOR TO_DWORD(bytes[i]);
            FOR k := INT#1 TO INT#8 DO
                IF (crc AND DWORD#1) <> DWORD#0 THEN
                    crc := SHR(crc, USINT#1) XOR DWORD#16#EDB88320;
                ELSE
                    crc := SHR(crc, USINT#1);
                END_IF;
            END_FOR;
        END_FOR;
        Crc32 := crc XOR DWORD#16#FFFFFFFF;
    END_FUNCTION

    /// FNV-1a 32-bit hash of bytes[0 .. length - 1]: a fast key for barcodes.
    FUNCTION Fnv1a32 : UDINT
        VAR_IN_OUT
            bytes : ARRAY[*] OF BYTE;
        END_VAR
        VAR_INPUT
            length : DINT;
        END_VAR
        VAR_OUTPUT
            clipped : BOOL;                 // length outside 0..the array's size: hashed what it holds
        END_VAR
        VAR_TEMP
            h : UDINT;
            i, last : DINT;
        END_VAR
        h := UDINT#2166136261;
        clipped := length < DINT#0 OR length > UPPER_BOUND(bytes, 1) - LOWER_BOUND(bytes, 1) + DINT#1;
        last := MIN(LOWER_BOUND(bytes, 1) + length - DINT#1, UPPER_BOUND(bytes, 1));
        FOR i := LOWER_BOUND(bytes, 1) TO last DO
            h := TO_UDINT(TO_DWORD(h) XOR TO_DWORD(bytes[i]));
            h := h * UDINT#16777619;                          // wraps modulo 2^32, as FNV wants
        END_FOR;
        Fnv1a32 := h;
    END_FUNCTION

END_NAMESPACE
