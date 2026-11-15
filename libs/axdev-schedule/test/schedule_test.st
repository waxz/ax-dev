USING AxUnit.Assert;
USING AxDev.Types;
USING AxDev.Schedule;

NAMESPACE AxDev.Schedule.Tests

    // A job that counts its runs.
    CLASS CountingJob IMPLEMENTS IJob
        VAR PUBLIC
            Runs : INT := INT#0;
        END_VAR
        METHOD PUBLIC Run : Status
            VAR_INPUT
                now_ns : LINT;
            END_VAR
            Runs := Runs + INT#1;
            Run := Status#Ok;
        END_METHOD
    END_CLASS

    {TestFixture}
    CLASS TimingTest
        VAR
            clock : ManualClock;
            far : Deadline;                         // deadline_never_overflows only
            opTime : OperatingTimeClock;            // operating_time_unwraps only
            sw : Stopwatch;
            dl : Deadline;
            pt : PeriodicTrigger;
            od : OnDelay;
            pwm : Pwm;
            fired : INT;
        END_VAR

        // The operating-time counter restarts at 2^31 ms: the clock keeps rising.
        {Test}
        METHOD PUBLIC operating_time_unwraps
            VAR_TEMP
                before, after : LINT;
            END_VAR
            before := opTime.FromRaw(raw_ns := LINT#2147483000000000);     // 2^31 ms - 0.648 s
            after := opTime.FromRaw(raw_ns := LINT#1000000);               // the counter restarted: 1 ms
            Equal(actual := after > before, expected := TRUE);
            Equal(actual := after, expected := LINT#2147483649000000);     // one period + 1 ms
            Equal(actual := opTime.Wraps, expected := UDINT#1);
            Equal(actual := opTime.FromRaw(raw_ns := LINT#5000000), expected := LINT#2147483653000000);
        END_METHOD

        // A clock set by hand.
        {Test}
        METHOD PUBLIC manual_clock
            clock.Advance(LINT#250);
            clock.Advance(LINT#750);
            Equal(actual := clock.NowNs(), expected := LINT#1000);
        END_METHOD

        {Test}
        METHOD PUBLIC stopwatch_and_deadline
            sw.Start(LINT#1000);
            Equal(actual := sw.Elapsed(LINT#1500), expected := LINT#500);
            Equal(actual := sw.Stop(LINT#1800), expected := LINT#800);
            Equal(actual := sw.Elapsed(LINT#9000), expected := LINT#800);
            Equal(actual := dl.Expired(LINT#0), expected := FALSE);
            dl.Start(now_ns := LINT#1000, timeout_ns := LINT#500);
            Equal(actual := dl.Remaining(LINT#1200), expected := LINT#300);
            Equal(actual := dl.Expired(LINT#1499), expected := FALSE);
            Equal(actual := dl.Expired(LINT#1500), expected := TRUE);
            Equal(actual := dl.Remaining(LINT#2000), expected := LINT#0);
        END_METHOD

        // A huge timeout doesn't overflow into "already expired".
        {Test}
        METHOD PUBLIC deadline_never_overflows
            far.Start(now_ns := LINT#1000, timeout_ns := LINT#9223372036854775000);
            Equal(actual := far.Expired(LINT#2000), expected := FALSE);
        END_METHOD

        // A 10 ms trigger on a 10 ms grid; a 35 ms gap fires once, misses 2.
        {Test}
        METHOD PUBLIC periodic_trigger
            Equal(actual := pt.Configure(period := LINT#0) = Status#Invalid, expected := TRUE);
            Equal(actual := pt.Configure(period := LINT#10, phase := LINT#-1) = Status#Invalid, expected := TRUE);
            Equal(actual := pt.Configure(period := LINT#10000000) = Status#Ok, expected := TRUE);
            Equal(actual := pt.Due(LINT#0), expected := TRUE);
            Equal(actual := pt.Due(LINT#5000000), expected := FALSE);
            Equal(actual := pt.Due(LINT#10000000), expected := TRUE);
            Equal(actual := pt.Due(LINT#45000000), expected := TRUE);
            Equal(actual := pt.Missed, expected := UDINT#2);
            Equal(actual := pt.Due(LINT#49000000), expected := FALSE);
            Equal(actual := pt.Due(LINT#50000000), expected := TRUE);
        END_METHOD

        {Test}
        METHOD PUBLIC on_delay_and_pwm
            od.Delay_ns := LINT#100;
            Equal(actual := od.Update(input := TRUE, now_ns := LINT#1000), expected := FALSE);
            Equal(actual := od.Update(input := TRUE, now_ns := LINT#1099), expected := FALSE);
            Equal(actual := od.Update(input := TRUE, now_ns := LINT#1100), expected := TRUE);
            Equal(actual := od.Update(input := FALSE, now_ns := LINT#1200), expected := FALSE);
            Equal(actual := od.Update(input := TRUE, now_ns := LINT#1250), expected := FALSE);
            pwm.Period_ns := LINT#1000;
            pwm.Duty := REAL#0.25;
            Equal(actual := pwm.Update(LINT#100), expected := TRUE);
            Equal(actual := pwm.Update(LINT#300), expected := FALSE);
            Equal(actual := pwm.Update(LINT#1100), expected := TRUE);
        END_METHOD
    END_CLASS

    {TestFixture}
    CLASS SchedulerTest
        VAR
            s : JobScheduler;
            a : CountingJob;
            b : CountingJob;
            c : CountingJob;
            t : LINT;
            r : JobScheduler;
            none : IJob;                            // never assigned: NULL
            slot : INT;                             // jobs_take_turns_within_the_budget only
            lone : CountingJob;                     // bad_jobs_are_refused only
            badSlot : INT;                          // bad_jobs_are_refused only
            busy : JobScheduler;                    // overruns_are_counted only
            j1 : CountingJob;                       // overruns_are_counted only
            j2 : CountingJob;                       // overruns_are_counted only
        END_VAR

        // Three jobs due every scan, one per scan: they take turns.
        {Test}
        METHOD PUBLIC jobs_take_turns_within_the_budget
            VAR_TEMP
                k : INT;
            END_VAR
            Equal(actual := s.Add(job := a, period_ns := LINT#10, slot => slot) = Status#Ok, expected := TRUE);
            Equal(actual := slot, expected := INT#0);
            s.Add(job := b, period_ns := LINT#10);
            Equal(actual := s.Add(job := c, period_ns := LINT#10, slot => slot) = Status#Ok, expected := TRUE);
            Equal(actual := slot, expected := INT#2);
            s.MaxPerScan := INT#1;
            FOR k := 1 TO 6 DO
                s.Run(now_ns := t);
                t := t + LINT#10;
            END_FOR;
            Equal(actual := a.Runs, expected := INT#2);
            Equal(actual := b.Runs, expected := INT#2);
            Equal(actual := c.Runs, expected := INT#2);
            Equal(actual := s.Deferred[2] > UDINT#0, expected := TRUE);
        END_METHOD

        // A NULL job, a period <= 0 and a full scheduler are refused and counted.
        {Test}
        METHOD PUBLIC bad_jobs_are_refused
            VAR_TEMP
                k : INT;
            END_VAR
            Equal(actual := r.Add(job := none, period_ns := LINT#10, slot => badSlot) = Status#Invalid, expected := TRUE);
            Equal(actual := badSlot, expected := INT#-1);
            Equal(actual := r.Add(job := lone, period_ns := LINT#0) = Status#Invalid, expected := TRUE);
            Equal(actual := r.JobCount(), expected := INT#0);
            FOR k := 1 TO 16 DO
                r.Add(job := lone, period_ns := LINT#10);
            END_FOR;
            Equal(actual := r.Add(job := lone, period_ns := LINT#10) = Status#Full, expected := TRUE);
            Equal(actual := r.Rejected, expected := UDINT#3);
            r.Run(now_ns := LINT#0);                        // runs only real jobs
            Equal(actual := r.Runs[0], expected := UDINT#1);
        END_METHOD

        // MaxPerScan below 1 is refused; a job due again while it still
        // waits is counted in Overruns.
        {Test}
        METHOD PUBLIC overruns_are_counted
            Equal(actual := busy.Configure(perScan := INT#0) = Status#Invalid, expected := TRUE);
            busy.Configure(perScan := INT#1);
            busy.Add(job := j1, period_ns := LINT#10);
            busy.Add(job := j2, period_ns := LINT#10);
            busy.Run(now_ns := LINT#0);                     // j1 runs, j2 waits
            busy.Run(now_ns := LINT#10);                    // both due: j2 still waiting
            Equal(actual := busy.Overruns[0] + busy.Overruns[1] > UDINT#0, expected := TRUE);
        END_METHOD
    END_CLASS

END_NAMESPACE
