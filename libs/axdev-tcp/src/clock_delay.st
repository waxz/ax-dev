NAMESPACE AxDev.Communication

    /// How much later than usual a message stamped with the SENDER's clock arrives, without knowing the clocks'
    /// offset and while they run at slightly different rates (a simulator's time is not the PLC's: 1 % apart is
    /// normal). delta = local now - remote stamp = offset + the wire delay; the best (smallest) delta is the
    /// baseline, and what Add returns is delta above it: queueing, waiting for the receive cycle, jitter - never the
    /// wire delay itself (that is half a round trip).
    /// The baseline is the smallest delta of the last completed window of WINDOW samples, followed along the clock
    /// rate difference: the slope between the first and the latest window minimum (once they are SLOPE_SPAN_NS apart).
    /// A remote clock that goes back (a restarted simulator) starts the estimate over (Resyncs).
    CLASS PUBLIC FINAL ClockDelayEstimator
        VAR CONSTANT PUBLIC
            WINDOW : UDINT := UDINT#500;
            SLOPE_SPAN_NS : LINT := LINT#10000000000;       // 10 s between the two minima before the slope is trusted
            ANCHOR_AGE_NS : LINT := LINT#120000000000;      // the first minimum is renewed after 2 min
        END_VAR

        VAR PUBLIC
            Baseline : LINT := LINT#0;                      // local - remote at the best delay now (offset + wire)
            DriftPpm : LREAL := LREAL#0.0;                  // the clocks' rate difference (local runs this much faster)
            Resyncs : UDINT := UDINT#0;
            Ready : BOOL := FALSE;                          // the clock rate is known (about 20 s in): before it, Add's
                                                            // result still contains the drift - ignore it
        END_VAR

        VAR PRIVATE
            _count : UDINT := UDINT#0;
            _curMin : LINT := LINT#0;                       // smallest delta of the window being filled
            _curAt : LINT := LINT#0;                        // ... and the local time it was seen at
            _lastMin : LINT := LINT#0;                      // the last completed window's minimum
            _lastAt : LINT := LINT#0;
            _anchorMin : LINT := LINT#0;                    // the first completed window's minimum
            _anchorAt : LINT := LINT#0;
            _haveLast : BOOL := FALSE;
            _haveAnchor : BOOL := FALSE;
            _prevRemote : LINT := LINT#0;
            _slope : LREAL := LREAL#0.0;                    // delta change per local ns
        END_VAR

        /// One message: local = this PLC's clock now (ns), remote = the sender's stamp (ns). Returns the delay
        /// above the best seen (>= 0; 0 for the first samples).
        METHOD PUBLIC Add : LINT
            VAR_INPUT
                local : LINT;
                remote : LINT;
            END_VAR
            VAR_TEMP
                delta : LINT;
                base : LINT;
            END_VAR
            Add := LINT#0;
            IF _count > UDINT#0 AND remote < _prevRemote THEN
                THIS.Restart();
            END_IF;
            _prevRemote := remote;
            delta := local - remote;
            IF _count = UDINT#0 OR delta < _curMin THEN
                _curMin := delta;
                _curAt := local;
            END_IF;
            _count := _count + UDINT#1;

            IF _haveLast THEN
                base := _lastMin + TO_LINT(_slope * TO_LREAL(local - _lastAt));
            ELSE
                base := _curMin;
            END_IF;
            IF delta < base THEN
                base := delta;                  // below the line: a new best, not a negative delay
            END_IF;
            Baseline := base;
            IF delta > base THEN
                Add := delta - base;
            END_IF;

            IF _count MOD WINDOW = UDINT#0 THEN
                _lastMin := _curMin;
                _lastAt := _curAt;
                _haveLast := TRUE;
                IF NOT _haveAnchor OR _lastAt - _anchorAt > ANCHOR_AGE_NS THEN
                    _anchorMin := _lastMin;
                    _anchorAt := _lastAt;
                    _haveAnchor := TRUE;
                ELSIF _lastAt - _anchorAt >= SLOPE_SPAN_NS THEN
                    _slope := TO_LREAL(_lastMin - _anchorMin) / TO_LREAL(_lastAt - _anchorAt);
                    DriftPpm := _slope * LREAL#1000000.0;
                    Ready := TRUE;
                END_IF;
                _count := UDINT#0;
                _curMin := delta;
                _curAt := local;
            END_IF;
        END_METHOD

        METHOD PUBLIC Restart
            Resyncs := Resyncs + UDINT#1;
            _count := UDINT#0;
            _haveLast := FALSE;
            _haveAnchor := FALSE;
            _slope := LREAL#0.0;
            DriftPpm := LREAL#0.0;
            Ready := FALSE;
        END_METHOD
    END_CLASS

END_NAMESPACE
