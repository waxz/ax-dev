USING AxDev.WarehouseLine;

// The warehouse line on one S7-1500: station 1 on its PROFINET I/O image
// (Machine), and the plant of complete_plant.json from the conveyor
// simulator (PlantLine), each in a 10 ms task. The fast (2 ms) and slow
// (100 ms) tasks of docs/architecture-plan.md section 5.4 are still to come.
CONFIGURATION PLC_1
    TASK Main_machine(Interval := T#10ms, Priority := 1);
    PROGRAM P1 WITH Main_machine : Machine;
    // The plant of complete_plant.json, from the conveyor simulator over TCP
    // (PlantLine; its control is PlantControl on the plant's tag image).
    TASK Line_task(Interval := T#10ms, Priority := 2);
    PROGRAM P2 WITH Line_task : PlantLine;

    VAR_GLOBAL
        // The station's I/O image: filled from the PROFINET process image on
        // the PLC, or from the simulator's frames (names kept for monitor/*.mon).
        MI_staion_1 : AxDev.WarehouseLine.Io.Station_1_Input;
        MO_staion_1 : AxDev.WarehouseLine.Io.Station_1_Output;
        // TRUE while the E-stop circuit is healthy. Wire it to the safety
        // relay's status contact (PROFINET input) - it is not in the I/O
        // image yet. FALSE, the default, holds every station in E-stop, so
        // a missing signal fails safe. This is a status for the control
        // logic only: the safety function itself stays in the safety relay.
        EStopOk : BOOL := FALSE;
    END_VAR
END_CONFIGURATION
