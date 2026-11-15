USING AxDev.Types;          // Status, EquipmentState, IEquipment

NAMESPACE AxDev.Logistics

    /// Carriers (any IEquipment) started and stopped together: one panel, one
    /// safety circuit (design conveyor-network.md, section 8). STOP is a level
    /// that wins (S2); START and RESET act on their rising edges; a fault in a
    /// member stops the zone, and only a new START runs it again (S3); RESET
    /// never restarts.
    CLASS PUBLIC FINAL Zone
        VAR CONSTANT PUBLIC
            ZONE_CAPACITY : INT := INT#32;
        END_VAR
        VAR PUBLIC
            Count : INT := INT#0;
            Running : BOOL := FALSE;                    // the permit for its members
            Faulted : BOOL := FALSE;                    // a member is faulted
            Starts : UDINT := UDINT#0;
            Stops : UDINT := UDINT#0;
            Refused : UDINT := UDINT#0;                 // START refused (STOP held, a member faulted), or Add refused
        END_VAR
        VAR PRIVATE
            _members : ARRAY[0..ZONE_CAPACITY - 1] OF IEquipment;
            _startWas : BOOL := FALSE;
            _resetWas : BOOL := FALSE;
        END_VAR

        /// Ok; Full; Invalid (NULL).
        METHOD PUBLIC Add : Status
            VAR_INPUT
                member : IEquipment;
            END_VAR
            IF member = NULL THEN
                Refused := Refused + UDINT#1;
                Add := Status#Invalid;
                RETURN;
            END_IF;
            IF Count >= ZONE_CAPACITY THEN
                Refused := Refused + UDINT#1;
                Add := Status#Full;
                RETURN;
            END_IF;
            _members[Count] := member;
            Count := Count + INT#1;
            Add := Status#Ok;
        END_METHOD

        /// Every scan, with the buttons' final states (TRUE = pressed) and
        /// the safety circuit (safetyOk FALSE holds the zone stopped, like STOP).
        METHOD PUBLIC Command
            VAR_INPUT
                start : BOOL;
                stop : BOOL;
                reset : BOOL;
                safetyOk : BOOL := TRUE;
            END_VAR
            VAR_TEMP
                i : INT;
                halt : BOOL;
            END_VAR
            Faulted := FALSE;
            FOR i := INT#0 TO Count - INT#1 DO
                IF _members[i].State() = EquipmentState#Faulted THEN
                    Faulted := TRUE;
                END_IF;
            END_FOR;
            halt := stop OR NOT safetyOk OR Faulted;
            IF halt THEN
                IF Running THEN
                    Stops := Stops + UDINT#1;
                END_IF;
                Running := FALSE;
                FOR i := INT#0 TO Count - INT#1 DO
                    _members[i].Stop();
                END_FOR;
            END_IF;
            IF reset AND NOT _resetWas THEN
                FOR i := INT#0 TO Count - INT#1 DO
                    _members[i].Reset();
                END_FOR;
            END_IF;
            IF start AND NOT _startWas THEN
                IF halt THEN
                    Refused := Refused + UDINT#1;
                ELSIF NOT Running THEN
                    Running := TRUE;
                    Starts := Starts + UDINT#1;
                    FOR i := INT#0 TO Count - INT#1 DO
                        _members[i].Start();
                    END_FOR;
                END_IF;
            END_IF;
            _startWas := start;
            _resetWas := reset;
        END_METHOD
    END_CLASS

    /// An operator panel: its buttons (inputs, the final state: TRUE =
    /// pressed; NO / NC is the I/O layer's detail) and its lamps and buzzer
    /// (outputs). Placement is where it stands, for the plant view.
    ///
    ///   zone.Command(start := panel.StartButton, stop := panel.StopButton, reset := panel.ResetButton);
    ///   panel.Update(running := zone.Running, faulted := zone.Faulted, now_ns := now);
    CLASS PUBLIC FINAL ControlPanel
        VAR PUBLIC
            Placement : Point3;                         // setting: where it stands in the plant
            BlinkPeriod_ns : LINT := LINT#500000000;    // setting: the fault lamp's blink, 0.5 s
            // inputs
            StartButton : BOOL := FALSE;
            StopButton : BOOL := FALSE;
            ResetButton : BOOL := FALSE;
            // outputs
            RunLamp : BOOL := FALSE;                    // on while the zone runs
            FaultLamp : BOOL := FALSE;                  // blinks while a member is faulted
            Buzzer : BOOL := FALSE;                     // on from a fault until RESET is pressed
        END_VAR
        VAR PRIVATE
            _acknowledged : BOOL := FALSE;
        END_VAR

        /// Every scan, after the zone.
        METHOD PUBLIC Update
            VAR_INPUT
                running : BOOL;
                faulted : BOOL;
                now_ns : LINT;
            END_VAR
            RunLamp := running;
            IF NOT faulted THEN
                _acknowledged := FALSE;
            ELSIF ResetButton THEN
                _acknowledged := TRUE;
            END_IF;
            FaultLamp := faulted AND BlinkPeriod_ns > LINT#0
                         AND (now_ns MOD BlinkPeriod_ns) < BlinkPeriod_ns / LINT#2;
            Buzzer := faulted AND NOT _acknowledged;
        END_METHOD
    END_CLASS

END_NAMESPACE
