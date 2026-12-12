NAMESPACE AxDev.Schedule

    /// A program's scan timing, from one clock read at its points: the cycle
    /// (start to start: the task's real period, its jitter and overruns), the
    /// execution (start to end) and each stage (from the previous point), in
    /// milliseconds, with the extremes since Reset.
    ///
    ///     metrics.Begin(now_ns := clock.NowNs());       // the scan's start
    ///     ...  metrics.Mark(stage := 0, now_ns := clock.NowNs());   // stage 0 done
    ///     ...  metrics.Mark(stage := 1, now_ns := clock.NowNs());
    ///     metrics.Finish(now_ns := clock.NowNs());      // the scan's end
    ///
    /// A cycle longer than Overrun_ns (0: none) counts in Overruns.
    CLASS FINAL ScanMetrics
        VAR CONSTANT PUBLIC
            LAST_STAGE : INT := INT#7;                  // stages 0..7
        END_VAR
        VAR PUBLIC
            Overrun_ns : LINT := LINT#0;
            Cycle_ms : REAL := REAL#0.0;                // the last cycle
            CycleMin_ms : REAL := REAL#0.0;
            CycleMax_ms : REAL := REAL#0.0;
            Exec_ms : REAL := REAL#0.0;                 // the last scan's execution
            ExecMax_ms : REAL := REAL#0.0;
            Stage_ms : ARRAY[0..7] OF REAL;             // each stage's last time
            StageMax_ms : ARRAY[0..7] OF REAL;
            Scans : UDINT := UDINT#0;
            Overruns : UDINT := UDINT#0;
        END_VAR
        VAR PRIVATE
            _start_ns : LINT := LINT#0;
            _mark_ns : LINT := LINT#0;
            _started : BOOL := FALSE;
            _cycles : UDINT := UDINT#0;                 // cycles measured since Reset (min / max)
        END_VAR

        /// The scan starts: the cycle since the previous start.
        METHOD PUBLIC Begin
            VAR_INPUT
                now_ns : LINT;
            END_VAR
            VAR_TEMP
                cycle_ns : LINT;
            END_VAR
            IF _started THEN
                cycle_ns := now_ns - _start_ns;
                Cycle_ms := THIS.Ms(ns := cycle_ns);
                IF _cycles = UDINT#0 OR Cycle_ms < CycleMin_ms THEN
                    CycleMin_ms := Cycle_ms;
                END_IF;
                IF _cycles = UDINT#0 OR Cycle_ms > CycleMax_ms THEN
                    CycleMax_ms := Cycle_ms;
                END_IF;
                _cycles := _cycles + UDINT#1;
                IF Overrun_ns > LINT#0 AND cycle_ns > Overrun_ns THEN
                    Overruns := Overruns + UDINT#1;
                END_IF;
            END_IF;
            _start_ns := now_ns;
            _mark_ns := now_ns;
            _started := TRUE;
            Scans := Scans + UDINT#1;
        END_METHOD

        /// A stage ends: its time since the previous point (Begin or Mark).
        /// A stage outside 0..LAST_STAGE moves the point only.
        METHOD PUBLIC Mark
            VAR_INPUT
                stage : INT;
                now_ns : LINT;
            END_VAR
            IF stage >= INT#0 AND stage <= LAST_STAGE THEN
                Stage_ms[stage] := THIS.Ms(ns := now_ns - _mark_ns);
                IF Stage_ms[stage] > StageMax_ms[stage] THEN
                    StageMax_ms[stage] := Stage_ms[stage];
                END_IF;
            END_IF;
            _mark_ns := now_ns;
        END_METHOD

        /// The scan ends: its execution since Begin.
        METHOD PUBLIC Finish
            VAR_INPUT
                now_ns : LINT;
            END_VAR
            Exec_ms := THIS.Ms(ns := now_ns - _start_ns);
            IF Exec_ms > ExecMax_ms THEN
                ExecMax_ms := Exec_ms;
            END_IF;
        END_METHOD

        /// The extremes and the overruns start again (the last values stay).
        METHOD PUBLIC Reset
            VAR_TEMP
                i : INT;
            END_VAR
            _cycles := UDINT#0;
            CycleMin_ms := Cycle_ms;
            CycleMax_ms := Cycle_ms;
            ExecMax_ms := REAL#0.0;
            Overruns := UDINT#0;
            FOR i := INT#0 TO LAST_STAGE DO
                StageMax_ms[i] := REAL#0.0;
            END_FOR;
        END_METHOD

        METHOD PRIVATE Ms : REAL
            VAR_INPUT
                ns : LINT;
            END_VAR
            Ms := TO_REAL(ns) * REAL#1.0E-6;
        END_METHOD
    END_CLASS

    /// The time between events (an input frame arriving): the last and the
    /// longest interval since Reset, in milliseconds, and how many came.
    CLASS FINAL EventInterval
        VAR PUBLIC
            Last_ms : REAL := REAL#0.0;
            Max_ms : REAL := REAL#0.0;
            Count : UDINT := UDINT#0;
        END_VAR
        VAR PRIVATE
            _last_ns : LINT := LINT#0;
        END_VAR

        METHOD PUBLIC Tick
            VAR_INPUT
                now_ns : LINT;
            END_VAR
            IF Count > UDINT#0 THEN
                Last_ms := TO_REAL(now_ns - _last_ns) * REAL#1.0E-6;
                IF Last_ms > Max_ms THEN
                    Max_ms := Last_ms;
                END_IF;
            END_IF;
            _last_ns := now_ns;
            Count := Count + UDINT#1;
        END_METHOD

        METHOD PUBLIC Reset
            Max_ms := Last_ms;
        END_METHOD
    END_CLASS

END_NAMESPACE
