// The link heartbeat (the layout's LinkWatchdog). The TCP session itself is libs/axdev-fieldbus's FieldbusClient.
NAMESPACE AxDev.Tests.PlantDemo

    /// The link's heartbeat, both ways (the layout's LinkWatchdog): Update
    /// once a scan counts ours up (Out: to the simulator's plcHeartbeat - the
    /// simulator stops our commands when it stands still) and watches the
    /// simulator's (its simHeartbeat, +1 every simulation step): PeerAlive
    /// while it moved within Timeout_ns. It stands still while the simulation
    /// is paused or stalls, even though frames keep coming: the plant is not
    /// moving then, and the line holds instead of timing jams on it.
    CLASS PUBLIC FINAL SimHeartbeat
        VAR PUBLIC
            Timeout_ns : LINT := LINT#500000000;        // 0.5 s: the simulation steps every 4 ms
            Out : UINT := UINT#0;                       // our heartbeat, +1 a scan (wraps)
            PeerAlive : BOOL := FALSE;                  // the simulator's moved within Timeout_ns
            Stalls : UDINT := UDINT#0;                  // how often it stood still
        END_VAR
        VAR PRIVATE
            _last : UINT := UINT#0;
            _since_ns : LINT := LINT#0;
            _seen : BOOL := FALSE;
        END_VAR

        METHOD PUBLIC Update : BOOL
            VAR_INPUT
                now_ns : LINT;
                peer : UINT;                            // the simulator's heartbeat, this scan
            END_VAR
            VAR_TEMP
                alive : BOOL;
            END_VAR
            Out := Out + UINT#1;
            IF NOT _seen OR peer <> _last THEN
                _seen := TRUE;
                _last := peer;
                _since_ns := now_ns;
            END_IF;
            alive := _seen AND now_ns - _since_ns <= Timeout_ns;
            IF PeerAlive AND NOT alive THEN
                Stalls := Stalls + UDINT#1;
            END_IF;
            PeerAlive := alive;
            Update := alive;
        END_METHOD
    END_CLASS

END_NAMESPACE
