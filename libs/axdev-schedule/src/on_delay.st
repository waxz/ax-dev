NAMESPACE AxDev.Schedule

    /// On-delay: Output TRUE once the input has been TRUE for Delay_ns; FALSE
    /// at once when the input falls. Elapsed_ns: how long it has been TRUE.
    CLASS FINAL OnDelay
        VAR PUBLIC
            Delay_ns : LINT := LINT#500000000;        // setting: 500 ms
            Output : BOOL := FALSE;
            Elapsed_ns : LINT := LINT#0;
        END_VAR
        VAR PRIVATE
            _since_ns : LINT := LINT#0;
            _previous : BOOL := FALSE;
        END_VAR

        METHOD PUBLIC Update : BOOL
            VAR_INPUT
                input : BOOL;
                now_ns : LINT;
            END_VAR
            IF input AND NOT _previous THEN
                _since_ns := now_ns;
            END_IF;
            _previous := input;
            IF input THEN
                Elapsed_ns := now_ns - _since_ns;
                Output := Elapsed_ns >= Delay_ns;
            ELSE
                Elapsed_ns := LINT#0;
                Output := FALSE;
            END_IF;
            Update := Output;
        END_METHOD
    END_CLASS

END_NAMESPACE
