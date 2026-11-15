USING AxDev.Types;         // Status

NAMESPACE AxDev.Schedule

    /// TRUE once per period, on a fixed grid (start + phase + k * period): a
    /// late call fires once and the grid is kept - no burst of catch-up
    /// firings; Missed counts the periods skipped that way.
    CLASS FINAL PeriodicTrigger
        VAR PUBLIC
            Period_ns : LINT := LINT#100000000;       // setting (Configure): 100 ms
            Phase_ns : LINT := LINT#0;                // setting (Configure): offset of the firings
            Missed : UDINT := UDINT#0;
        END_VAR
        VAR PRIVATE
            _next_ns : LINT := LINT#0;
            _started : BOOL := FALSE;
        END_VAR

        /// Ok (restarts the trigger), or Invalid (settings unchanged) for a
        /// period <= 0 or a negative phase.
        METHOD PUBLIC Configure : Status
            VAR_INPUT
                period : LINT;                          // ns
                phase : LINT := LINT#0;                 // ns
            END_VAR
            IF period <= LINT#0 OR phase < LINT#0 THEN
                Configure := Status#Invalid;
                RETURN;
            END_IF;
            Period_ns := period;
            Phase_ns := phase;
            _started := FALSE;
            Configure := Status#Ok;
        END_METHOD

        METHOD PUBLIC Due : BOOL
            VAR_INPUT
                now_ns : LINT;
            END_VAR
            VAR_TEMP
                late : LINT;
            END_VAR
            Due := FALSE;
            IF Period_ns <= LINT#0 THEN
                RETURN;
            END_IF;
            IF NOT _started THEN
                _next_ns := now_ns + Phase_ns;
                _started := TRUE;
            END_IF;
            IF now_ns >= _next_ns THEN
                Due := TRUE;
                late := (now_ns - _next_ns) / Period_ns;          // whole periods skipped
                Missed := Missed + TO_UDINT(late);
                _next_ns := _next_ns + (late + LINT#1) * Period_ns;
            END_IF;
        END_METHOD
    END_CLASS

END_NAMESPACE
