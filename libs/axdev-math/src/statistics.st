USING System.Math;

NAMESPACE AxDev.Math

    /// Running statistics of a stream of values, O(1) per value and no
    /// stored samples: count, mean, variance (Welford's method), min, max.
    CLASS FINAL RunningStats
        VAR PUBLIC
            Count : UDINT := UDINT#0;
            Rejected : UDINT := UDINT#0;       // values not finite (NaN, infinity): ignored
            Mean : LREAL := LREAL#0.0;
            Min : LREAL := LREAL#0.0;
            Max : LREAL := LREAL#0.0;
        END_VAR
        VAR PRIVATE
            _m2 : LREAL := LREAL#0.0;          // sum of squared deviations from the mean
        END_VAR

        METHOD PUBLIC Add
            VAR_INPUT
                x : LREAL;
            END_VAR
            VAR_TEMP
                delta : LREAL;
            END_VAR
            IF NOT IsValid(x) THEN                 // it would poison Mean and the variance until Reset
                Rejected := Rejected + UDINT#1;
                RETURN;
            END_IF;
            Count := Count + UDINT#1;
            IF Count = UDINT#1 THEN
                Min := x;
                Max := x;
            ELSE
                Min := MIN(Min, x);
                Max := MAX(Max, x);
            END_IF;
            delta := x - Mean;
            Mean := Mean + delta / TO_LREAL(Count);
            _m2 := _m2 + delta * (x - Mean);
        END_METHOD

        /// The sample variance (n - 1); 0 below two values.
        METHOD PUBLIC Variance : LREAL
            IF Count < UDINT#2 THEN
                Variance := LREAL#0.0;
            ELSE
                Variance := _m2 / TO_LREAL(Count - UDINT#1);
            END_IF;
        END_METHOD

        METHOD PUBLIC StdDev : LREAL
            StdDev := SQRT(THIS.Variance());
        END_METHOD

        METHOD PUBLIC Reset
            Count := UDINT#0;
            Mean := LREAL#0.0;
            Min := LREAL#0.0;
            Max := LREAL#0.0;
            _m2 := LREAL#0.0;
            Rejected := UDINT#0;
        END_METHOD
    END_CLASS

END_NAMESPACE
