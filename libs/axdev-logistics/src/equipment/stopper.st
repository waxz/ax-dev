USING AxDev.Types;          // EquipmentState, Status

NAMESPACE AxDev.Logistics

    TYPE
        StopperPhase : (
            Holding,            // up: holds what arrives for HoldTime_ns
            Releasing           // down for ReleaseTime_ns, then up again
        ) := Holding;
    END_TYPE

    /// A stopper (a pop-up stop on a belt): while Running it holds whatever
    /// arrives for HoldTime_ns, then lowers (Release) for ReleaseTime_ns.
    /// Not running: up, and its timing waits. (The conveyor simulator's
    /// PLC program: machines.stopper_wants_up.)
    ///
    ///   stopper.Update(occupied := io.stopper_1_occupied, now_ns := now);
    ///   io.stopper_1_release := stopper.Release;
    CLASS PUBLIC FINAL Stopper EXTENDS EquipmentModule
        VAR PUBLIC
            HoldTime_ns : LINT := LINT#2000000000;      // setting (Configure)
            ReleaseTime_ns : LINT := LINT#1000000000;   // setting (Configure)
            Release : BOOL := FALSE;                    // output: lowered (lets it pass)
            Phase : StopperPhase := StopperPhase#Holding;
            Released : UDINT := UDINT#0;                // times it lowered
        END_VAR
        VAR PRIVATE
            _t_ns : LINT := LINT#0;                     // in the phase (while running)
        END_VAR

        /// Ok, or Invalid (unchanged) for a negative time.
        METHOD PUBLIC Configure : Status
            VAR_INPUT
                hold_ns : LINT;
                release_ns : LINT;
            END_VAR
            IF hold_ns < LINT#0 OR release_ns < LINT#0 THEN
                Configure := Status#Invalid;
                RETURN;
            END_IF;
            HoldTime_ns := hold_ns;
            ReleaseTime_ns := release_ns;
            Configure := Status#Ok;
        END_METHOD

        METHOD PUBLIC Update
            VAR_INPUT
                occupied : BOOL;                        // something stands at the stopper
                now_ns : LINT;
            END_VAR
            THIS.Tick(now_ns);
            IF _state <> EquipmentState#Running THEN
                Release := FALSE;
                RETURN;
            END_IF;
            _t_ns := _t_ns + _dt_ns;
            CASE Phase OF
                StopperPhase#Holding:
                    IF NOT occupied THEN
                        _t_ns := LINT#0;
                    ELSIF _t_ns >= HoldTime_ns THEN
                        Phase := StopperPhase#Releasing;
                        _t_ns := LINT#0;
                        Released := Released + UDINT#1;
                    END_IF;
                StopperPhase#Releasing:
                    IF _t_ns >= ReleaseTime_ns THEN
                        Phase := StopperPhase#Holding;
                        _t_ns := LINT#0;
                    END_IF;
            END_CASE;
            Release := Phase = StopperPhase#Releasing;
        END_METHOD
    END_CLASS

END_NAMESPACE
