USING Siemens.Simatic.S71500.Clocks;

NAMESPACE AxDev.Schedule

    /// The PLC's operating time (GetOperatingTime), unwrapped: the counter runs
    /// 0 .. 2^31 - 1 ms and restarts at 0, so each restart seen (a reading
    /// lower than the last) adds one period of 2^31 ms. Millisecond
    /// resolution. A warm restart clears the counter and this class alike
    /// (time starts again at 0 for the program too); in STOP it stands still.
    CLASS FINAL OperatingTimeClock IMPLEMENTS IClock
        VAR CONSTANT PUBLIC
            PERIOD_NS : LINT := LINT#2147483648000000;  // 2^31 ms: the counter's wrap
        END_VAR
        VAR PUBLIC
            Wraps : UDINT := UDINT#0;                 // counter restarts seen
        END_VAR
        VAR PRIVATE
            _last_ns : LINT := LINT#0;
            _offset_ns : LINT := LINT#0;
            _started : BOOL := FALSE;
        END_VAR

        METHOD PUBLIC NowNs : LINT
            NowNs := THIS.FromRaw(TO_LINT(GetOperatingTime()));
        END_METHOD

        /// The unwrapped time for a raw counter reading (ns): what NowNs
        /// returns, testable without a PLC.
        METHOD PUBLIC FromRaw : LINT
            VAR_INPUT
                raw_ns : LINT;
            END_VAR
            IF _started AND raw_ns < _last_ns THEN
                _offset_ns := _offset_ns + PERIOD_NS;
                Wraps := Wraps + UDINT#1;
            END_IF;
            _last_ns := raw_ns;
            _started := TRUE;
            FromRaw := raw_ns + _offset_ns;
        END_METHOD
    END_CLASS

END_NAMESPACE
