USING AxUnit.Assert;
USING AxDev.Types;
USING AxDev.Logistics;
USING System.Math;          // ABS

// The equipment modules, routing and the line (phase 4). These run on the
// compiler (apax test); tools/test_logistics_equipment.py runs the same
// classes in lockstep with the conveyor simulator's PLC program as well.
NAMESPACE AxDev.Logistics.Tests

    {TestFixture}
    CLASS EquipmentTest
        VAR
            stopper : Stopper;                      // stopper_holds_then_releases only
            life : Stopper;                         // start_fault_reset only
            belt : BeltDrive;                       // belt_drive_ramps only
            back : BeltDrive;                       // belt_drive_ramps only
            eye : PhotoEye;                         // photo_eye_invert_and_debounce only
            table : Turntable;                      // turntable_cycle only
            lift : Elevator;                        // elevator_cycle only
            xfer : PalletTransfer;                  // transfer_and_chute only
            chute : Chute;                          // transfer_and_chute only
            arm : RobotCell;                        // robot_holds_while_stopped only
        END_VAR

        // IEquipment: Start, a fault, Start refused, Reset, Start.
        {Test}
        METHOD PUBLIC start_fault_reset
            Equal(actual := life.State() = EquipmentState#Stopped, expected := TRUE);
            Equal(actual := life.Start() = Status#Ok, expected := TRUE);
            life.Update(occupied := FALSE, now_ns := LINT#100);
            Equal(actual := life.IsRunning(), expected := TRUE);
            life.Fault(code := UINT#4711);
            Equal(actual := life.State() = EquipmentState#Faulted, expected := TRUE);
            Equal(actual := life.StateSince_ns, expected := LINT#100);
            Equal(actual := life.Start() = Status#Invalid, expected := TRUE);
            life.Stop();
            Equal(actual := life.State() = EquipmentState#Faulted, expected := TRUE);   // Stop keeps a fault
            life.Reset();
            Equal(actual := life.State() = EquipmentState#Stopped, expected := TRUE);
            Equal(actual := life.FaultCode, expected := UINT#0);
            Equal(actual := life.Start() = Status#Ok, expected := TRUE);
            Equal(actual := life.Faults, expected := UDINT#1);
        END_METHOD

        // Holds 2 s, lowers 1 s, up again; not running: up.
        {Test}
        METHOD PUBLIC stopper_holds_then_releases
            stopper.Start();
            stopper.Update(occupied := TRUE, now_ns := LINT#0);
            stopper.Update(occupied := TRUE, now_ns := LINT#1900000000);
            Equal(actual := stopper.Release, expected := FALSE);
            stopper.Update(occupied := TRUE, now_ns := LINT#2000000000);
            Equal(actual := stopper.Release, expected := TRUE);
            stopper.Update(occupied := FALSE, now_ns := LINT#2900000000);
            Equal(actual := stopper.Release, expected := TRUE);
            stopper.Update(occupied := FALSE, now_ns := LINT#3000000000);
            Equal(actual := stopper.Release, expected := FALSE);
            Equal(actual := stopper.Released, expected := UDINT#1);
            stopper.Stop();
            stopper.Update(occupied := TRUE, now_ns := LINT#9000000000);
            Equal(actual := stopper.Release, expected := FALSE);
            Equal(actual := stopper.Configure(hold_ns := LINT#-1, release_ns := LINT#0) = Status#Invalid, expected := TRUE);
        END_METHOD

        // 2 m/s^2 to 1 m/s: 0.5 m/s after 0.25 s, 1 m/s after 0.5 s; a
        // reverse belt: negative speed, VFD reverse.
        {Test}
        METHOD PUBLIC belt_drive_ramps
            Equal(actual := belt.Configure(designSpeed := REAL#1.0, accel := REAL#2.0) = Status#Ok, expected := TRUE);
            belt.Start();
            belt.Update(driveFault := FALSE, now_ns := LINT#0);
            belt.Update(driveFault := FALSE, now_ns := LINT#250000000);
            Equal(actual := belt.Speed_mps, expected := REAL#0.5);
            Equal(actual := belt.Run, expected := TRUE);
            belt.Update(driveFault := FALSE, now_ns := LINT#600000000);
            Equal(actual := belt.Speed_mps, expected := REAL#1.0);
            belt.Stop();
            belt.Update(driveFault := TRUE, now_ns := LINT#850000000);
            Equal(actual := belt.Speed_mps, expected := REAL#0.5);
            Equal(actual := belt.Run, expected := FALSE);
            Equal(actual := belt.FaultInput, expected := TRUE);

            back.Configure(designSpeed := REAL#-0.8);
            back.Start();
            back.Update(driveFault := FALSE, now_ns := LINT#0);
            Equal(actual := back.Speed_mps, expected := REAL#-0.8);
            Equal(actual := back.Reverse, expected := TRUE);
            Equal(actual := back.Magnitude_mps, expected := REAL#0.8);
            Equal(actual := back.Configure(designSpeed := REAL#1.0, accel := REAL#-1.0) = Status#Invalid, expected := TRUE);
            // an inverter: 0.8 m/s at 0.02 m/s per Hz = 40 Hz
            Equal(actual := back.ConfigureFrequency(mpsPerHz := REAL#0.02) = Status#Ok, expected := TRUE);
            Equal(actual := ABS(back.Frequency_Hz - REAL#40.0) < REAL#0.001, expected := TRUE);
            Equal(actual := back.ConfigureFrequency(mpsPerHz := REAL#0.0) = Status#Invalid, expected := TRUE);
        END_METHOD

        // A light-on eye reads FALSE when blocked; 20 ms debounce ignores a
        // 10 ms flicker; edges counted.
        {Test}
        METHOD PUBLIC photo_eye_invert_and_debounce
            eye.Configure(lightOn := TRUE, debounceFor_ns := LINT#20000000);
            eye.Update(signal := TRUE, now_ns := LINT#0);
            Equal(actual := eye.Blocked, expected := FALSE);
            eye.Update(signal := FALSE, now_ns := LINT#10000000);              // blocked ...
            eye.Update(signal := TRUE, now_ns := LINT#20000000);               // ... for 10 ms only
            Equal(actual := eye.Count, expected := UDINT#0);
            eye.Update(signal := FALSE, now_ns := LINT#30000000);
            eye.Update(signal := FALSE, now_ns := LINT#50000000);
            Equal(actual := eye.Blocked, expected := TRUE);
            Equal(actual := eye.Rising, expected := TRUE);
            Equal(actual := eye.Count, expected := UDINT#1);
            Equal(actual := eye.BlockedFor_ns(LINT#80000000), expected := LINT#30000000);
        END_METHOD

        // Loads at 0 (belt runs), loaded after 0.3 s: turn to 2; there,
        // unloads, empty 0.5 s: back to 0.
        {Test}
        METHOD PUBLIC turntable_cycle
            Equal(actual := table.Configure(loadAt := INT#0, unloadAt := INT#0) = Status#Invalid, expected := TRUE);
            table.Configure(loadAt := INT#0, unloadAt := INT#2);
            table.Start();
            table.Update(inPosition := TRUE, index := INT#0, occupied := FALSE, now_ns := LINT#0);
            Equal(actual := table.RunBelt, expected := TRUE);
            table.Update(inPosition := TRUE, index := INT#0, occupied := TRUE, now_ns := LINT#100000000);
            table.Update(inPosition := TRUE, index := INT#0, occupied := TRUE, now_ns := LINT#400000000);
            Equal(actual := table.TargetIndex, expected := INT#2);
            Equal(actual := table.RunBelt, expected := FALSE);
            table.Update(inPosition := FALSE, index := INT#0, occupied := TRUE, now_ns := LINT#500000000);
            Equal(actual := table.TargetIndex, expected := INT#2);                 // turning
            table.Update(inPosition := TRUE, index := INT#2, occupied := TRUE, now_ns := LINT#900000000);
            Equal(actual := table.RunBelt, expected := TRUE);                      // unloading
            table.Update(inPosition := TRUE, index := INT#2, occupied := FALSE, now_ns := LINT#1000000000);
            table.Update(inPosition := TRUE, index := INT#2, occupied := FALSE, now_ns := LINT#1500000000);
            Equal(actual := table.TargetIndex, expected := INT#0);
            Equal(actual := table.Cycles, expected := UDINT#1);
        END_METHOD

        // Loads at level 0 (0.5 s on board), lifts to 1, unloads, back.
        {Test}
        METHOD PUBLIC elevator_cycle
            lift.Configure(loadAt := INT#0, unloadAt := INT#1);
            lift.Start();
            lift.Update(atLevel := TRUE, level := INT#0, occupied := TRUE, now_ns := LINT#0);
            Equal(actual := lift.RunBelt, expected := TRUE);
            lift.Update(atLevel := TRUE, level := INT#0, occupied := TRUE, now_ns := LINT#500000000);
            Equal(actual := lift.TargetLevel, expected := INT#1);
            Equal(actual := lift.Phase = ElevatorPhase#Unloading, expected := TRUE);
            lift.Update(atLevel := TRUE, level := INT#1, occupied := TRUE, now_ns := LINT#2000000000);
            Equal(actual := lift.RunBelt, expected := TRUE);
            lift.Update(atLevel := TRUE, level := INT#1, occupied := FALSE, now_ns := LINT#2100000000);
            lift.Update(atLevel := TRUE, level := INT#1, occupied := FALSE, now_ns := LINT#2600000000);
            Equal(actual := lift.TargetLevel, expected := INT#0);
            Equal(actual := lift.Trips, expected := UDINT#1);
        END_METHOD

        {Test}
        METHOD PUBLIC transfer_and_chute
            xfer.Start();
            xfer.Update(centered := FALSE, present := TRUE, now_ns := LINT#0);
            Equal(actual := xfer.Lift, expected := FALSE);
            xfer.Update(centered := TRUE, present := TRUE, now_ns := LINT#10);
            xfer.Update(centered := FALSE, present := TRUE, now_ns := LINT#20);
            Equal(actual := xfer.Lift, expected := TRUE);                          // until it has left
            xfer.Update(centered := FALSE, present := FALSE, now_ns := LINT#30);
            Equal(actual := xfer.Lift, expected := FALSE);
            Equal(actual := xfer.Transfers, expected := UDINT#1);

            chute.Update(full := TRUE, now_ns := LINT#0);
            chute.Update(full := TRUE, now_ns := LINT#4900000000);
            Equal(actual := chute.Empty, expected := FALSE);
            chute.Update(full := TRUE, now_ns := LINT#5000000000);
            Equal(actual := chute.Empty, expected := TRUE);
        END_METHOD

        // The robot holds while not running, and is disabled when faulted.
        {Test}
        METHOD PUBLIC robot_holds_while_stopped
            arm.Update(ready := TRUE, partAtPick := TRUE, placeReady := TRUE, robotFault := FALSE,
                       resetRequest := FALSE, now_ns := LINT#0);
            Equal(actual := arm.Hold, expected := TRUE);
            Equal(actual := arm.StartCycle, expected := FALSE);
            Equal(actual := arm.Enable, expected := TRUE);
            arm.Start();
            arm.Update(ready := TRUE, partAtPick := TRUE, placeReady := TRUE, robotFault := FALSE,
                       resetRequest := FALSE, now_ns := LINT#10);
            Equal(actual := arm.Hold, expected := FALSE);
            Equal(actual := arm.StartCycle, expected := TRUE);
            arm.Fault(code := UINT#7);
            arm.Update(ready := TRUE, partAtPick := TRUE, placeReady := TRUE, robotFault := TRUE,
                       resetRequest := FALSE, now_ns := LINT#20);
            Equal(actual := arm.Enable, expected := FALSE);
            Equal(actual := arm.StartCycle, expected := FALSE);
        END_METHOD

    END_CLASS

    {TestFixture}
    CLASS RoutingTest
        VAR
            book : RouteBook;
            scan : BarcodeScanner;
            d2 : Diverter;
            d3 : Diverter;
            none : IRouteBook;                      // never assigned: NULL
            small : RouteBook;                      // the_oldest_code_is_forgotten only
        END_VAR

        // A read books code 501 to 2: diverter 2 fires for it, 3 doesn't;
        // an unknown code is counted once.
        {Test}
        METHOD PUBLIC read_then_divert
            VAR_TEMP
                target : UINT;
            END_VAR
            Equal(actual := scan.Configure(book := none) = Status#Invalid, expected := TRUE);
            scan.Configure(book := book);
            d2.Configure(branch := UINT#2, speed := REAL#1.2, book := book);
            d3.Configure(branch := UINT#3, speed := REAL#1.2, book := book);
            d2.Start();
            d3.Start();
            scan.Update(code := UDINT#501, target := UINT#2, readCount := UDINT#0, now_ns := LINT#0);
            Equal(actual := book.Count(), expected := DINT#0);                     // count 0: no read yet
            scan.Update(code := UDINT#501, target := UINT#2, readCount := UDINT#1, now_ns := LINT#10);
            scan.Update(code := UDINT#501, target := UINT#2, readCount := UDINT#1, now_ns := LINT#20);
            Equal(actual := scan.Reads, expected := UDINT#1);
            Equal(actual := book.DestinationOf(code := UDINT#501, target => target) = Status#Ok, expected := TRUE);
            Equal(actual := target, expected := UINT#2);
            d2.Update(presentCode := UDINT#501, now_ns := LINT#30);
            d3.Update(presentCode := UDINT#501, now_ns := LINT#30);
            Equal(actual := d2.Divert, expected := TRUE);
            Equal(actual := d3.Divert, expected := FALSE);
            Equal(actual := d2.CommandSpeed, expected := REAL#1.2);
            d2.Update(presentCode := UDINT#777, now_ns := LINT#40);
            d2.Update(presentCode := UDINT#777, now_ns := LINT#50);
            Equal(actual := d2.Unknown, expected := UDINT#1);
            Equal(actual := d2.Divert, expected := FALSE);
            d2.Stop();
            d2.Update(presentCode := UDINT#501, now_ns := LINT#60);
            Equal(actual := d2.Divert, expected := FALSE);                        // stopped: never fires
            Equal(actual := d2.CommandSpeed, expected := REAL#0.0);               // and its wheels are still
            Equal(actual := book.Learn(code := UDINT#0, target := UINT#1) = Status#Invalid, expected := TRUE);
        END_METHOD

        // Beyond its 1024 codes the book forgets the oldest; an update keeps
        // a code's place.
        {Test}
        METHOD PUBLIC the_oldest_code_is_forgotten
            VAR_TEMP
                code : UDINT;
                target : UINT;
            END_VAR
            FOR code := UDINT#1 TO UDINT#1026 DO
                small.Learn(code := code, target := UINT#1);
            END_FOR;
            Equal(actual := small.Count(), expected := DINT#1024);
            Equal(actual := small.Forgotten, expected := UDINT#2);
            Equal(actual := small.DestinationOf(code := UDINT#1, target => target) = Status#NotFound, expected := TRUE);
            Equal(actual := small.DestinationOf(code := UDINT#3, target => target) = Status#Ok, expected := TRUE);
            Equal(actual := small.DestinationOf(code := UDINT#1026, target => target) = Status#Ok, expected := TRUE);
        END_METHOD
    END_CLASS

    {TestFixture}
    CLASS ConveyorLineTest
        VAR
            line : ConveyorLine;                    // jam_until_reset_with_the_eye_clear only
            held : ConveyorLine;                    // start_is_refused_while_stop_is_held only
            main : ConveyorLine;                    // feeder_holds_at_the_merge only
            feeder : ConveyorLine;                  // feeder_holds_at_the_merge only
            eyes : ARRAY[0..1] OF BOOL;
            mainEyes : ARRAY[0..1] OF BOOL;
            feedEyes : ARRAY[0..1] OF BOOL;
            odd : ConveyorLine;                     // bad_counts_and_time_going_back only
        END_VAR

        // Eye 1 blocked > 1 s while moving: a jam, which stops the line; RESET
        // with it still blocked doesn't clear it; with it clear, it does, but
        // only START runs the line again (S3).
        {Test}
        METHOD PUBLIC jam_until_reset_with_the_eye_clear
            line.Configure(jamLimit_ns := LINT#1000000000);
            line.Sense(eyes := eyes, eyeCount := INT#2, driveFault := FALSE, now_ns := LINT#0);
            line.Command(start := TRUE, stop := FALSE, reset := FALSE);
            Equal(actual := line.Moving(), expected := TRUE);
            eyes[1] := TRUE;
            line.Sense(eyes := eyes, eyeCount := INT#2, driveFault := FALSE, now_ns := LINT#100000000);
            line.Sense(eyes := eyes, eyeCount := INT#2, driveFault := FALSE, now_ns := LINT#1200000000);
            Equal(actual := line.Jammed, expected := TRUE);
            Equal(actual := line.JamEye, expected := INT#1);
            Equal(actual := line.Moving(), expected := FALSE);
            line.Command(start := FALSE, stop := FALSE, reset := TRUE);
            Equal(actual := line.Jammed, expected := TRUE);                        // still blocked
            eyes[1] := FALSE;
            line.Sense(eyes := eyes, eyeCount := INT#2, driveFault := FALSE, now_ns := LINT#1300000000);
            line.Command(start := FALSE, stop := FALSE, reset := FALSE);
            line.Command(start := FALSE, stop := FALSE, reset := TRUE);
            Equal(actual := line.Jammed, expected := FALSE);
            Equal(actual := line.ResetPulse, expected := TRUE);
            Equal(actual := line.Moving(), expected := FALSE);                     // a jam stopped it: no restart on RESET
            line.Command(start := TRUE, stop := FALSE, reset := FALSE);
            Equal(actual := line.Moving(), expected := TRUE);                      // START runs it again
            line.Command(start := FALSE, stop := FALSE, reset := FALSE);           // released
            // a drive fault stops it; START refused until it clears
            line.Sense(eyes := eyes, eyeCount := INT#2, driveFault := TRUE, now_ns := LINT#1400000000);
            Equal(actual := line.Running, expected := FALSE);
            line.Command(start := TRUE, stop := FALSE, reset := FALSE);
            Equal(actual := line.Running, expected := FALSE);
            Equal(actual := line.Refused, expected := UDINT#1);
            Equal(actual := line.Counts[1], expected := UDINT#1);
        END_METHOD

        // STOP (an E-stop's status, a lost link) is a level: while held, START
        // is refused and the line can't run; released, START runs it.
        {Test}
        METHOD PUBLIC start_is_refused_while_stop_is_held
            held.Configure(jamLimit_ns := LINT#1000000000);
            held.Command(start := FALSE, stop := TRUE, reset := FALSE);
            held.Command(start := TRUE, stop := TRUE, reset := FALSE);
            Equal(actual := held.Running, expected := FALSE);
            Equal(actual := held.Moving(), expected := FALSE);
            Equal(actual := held.Refused, expected := UDINT#1);
            held.Command(start := FALSE, stop := FALSE, reset := FALSE);
            held.Command(start := TRUE, stop := FALSE, reset := FALSE);
            Equal(actual := held.Running, expected := TRUE);
            held.Command(start := TRUE, stop := TRUE, reset := FALSE);           // pressed while running
            Equal(actual := held.Running, expected := FALSE);
        END_METHOD

        // A feeder starts only with the main line running; it holds at its
        // end eye while the main line's merge eye is busy, and releases.
        {Test}
        METHOD PUBLIC feeder_holds_at_the_merge
            main.Configure(jamLimit_ns := LINT#5000000000);
            feeder.Configure(jamLimit_ns := LINT#5000000000, feeder := TRUE);
            feeder.Command(start := TRUE, stop := FALSE, reset := FALSE, feedsRunning := main.Running);
            Equal(actual := feeder.Running, expected := FALSE);                   // main line stopped
            main.Command(start := TRUE, stop := FALSE, reset := FALSE);
            feeder.Command(start := FALSE, stop := FALSE, reset := FALSE, feedsRunning := main.Running);
            feeder.Command(start := TRUE, stop := FALSE, reset := FALSE, feedsRunning := main.Running);
            Equal(actual := feeder.Running, expected := TRUE);
            feeder.Merge(feedsMoving := main.Moving(), atMerge := TRUE, mergeBusy := TRUE);
            Equal(actual := feeder.Holding, expected := TRUE);
            Equal(actual := feeder.Yields, expected := UDINT#1);
            feeder.Merge(feedsMoving := main.Moving(), atMerge := FALSE, mergeBusy := TRUE);
            Equal(actual := feeder.Holding, expected := TRUE);                     // latched
            feeder.Merge(feedsMoving := main.Moving(), atMerge := FALSE, mergeBusy := FALSE);
            Equal(actual := feeder.Holding, expected := FALSE);
            Equal(actual := feeder.Moving(), expected := TRUE);
        END_METHOD

        // A bad eye count is clamped and counted, and eyes dropped from the
        // count read clear; the clock going back restarts jam timing.
        {Test}
        METHOD PUBLIC bad_counts_and_time_going_back
            VAR_TEMP
                two : ARRAY[0..1] OF BOOL;
            END_VAR
            odd.Configure(jamLimit_ns := LINT#1000000000);
            two[1] := TRUE;
            odd.Sense(eyes := two, eyeCount := INT#9, driveFault := FALSE, now_ns := LINT#0);
            Equal(actual := odd.BadEyeCounts, expected := UDINT#1);
            Equal(actual := odd.Blocked(INT#1), expected := TRUE);
            odd.Sense(eyes := two, eyeCount := INT#1, driveFault := FALSE, now_ns := LINT#10);
            Equal(actual := odd.Blocked(INT#1), expected := FALSE);                 // no longer sensed
            odd.Command(start := TRUE, stop := FALSE, reset := FALSE);
            odd.Sense(eyes := two, eyeCount := INT#2, driveFault := FALSE, now_ns := LINT#5000000000);
            odd.Sense(eyes := two, eyeCount := INT#2, driveFault := FALSE, now_ns := LINT#100);   // the clock went back
            Equal(actual := odd.TimeErrors, expected := UDINT#1);
            odd.Sense(eyes := two, eyeCount := INT#2, driveFault := FALSE, now_ns := LINT#1000000200);
            Equal(actual := odd.Jammed, expected := TRUE);                          // jam timing from the restart
        END_METHOD
    END_CLASS

END_NAMESPACE
