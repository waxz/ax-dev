USING System.Math;
USING AxDev.Types;         // Status

NAMESPACE AxDev.Algorithm

    /// Follows a target at no more than MaxRate_per_s (units per second):
    /// a speed setpoint ramp.
    CLASS FINAL RateLimiter
        VAR PUBLIC
            MaxRate_per_s : LREAL := LREAL#1.0;      // setting (Configure)
            Value : LREAL := LREAL#0.0;
        END_VAR
        VAR PRIVATE
            _last_ns : LINT := LINT#0;
            _started : BOOL := FALSE;
        END_VAR

        /// Ok, or Invalid (setting unchanged) for a negative rate.
        METHOD PUBLIC Configure : Status
            VAR_INPUT
                rate_per_s : LREAL;
            END_VAR
            IF NOT (rate_per_s >= LREAL#0.0) THEN
                Configure := Status#Invalid;
                RETURN;
            END_IF;
            MaxRate_per_s := rate_per_s;
            Configure := Status#Ok;
        END_METHOD

        /// Value set (a known starting point, e.g. the actual speed); the next
        /// Update limits from there.
        METHOD PUBLIC Reset
            VAR_INPUT
                startValue : LREAL;
                now_ns : LINT;
            END_VAR
            Value := startValue;
            _last_ns := now_ns;
            _started := TRUE;
        END_METHOD

        METHOD PUBLIC Update : LREAL
            VAR_INPUT
                target : LREAL;
                now_ns : LINT;
            END_VAR
            VAR_TEMP
                stepMax : LREAL;
            END_VAR
            // The first call only starts the clock: Value moves from where it
            // is (0, or Reset's value), never jumps. Time going backwards
            // moves nothing; so does a rate below 0 (or NaN) written directly
            // into MaxRate_per_s, which Configure would have refused.
            IF _started AND now_ns > _last_ns AND MaxRate_per_s >= LREAL#0.0 THEN
                stepMax := MaxRate_per_s * TO_LREAL(now_ns - _last_ns) * LREAL#1.0E-9;
                Value := Value + Clamp(value := target - Value, min := -stepMax, max := stepMax);
            END_IF;
            _started := TRUE;
            _last_ns := now_ns;
            Update := Value;
        END_METHOD
    END_CLASS

END_NAMESPACE
