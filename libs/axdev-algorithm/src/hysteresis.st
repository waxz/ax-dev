USING AxDev.Types;         // Status

NAMESPACE AxDev.Algorithm

    /// A switching threshold with hysteresis: on at or above High, off at or
    /// below Low, unchanged in between.
    CLASS FINAL Hysteresis
        VAR PUBLIC
            Low : LREAL := LREAL#0.0;                // setting (Configure)
            High : LREAL := LREAL#1.0;               // setting (Configure)
            Output : BOOL := FALSE;
        END_VAR

        /// Ok, or Invalid (settings unchanged) when low > high.
        METHOD PUBLIC Configure : Status
            VAR_INPUT
                lowLimit : LREAL;                    // not low / high: names are case-insensitive,
                highLimit : LREAL;                   // so those would hide the fields
            END_VAR
            IF NOT (lowLimit <= highLimit) THEN
                Configure := Status#Invalid;
                RETURN;
            END_IF;
            Low := lowLimit;
            High := highLimit;
            Configure := Status#Ok;
        END_METHOD

        METHOD PUBLIC Update : BOOL
            VAR_INPUT
                value : LREAL;
            END_VAR
            IF value >= High THEN
                Output := TRUE;
            ELSIF value <= Low THEN
                Output := FALSE;
            END_IF;
            Update := Output;
        END_METHOD
    END_CLASS

END_NAMESPACE
