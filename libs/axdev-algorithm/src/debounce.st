NAMESPACE AxDev.Algorithm

    /// A debounced input: the output follows the input once it has been
    /// stable for OnDelay_ns (rising) / OffDelay_ns (falling).
    CLASS FINAL Debounce
        VAR PUBLIC
            OnDelay_ns : LINT := LINT#20000000;      // setting: stable this long to turn on (20 ms)
            OffDelay_ns : LINT := LINT#20000000;     // setting: stable this long to turn off
            Output : BOOL := FALSE;
        END_VAR
        VAR PRIVATE
            _candidate : BOOL := FALSE;
            _since_ns : LINT := LINT#0;
            _started : BOOL := FALSE;
        END_VAR

        METHOD PUBLIC Update : BOOL
            VAR_INPUT
                input : BOOL;
                now_ns : LINT;
            END_VAR
            IF NOT _started OR input <> _candidate THEN
                _candidate := input;
                _since_ns := now_ns;
                _started := TRUE;
            END_IF;
            IF _candidate <> Output THEN
                IF (_candidate AND now_ns - _since_ns >= OnDelay_ns)
                   OR (NOT _candidate AND now_ns - _since_ns >= OffDelay_ns) THEN
                    Output := _candidate;
                END_IF;
            END_IF;
            Update := Output;
        END_METHOD
    END_CLASS

END_NAMESPACE
