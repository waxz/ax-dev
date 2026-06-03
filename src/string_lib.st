USING Siemens.Simatic.Communication.OUC;
USING Siemens.Simatic.Communication.OpenUser;
USING Siemens.Simatic.Communication.MQTT;
USING Siemens.Simatic.Communication.Util;
USING System.Strings;
USING System.Serialization;

// ---------------------------------------------------------------------------
// AppendUdint – appends a UDINT value as decimal digits to a WSTRING
// (poor-man's UDINT-to-string since TO_WSTRING may not be available)
// ---------------------------------------------------------------------------
FUNCTION AppendUdint
    VAR_IN_OUT
        s : WSTRING;
    END_VAR
    VAR_INPUT
        value : UDINT;
    END_VAR
    VAR_TEMP
        digits : Array[0..9] OF WCHAR;
        n      : INT := INT#0;
        v      : UDINT;
        i      : INT;
    END_VAR

    v := value;
    IF v = UDINT#0 THEN
        s := CONCAT(s, WSTRING#'0');
        RETURN;
    END_IF;

    // Extract digits in reverse
    WHILE v > UDINT#0 DO
        digits[n] := TO_WCHAR(TO_WORD((v MOD UDINT#10) + UDINT#16#30));
        v := v / UDINT#10;
        n := n + INT#1;
    END_WHILE;

    // Append in forward order
    i := n - INT#1;
    WHILE i >= INT#0 DO
        s := CONCAT(s, digits[i]);
        i := i - INT#1;
    END_WHILE;
END_FUNCTION
