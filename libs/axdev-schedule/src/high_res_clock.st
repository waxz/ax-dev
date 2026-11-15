USING Siemens.Simatic.S71500.Clocks;

NAMESPACE AxDev.Schedule

    /// The PLC's time from its performance counter (RuntimeMeasurement), with
    /// nanosecond resolution: each call adds the time since the previous one.
    CLASS FINAL HighResClock IMPLEMENTS IClock
        VAR PRIVATE
            _m : RuntimeMeasurement;
            _total_ns : LINT := LINT#0;
            _running : BOOL := FALSE;
        END_VAR

        METHOD PUBLIC NowNs : LINT
            IF _running THEN
                _m.Stop();
                _total_ns := _total_ns + _m.GetElapsedNanoseconds();
            END_IF;
            _m.Start();
            _running := TRUE;
            NowNs := _total_ns;
        END_METHOD
    END_CLASS

END_NAMESPACE
