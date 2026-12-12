NAMESPACE AxDev.Schedule

    /// A square wave: TRUE for Duty of each Period_ns (lamps flashing).
    CLASS FINAL Pwm
        VAR PUBLIC
            Period_ns : LINT := LINT#1000000000;      // setting: 1 s
            Duty : REAL := REAL#0.5;                  // setting: the TRUE share, 0..1
            Output : BOOL := FALSE;
        END_VAR

        METHOD PUBLIC Update : BOOL
            VAR_INPUT
                now_ns : LINT;
            END_VAR
            IF Period_ns <= LINT#0 THEN
                Output := FALSE;
            ELSE
                Output := TO_LREAL(now_ns MOD Period_ns) < TO_LREAL(Duty) * TO_LREAL(Period_ns);
            END_IF;
            Update := Output;
        END_METHOD
    END_CLASS

END_NAMESPACE
