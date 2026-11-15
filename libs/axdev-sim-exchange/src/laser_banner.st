// A laser banner's beams as the generated frames hold them (the simulator's
// ax_export.py / generate_st_serde.py): one ARRAY OF BYTE, whatever the
// number of beams (16, 32, 48, ...) - beam i is bit (i MOD 8) of byte
// (i DIV 8), as the simulator sends them; a blocked beam is a 1.
//
//   IF AnyBeamBlocked(beams := simIn.banner_1) THEN ...
//   IF BeamBlocked(index := 17, beams := simIn.banner_1) THEN ...
NAMESPACE AxDev.SimExchange

    /// Is beam `index` (from 0) blocked? FALSE for a beam the array does not have.
    FUNCTION BeamBlocked : BOOL
        VAR_INPUT
            index : INT;
        END_VAR
        VAR_IN_OUT
            beams : ARRAY[*] OF BYTE;
        END_VAR
        VAR_TEMP
            byteIdx : DINT;
        END_VAR

        byteIdx := LOWER_BOUND(beams, 1) + TO_DINT(index / INT#8);
        IF index < INT#0 OR byteIdx > UPPER_BOUND(beams, 1) THEN
            BeamBlocked := FALSE;
            RETURN;
        END_IF;
        BeamBlocked := (SHR(beams[byteIdx], TO_USINT(index MOD INT#8)) AND BYTE#16#01) <> BYTE#16#00;
    END_FUNCTION

    /// Is any beam blocked - something under the banner?
    FUNCTION AnyBeamBlocked : BOOL
        VAR_IN_OUT
            beams : ARRAY[*] OF BYTE;
        END_VAR
        VAR_TEMP
            i : DINT;
        END_VAR

        AnyBeamBlocked := FALSE;
        FOR i := LOWER_BOUND(beams, 1) TO UPPER_BOUND(beams, 1) DO
            IF beams[i] <> BYTE#16#00 THEN
                AnyBeamBlocked := TRUE;
                RETURN;
            END_IF;
        END_FOR;
    END_FUNCTION

END_NAMESPACE
