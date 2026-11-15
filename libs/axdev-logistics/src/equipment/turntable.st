USING AxDev.Types;          // EquipmentState, Status

NAMESPACE AxDev.Logistics

    /// A turntable with a belt on it: loads at AutoFrom (its belt runs until a
    /// parcel has been on board LoadedTime_ns), turns to AutoTo, unloads (the
    /// belt runs until the table has been empty EmptyTime_ns) and turns back.
    /// The cycle follows the table's feedback even while stopped; only
    /// Running commands it. (The conveyor simulator's PLC program:
    /// logistics.turntable_auto.)
    ///
    ///   table.Update(inPosition := ..., index := ..., occupied := ..., now_ns := now);
    ///   io.target_index := table.TargetIndex;  io.belt_run := table.RunBelt;
    CLASS PUBLIC FINAL Turntable EXTENDS EquipmentModule
        VAR PUBLIC
            AutoFrom : INT := INT#0;                    // setting (Configure): the loading position
            AutoTo : INT := INT#1;                      // setting (Configure): the unloading position
            LoadedTime_ns : LINT := LINT#300000000;     // on board this long: loaded
            EmptyTime_ns : LINT := LINT#500000000;      // empty this long: unloaded
            TargetIndex : INT := INT#0;                 // output: the position to turn to
            RunBelt : BOOL := FALSE;                    // output: the table's belt
            Cycles : UDINT := UDINT#0;                  // loads carried over
        END_VAR
        VAR PRIVATE
            _target : INT := INT#0;                     // where the cycle wants the table
            _targetSet : BOOL := FALSE;                 // ... once it has chosen
            _on_ns : LINT := LINT#0;
            _off_ns : LINT := LINT#0;
        END_VAR

        /// Ok, or Invalid for a negative position or the same one twice.
        METHOD PUBLIC Configure : Status
            VAR_INPUT
                loadAt : INT;
                unloadAt : INT;
            END_VAR
            IF loadAt < INT#0 OR unloadAt < INT#0 OR loadAt = unloadAt THEN
                Configure := Status#Invalid;
                RETURN;
            END_IF;
            AutoFrom := loadAt;
            AutoTo := unloadAt;
            TargetIndex := loadAt;
            Configure := Status#Ok;
        END_METHOD

        METHOD PUBLIC Update
            VAR_INPUT
                inPosition : BOOL;                      // the table stands at a position
                index : INT;                            // ... this one
                occupied : BOOL;                        // a parcel on the table
                now_ns : LINT;
            END_VAR
            VAR_TEMP
                want : INT;
                run : BOOL;
            END_VAR
            THIS.Tick(now_ns);
            run := FALSE;
            IF NOT inPosition THEN
                IF _targetSet THEN
                    want := _target;
                ELSE
                    want := index;
                END_IF;
            ELSIF index = AutoFrom THEN
                IF occupied THEN
                    _on_ns := _on_ns + _dt_ns;
                ELSE
                    _on_ns := LINT#0;
                END_IF;
                IF _on_ns >= LoadedTime_ns THEN
                    _target := AutoTo;
                    _targetSet := TRUE;
                    _on_ns := LINT#0;
                    want := AutoTo;
                    IF _state = EquipmentState#Running THEN
                        Cycles := Cycles + UDINT#1;             // a load it carried, not one seen while stopped
                    END_IF;
                ELSE
                    want := AutoFrom;
                    run := TRUE;
                END_IF;
            ELSE
                IF NOT occupied THEN
                    _off_ns := _off_ns + _dt_ns;
                ELSE
                    _off_ns := LINT#0;
                END_IF;
                IF _off_ns >= EmptyTime_ns THEN
                    _target := AutoFrom;
                    _targetSet := TRUE;
                    _off_ns := LINT#0;
                    want := AutoFrom;
                ELSE
                    want := index;
                    run := TRUE;
                END_IF;
            END_IF;
            IF _state = EquipmentState#Running THEN
                TargetIndex := want;
            END_IF;
            RunBelt := run AND _state = EquipmentState#Running;
        END_METHOD
    END_CLASS

END_NAMESPACE
