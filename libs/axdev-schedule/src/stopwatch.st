NAMESPACE AxDev.Schedule

    /// Measures an interval: Start, then Elapsed / Stop.
    CLASS FINAL Stopwatch
        VAR PUBLIC
            Running : BOOL := FALSE;
            Last_ns : LINT := LINT#0;           // the interval of the last Stop
        END_VAR
        VAR PRIVATE
            _start_ns : LINT := LINT#0;
        END_VAR

        METHOD PUBLIC Start
            VAR_INPUT
                now_ns : LINT;
            END_VAR
            _start_ns := now_ns;
            Running := TRUE;
        END_METHOD

        METHOD PUBLIC Elapsed : LINT
            VAR_INPUT
                now_ns : LINT;
            END_VAR
            IF Running THEN
                Elapsed := now_ns - _start_ns;
            ELSE
                Elapsed := Last_ns;
            END_IF;
        END_METHOD

        METHOD PUBLIC Stop : LINT
            VAR_INPUT
                now_ns : LINT;
            END_VAR
            IF Running THEN
                Last_ns := now_ns - _start_ns;
                Running := FALSE;
            END_IF;
            Stop := Last_ns;
        END_METHOD
    END_CLASS

END_NAMESPACE
