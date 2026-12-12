USING System.Math;

NAMESPACE AxDev.Algorithm

    /// The mean of the last CAPACITY values (fewer at the start). O(1) per value.
    CLASS FINAL MovingAverage
        VAR CONSTANT PUBLIC
            CAPACITY : INT := 16;                    // the window: change here to resize
        END_VAR
        VAR PUBLIC
            Count : INT := INT#0;
            Value : LREAL := LREAL#0.0;
            Rejected : UDINT := UDINT#0;             // values not finite (NaN, infinity): ignored
        END_VAR
        VAR PRIVATE
            _samples : ARRAY[0..CAPACITY - 1] OF LREAL;
            _next : INT := INT#0;
            _sum : LREAL := LREAL#0.0;
        END_VAR

        /// A non-finite x is ignored (counted): it would poison the sum. The
        /// running sum is recomputed once per window, so rounding can't build
        /// up (O(CAPACITY) once every CAPACITY values).
        METHOD PUBLIC Update : LREAL
            VAR_INPUT
                x : LREAL;
            END_VAR
            VAR_TEMP
                i : INT;
            END_VAR
            IF NOT IsValid(x) THEN
                Rejected := Rejected + UDINT#1;
                Update := Value;
                RETURN;
            END_IF;
            IF Count = CAPACITY THEN
                _sum := _sum - _samples[_next];
            ELSE
                Count := Count + INT#1;
            END_IF;
            _samples[_next] := x;
            _sum := _sum + x;
            _next := (_next + INT#1) MOD CAPACITY;
            IF _next = INT#0 THEN
                _sum := LREAL#0.0;
                FOR i := INT#0 TO Count - INT#1 DO
                    _sum := _sum + _samples[i];
                END_FOR;
            END_IF;
            Value := _sum / TO_LREAL(Count);
            Update := Value;
        END_METHOD

        METHOD PUBLIC Reset
            Count := INT#0;
            _next := INT#0;
            _sum := LREAL#0.0;
            Value := LREAL#0.0;
        END_METHOD
    END_CLASS

END_NAMESPACE
