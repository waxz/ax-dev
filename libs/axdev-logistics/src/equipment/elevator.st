USING AxDev.Types;          // EquipmentState, Status

NAMESPACE AxDev.Logistics

    TYPE
        ElevatorPhase : (
            Loading,            // at AutoFrom: the platform belt runs until a part is on board
            Unloading           // at AutoTo: the belt runs until the platform is empty
        ) := Loading;
    END_TYPE

    /// An elevator with a belt on its platform: loads at AutoFrom (a part on
    /// board LoadedTime_ns), lifts to AutoTo, unloads (empty for
    /// EmptyTime_ns) and goes back. The cycle follows the feedback even while
    /// stopped; only Running commands the level and the belt. (The conveyor
    /// simulator's PLC program: machines.elevator_auto.)
    ///
    ///   lift.Update(atLevel := ..., level := ..., occupied := ..., now_ns := now);
    ///   io.target_level := lift.TargetLevel;  io.belt_run := lift.RunBelt;
    CLASS PUBLIC FINAL Elevator EXTENDS EquipmentModule
        VAR PUBLIC
            AutoFrom : INT := INT#0;                    // setting (Configure): the loading level
            AutoTo : INT := INT#1;                      // setting (Configure): the unloading level
            LoadedTime_ns : LINT := LINT#500000000;
            EmptyTime_ns : LINT := LINT#500000000;
            TargetLevel : INT := INT#0;                 // output
            RunBelt : BOOL := FALSE;                    // output: the platform belt
            Phase : ElevatorPhase := ElevatorPhase#Loading;
            Trips : UDINT := UDINT#0;                   // loads lifted
        END_VAR
        VAR PRIVATE
            _on_ns : LINT := LINT#0;                    // a part on board
            _empty_ns : LINT := LINT#0;                 // the platform empty (unloading)
        END_VAR

        /// Ok, or Invalid for a negative level or the same one twice.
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
            TargetLevel := loadAt;
            Configure := Status#Ok;
        END_METHOD

        METHOD PUBLIC Update
            VAR_INPUT
                atLevel : BOOL;                         // the platform stands at a level
                level : INT;                            // ... this one
                occupied : BOOL;                        // a part on the platform
                now_ns : LINT;
            END_VAR
            VAR_TEMP
                want : INT;
                run : BOOL;
            END_VAR
            THIS.Tick(now_ns);
            IF occupied AND atLevel THEN
                _on_ns := _on_ns + _dt_ns;
            ELSE
                _on_ns := LINT#0;
            END_IF;

            run := FALSE;
            want := TargetLevel;
            IF atLevel THEN
                CASE Phase OF
                    ElevatorPhase#Loading:
                        IF level <> AutoFrom THEN
                            want := AutoFrom;
                        ELSIF _on_ns >= LoadedTime_ns THEN
                            Phase := ElevatorPhase#Unloading;
                            _empty_ns := LINT#0;
                            Trips := Trips + UDINT#1;
                            want := AutoTo;
                        ELSE
                            want := AutoFrom;
                            run := TRUE;
                        END_IF;
                    ElevatorPhase#Unloading:
                        IF level <> AutoTo THEN
                            want := AutoTo;
                        ELSE
                            IF occupied THEN
                                _empty_ns := LINT#0;
                            ELSE
                                _empty_ns := _empty_ns + _dt_ns;
                            END_IF;
                            IF _empty_ns >= EmptyTime_ns THEN
                                Phase := ElevatorPhase#Loading;
                                want := AutoFrom;
                            ELSE
                                want := AutoTo;
                                run := TRUE;
                            END_IF;
                        END_IF;
                END_CASE;
            END_IF;
            IF _state = EquipmentState#Running THEN
                TargetLevel := want;
                RunBelt := run;
            ELSE
                RunBelt := FALSE;
            END_IF;
        END_METHOD
    END_CLASS

END_NAMESPACE
