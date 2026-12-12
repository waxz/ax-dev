USING System.Strings;

// AxDev.Algorithm - generic algorithms with bounded cost: text, bits and
// hashes, search, filters. Every loop is bounded by its input's size.
NAMESPACE AxDev.Algorithm

    /// Appends value's decimal digits to s ("" + 1234 -> "1234"). At most 10 digits.
    FUNCTION AppendUdint
        VAR_IN_OUT
            s : WSTRING;
        END_VAR
        VAR_INPUT
            value : UDINT;
        END_VAR
        VAR_TEMP
            digits : ARRAY[0..9] OF WCHAR;
            n : INT := INT#0;
            v : UDINT;
            i : INT;
        END_VAR

        v := value;
        IF v = UDINT#0 THEN
            s := CONCAT(s, "0");
            RETURN;
        END_IF;
        WHILE v > UDINT#0 AND n < INT#10 DO                 // at most 10 digits in a UDINT
            digits[n] := TO_WCHAR(TO_WORD(v MOD UDINT#10) OR WORD#16#30);
            v := v / UDINT#10;
            n := n + INT#1;
        END_WHILE;
        FOR i := n - INT#1 TO INT#0 BY INT#-1 DO
            s := CONCAT(s, digits[i]);
        END_FOR;
    END_FUNCTION

END_NAMESPACE
