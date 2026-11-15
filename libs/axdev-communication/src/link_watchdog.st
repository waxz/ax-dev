USING AxDev.Types;          // Status

NAMESPACE AxDev.Communication

    /// Is the link alive: connected, at least one message since, and the last
    /// one no older than Timeout_ns. Once per scan:
    ///
    ///   ok := watchdog.Update(connected := client.IsConnected, received := newInput, now_ns := now);
    CLASS FINAL LinkWatchdog
        VAR PUBLIC
            Timeout_ns : LINT := LINT#1000000000;   // setting (Configure): 1 s
            LinkOk : BOOL := FALSE;
            Messages : UDINT := UDINT#0;            // scans with a message
            Drops : UDINT := UDINT#0;               // LinkOk went FALSE (silence or disconnect)
            LastSeen_ns : LINT := LINT#0;           // the last message's now_ns
        END_VAR
        VAR PRIVATE
            _seen : BOOL := FALSE;                  // a message since connecting
        END_VAR

        /// Ok, or Invalid (unchanged) for a timeout <= 0.
        METHOD PUBLIC Configure : Status
            VAR_INPUT
                limit_ns : LINT;                    // not timeout_ns: names are case-insensitive
            END_VAR
            IF limit_ns <= LINT#0 THEN
                Configure := Status#Invalid;
                RETURN;
            END_IF;
            Timeout_ns := limit_ns;
            Configure := Status#Ok;
        END_METHOD

        METHOD PUBLIC Update : BOOL
            VAR_INPUT
                connected : BOOL;
                received : BOOL;                    // a message arrived this scan (not a field's name)
                now_ns : LINT;
            END_VAR
            VAR_TEMP
                ok : BOOL;
            END_VAR
            IF NOT connected THEN
                _seen := FALSE;                     // a new connection must show a message first
            ELSIF received THEN
                _seen := TRUE;
                LastSeen_ns := now_ns;
                Messages := Messages + UDINT#1;
            END_IF;
            ok := connected AND _seen AND now_ns - LastSeen_ns <= Timeout_ns;
            IF LinkOk AND NOT ok THEN
                Drops := Drops + UDINT#1;
            END_IF;
            LinkOk := ok;
            Update := ok;
        END_METHOD
    END_CLASS

END_NAMESPACE
