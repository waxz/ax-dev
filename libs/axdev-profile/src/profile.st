USING AxDev.Math;

// AxDev.Profile - performance measured on the PLC: how long sections of a
// program take, how regular the task's cycle is, how full queues get. Every
// call is O(1). Time comes in as now_ns, from one clock read per scan
// (AxDev.Schedule.HighResClock on the PLC, a ManualClock in tests).
NAMESPACE AxDev.Profile

    /// The time of up to CAPACITY sections (0 .. CAPACITY-1): Begin(id, now)
    /// ... End(id, now). Per section: last, min, max, mean, count, a histogram
    /// and how often it exceeded its budget.
    ///
    /// Histogram buckets (upper bounds): < 0.1 ms, < 0.25, < 0.5, < 1, < 2,
    /// < 5, < 10 ms, and longer; bucket b of section s is Histogram[s * BUCKETS + b].
    CLASS FINAL SectionProfiler
        VAR CONSTANT PUBLIC
            CAPACITY : INT := INT#16;                     // sections; change here to resize
            BUCKETS : INT := 8;
        END_VAR
        VAR PUBLIC
            Last_ns : ARRAY[0..CAPACITY - 1] OF LINT;
            Budget_ns : ARRAY[0..CAPACITY - 1] OF LINT;   // setting: per section, 0 = no budget
            OverBudget : ARRAY[0..CAPACITY - 1] OF UDINT;
            Histogram : ARRAY[0..CAPACITY * BUCKETS - 1] OF UDINT;
            Unmatched : UDINT := UDINT#0;                 // End without Begin, or an id out of range
            Reentered : UDINT := UDINT#0;                 // Begin on a section already begun (restarted)
            BadTimes : UDINT := UDINT#0;                  // End before Begin in time (clock went back): not recorded
        END_VAR
        VAR PRIVATE
            _begin_ns : ARRAY[0..CAPACITY - 1] OF LINT;
            _open : ARRAY[0..CAPACITY - 1] OF BOOL;
            _stats : ARRAY[0..CAPACITY - 1] OF RunningStats;  // in ns: Runs, Mean_ns, Max_ns
            // The upper limits of the histogram's buckets but the last
            // (BUCKETS - 1 of them, rising); the last bucket takes the rest.
            _limits_ns : ARRAY[0..BUCKETS - 2] OF LINT := [LINT#100000, LINT#250000, LINT#500000, LINT#1000000,
                                                           LINT#2000000, LINT#5000000, LINT#10000000];
        END_VAR

        /// Section id's statistics: how many runs, their mean and longest (ns).
        /// 0 for an id out of range.
        METHOD PUBLIC Runs : UDINT
            VAR_INPUT
                id : INT;
            END_VAR
            Runs := UDINT#0;
            IF id >= INT#0 AND id < CAPACITY THEN
                Runs := _stats[id].Count;
            END_IF;
        END_METHOD

        METHOD PUBLIC Mean_ns : LREAL
            VAR_INPUT
                id : INT;
            END_VAR
            Mean_ns := LREAL#0.0;
            IF id >= INT#0 AND id < CAPACITY THEN
                Mean_ns := _stats[id].Mean;
            END_IF;
        END_METHOD

        METHOD PUBLIC Max_ns : LREAL
            VAR_INPUT
                id : INT;
            END_VAR
            Max_ns := LREAL#0.0;
            IF id >= INT#0 AND id < CAPACITY THEN
                Max_ns := _stats[id].Max;
            END_IF;
        END_METHOD

        METHOD PUBLIC Begin
            VAR_INPUT
                id : INT;
                now_ns : LINT;
            END_VAR
            IF id < INT#0 OR id >= CAPACITY THEN
                Unmatched := Unmatched + UDINT#1;
                RETURN;
            END_IF;
            IF _open[id] THEN
                Reentered := Reentered + UDINT#1;
            END_IF;
            _begin_ns[id] := now_ns;
            _open[id] := TRUE;
        END_METHOD

        /// Ends section id: its duration (ns), or -1 when it was not begun.
        METHOD PUBLIC End : LINT
            VAR_INPUT
                id : INT;
                now_ns : LINT;
            END_VAR
            VAR_TEMP
                d : LINT;
            END_VAR
            End := LINT#-1;
            IF id < INT#0 OR id >= CAPACITY THEN
                Unmatched := Unmatched + UDINT#1;
                RETURN;
            END_IF;
            IF NOT _open[id] THEN
                Unmatched := Unmatched + UDINT#1;
                RETURN;
            END_IF;
            _open[id] := FALSE;
            d := now_ns - _begin_ns[id];
            IF d < LINT#0 THEN
                BadTimes := BadTimes + UDINT#1;
                RETURN;
            END_IF;
            Last_ns[id] := d;
            _stats[id].Add(TO_LREAL(d));
            Histogram[id * BUCKETS + THIS.Bucket(d)] := Histogram[id * BUCKETS + THIS.Bucket(d)] + UDINT#1;
            IF Budget_ns[id] > LINT#0 AND d > Budget_ns[id] THEN
                OverBudget[id] := OverBudget[id] + UDINT#1;
            END_IF;
            End := d;
        END_METHOD

        /// The histogram bucket of a duration: the first whose limit it is
        /// under, else the last. O(BUCKETS).
        METHOD PRIVATE Bucket : INT
            VAR_INPUT
                d_ns : LINT;
            END_VAR
            VAR_TEMP
                i : INT;
            END_VAR
            Bucket := BUCKETS - INT#1;
            FOR i := INT#0 TO BUCKETS - INT#2 DO
                IF d_ns < _limits_ns[i] THEN
                    Bucket := i;
                    RETURN;
                END_IF;
            END_FOR;
        END_METHOD

        METHOD PUBLIC Reset
            VAR_TEMP
                i : INT;
            END_VAR
            FOR i := INT#0 TO CAPACITY - INT#1 DO
                Last_ns[i] := LINT#0;
                OverBudget[i] := UDINT#0;
                _stats[i].Reset();
                _open[i] := FALSE;
            END_FOR;
            FOR i := INT#0 TO CAPACITY * BUCKETS - INT#1 DO
                Histogram[i] := UDINT#0;
            END_FOR;
            Unmatched := UDINT#0;
            Reentered := UDINT#0;
            BadTimes := UDINT#0;
        END_METHOD
    END_CLASS

END_NAMESPACE
