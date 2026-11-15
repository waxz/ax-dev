NAMESPACE AxDev.Schedule

    /// A clock the caller sets: for tests and simulations.
    CLASS FINAL ManualClock IMPLEMENTS IClock
        VAR PUBLIC
            Now_ns : LINT := LINT#0;
        END_VAR

        METHOD PUBLIC NowNs : LINT
            NowNs := Now_ns;
        END_METHOD

        METHOD PUBLIC Advance
            VAR_INPUT
                dt_ns : LINT;
            END_VAR
            Now_ns := Now_ns + dt_ns;
        END_METHOD
    END_CLASS

END_NAMESPACE
