USING AxDev.Types;          // EquipmentState

NAMESPACE AxDev.Logistics

    /// A pick-and-place robot driven by its own controller: the PLC enables
    /// it, selects program 1, and starts a cycle when a part waits at the
    /// pick point and the place point is ready; a robot fault is reset with
    /// the line's reset. (The conveyor simulator's PLC program:
    /// plc_logic._robot.)
    ///
    ///   arm.Update(ready := ..., partAtPick := pickEye.Blocked, placeReady := ...,
    ///              robotFault := ..., resetRequest := line.ResetPulse, now_ns := now);
    CLASS PUBLIC FINAL RobotCell EXTENDS EquipmentModule
        VAR PUBLIC
            ProgramNumber : INT := INT#1;               // setting: the program it runs (PROGRAM is a keyword)
            Enable : BOOL := TRUE;                      // output: FALSE while the module is Faulted
            Hold : BOOL := TRUE;                        // output: pause the program while not Running (S1)
            StartCycle : BOOL := FALSE;                 // output
            FaultReset : BOOL := FALSE;                 // output
            Cycles : UDINT := UDINT#0;                  // starts given (rising edges)
        END_VAR

        METHOD PUBLIC Update
            VAR_INPUT
                ready : BOOL;                           // the robot is idle and able
                partAtPick : BOOL;                      // a part waits at the pick point
                placeReady : BOOL;                      // there is somewhere to put it
                robotFault : BOOL;                      // the robot reports a fault
                resetRequest : BOOL;                    // the line's reset (one scan)
                now_ns : LINT;
            END_VAR
            VAR_TEMP
                go : BOOL;
            END_VAR
            THIS.Tick(now_ns);
            Enable := _state <> EquipmentState#Faulted;
            Hold := _state <> EquipmentState#Running;
            go := _state = EquipmentState#Running AND ready AND partAtPick AND placeReady;
            IF go AND NOT StartCycle THEN
                Cycles := Cycles + UDINT#1;
            END_IF;
            StartCycle := go;
            FaultReset := robotFault AND resetRequest;
        END_METHOD
    END_CLASS

END_NAMESPACE
