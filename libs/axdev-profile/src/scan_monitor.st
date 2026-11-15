USING AxDev.Math;

NAMESPACE AxDev.Profile

    /// The task's own cycle: call Update(now) once per scan. Period_ns between
    /// calls, its min / max / mean, and the scans longer than Expected_ns + Tolerance_ns.
    CLASS FINAL ScanMonitor
        VAR PUBLIC
            Expected_ns : LINT := LINT#10000000;          // setting: the task's period, 10 ms
            Tolerance_ns : LINT := LINT#1000000;          // setting: 1 ms
            Period_ns : LINT := LINT#0;
            Stats : RunningStats;                         // of the periods, ns
            Overruns : UDINT := UDINT#0;
            Scans : UDINT := UDINT#0;
        END_VAR
        VAR PRIVATE
            _last_ns : LINT := LINT#0;
        END_VAR

        METHOD PUBLIC Update
            VAR_INPUT
                now_ns : LINT;
            END_VAR
            IF Scans > UDINT#0 THEN
                Period_ns := now_ns - _last_ns;
                Stats.Add(TO_LREAL(Period_ns));
                IF Period_ns > Expected_ns + Tolerance_ns THEN
                    Overruns := Overruns + UDINT#1;
                END_IF;
            END_IF;
            _last_ns := now_ns;
            Scans := Scans + UDINT#1;
        END_METHOD

        /// The spread of the period: max - min (ns).
        METHOD PUBLIC Jitter_ns : LINT
            IF Stats.Count < UDINT#1 THEN
                Jitter_ns := LINT#0;
            ELSE
                Jitter_ns := TO_LINT(Stats.Max - Stats.Min);
            END_IF;
        END_METHOD
    END_CLASS

END_NAMESPACE
