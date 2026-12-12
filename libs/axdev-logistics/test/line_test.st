USING AxUnit.Assert;
USING System.Math;          // Abs
USING AxDev.Types;
USING AxDev.Logistics;
USING AxDev.Logistics.Line;

// Step 2p.1: a line as named data and functions (design 15, reviews 31-32) -
// belt control apart from load tracking; paths, eyes, loads riding in their
// tracked belt, HandOver instead of a network.
NAMESPACE AxDev.Logistics.Tests

    {TestFixture}
    CLASS LineTest
        VAR
            oldLine, oldArc : ConveyorPath;             // paths_are_the_first_generations only
            motor : Belt;                               // a_belt_runs_and_a_jam_faults_it only
            feeder, receiver : Belt;                    // a_feeder_makes_the_pitch only
            filler : Belt;                              // a_belt_fills_itself_at_pitch only
            source : Belt;                              // the_tracker_s_travel_and_eye only
            bin : ChuteBin;                              // a_belt_runs_and_a_jam_faults_it only
            tracked : TrackedBelt;                      // the_tracker_s_travel_and_eye only
            gate : Eye;                                 // the_tracker_s_travel_and_eye only
            feed : TrackedBelt;                             // loads_ride_and_are_found only
            nextId : UDINT;                             // loads_ride_and_are_found only
            a, b, chute : TrackedBelt;                      // hand_over_end_to_end_and_into_a_chute only
            abIds : UDINT;                              // hand_over_end_to_end_and_into_a_chute only
            junction, straight, branch : TrackedBelt;       // a_junction_hands_over_by_route only
            jIds : UDINT;                               // a_junction_hands_over_by_route only
            small, full : TrackedBelt;                      // no_room_keeps_the_load only
            sIds : UDINT;                               // no_room_keeps_the_load only
            side, main : TrackedBelt;                       // a_side_merge_lands_where_it_is only
            mIds : UDINT;                               // a_side_merge_lands_where_it_is only
        END_VAR

        METHOD PRIVATE Near : BOOL
            VAR_INPUT
                x, y : LREAL;
            END_VAR
            Near := Abs(x - y) < LREAL#1.0E-9;
        END_METHOD

        // LinePath / ArcPath with PathPoseAt / PathLocate give what the first
        // generation's ConveyorPath gives (the same formulas: a port, not a change).
        {Test}
        METHOD PUBLIC paths_are_the_first_generations
            VAR_TEMP
                line, arc : PathSegment;
                k : INT;
                s, s2, lat, lat2 : LINT;
                x, y, yaw, x2, y2, yaw2 : LREAL;
            END_VAR
            line := LinePath(startPoint := Point3Of(LREAL#0.2, LREAL#-1.0, LREAL#0.75),
                             endPoint := Point3Of(LREAL#3.0, LREAL#1.5, LREAL#0.75));
            oldLine.AddLine(startPoint := Point3Of(LREAL#0.2, LREAL#-1.0, LREAL#0.75),
                            endPoint := Point3Of(LREAL#3.0, LREAL#1.5, LREAL#0.75));
            arc := ArcPath(startPoint := Point3Of(LREAL#11.0, LREAL#0.0, LREAL#0.75),
                           endPoint := Point3Of(LREAL#12.0, LREAL#1.0, LREAL#0.75),
                           center := Point3Of(LREAL#11.0, LREAL#1.0, LREAL#0.75), ccw := TRUE);
            oldArc.AddArc(startPoint := Point3Of(LREAL#11.0, LREAL#0.0, LREAL#0.75),
                          endPoint := Point3Of(LREAL#12.0, LREAL#1.0, LREAL#0.75),
                          center := Point3Of(LREAL#11.0, LREAL#1.0, LREAL#0.75), ccw := TRUE);
            Equal(actual := line.Length_um, expected := oldLine.Length_um);
            Equal(actual := arc.Length_um, expected := oldArc.Length_um);
            FOR k := INT#0 TO INT#4 DO
                PathPoseAt(path := line, s_um := line.Length_um * TO_LINT(k) / LINT#4, x_m => x, y_m => y, yaw_rad => yaw);
                oldLine.PoseAt(s_um := oldLine.Length_um * TO_LINT(k) / LINT#4, x_m => x2, y_m => y2, yaw_rad => yaw2);
                Equal(actual := THIS.Near(x, x2) AND THIS.Near(y, y2) AND THIS.Near(yaw, yaw2), expected := TRUE);
                PathPoseAt(path := arc, s_um := arc.Length_um * TO_LINT(k) / LINT#4, x_m => x, y_m => y, yaw_rad => yaw);
                oldArc.PoseAt(s_um := oldArc.Length_um * TO_LINT(k) / LINT#4, x_m => x2, y_m => y2, yaw_rad => yaw2);
                Equal(actual := THIS.Near(x, x2) AND THIS.Near(y, y2) AND THIS.Near(yaw, yaw2), expected := TRUE);
            END_FOR;
            PathLocate(path := arc, x_m := LREAL#11.9, y_m := LREAL#0.3, s_um => s, lateral_um => lat);
            oldArc.Locate(x_m := LREAL#11.9, y_m := LREAL#0.3, s_um => s2, lateral_um => lat2);
            Equal(actual := s, expected := s2);
            Equal(actual := lat, expected := lat2);
            Equal(actual := PathPoseAt(path := line, s_um := LINT#-1, x_m => x, y_m => y, yaw_rad => yaw) = Status#OutOfRange,
                  expected := TRUE);
            line := LinePath(startPoint := Point3Of(LREAL#1.0, LREAL#1.0, LREAL#0.0),
                             endPoint := Point3Of(LREAL#1.0, LREAL#1.0, LREAL#2.0));
            Equal(actual := line.Length_um, expected := LINT#0);                    // vertical: refused
        END_METHOD

        METHOD PRIVATE Scan
            VAR_IN_OUT
                belt : Belt;
            END_VAR
            VAR_INPUT
                permit : BOOL;
                reset : BOOL;
                now : LINT;
            END_VAR
            BeltSense(belt := belt, now_ns := now);
            BeltAct(belt := belt, permit := permit, reset := reset);
        END_METHOD

        // Belt control: it runs while permitted; its jam eye blocked 3 s while
        // running faults it until the eye clears and RESET; a standing load is
        // no jam. A chute is full after its eye is blocked 2 s.
        {Test}
        METHOD PUBLIC a_belt_runs_and_a_jam_faults_it
            VAR_TEMP
                i : INT;
            END_VAR
            motor.DesignSpeed_mps := REAL#1.2;
            THIS.Scan(belt := motor, permit := TRUE, reset := FALSE, now := LINT#0);
            Equal(actual := motor.Run, expected := TRUE);
            Equal(actual := motor.Speed_mps, expected := REAL#1.2);
            motor.JamEye := TRUE;
            FOR i := INT#1 TO INT#310 DO                                            // 3.1 s blocked while running
                THIS.Scan(belt := motor, permit := TRUE, reset := FALSE, now := TO_LINT(i) * LINT#10000000);
            END_FOR;
            Equal(actual := motor.Jammed AND motor.Faulted, expected := TRUE);
            Equal(actual := motor.Run, expected := FALSE);
            motor.JamEye := FALSE;
            THIS.Scan(belt := motor, permit := TRUE, reset := FALSE, now := LINT#3200000000);
            Equal(actual := motor.Jammed, expected := FALSE);
            Equal(actual := motor.Run, expected := FALSE);                         // faulted until reset
            THIS.Scan(belt := motor, permit := TRUE, reset := TRUE, now := LINT#3210000000);
            Equal(actual := motor.Run, expected := TRUE);
            motor.JamEye := TRUE;                                                   // blocked while stopped: no jam
            FOR i := INT#1 TO INT#400 DO
                THIS.Scan(belt := motor, permit := FALSE, reset := FALSE, now := LINT#3210000000 + TO_LINT(i) * LINT#10000000);
            END_FOR;
            Equal(actual := motor.Jammed, expected := FALSE);
            bin.FullEye := TRUE;
            ChuteControl(chute := bin, now_ns := LINT#0);
            ChuteControl(chute := bin, now_ns := LINT#1900000000);
            Equal(actual := bin.Full, expected := FALSE);
            ChuteControl(chute := bin, now_ns := LINT#2000000000);
            Equal(actual := bin.Full, expected := TRUE);
        END_METHOD

        // The gap policy: loads come to the feeder's end 0.2 m apart; the feeder
        // holds each until the receiver has moved a pitch (0.6 m) since the last,
        // so they leave a pitch apart on the receiver's travel.
        {Test}
        METHOD PUBLIC a_feeder_makes_the_pitch
            VAR_TEMP
                i : INT;
                now : LINT;
                firstRef : LINT;
            END_VAR
            feeder.Pitch_um := LINT#600000;
            receiver.TravelStepValid := TRUE;
            receiver.TravelStep_um := LREAL#10000.0;                                // 10 mm a scan: 1 m/s
            // the first load: it goes at once
            feeder.ExitEye := TRUE;
            BeltSense(belt := feeder, now_ns := LINT#0);
            BeltSense(belt := receiver, now_ns := LINT#0);
            GapPolicy(feeder := feeder, receiverTravel_um := receiver.Travel_um);
            BeltAct(belt := feeder, permit := TRUE);
            Equal(actual := feeder.Run, expected := TRUE);
            Equal(actual := feeder.Passed, expected := UDINT#1);
            firstRef := feeder.Ref_um;
            // the next load's head 20 scans (0.2 m of the receiver) later: held
            FOR i := INT#1 TO INT#20 DO
                now := TO_LINT(i) * LINT#10000000;
                feeder.ExitEye := i < INT#10 OR i >= INT#20;                       // the first clears, the next arrives
                BeltSense(belt := feeder, now_ns := now);
                BeltSense(belt := receiver, now_ns := now);
                GapPolicy(feeder := feeder, receiverTravel_um := receiver.Travel_um);
                BeltAct(belt := feeder, permit := TRUE);
            END_FOR;
            Equal(actual := feeder.Hold, expected := TRUE);
            Equal(actual := feeder.Run, expected := FALSE);
            // it goes when the receiver has moved 0.6 m since the first
            FOR i := INT#21 TO INT#100 DO
                now := TO_LINT(i) * LINT#10000000;
                BeltSense(belt := feeder, now_ns := now);
                BeltSense(belt := receiver, now_ns := now);
                GapPolicy(feeder := feeder, receiverTravel_um := receiver.Travel_um);
                BeltAct(belt := feeder, permit := TRUE);
                IF NOT feeder.Hold THEN
                    EXIT;
                END_IF;
            END_FOR;
            Equal(actual := feeder.Run, expected := TRUE);
            Equal(actual := feeder.Passed, expected := UDINT#2);
            Equal(actual := feeder.Ref_um - firstRef, expected := LINT#600000);    // a pitch apart
        END_METHOD

        // The index policy: a belt fills itself - each load at its entry moves it
        // a pitch, then it stops; full (its exit eye) it holds; released it runs.
        {Test}
        METHOD PUBLIC a_belt_fills_itself_at_pitch
            VAR_TEMP
                i : INT;
                now : LINT;
            END_VAR
            filler.Pitch_um := LINT#500000;
            filler.DesignSpeed_mps := REAL#1.0;                                     // no feedback: the command's travel
            BeltSense(belt := filler, now_ns := LINT#0);
            IndexPolicy(belt := filler, release := FALSE);
            BeltAct(belt := filler, permit := TRUE);
            Equal(actual := filler.Run, expected := FALSE);                         // empty: it waits for a load
            filler.EntryEye := TRUE;                                                // a load at its entry
            FOR i := INT#1 TO INT#80 DO
                now := TO_LINT(i) * LINT#10000000;
                IF i = INT#10 THEN
                    filler.EntryEye := FALSE;                                       // it is on
                END_IF;
                BeltSense(belt := filler, now_ns := now);
                IndexPolicy(belt := filler, release := FALSE);
                BeltAct(belt := filler, permit := TRUE);
            END_FOR;
            Equal(actual := filler.Run, expected := FALSE);                         // moved its pitch: stopped
            Equal(actual := filler.Travel_um >= LINT#500000 AND filler.Travel_um < LINT#520000, expected := TRUE);
            Equal(actual := filler.Passed, expected := UDINT#1);
            filler.ExitEye := TRUE;                                                 // full
            filler.EntryEye := TRUE;                                                // another arrives: still held
            BeltSense(belt := filler, now_ns := LINT#810000000);
            IndexPolicy(belt := filler, release := FALSE);
            BeltAct(belt := filler, permit := TRUE);
            Equal(actual := filler.Run, expected := FALSE);
            BeltSense(belt := filler, now_ns := LINT#820000000);
            IndexPolicy(belt := filler, release := TRUE);                          // released: it runs out
            BeltAct(belt := filler, permit := TRUE);
            Equal(actual := filler.Run, expected := TRUE);
        END_METHOD

        // The tracker takes its belt's travel from the belt's control (from the
        // drive's position feedback: the first valid scan is the reference); an
        // eye's edge between two scans.
        {Test}
        METHOD PUBLIC the_tracker_s_travel_and_eye
            VAR_TEMP
                i : INT;
                now : LINT;
            END_VAR
            tracked.Path := LinePath(startPoint := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.0),
                                     endPoint := Point3Of(LREAL#4.0, LREAL#0.0, LREAL#0.0));
            gate.S_um := LINT#1000000;
            source.TravelStepValid := TRUE;
            source.TravelStep_um := LREAL#10000.0;                      // 10 mm a scan
            FOR i := INT#0 TO INT#10 DO
                now := TO_LINT(i) * LINT#10000000;
                gate.Signal := i >= INT#5;
                BeltSense(belt := source, now_ns := now);               // the belt's control measures it
                TrackTravel(belt := tracked, travel_um := source.Travel_um);
                EyeUpdate(eye := gate, belt := tracked, now_ns := now);
            END_FOR;
            Equal(actual := tracked.Travel_um, expected := LINT#100000);           // 10 steps (the first: the reference)
            Equal(actual := gate.State, expected := TRUE);
            Equal(actual := gate.RiseTravel_um, expected := LINT#45000);           // between scan 4 (40 mm) and 5 (50 mm)
            Equal(actual := tracked.ScanTravel_um, expected := LINT#10000);
        END_METHOD

        // Loads ride on their belt's travel; found by Id, nearest, leading;
        // placed; their pose in the plant.
        {Test}
        METHOD PUBLIC loads_ride_and_are_found
            VAR_TEMP
                first, second, id : UDINT;
                d : LINT;
                x, y, yaw : LREAL;
            END_VAR
            feed.Path := LinePath(startPoint := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.0),
                                  endPoint := Point3Of(LREAL#4.0, LREAL#0.0, LREAL#0.0));
            first := CreateLoad(belt := feed, nextId := nextId, center_um := LINT#2000000, atTravel_um := LINT#0,
                                length_um := LINT#400000, width_um := LINT#250000, now_ns := LINT#0);
            second := CreateLoad(belt := feed, nextId := nextId, center_um := LINT#500000, atTravel_um := LINT#0,
                                 length_um := LINT#400000, width_um := LINT#250000, now_ns := LINT#0);
            Equal(actual := first, expected := UDINT#1);
            Equal(actual := second, expected := UDINT#2);
            Equal(actual := feed.LoadCount, expected := INT#2);
            feed.Travel_um := LINT#300000;                                          // it moved 0.3 m
            Equal(actual := NearestLoad(belt := feed, s_um := LINT#900000, id => id, distance_um => d), expected := TRUE);
            Equal(actual := id, expected := second);
            Equal(actual := d, expected := LINT#-100000);                           // at 0.8 m: 0.1 m before
            Equal(actual := LeadingLoad(belt := feed, id => id, toEnd_um => d), expected := TRUE);
            Equal(actual := id, expected := first);
            Equal(actual := d, expected := LINT#1700000);                           // at 2.3 m of 4
            Equal(actual := PlaceLoad(belt := feed, id := first, center_um := LINT#2500000, atTravel_um := LINT#300000),
                  expected := TRUE);
            Equal(actual := SetLoadWidth(belt := feed, id := first, width_um := LINT#300000, lateral_um := LINT#100000),
                  expected := TRUE);
            Equal(actual := PoseOfLoad(belt := feed, id := first, x_m => x, y_m => y, yaw_rad => yaw) = Status#Ok,
                  expected := TRUE);
            Equal(actual := THIS.Near(x, LREAL#2.5) AND THIS.Near(y, LREAL#0.1), expected := TRUE);
            Equal(actual := PlaceLoad(belt := feed, id := UDINT#99, center_um := LINT#0, atTravel_um := LINT#0),
                  expected := FALSE);                                               // not on this carrier
        END_METHOD

        // End to end a load keeps how far it is past the join; into a chute it
        // ends there (counted); its route is used.
        {Test}
        METHOD PUBLIC hand_over_end_to_end_and_into_a_chute
            VAR_TEMP
                id : UDINT;
                d : LINT;
            END_VAR
            a.Path := LinePath(startPoint := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.0),
                               endPoint := Point3Of(LREAL#2.0, LREAL#0.0, LREAL#0.0));
            b.Path := LinePath(startPoint := Point3Of(LREAL#2.0, LREAL#0.0, LREAL#0.0),
                               endPoint := Point3Of(LREAL#3.0, LREAL#0.0, LREAL#0.0));
            chute.Sink := TRUE;
            chute.Path := LinePath(startPoint := Point3Of(LREAL#3.0, LREAL#0.0, LREAL#0.0),
                                   endPoint := Point3Of(LREAL#3.3, LREAL#0.0, LREAL#0.0));
            id := CreateLoad(belt := a, nextId := abIds, center_um := LINT#1950000, atTravel_um := LINT#0,
                             length_um := LINT#300000, width_um := LINT#250000, now_ns := LINT#0);
            a.Travel_um := LINT#80000;                                              // its centre at 2.03 m
            b.Travel_um := LINT#7000;
            HandOver(fromBelt := a, toBelt := b);
            Equal(actual := a.LoadCount, expected := INT#0);
            Equal(actual := b.LoadCount, expected := INT#1);
            Equal(actual := NearestLoad(belt := b, s_um := LINT#0, id => id, distance_um => d), expected := TRUE);
            Equal(actual := d, expected := LINT#30000);                             // 30 mm past b's start
            b.Travel_um := b.Travel_um + LINT#980000;
            HandOver(fromBelt := b, toBelt := chute);
            Equal(actual := b.LoadCount, expected := INT#0);
            Equal(actual := chute.Finished, expected := UDINT#1);
            Equal(actual := chute.LastFinishedId, expected := id);
        END_METHOD

        // A junction: the loads routed 1 leave by its side at 0.5 m, the others
        // go on to its end.
        {Test}
        METHOD PUBLIC a_junction_hands_over_by_route
            VAR_TEMP
                routed, plain : UDINT;
            END_VAR
            junction.Path := LinePath(startPoint := Point3Of(LREAL#8.0, LREAL#0.0, LREAL#0.0),
                                      endPoint := Point3Of(LREAL#9.0, LREAL#0.0, LREAL#0.0));
            straight.Path := LinePath(startPoint := Point3Of(LREAL#9.0, LREAL#0.0, LREAL#0.0),
                                      endPoint := Point3Of(LREAL#11.0, LREAL#0.0, LREAL#0.0));
            branch.Path := LinePath(startPoint := Point3Of(LREAL#8.5, LREAL#-0.25, LREAL#0.0),
                                    endPoint := Point3Of(LREAL#10.5, LREAL#-1.4, LREAL#0.0));
            routed := CreateLoad(belt := junction, nextId := jIds, center_um := LINT#600000, atTravel_um := LINT#0,
                                 length_um := LINT#300000, width_um := LINT#250000, now_ns := LINT#0);
            plain := CreateLoad(belt := junction, nextId := jIds, center_um := LINT#600000, atTravel_um := LINT#0,
                                length_um := LINT#300000, width_um := LINT#250000, now_ns := LINT#0);
            SetLoadRoute(belt := junction, id := routed, route := INT#1);
            HandOver(fromBelt := junction, toBelt := branch, route := INT#1, atS_um := LINT#500000, side := TRUE);
            HandOver(fromBelt := junction, toBelt := straight);
            Equal(actual := LoadSlot(loads := branch.Loads, id := routed) >= DINT#0, expected := TRUE);
            Equal(actual := LoadSlot(loads := junction.Loads, id := plain) >= DINT#0, expected := TRUE);   // not at the end yet
            junction.Travel_um := LINT#450000;                                     // the plain one at 1.05 m
            HandOver(fromBelt := junction, toBelt := branch, route := INT#1, atS_um := LINT#500000, side := TRUE);
            HandOver(fromBelt := junction, toBelt := straight);
            Equal(actual := LoadSlot(loads := straight.Loads, id := plain) >= DINT#0, expected := TRUE);
            Equal(actual := branch.Loads[LoadSlot(loads := branch.Loads, id := routed)].Route, expected := INT#0);   // used
        END_METHOD

        // No room on the next carrier: the load stays, counted.
        {Test}
        METHOD PUBLIC no_room_keeps_the_load
            VAR_TEMP
                i : INT;
                id : UDINT;
            END_VAR
            small.Path := LinePath(startPoint := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.0),
                                   endPoint := Point3Of(LREAL#1.0, LREAL#0.0, LREAL#0.0));
            full.Path := LinePath(startPoint := Point3Of(LREAL#1.0, LREAL#0.0, LREAL#0.0),
                                  endPoint := Point3Of(LREAL#5.0, LREAL#0.0, LREAL#0.0));
            FOR i := INT#1 TO INT#16 DO                                             // LOADS_PER_CARRIER
                CreateLoad(belt := full, nextId := sIds, center_um := TO_LINT(i) * LINT#200000, atTravel_um := LINT#0,
                           length_um := LINT#100000, width_um := LINT#100000, now_ns := LINT#0);
            END_FOR;
            Equal(actual := full.LoadCount, expected := INT#16);
            id := CreateLoad(belt := full, nextId := sIds, center_um := LINT#0, atTravel_um := LINT#0,
                             length_um := LINT#100000, width_um := LINT#100000, now_ns := LINT#0);
            Equal(actual := id, expected := UDINT#0);                               // full: refused
            id := CreateLoad(belt := small, nextId := sIds, center_um := LINT#1000000, atTravel_um := LINT#0,
                             length_um := LINT#100000, width_um := LINT#100000, now_ns := LINT#0);
            HandOver(fromBelt := small, toBelt := full);
            Equal(actual := small.LoadCount, expected := INT#1);
            Equal(actual := small.Stuck, expected := UDINT#1);
        END_METHOD

        // A side merge at 30 degrees: the load lands where it is in the plant,
        // on the main carrier's centre line.
        {Test}
        METHOD PUBLIC a_side_merge_lands_where_it_is
            VAR_TEMP
                id : UDINT;
                d : LINT;
            END_VAR
            side.Path := LinePath(startPoint := Point3Of(LREAL#1.566987, LREAL#0.5, LREAL#0.0),
                                  endPoint := Point3Of(LREAL#2.0, LREAL#0.25, LREAL#0.0));
            main.Path := LinePath(startPoint := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.0),
                                  endPoint := Point3Of(LREAL#8.0, LREAL#0.0, LREAL#0.0));
            id := CreateLoad(belt := side, nextId := mIds, center_um := side.Path.Length_um, atTravel_um := LINT#0,
                             length_um := LINT#300000, width_um := LINT#250000, now_ns := LINT#0);
            HandOver(fromBelt := side, toBelt := main, side := TRUE);
            Equal(actual := NearestLoad(belt := main, s_um := LINT#2000000, id => id, distance_um => d), expected := TRUE);
            Equal(actual := Abs(d) <= LINT#1, expected := TRUE);                    // at x = 2.0 m on the main line
            Equal(actual := main.Loads[LoadSlot(loads := main.Loads, id := id)].Lateral_um, expected := LINT#0);
        END_METHOD
    END_CLASS

END_NAMESPACE
