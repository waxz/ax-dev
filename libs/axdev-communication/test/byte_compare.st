NAMESPACE AxDev.Communication.Tests

// The index (from 0) of the first of count bytes that differ between the
// two arrays, or -1 when they are equal: Equal(..., -1) reports where a
// byte sequence went wrong.
FUNCTION FirstByteDifference : DINT
    VAR_IN_OUT
        actual : ARRAY[*] OF BYTE;
        expected : ARRAY[*] OF BYTE;
    END_VAR
    VAR_INPUT
        count : DINT;
    END_VAR
    VAR_TEMP
        i : DINT;
    END_VAR

    FirstByteDifference := DINT#-1;
    FOR i := DINT#0 TO count - DINT#1 DO
        IF actual[LOWER_BOUND(actual, 1) + i] <> expected[LOWER_BOUND(expected, 1) + i] THEN
            FirstByteDifference := i;
            RETURN;
        END_IF;
    END_FOR;
END_FUNCTION

END_NAMESPACE
