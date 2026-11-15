USING AxDev.Types;          // EquipmentState, IEquipment, Status

NAMESPACE AxDev.Logistics

    /// The life every equipment module shares (PackML-like, AxDev.Types.
    /// EquipmentState): Stopped --Start--> Running --Stop--> Stopped; a fault
    /// (Fault) --> Faulted, which only Reset leaves (to Stopped). A module's
    /// Update calls Tick(now_ns) first: the time of the scan, and the step
    /// since the last one (0 on the first, or if the clock went back).
    ///
    ///   belt.Start();                       // from the line's supervisor
    ///   belt.Update(..., now_ns := now);    // every scan
    ///
    /// A base to extend, not to use alone: each module's Update has its own
    /// inputs, so there is no common ABSTRACT method (which AX requires of an
    /// ABSTRACT class).
    CLASS PUBLIC EquipmentModule IMPLEMENTS IEquipment
        VAR PUBLIC
            StateSince_ns : LINT := LINT#0;     // when the current state was entered
            FaultCode : UINT := UINT#0;         // why it faulted (0: not faulted); an alarm code
            Faults : UDINT := UDINT#0;          // faults so far
        END_VAR
        VAR PROTECTED
            _state : EquipmentState := EquipmentState#Stopped;
            _now_ns : LINT := LINT#0;           // this scan's time (Tick)
            _dt_ns : LINT := LINT#0;            // since the previous scan (Tick)
            _timed : BOOL := FALSE;             // Tick has run once
        END_VAR

        METHOD PUBLIC State : EquipmentState
            State := _state;
        END_METHOD

        METHOD PUBLIC IsRunning : BOOL
            IsRunning := _state = EquipmentState#Running;
        END_METHOD

        /// Running (from Stopped or Held): Ok; Invalid while Faulted (Reset first).
        METHOD PUBLIC Start : Status
            IF _state = EquipmentState#Faulted THEN
                Start := Status#Invalid;
                RETURN;
            END_IF;
            THIS.Enter(EquipmentState#Running);
            Start := Status#Ok;
        END_METHOD

        /// Stopped: Ok; a fault stays (Reset clears it).
        METHOD PUBLIC Stop : Status
            IF _state <> EquipmentState#Faulted THEN
                THIS.Enter(EquipmentState#Stopped);
            END_IF;
            Stop := Status#Ok;
        END_METHOD

        /// Faulted -> Stopped; anything else unchanged. Ok.
        METHOD PUBLIC Reset : Status
            IF _state = EquipmentState#Faulted THEN
                FaultCode := UINT#0;
                THIS.Enter(EquipmentState#Stopped);
            END_IF;
            Reset := Status#Ok;
        END_METHOD

        /// Faulted with an alarm code (the first one is kept until Reset).
        METHOD PUBLIC Fault
            VAR_INPUT
                code : UINT;
            END_VAR
            IF _state <> EquipmentState#Faulted THEN
                FaultCode := code;
                Faults := Faults + UDINT#1;
                THIS.Enter(EquipmentState#Faulted);
            END_IF;
        END_METHOD

        /// How long the module has been in its state (ns), at the last Tick.
        METHOD PUBLIC TimeInState_ns : LINT
            TimeInState_ns := _now_ns - StateSince_ns;
        END_METHOD

        /// The scan's time: call first in Update.
        METHOD PROTECTED Tick
            VAR_INPUT
                now_ns : LINT;
            END_VAR
            _dt_ns := LINT#0;
            IF _timed AND now_ns > _now_ns THEN
                _dt_ns := now_ns - _now_ns;
            END_IF;
            _now_ns := now_ns;
            _timed := TRUE;
        END_METHOD

        METHOD PROTECTED Enter
            VAR_INPUT
                next : EquipmentState;
            END_VAR
            IF next <> _state THEN
                _state := next;
                StateSince_ns := _now_ns;
            END_IF;
        END_METHOD
    END_CLASS

END_NAMESPACE
