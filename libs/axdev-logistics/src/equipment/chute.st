NAMESPACE AxDev.Logistics

    /// A chute (a sink with a bin): a full bin is reported for swapping, and
    /// Empty asked for SwapTime_ns after it filled (where the plant has no
    /// bin sensor of its own; the conveyor simulator's PLC program:
    /// plc_logic._chute). Runs whatever the line does.
    CLASS PUBLIC FINAL Chute EXTENDS EquipmentModule
        VAR PUBLIC
            SwapTime_ns : LINT := LINT#5000000000;      // setting
            Empty : BOOL := FALSE;                      // output: empty the bin now
            Fills : UDINT := UDINT#0;                   // times it filled
        END_VAR
        VAR PRIVATE
            _full_ns : LINT := LINT#0;
            _wasFull : BOOL := FALSE;
        END_VAR

        METHOD PUBLIC Update
            VAR_INPUT
                full : BOOL;
                now_ns : LINT;
            END_VAR
            THIS.Tick(now_ns);
            IF full THEN
                _full_ns := _full_ns + _dt_ns;
                IF NOT _wasFull THEN
                    Fills := Fills + UDINT#1;
                END_IF;
            ELSE
                _full_ns := LINT#0;
            END_IF;
            _wasFull := full;
            Empty := _full_ns >= SwapTime_ns;
        END_METHOD
    END_CLASS

END_NAMESPACE
