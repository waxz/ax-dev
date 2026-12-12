USING AxDev.Types;          // Status

NAMESPACE AxDev.Logistics

    /// A photo-eye (a parcel sensor): Blocked from its signal (Invert for a
    /// light-on output, which reads FALSE when blocked), optionally after
    /// Debounce_ns of the same reading; Count of parcels (blocked edges),
    /// when it last became blocked and cleared. (The conveyor simulator's
    /// plc_logic.occupied and SensorTrack.)
    ///
    ///   eye.Update(signal := io.sensor_1, now_ns := now);
    ///   IF eye.Rising THEN ... END_IF;
    CLASS PUBLIC FINAL PhotoEye
        VAR PUBLIC
            Invert : BOOL := FALSE;                     // setting (Configure): light-on output
            Debounce_ns : LINT := LINT#0;               // setting (Configure): 0 = none
            Blocked : BOOL := FALSE;
            Rising : BOOL := FALSE;                     // became blocked this scan
            Falling : BOOL := FALSE;                    // cleared this scan
            Count : UDINT := UDINT#0;                   // parcels (rising edges)
            BlockedAt_ns : LINT := LINT#0;              // the last rising edge
            ClearedAt_ns : LINT := LINT#0;              // the last falling edge
        END_VAR
        VAR PRIVATE
            _raw : BOOL := FALSE;                       // the reading being debounced
            _rawSince_ns : LINT := LINT#0;
        END_VAR

        /// Ok, or Invalid (unchanged) for a negative debounce.
        METHOD PUBLIC Configure : Status
            VAR_INPUT
                lightOn : BOOL;
                debounceFor_ns : LINT := LINT#0;
            END_VAR
            IF debounceFor_ns < LINT#0 THEN
                Configure := Status#Invalid;
                RETURN;
            END_IF;
            Invert := lightOn;
            Debounce_ns := debounceFor_ns;
            Configure := Status#Ok;
        END_METHOD

        METHOD PUBLIC Update
            VAR_INPUT
                signal : BOOL;
                now_ns : LINT;
            END_VAR
            VAR_TEMP
                reading : BOOL;
                next : BOOL;
            END_VAR
            reading := signal XOR Invert;
            IF reading <> _raw THEN
                _raw := reading;
                _rawSince_ns := now_ns;
            END_IF;
            next := Blocked;
            IF Debounce_ns <= LINT#0 OR now_ns - _rawSince_ns >= Debounce_ns THEN
                next := _raw;
            END_IF;
            Rising := next AND NOT Blocked;
            Falling := Blocked AND NOT next;
            IF Rising THEN
                Count := Count + UDINT#1;
                BlockedAt_ns := now_ns;
            ELSIF Falling THEN
                ClearedAt_ns := now_ns;
            END_IF;
            Blocked := next;
        END_METHOD

        /// How long it has been blocked (0 when clear).
        METHOD PUBLIC BlockedFor_ns : LINT
            VAR_INPUT
                now_ns : LINT;
            END_VAR
            BlockedFor_ns := LINT#0;
            IF Blocked THEN
                BlockedFor_ns := now_ns - BlockedAt_ns;
            END_IF;
        END_METHOD
    END_CLASS

END_NAMESPACE
