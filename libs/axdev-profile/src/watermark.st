NAMESPACE AxDev.Profile

    /// The current value of something that fills and empties (a queue's
    /// length, a table's count) and the highest it reached.
    CLASS FINAL Watermark
        VAR PUBLIC
            Current : DINT := DINT#0;
            HighWater : DINT := DINT#0;
        END_VAR

        METHOD PUBLIC Update
            VAR_INPUT
                value : DINT;
            END_VAR
            Current := value;
            IF value > HighWater THEN
                HighWater := value;
            END_IF;
        END_METHOD

        METHOD PUBLIC Reset
            HighWater := Current;
        END_METHOD
    END_CLASS

END_NAMESPACE
