USING AxUnit.Assert;
USING AxDev.Communication;

NAMESPACE AxDev.Communication.Tests

    // TimingStat and the parser's metrics.
    /// One test's own instances and helpers (a fixture field shared between tests makes them depend on order).
    CLASS PUBLIC MetricsTestRig
        VAR PUBLIC
            stat : TimingStat;
            codec : FixedSizeCodec;
            parser : TcpStreamParser;
            data : ARRAY[0..15] OF BYTE;
            latest : ARRAY[0..3] OF BYTE;
            est : ClockDelayEstimator;
        END_VAR

    END_CLASS

    {TestFixture}
    CLASS MetricsTest
        VAR
            r1 : MetricsTestRig;
            r2 : MetricsTestRig;
            r3 : MetricsTestRig;
            r4 : MetricsTestRig;
            r5 : MetricsTestRig;
            r6 : MetricsTestRig;
            r7 : MetricsTestRig;
            r8 : MetricsTestRig;
            r9 : MetricsTestRig;
        END_VAR


        {Test}
        METHOD PUBLIC timing_stat_tracks_last_min_max_and_mean
            r1.stat.Add(sample := LINT#300);
            r1.stat.Add(sample := LINT#100);
            r1.stat.Add(sample := LINT#200);
            Equal(actual := r1.stat.Last, expected := LINT#200);
            Equal(actual := r1.stat.Min, expected := LINT#100);
            Equal(actual := r1.stat.Max, expected := LINT#300);
            Equal(actual := r1.stat.Count, expected := UDINT#3);
            Equal(actual := r1.stat.Mean(), expected := LINT#200);
        END_METHOD

        {Test}
        METHOD PUBLIC timing_stat_rejects_a_clock_that_went_back_and_resets
            r2.stat.Add(sample := LINT#50);
            r2.stat.Add(sample := LINT#-5);
            Equal(actual := r2.stat.Rejected, expected := UDINT#1);
            Equal(actual := r2.stat.Count, expected := UDINT#1);
            r2.stat.Reset();
            Equal(actual := r2.stat.Count, expected := UDINT#0);
            Equal(actual := r2.stat.Mean(), expected := LINT#0);
        END_METHOD

        {Test}
        METHOD PUBLIC the_parser_counts_bytes_and_its_peak_use
            VAR_TEMP
                n : INT;
            END_VAR
            r3.codec.FrameLength := INT#4;
            r3.parser.Configure(frameCodec := r3.codec);
            n := INT#10;
            r3.parser.Append(RxTemp := r3.data, RxCount := n);
            Equal(actual := r3.parser.BytesAppended, expected := LINT#10);
            Equal(actual := r3.parser.PeakBuffered, expected := INT#10);
            Equal(actual := r3.parser.NextFrame(), expected := TRUE);
            n := INT#2;
            r3.parser.Append(RxTemp := r3.data, RxCount := n);
            Equal(actual := r3.parser.BytesAppended, expected := LINT#12);
            Equal(actual := r3.parser.PeakBuffered, expected := INT#10);
            Equal(actual := r3.parser.FootprintBytes() > UDINT#16000, expected := TRUE);
            r3.parser.ResetMetrics();
            Equal(actual := r3.parser.BytesAppended, expected := LINT#0);
        END_METHOD

        // I/O mapping: only the newest frame is copied; the older ones cost no copy.
        {Test}
        METHOD PUBLIC defer_copy_reads_only_the_latest_frame_from_the_buffer
            VAR_TEMP
                n : INT;
                i : INT;
                keepStart : INT;
                ok : BOOL;
            END_VAR
            r4.codec.FrameLength := INT#4;
            r4.parser.Configure(frameCodec := r4.codec);
            r4.parser.DeferCopy := TRUE;
            FOR i := INT#0 TO INT#11 DO
                r4.data[i] := TO_BYTE(i / INT#4 + INT#1);               // three frames: 1 1 1 1, 2 2 2 2, 3 3 3 3
            END_FOR;
            n := INT#12;
            r4.parser.Append(RxTemp := r4.data, RxCount := n);
            WHILE r4.parser.NextFrame() DO
                keepStart := r4.parser.FrameStart;                      // only the position is kept
            END_WHILE;
            Equal(actual := r4.parser.ExtractedPayload[0], expected := BYTE#0);     // nothing was copied
            ok := r4.parser.CopyRange(start := keepStart, length := INT#4, dest := r4.latest);
            Equal(actual := ok, expected := TRUE);
            Equal(actual := r4.latest[0], expected := BYTE#3);
            Equal(actual := r4.latest[3], expected := BYTE#3);
        END_METHOD

        // A steady stream: jump to the newest frame without parsing the ones before it.
        {Test}
        METHOD PUBLIC skip_ahead_jumps_to_the_newest_frame
            VAR_TEMP
                n : INT;
                i : INT;
                skipped : INT;
            END_VAR
            r5.codec.FrameLength := INT#4;
            r5.parser.Configure(frameCodec := r5.codec);
            FOR i := INT#0 TO INT#15 DO
                r5.data[i] := TO_BYTE(i / INT#4 + INT#1);               // four frames: 1111 2222 3333 4444
            END_FOR;
            n := INT#16;
            r5.parser.Append(RxTemp := r5.data, RxCount := n);
            skipped := r5.parser.SkipAhead(frameBytes := INT#4);
            Equal(actual := skipped, expected := INT#3);
            Equal(actual := r5.parser.NextFrame(), expected := TRUE);
            Equal(actual := r5.parser.ExtractedPayload[0], expected := BYTE#4);
            Equal(actual := r5.parser.NextFrame(), expected := FALSE);
            Equal(actual := r5.parser.SkippedAhead, expected := LINT#3);
        END_METHOD

        {Test}
        METHOD PUBLIC skip_ahead_does_nothing_for_a_wrong_frame_size_or_few_frames
            VAR_TEMP
                n : INT;
            END_VAR
            r6.codec.FrameLength := INT#4;
            r6.parser.Configure(frameCodec := r6.codec);
            n := INT#16;
            r6.parser.Append(RxTemp := r6.data, RxCount := n);
            Equal(actual := r6.parser.SkipAhead(frameBytes := INT#5), expected := INT#0);   // not what the codec finds
            Equal(actual := r6.parser.Buffered(), expected := INT#16);
            Equal(actual := r6.parser.SkipAhead(frameBytes := INT#8), expected := INT#0);   // only two such frames
        END_METHOD

        // The sender's clock runs 1 % slow and 4000 s apart: without the drift the "delay" would grow 10 ms a second.
        {Test}
        METHOD PUBLIC the_clock_delay_ignores_offset_and_drift_and_shows_a_late_message
            VAR_TEMP
                i : DINT;
                local : LINT;
                remote : LINT;
                extra : LINT;
                d : LINT;
                worstSteady : LINT;
                lateSeen : LINT;
            END_VAR
            worstSteady := LINT#0;
            lateSeen := LINT#0;
            FOR i := DINT#0 TO DINT#5999 DO                        // 20 ms apart: 120 s
                local := TO_LINT(i) * LINT#20000000;
                extra := LINT#0;
                IF i MOD DINT#10 = DINT#7 THEN
                    extra := LINT#8000000;                          // every tenth message 8 ms late
                END_IF;
                remote := local * LINT#99 / LINT#100 - LINT#4000000000000 - extra;   // stamped before it was late
                d := r7.est.Add(local := local, remote := remote);
                IF i > DINT#2000 THEN
                    IF extra = LINT#0 AND d > worstSteady THEN
                        worstSteady := d;
                    END_IF;
                    IF extra > LINT#0 AND d > lateSeen THEN
                        lateSeen := d;
                    END_IF;
                END_IF;
            END_FOR;
            Equal(actual := worstSteady < LINT#2000000, expected := TRUE);          // under 2 ms
            Equal(actual := lateSeen > LINT#6000000 AND lateSeen < LINT#10000000, expected := TRUE);
            Equal(actual := r7.est.DriftPpm > LREAL#9000.0 AND r7.est.DriftPpm < LREAL#11000.0, expected := TRUE);
        END_METHOD

        {Test}
        METHOD PUBLIC the_clock_delay_restarts_when_the_sender_clock_goes_back
            VAR_TEMP
                d : LINT;
            END_VAR
            d := r8.est.Add(local := LINT#1000000000, remote := LINT#500000000);
            d := r8.est.Add(local := LINT#1020000000, remote := LINT#520000000);
            d := r8.est.Add(local := LINT#1040000000, remote := LINT#10000000);     // the simulator restarted
            Equal(actual := r8.est.Resyncs, expected := UDINT#1);
            Equal(actual := d, expected := LINT#0);
        END_METHOD

        {Test}
        METHOD PUBLIC copy_range_refuses_a_range_outside_the_buffer
            Equal(actual := r9.parser.CopyRange(start := INT#-1, length := INT#4, dest := r9.latest), expected := FALSE);
            Equal(actual := r9.parser.CopyRange(start := INT#16383, length := INT#4, dest := r9.latest), expected := FALSE);
        END_METHOD
    END_CLASS

END_NAMESPACE
