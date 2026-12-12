NAMESPACE AxDev.Schedule

    /// A timeout: Start(now, timeout), then Expired(now) / Remaining(now).
    CLASS FINAL Deadline
        VAR PUBLIC
            Active : BOOL := FALSE;
        END_VAR
        VAR PRIVATE
            _end_ns : LINT := LINT#0;
        END_VAR

        METHOD PUBLIC Start
            VAR_INPUT
                now_ns : LINT;
                timeout_ns : LINT;
            END_VAR
            // now + timeout without overflowing (a huge timeout never expires,
            // instead of wrapping negative and expiring at once).
            IF timeout_ns > LINT#9223372036854775807 - now_ns THEN
                _end_ns := LINT#9223372036854775807;
            ELSE
                _end_ns := now_ns + timeout_ns;
            END_IF;
            Active := TRUE;
        END_METHOD

        METHOD PUBLIC Cancel
            Active := FALSE;
        END_METHOD

        /// TRUE once the timeout has passed (FALSE when not started).
        METHOD PUBLIC Expired : BOOL
            VAR_INPUT
                now_ns : LINT;
            END_VAR
            Expired := Active AND now_ns >= _end_ns;
        END_METHOD

        /// Nanoseconds left, 0 when expired or not started.
        METHOD PUBLIC Remaining : LINT
            VAR_INPUT
                now_ns : LINT;
            END_VAR
            IF Active AND now_ns < _end_ns THEN
                Remaining := _end_ns - now_ns;
            ELSE
                Remaining := LINT#0;
            END_IF;
        END_METHOD
    END_CLASS

END_NAMESPACE
