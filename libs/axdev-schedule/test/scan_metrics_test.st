USING AxUnit.Assert;
USING AxDev.Schedule;

// ScanMetrics and EventInterval: a program's cycle, execution and stage
// times, and the time between events (the PLC's performance metrics, sent to
// the simulator as values of its exchange table).
NAMESPACE AxDev.Schedule.Tests

    {TestFixture}
    CLASS ScanMetricsTest
        VAR
            scans : ScanMetrics;                        // cycle_execution_and_stages only
            over : ScanMetrics;                         // overruns_and_reset only
            frames : EventInterval;                     // event_interval only
        END_VAR

        // Three scans 10, 12, 9 ms apart; each runs 2 ms: stage 0 0.5 ms,
        // stage 1 1.5 ms. The first Begin has no cycle yet.
        {Test}
        METHOD PUBLIC cycle_execution_and_stages
            scans.Begin(now_ns := LINT#0);
            scans.Mark(stage := INT#0, now_ns := LINT#500000);
            scans.Mark(stage := INT#1, now_ns := LINT#2000000);
            scans.Finish(now_ns := LINT#2000000);
            Equal(actual := scans.Cycle_ms, expected := REAL#0.0);
            Equal(actual := scans.Exec_ms, expected := REAL#2.0);
            Equal(actual := scans.Stage_ms[0], expected := REAL#0.5);
            Equal(actual := scans.Stage_ms[1], expected := REAL#1.5);
            scans.Begin(now_ns := LINT#10000000);
            Equal(actual := scans.Cycle_ms, expected := REAL#10.0);
            scans.Begin(now_ns := LINT#22000000);
            scans.Begin(now_ns := LINT#31000000);
            Equal(actual := scans.Cycle_ms, expected := REAL#9.0);
            Equal(actual := scans.CycleMin_ms, expected := REAL#9.0);
            Equal(actual := scans.CycleMax_ms, expected := REAL#12.0);
            Equal(actual := scans.Scans, expected := UDINT#4);
            Equal(actual := scans.ExecMax_ms, expected := REAL#2.0);
            Equal(actual := scans.StageMax_ms[1], expected := REAL#1.5);
        END_METHOD

        // A cycle over Overrun_ns counts; Reset starts the extremes again.
        {Test}
        METHOD PUBLIC overruns_and_reset
            over.Overrun_ns := LINT#15000000;
            over.Begin(now_ns := LINT#0);
            over.Begin(now_ns := LINT#10000000);
            over.Begin(now_ns := LINT#30000000);           // 20 ms: an overrun
            over.Finish(now_ns := LINT#33000000);
            Equal(actual := over.Overruns, expected := UDINT#1);
            Equal(actual := over.CycleMax_ms, expected := REAL#20.0);
            over.Reset();
            Equal(actual := over.Overruns, expected := UDINT#0);
            Equal(actual := over.CycleMax_ms, expected := REAL#20.0);    // the last cycle
            Equal(actual := over.ExecMax_ms, expected := REAL#0.0);
            over.Begin(now_ns := LINT#40000000);
            Equal(actual := over.CycleMax_ms, expected := REAL#10.0);
            Equal(actual := over.CycleMin_ms, expected := REAL#10.0);
        END_METHOD

        // Events 4, 4, 9 ms apart: the last 9, the longest 9, four events.
        {Test}
        METHOD PUBLIC event_interval
            frames.Tick(now_ns := LINT#1000000);
            Equal(actual := frames.Last_ms, expected := REAL#0.0);
            frames.Tick(now_ns := LINT#5000000);
            frames.Tick(now_ns := LINT#9000000);
            frames.Tick(now_ns := LINT#18000000);
            Equal(actual := frames.Last_ms, expected := REAL#9.0);
            Equal(actual := frames.Max_ms, expected := REAL#9.0);
            Equal(actual := frames.Count, expected := UDINT#4);
        END_METHOD
    END_CLASS

END_NAMESPACE
