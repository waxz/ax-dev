USING AxDev.Types;                  // Status
USING AxDev.Logistics;              // equipment, routing, ConveyorLine
USING AxDev.SimExchange;            // AnyBeamBlocked (a banner's beams)
USING AxDev.WarehouseLine.Plant.Io; // Sim_Tags (generated from complete_plant.json)

NAMESPACE AxDev.WarehouseLine

    /// The plant of complete_plant.json, on its tag image (Sim_Tags: the
    /// PLC tags of the layout, %I / %Q). Whatever fills the tags - the
    /// simulator's frames (PlantLine), or the I/O of a real PLC - this is the
    /// control: one line under the operator panel, its belts, the sorter
    /// (scanners -> route book -> diverters), the pallet loop (stoppers,
    /// robot, elevator, transfers), the turntable, the tote line.
    ///
    /// It does what the conveyor simulator's own PLC program does for this
    /// layout (plc_logic.DeliveryController and the device programs), with
    /// two deliberate differences: the panel's STOP and both RESETs act
    /// (the simulator's program gives only one button each role), and the
    /// line is one ConveyorLine (the per-line rules of its LineController).
    ///
    ///   plant.Configure();                          // once
    ///   plant.Update(tags := tags, now_ns := now);  // every scan
    CLASS PUBLIC FINAL PlantControl
        VAR CONSTANT PUBLIC
            // The belts, in the order of _belts (and of the output frame).
            LOOP_S : INT := INT#0;
            LOOP_E : INT := INT#1;
            LOOP_N : INT := INT#2;
            LOOP_W : INT := INT#3;
            FEED : INT := INT#4;
            LOW : INT := INT#5;
            LIFT : INT := INT#6;                // the elevator's platform belt
            HIGH : INT := INT#7;
            UNDER : INT := INT#8;
            INFEED : INT := INT#9;              // in Hz
            ACC_1 : INT := INT#10;
            ACC_2 : INT := INT#11;
            ACC_3 : INT := INT#12;
            SCAN : INT := INT#13;
            SORTER : INT := INT#14;             // in Hz
            BRANCH_1 : INT := INT#15;
            BRANCH_2 : INT := INT#16;
            BRANCH_3 : INT := INT#17;
            TT_BELT : INT := INT#18;            // the turntable's belt
            REJECT : INT := INT#19;
            TOTE_IN : INT := INT#20;
            TOTE_CURVE : INT := INT#21;
            TOTE_UP : INT := INT#22;
            TOTE_TURN : INT := INT#23;
            TOTE_OUT : INT := INT#24;
            BELTS : INT := INT#25;
            // The line's photo-eyes (ConveyorLine eyes).
            EYE_HIGH : INT := INT#0;
            EYE_PICK : INT := INT#1;            // the robot's pick sensor: parts wait there
            EYE_BANNER : INT := INT#2;
            EYE_CURTAIN : INT := INT#3;
            EYE_TOTE : INT := INT#4;            // the tote line's end: deliveries
            EYES : INT := INT#5;
        END_VAR
        VAR PUBLIC
            Line : ConveyorLine;
            Routes : RouteBook;
            Dws : BarcodeScanner;
            Bcr : BarcodeScanner;
            Rfid : BarcodeScanner;
            Divert1 : Diverter;
            Divert2 : Diverter;
            Divert3 : Diverter;
            FeedStop : Stopper;
            LoadStop : Stopper;
            Robot : RobotCell;
            Lift1 : Elevator;
            Table : Turntable;
            TransferSE : PalletTransfer;
            TransferNE : PalletTransfer;
            TransferNW : PalletTransfer;
            TransferSW : PalletTransfer;
            Configured : BOOL := FALSE;
            ConfigureErrors : UDINT := UDINT#0;     // Configure found a part refusing its settings
            AutoStart : BOOL := FALSE;      // setting: START pressed once, on the first scan without STOP held (unattended simulation runs)
            StopHeld : BOOL := FALSE;       // STOP held this scan: E-stop, STOP, the safety relay not OK, the guard door open
            Delivered : UDINT := UDINT#0;   // totes out (EYE_TOTE edges)
            Scans : UDINT := UDINT#0;
        END_VAR
        VAR PRIVATE
            _belts : ARRAY[0..BELTS - 1] OF BeltDrive;
            _eyes : ARRAY[0..EYES - 1] OF BOOL;
            _autoStarted : BOOL := FALSE;
        END_VAR

        /// The layout's settings (complete_plant.json), once: Ok, or Invalid
        /// when a part refused its settings (counted; the plant then stays idle).
        METHOD PUBLIC Configure : Status
            VAR_TEMP
                i : INT;
                ok : BOOL;
            END_VAR
            IF Configured THEN
                Configure := Status#Ok;
                RETURN;
            END_IF;
            ok := TRUE;
            FOR i := INT#0 TO BELTS - INT#1 DO
                ok := ok AND IsOk(_belts[i].Configure(designSpeed := REAL#1.0));   // the layout's 0: 1 m/s
            END_FOR;
            // infeed and sorter take Hz: 1450 rpm at 50 Hz, the gear for
            // 1 m/s at 50 Hz, a 100 mm drum (AxDev.Math.LinearScalePerHz_mps): 0.02 m/s per Hz
            ok := ok AND IsOk(_belts[INFEED].ConfigureFrequency(mpsPerHz := REAL#0.02));
            ok := ok AND IsOk(_belts[SORTER].ConfigureFrequency(mpsPerHz := REAL#0.02));

            ok := ok AND IsOk(Line.Configure(jamLimit_ns := LINT#5000000000));
            Line.Waiting[EYE_PICK] := TRUE;

            ok := ok AND IsOk(Dws.Configure(book := Routes));
            ok := ok AND IsOk(Bcr.Configure(book := Routes));
            ok := ok AND IsOk(Rfid.Configure(book := Routes));
            ok := ok AND IsOk(Divert1.Configure(branch := UINT#1, speed := REAL#1.0, book := Routes));
            ok := ok AND IsOk(Divert2.Configure(branch := UINT#2, speed := REAL#1.2, book := Routes));
            ok := ok AND IsOk(Divert3.Configure(branch := UINT#3, speed := REAL#1.0, book := Routes));

            ok := ok AND IsOk(FeedStop.Configure(hold_ns := LINT#60000000000, release_ns := LINT#1000000000));
            ok := ok AND IsOk(LoadStop.Configure(hold_ns := LINT#6000000000, release_ns := LINT#1500000000));
            ok := ok AND IsOk(Lift1.Configure(loadAt := INT#0, unloadAt := INT#1));
            ok := ok AND IsOk(Table.Configure(loadAt := INT#0, unloadAt := INT#1));
            // Every part must take its settings; otherwise the plant stays
            // unconfigured and Update does nothing (S1).
            IF NOT ok THEN
                ConfigureErrors := ConfigureErrors + UDINT#1;
                Configure := Status#Invalid;
                RETURN;
            END_IF;
            Configured := TRUE;
            Configure := Status#Ok;
        END_METHOD

        /// One scan on the tag image: inputs read, outputs written.
        METHOD PUBLIC Update
            VAR_IN_OUT
                tags : Sim_Tags;
            END_VAR
            VAR_INPUT
                now_ns : LINT;
            END_VAR
            VAR_TEMP
                i : INT;
                moving : BOOL;
                error : BOOL;
            END_VAR
            IF NOT Configured THEN
                IF THIS.Configure() <> Status#Ok THEN
                    RETURN;                         // nothing runs on refused settings; outputs stay as they are (off)
                END_IF;
            END_IF;

            // The line: its eyes, then the panel (each button TRUE while
            // pressed). No drive feedback in this image.
            _eyes[EYE_HIGH] := tags.s_high;
            _eyes[EYE_PICK] := tags.s_pick;
            _eyes[EYE_BANNER] := AnyBeamBlocked(beams := tags.banner_1);
            _eyes[EYE_CURTAIN] := AnyBeamBlocked(beams := tags.curtain_1);
            _eyes[EYE_TOTE] := tags.s_tote;
            Line.Sense(eyes := _eyes, eyeCount := EYES, driveFault := FALSE, now_ns := now_ns);
            // STOP held (a level, it wins over START): the E-stop or the
            // panel's STOP pressed, the safety relay not OK (tripped), or the
            // guard door open. The safety function itself is the relay's;
            // this only keeps the line from running (or restarting) while the
            // circuit is open. Every button arrives as its final state (TRUE =
            // pressed): how it is wired (NO / NC) is the simulator's detail.
            StopHeld := tags.estop OR tags.op_panel_stop OR NOT tags.safety_1_ok OR NOT tags.door_1_closed;
            Line.Command(start := tags.op_panel_start OR (AutoStart AND NOT _autoStarted AND NOT StopHeld),
                         stop := StopHeld,
                         reset := tags.reset OR tags.op_panel_reset);
            IF AutoStart AND NOT StopHeld THEN
                _autoStarted := TRUE;
            END_IF;
            Delivered := Line.Counts[EYE_TOTE];
            moving := Line.Moving();
            error := Line.Jammed OR Line.Faulted;

            // Equipment runs while the line moves.
            THIS.Run(moving);

            // Belts: the line's, except the platform belts, which their machines run.
            FOR i := INT#0 TO BELTS - INT#1 DO
                IF i <> LIFT AND i <> TT_BELT THEN
                    IF moving THEN
                        _belts[i].Start();
                    ELSE
                        _belts[i].Stop();
                    END_IF;
                END_IF;
            END_FOR;

            // Sorting: reads book destinations, diverters fire on them.
            Dws.Update(code := tags.dws_1_code, target := TO_UINT(tags.dws_1_destination),
                       readCount := TO_UDINT(tags.dws_1_readCount), now_ns := now_ns);
            Bcr.Update(code := tags.bcr_1_code, target := TO_UINT(tags.bcr_1_destination),
                       readCount := TO_UDINT(tags.bcr_1_readCount), now_ns := now_ns);
            Rfid.Update(code := tags.rfid_1_code, target := TO_UINT(tags.rfid_1_destination),
                        readCount := TO_UDINT(tags.rfid_1_readCount), now_ns := now_ns);
            Divert1.Update(presentCode := tags.div_1_presentCode, now_ns := now_ns);
            Divert2.Update(presentCode := tags.div_2_presentCode, now_ns := now_ns);
            Divert3.Update(presentCode := tags.div_3_presentCode, now_ns := now_ns);

            // The pallet loop and the turntable.
            FeedStop.Update(occupied := tags.st_feed_occupied, now_ns := now_ns);
            LoadStop.Update(occupied := tags.st_load_occupied, now_ns := now_ns);
            Robot.Update(ready := tags.robot_1_ready, partAtPick := tags.s_pick, placeReady := tags.robot_1_placeReady,
                         robotFault := tags.robot_1_fault, resetRequest := Line.ResetPulse, now_ns := now_ns);
            Lift1.Update(atLevel := tags.lift_1_atLevel, level := TO_INT(tags.lift_1_level),
                         occupied := tags.lift_1_occupied, now_ns := now_ns);
            Table.Update(inPosition := tags.tt_1_inPosition, index := TO_INT(tags.tt_1_index),
                         occupied := tags.tt_1_occupied, now_ns := now_ns);
            TransferSE.Update(centered := tags.rat_se_centered, present := tags.rat_se_present, now_ns := now_ns);
            TransferNE.Update(centered := tags.rat_ne_centered, present := tags.rat_ne_present, now_ns := now_ns);
            TransferNW.Update(centered := tags.rat_nw_centered, present := tags.rat_nw_present, now_ns := now_ns);
            TransferSW.Update(centered := tags.rat_sw_centered, present := tags.rat_sw_present, now_ns := now_ns);

            // Platform belts follow their machines.
            IF Lift1.RunBelt THEN
                _belts[LIFT].Start();
            ELSE
                _belts[LIFT].Stop();
            END_IF;
            IF Table.RunBelt THEN
                _belts[TT_BELT].Start();
            ELSE
                _belts[TT_BELT].Stop();
            END_IF;
            FOR i := INT#0 TO BELTS - INT#1 DO
                _belts[i].Update(driveFault := FALSE, now_ns := now_ns);
            END_FOR;

            THIS.WriteOutputs(tags := tags, moving := moving, error := error);
            Scans := Scans + UDINT#1;
        END_METHOD

        /// Start or stop every machine with the line.
        METHOD PRIVATE Run
            VAR_INPUT
                moving : BOOL;
            END_VAR
            IF moving THEN
                Divert1.Start(); Divert2.Start(); Divert3.Start();
                FeedStop.Start(); LoadStop.Start(); Robot.Start(); Lift1.Start(); Table.Start();
                TransferSE.Start(); TransferNE.Start(); TransferNW.Start(); TransferSW.Start();
            ELSE
                Divert1.Stop(); Divert2.Stop(); Divert3.Stop();
                FeedStop.Stop(); LoadStop.Stop(); Robot.Stop(); Lift1.Stop(); Table.Stop();
                TransferSE.Stop(); TransferNE.Stop(); TransferNW.Stop(); TransferSW.Stop();
            END_IF;
        END_METHOD

        METHOD PRIVATE WriteOutputs
            VAR_IN_OUT
                tags : Sim_Tags;
            END_VAR
            VAR_INPUT
                moving : BOOL;
                error : BOOL;
            END_VAR
            // the panel
            tags.op_panel_run := moving;
            tags.op_panel_fault := error;
            tags.op_panel_horn := FALSE;

            // belts (speed: signed m/s; the angles are the layout's)
            tags.loop_s_speed := _belts[LOOP_S].Speed_mps;      tags.loop_s_directionAngle := REAL#0.0;
            tags.loop_e_speed := _belts[LOOP_E].Speed_mps;      tags.loop_e_directionAngle := REAL#0.0;
            tags.loop_n_speed := _belts[LOOP_N].Speed_mps;      tags.loop_n_directionAngle := REAL#0.0;
            tags.loop_w_speed := _belts[LOOP_W].Speed_mps;      tags.loop_w_directionAngle := REAL#0.0;
            tags.feed_speed := _belts[FEED].Speed_mps;          tags.feed_directionAngle := REAL#0.0;
            tags.low_speed := _belts[LOW].Speed_mps;            tags.low_directionAngle := REAL#0.0;
            tags.lift_speed := _belts[LIFT].Speed_mps;          tags.lift_directionAngle := REAL#0.0;
            tags.high_speed := _belts[HIGH].Speed_mps;          tags.high_directionAngle := REAL#0.0;
            tags.under_speed := _belts[UNDER].Speed_mps;        tags.under_directionAngle := REAL#0.0;
            tags.acc_1_speed := _belts[ACC_1].Speed_mps;        tags.acc_1_directionAngle := REAL#0.0;
            tags.acc_2_speed := _belts[ACC_2].Speed_mps;        tags.acc_2_directionAngle := REAL#0.0;
            tags.acc_3_speed := _belts[ACC_3].Speed_mps;        tags.acc_3_directionAngle := REAL#0.0;
            tags.scan_speed := _belts[SCAN].Speed_mps;          tags.scan_directionAngle := REAL#0.0;
            tags.branch_1_speed := _belts[BRANCH_1].Speed_mps;  tags.branch_1_directionAngle := REAL#0.0;
            tags.branch_2_speed := _belts[BRANCH_2].Speed_mps;  tags.branch_2_directionAngle := REAL#0.0;
            tags.branch_3_speed := _belts[BRANCH_3].Speed_mps;  tags.branch_3_directionAngle := REAL#0.0;
            tags.tt_belt_speed := _belts[TT_BELT].Speed_mps;    tags.tt_belt_directionAngle := REAL#0.0;
            tags.reject_speed := _belts[REJECT].Speed_mps;      tags.reject_directionAngle := REAL#0.0;
            tags.tote_in_speed := _belts[TOTE_IN].Speed_mps;    tags.tote_in_directionAngle := REAL#0.0;
            tags.tote_curve_speed := _belts[TOTE_CURVE].Speed_mps;  tags.tote_curve_directionAngle := REAL#90.0;
            tags.tote_up_speed := _belts[TOTE_UP].Speed_mps;    tags.tote_up_directionAngle := REAL#0.0;
            tags.tote_turn_speed := _belts[TOTE_TURN].Speed_mps;    tags.tote_turn_directionAngle := REAL#-90.0;
            tags.tote_out_speed := _belts[TOTE_OUT].Speed_mps;  tags.tote_out_directionAngle := REAL#0.0;
            // the inverter belts (Hz)
            tags.infeed_run := _belts[INFEED].Run;
            tags.infeed_reverse := _belts[INFEED].Reverse;
            tags.infeed_frequency := _belts[INFEED].Frequency_Hz;
            tags.sorter_run := _belts[SORTER].Run;
            tags.sorter_reverse := _belts[SORTER].Reverse;
            tags.sorter_frequency := _belts[SORTER].Frequency_Hz;

            // sorting
            tags.div_1_divert := Divert1.Divert;
            tags.div_1_commandSpeed := Divert1.CommandSpeed;
            tags.div_1_commandAngle := Divert1.CommandAngle;
            tags.div_2_divert := Divert2.Divert;
            tags.div_2_commandSpeed := Divert2.CommandSpeed;
            tags.div_2_commandAngle := Divert2.CommandAngle;
            tags.div_3_divert := Divert3.Divert;
            tags.div_3_commandSpeed := Divert3.CommandSpeed;
            tags.div_3_commandAngle := Divert3.CommandAngle;
            tags.tt_1_targetIndex := TO_BYTE(Table.TargetIndex);

            // the pallet loop
            tags.st_feed_release := FeedStop.Release;
            tags.st_load_release := LoadStop.Release;
            tags.robot_1_start := Robot.StartCycle;
            tags.robot_1_enable := Robot.Enable;
            tags.robot_1_faultReset := Robot.FaultReset;
            tags.robot_1_hold := Robot.Hold;
            tags.robot_1_gripperClose := FALSE;
            tags.robot_1_program := TO_BYTE(Robot.ProgramNumber);
            tags.robot_1_speedOverride := BYTE#100;             // the layout's
            tags.robot_1_targetX := REAL#0.0;
            tags.robot_1_targetY := REAL#0.0;
            tags.robot_1_targetZ := REAL#1.2;
            tags.robot_1_targetYaw := REAL#0.0;
            tags.lift_1_targetLevel := TO_BYTE(Lift1.TargetLevel);
            tags.rat_se_transfer := TransferSE.Lift;
            tags.rat_ne_transfer := TransferNE.Lift;
            tags.rat_nw_transfer := TransferNW.Lift;
            tags.rat_sw_transfer := TransferSW.Lift;

            // the rest of the plant (the simulator's device programs)
            tags.acc_release := moving;                         // released while the line runs
            tags.door_1_lock := moving;                         // locked while it runs
            tags.safety_1_reset := Line.ResetPulse;
            tags.chute_1_empty := FALSE;                        // these chutes empty themselves
            tags.chute_2_empty := FALSE;
            tags.chute_3_empty := FALSE;
        END_METHOD
    END_CLASS

END_NAMESPACE
