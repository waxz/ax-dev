USING AxUnit.Assert;
USING AxDev.Profile;

NAMESPACE AxDev.Profile.Tests

    {TestFixture}
    CLASS ProfileTest
        VAR
            p : SectionProfiler;                    // section_times only
            loose : SectionProfiler;                // unmatched_ends only
            scan : ScanMonitor;
            w : Watermark;
            d : LINT;
            back : SectionProfiler;                 // reentry_and_time_going_back only
        END_VAR

        // Two runs of section 3: 0.3 ms then 1.5 ms (budget 1 ms).
        {Test}
        METHOD PUBLIC section_times
            p.Budget_ns[3] := LINT#1000000;
            p.Begin(id := INT#3, now_ns := LINT#1000000);
            d := p.End(id := INT#3, now_ns := LINT#1300000);
            Equal(actual := d, expected := LINT#300000);
            p.Begin(id := INT#3, now_ns := LINT#2000000);
            d := p.End(id := INT#3, now_ns := LINT#3500000);
            Equal(actual := p.Last_ns[3], expected := LINT#1500000);
            Equal(actual := p.Runs(INT#3), expected := UDINT#2);
            Equal(actual := p.Mean_ns(INT#3), expected := LREAL#900000.0);
            Equal(actual := p.Max_ns(INT#3), expected := LREAL#1500000.0);
            Equal(actual := p.Runs(INT#99), expected := UDINT#0);
            Equal(actual := p.OverBudget[3], expected := UDINT#1);
            Equal(actual := p.Histogram[3 * 8 + 2], expected := UDINT#1);    // 0.25 .. 0.5 ms
            Equal(actual := p.Histogram[3 * 8 + 4], expected := UDINT#1);    // 1 .. 2 ms
            p.Begin(id := INT#3, now_ns := LINT#0);
            d := p.End(id := INT#3, now_ns := LINT#20000000);                 // 20 ms: the last bucket
            Equal(actual := p.Histogram[3 * 8 + 7], expected := UDINT#1);
        END_METHOD

        {Test}
        METHOD PUBLIC unmatched_ends
            Equal(actual := loose.End(id := INT#2, now_ns := LINT#5), expected := LINT#-1);
            loose.Begin(id := INT#99, now_ns := LINT#5);
            Equal(actual := loose.Unmatched, expected := UDINT#2);
        END_METHOD

        // A 10 ms task with one 14 ms scan.
        {Test}
        METHOD PUBLIC scan_monitor
            scan.Update(LINT#0);
            scan.Update(LINT#10000000);
            scan.Update(LINT#24000000);
            scan.Update(LINT#34000000);
            Equal(actual := scan.Period_ns, expected := LINT#10000000);
            Equal(actual := scan.Overruns, expected := UDINT#1);
            Equal(actual := scan.Jitter_ns(), expected := LINT#4000000);
        END_METHOD

        {Test}
        METHOD PUBLIC watermark
            w.Update(DINT#3);
            w.Update(DINT#9);
            w.Update(DINT#2);
            Equal(actual := w.Current, expected := DINT#2);
            Equal(actual := w.HighWater, expected := DINT#9);
            w.Reset();
            Equal(actual := w.HighWater, expected := DINT#2);
        END_METHOD

        // Begin on an open section is counted; an End earlier than its Begin
        // (the clock went back) is counted, not recorded.
        {Test}
        METHOD PUBLIC reentry_and_time_going_back
            back.Begin(id := INT#1, now_ns := LINT#100);
            back.Begin(id := INT#1, now_ns := LINT#200);
            Equal(actual := back.Reentered, expected := UDINT#1);
            back.Begin(id := INT#2, now_ns := LINT#100);
            Equal(actual := back.End(id := INT#2, now_ns := LINT#50), expected := LINT#-1);
            Equal(actual := back.BadTimes, expected := UDINT#1);
            Equal(actual := back.Runs(INT#2), expected := UDINT#0);
        END_METHOD
    END_CLASS

END_NAMESPACE
