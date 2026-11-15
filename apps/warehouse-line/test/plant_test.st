USING AxUnit.Assert;
USING AxDev.Types;
USING AxDev.WarehouseLine;
USING AxDev.WarehouseLine.Plant.Io;

// The plant control on its tag image (the full plant in the simulator's
// physics: tools/test_plant_app.py).
NAMESPACE AxDev.WarehouseLine.Tests

    {TestFixture}
    CLASS PlantControlTest
        VAR
            plant : PlantControl;                   // start_run_and_e_stop only
            sorter : PlantControl;                  // a_read_routes_to_its_diverter only
            frames : PlantFrames;                   // a_frame_of_another_size_is_refused only
            tags : Sim_Tags;
            sortTags : Sim_Tags;
        END_VAR

        // START with nothing pressed (buttons arrive as TRUE = pressed): the
        // line runs, belts at 1 m/s, the inverter belts at 50 Hz, the lamp
        // on; the E-stop pressed: everything stops.
        {Test}
        METHOD PUBLIC start_run_and_e_stop
            tags.estop := FALSE;
            tags.op_panel_stop := FALSE;
            tags.safety_1_ok := TRUE;
            tags.door_1_closed := TRUE;
            plant.Update(tags := tags, now_ns := LINT#0);
            Equal(actual := plant.Line.Running, expected := FALSE);
            tags.op_panel_start := TRUE;
            plant.Update(tags := tags, now_ns := LINT#10000000);
            Equal(actual := plant.Line.Running, expected := TRUE);
            Equal(actual := tags.op_panel_run, expected := TRUE);
            Equal(actual := tags.loop_s_speed, expected := REAL#1.0);
            Equal(actual := tags.tote_curve_directionAngle, expected := REAL#90.0);
            Equal(actual := tags.sorter_run, expected := TRUE);
            Equal(actual := tags.sorter_frequency > REAL#49.99 AND tags.sorter_frequency < REAL#50.01, expected := TRUE);
            Equal(actual := tags.acc_release, expected := TRUE);
            tags.op_panel_start := FALSE;
            tags.estop := TRUE;                                                     // pressed
            plant.Update(tags := tags, now_ns := LINT#20000000);
            Equal(actual := plant.Line.Running, expected := FALSE);
            Equal(actual := tags.loop_s_speed, expected := REAL#0.0);
            Equal(actual := tags.sorter_run, expected := FALSE);
            Equal(actual := tags.op_panel_run, expected := FALSE);
            // START while the E-stop is still pressed: refused, nothing moves
            tags.op_panel_start := TRUE;
            plant.Update(tags := tags, now_ns := LINT#30000000);
            Equal(actual := plant.Line.Running, expected := FALSE);
            Equal(actual := tags.loop_s_speed, expected := REAL#0.0);
            Equal(actual := tags.door_1_lock, expected := FALSE);
            // released, START again: it runs
            tags.op_panel_start := FALSE;
            tags.estop := FALSE;
            plant.Update(tags := tags, now_ns := LINT#40000000);
            tags.op_panel_start := TRUE;
            plant.Update(tags := tags, now_ns := LINT#50000000);
            Equal(actual := plant.Line.Running, expected := TRUE);
            // the guard door opened: stopped; closed again, START is needed
            tags.op_panel_start := FALSE;
            tags.door_1_closed := FALSE;
            plant.Update(tags := tags, now_ns := LINT#60000000);
            Equal(actual := plant.Line.Running, expected := FALSE);
            Equal(actual := plant.StopHeld, expected := TRUE);
            tags.door_1_closed := TRUE;
            plant.Update(tags := tags, now_ns := LINT#70000000);
            Equal(actual := plant.Line.Running, expected := FALSE);
            // the safety relay tripped: START refused
            tags.safety_1_ok := FALSE;
            tags.op_panel_start := TRUE;
            plant.Update(tags := tags, now_ns := LINT#80000000);
            Equal(actual := plant.Line.Running, expected := FALSE);
        END_METHOD

        // A barcode read books code 5001 to destination 2: diverter 2 fires
        // when it is in its zone, diverter 1 doesn't.
        {Test}
        METHOD PUBLIC a_read_routes_to_its_diverter
            sorter.AutoStart := TRUE;
            sortTags.estop := FALSE;
            sortTags.op_panel_stop := FALSE;
            sortTags.safety_1_ok := TRUE;
            sortTags.door_1_closed := TRUE;
            sorter.Update(tags := sortTags, now_ns := LINT#0);
            sortTags.bcr_1_code := UDINT#5001;
            sortTags.bcr_1_destination := BYTE#2;
            sortTags.bcr_1_readCount := UINT#1;
            sorter.Update(tags := sortTags, now_ns := LINT#10000000);
            sortTags.div_1_presentCode := UDINT#5001;
            sortTags.div_2_presentCode := UDINT#5001;
            sorter.Update(tags := sortTags, now_ns := LINT#20000000);
            Equal(actual := sortTags.div_2_divert, expected := TRUE);
            Equal(actual := sortTags.div_1_divert, expected := FALSE);
            Equal(actual := sortTags.div_2_commandSpeed, expected := REAL#1.2);
        END_METHOD

        {Test}
        METHOD PUBLIC a_frame_of_another_size_is_refused
            VAR_TEMP
                payload : ARRAY[0..199] OF BYTE;
            END_VAR
            Equal(actual := frames.TakeInput(payload := payload, length := UDINT#18) = Status#Invalid, expected := TRUE);
            Equal(actual := frames.SizeErrors, expected := UDINT#1);
            Equal(actual := frames.TakeInput(payload := payload, length := UDINT#165) = Status#Ok, expected := TRUE);
            Equal(actual := frames.HaveInput, expected := TRUE);
        END_METHOD
    END_CLASS

END_NAMESPACE
