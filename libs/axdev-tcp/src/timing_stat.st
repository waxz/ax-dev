NAMESPACE AxDev.Communication

    /// A duration (or any LINT) measured many times: last, smallest, largest, count and mean since the last Reset.
    /// Samples are nanoseconds by convention (the library takes its time as `now_ns : LINT`, from any monotonic clock:
    /// HighResClock.NowNs() in axdev-schedule); nothing here reads a clock. Constant time and memory: the sum is a LINT
    /// (292 years of nanoseconds), so Mean is exact and never drifts. A negative sample (a clock that went back) is
    /// counted in Rejected and otherwise ignored.
    CLASS PUBLIC FINAL TimingStat
        VAR PUBLIC
            Last : LINT := LINT#0;
            Min : LINT := LINT#0;           // valid when Count > 0
            Max : LINT := LINT#0;
            Count : UDINT := UDINT#0;
            Rejected : UDINT := UDINT#0;
            Sum : LINT := LINT#0;
        END_VAR

        METHOD PUBLIC Add
            VAR_INPUT
                sample : LINT;
            END_VAR
            IF sample < LINT#0 THEN
                Rejected := Rejected + UDINT#1;
                RETURN;
            END_IF;
            Last := sample;
            IF Count = UDINT#0 OR sample < Min THEN
                Min := sample;
            END_IF;
            IF Count = UDINT#0 OR sample > Max THEN
                Max := sample;
            END_IF;
            IF Count = UDINT#16#FFFFFFFF OR Sum > LINT#9000000000000000000 - sample THEN
                // about to overflow (never in practice): start the window over, keeping this sample
                Sum := LINT#0;
                Count := UDINT#0;
                Min := sample;
                Max := sample;
            END_IF;
            Sum := Sum + sample;
            Count := Count + UDINT#1;
        END_METHOD

        /// The mean of the samples (0 without any).
        METHOD PUBLIC Mean : LINT
            IF Count = UDINT#0 THEN
                Mean := LINT#0;
            ELSE
                Mean := Sum / TO_LINT(Count);
            END_IF;
        END_METHOD

        METHOD PUBLIC Reset
            Last := LINT#0;
            Min := LINT#0;
            Max := LINT#0;
            Count := UDINT#0;
            Sum := LINT#0;
        END_METHOD
    END_CLASS

END_NAMESPACE
