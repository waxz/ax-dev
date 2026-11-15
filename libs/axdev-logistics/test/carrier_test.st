USING AxUnit.Assert;
USING AxDev.Types;
USING AxDev.Math;           // TravelFromCounts
USING AxDev.Logistics;

// The first carrier parts (docs/design/conveyor-network-plan.md): the eye's
// filter and timestamps, travel, the zone and the panel, and LoadManager:
// loads riding on a line, and routed at a junction by the program's route. tools/test_sort_demo.py runs the whole
// sorting demo (sort_demo.st) against a plant model.
NAMESPACE AxDev.Logistics.Tests

    {TestFixture}
    CLASS CarrierTest
        VAR
            eye : CarrierEye;                       // eye_filters_and_stamps_the_raw_edge only
            rnet : Network;                         // a_load_takes_its_route_at_a_junction only
            rfeed, rjunction, rside, rstraight : ContinuousCarrier;   // ... only
            rloads : LoadManager;                   // ... only
            belt : ContinuousCarrier;               // travel_is_exact_and_runs_only_when_permitted only
            encBelt : ContinuousCarrier;            // the_position_feedback_is_the_travel_whatever_the_clock only
            zone : Zone;                            // zone_stop_wins_and_no_restart only
            zbelt, zchute : ContinuousCarrier;      // zone_stop_wins_and_no_restart only
            panel : ControlPanel;                   // panel_lamps_and_buzzer only
            jamBelt : ContinuousCarrier;            // a_jam_is_time_blocked_while_moving only
            lineBelt, arcBelt, mixedBelt, rollers, noPath : ContinuousCarrier;   // a_carrier_is_one_segment only
            mergeBelt : ContinuousCarrier;          // side_ports_sit_on_the_surface only
            shapeNet : Network;                     // a_carrier_is_one_segment only
            net : Network;                          // loads_ride_and_finish_in_the_chute only
            feed, sink : ContinuousCarrier;         // loads_ride_and_finish_in_the_chute only
            loads : LoadManager;                    // loads_ride_and_finish_in_the_chute only
        END_VAR

        // A 2 mm blip is flicker; a real edge counts after 5 mm of travel and
        // carries the travel and time of the raw edge: the middle between the
        // scan that saw it (10 mm, 20 ms) and the one before (3 mm, 10 ms).
        {Test}
        METHOD PUBLIC eye_filters_and_stamps_the_raw_edge
            eye.Signal := TRUE;
            eye.Update(travel_um := LINT#1000, now_ns := LINT#0);
            eye.Signal := FALSE;
            eye.Update(travel_um := LINT#3000, now_ns := LINT#10000000);
            Equal(actual := eye.State, expected := FALSE);
            Equal(actual := eye.Flicker, expected := UDINT#1);
            eye.Signal := TRUE;
            eye.Update(travel_um := LINT#10000, now_ns := LINT#20000000);
            Equal(actual := eye.State, expected := FALSE);
            eye.Update(travel_um := LINT#16000, now_ns := LINT#30000000);
            Equal(actual := eye.Rose, expected := TRUE);
            Equal(actual := eye.RiseTravel_um, expected := LINT#6500);
            Equal(actual := eye.Rise_ns, expected := LINT#15000000);
            eye.Update(travel_um := LINT#17000, now_ns := LINT#40000000);
            Equal(actual := eye.Rose, expected := FALSE);
            Equal(actual := eye.BlockedFor_ns(now_ns := LINT#40000000), expected := LINT#25000000);
        END_METHOD

        // A junction (2 outlets; outlet 1 on its side at 0.5 m) between a feed
        // and two sinks. Three loads: routed to 1 by the program (SetRoute),
        // no route (outlet 0, counted Defaulted), a route the junction does not
        // have (outlet 0, counted BadRoutes). Leading / Trailing find them.
        {Test}
        METHOD PUBLIC a_load_takes_its_route_at_a_junction
            VAR_TEMP
                i : INT;
                a, b, c, found : DINT;
                d : LINT;
                record : LoadRecord;
            END_VAR
            rfeed.Path.AddLine(startPoint := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.0),
                               endPoint := Point3Of(LREAL#3.0, LREAL#0.0, LREAL#0.0));
            rjunction.Kind := CarrierKind#Diverter;
            rjunction.Outlets := INT#2;
            rjunction.Path.AddLine(startPoint := Point3Of(LREAL#3.0, LREAL#0.0, LREAL#0.0),
                                   endPoint := Point3Of(LREAL#4.0, LREAL#0.0, LREAL#0.0));
            rjunction.PlaceOutlet(outlet := INT#1, s_um := LINT#500000, lateral_m := REAL#-0.25,
                                  relYaw_rad := REAL#-0.7853982);
            rside.Kind := CarrierKind#Chute;
            rside.Outlets := INT#0;
            rside.Path.AddLine(startPoint := Point3Of(LREAL#3.5, LREAL#-0.25, LREAL#0.0),
                               endPoint := Point3Of(LREAL#4.0, LREAL#-0.75, LREAL#0.0));
            rstraight.Kind := CarrierKind#Chute;
            rstraight.Outlets := INT#0;
            rstraight.Path.AddLine(startPoint := Point3Of(LREAL#4.0, LREAL#0.0, LREAL#0.0),
                                   endPoint := Point3Of(LREAL#5.0, LREAL#0.0, LREAL#0.0));
            rnet.Add(rfeed);
            rnet.Add(rjunction);
            rnet.Add(rside);
            rnet.Add(rstraight);
            rnet.Connect(fromCarrier := rfeed, outlet := INT#0, toCarrier := rjunction, inlet := INT#0);
            rnet.Connect(fromCarrier := rjunction, outlet := INT#1, toCarrier := rside, inlet := INT#0);
            rnet.Connect(fromCarrier := rjunction, outlet := INT#0, toCarrier := rstraight, inlet := INT#0);
            Equal(actual := rnet.Check() = Status#Ok, expected := TRUE);
            a := rloads.Create(network := rnet, carrierId := UINT#1, center_um := LINT#2500000, atTravel_um := LINT#0, now_ns := LINT#0);
            b := rloads.Create(network := rnet, carrierId := UINT#1, center_um := LINT#1500000, atTravel_um := LINT#0, now_ns := LINT#0);
            c := rloads.Create(network := rnet, carrierId := UINT#1, center_um := LINT#500000, atTravel_um := LINT#0, now_ns := LINT#0);
            // the queries a policy uses: the next to leave, the last to enter
            Equal(actual := rloads.Leading(network := rnet, carrierId := UINT#1, index => found, toEnd_um => d), expected := TRUE);
            Equal(actual := found = a AND d = LINT#500000, expected := TRUE);
            Equal(actual := rloads.Trailing(network := rnet, carrierId := UINT#1, index => found, fromStart_um => d), expected := TRUE);
            Equal(actual := found = c AND d = LINT#500000, expected := TRUE);
            Equal(actual := rloads.Leading(network := rnet, carrierId := UINT#2, index => found, toEnd_um => d), expected := FALSE);
            // the program's routes
            Equal(actual := rloads.SetRoute(index := a, outlet := INT#1) = Status#Ok, expected := TRUE);
            Equal(actual := rloads.SetRoute(index := c, outlet := INT#5) = Status#Ok, expected := TRUE);
            Equal(actual := rloads.SetRoute(index := c, outlet := INT#-1) = Status#Invalid, expected := TRUE);
            rfeed.Start();
            rjunction.Start();
            FOR i := INT#1 TO INT#500 DO                                         // 5 s at 1 m/s
                rfeed.Sense(now_ns := TO_LINT(i) * LINT#10000000);
                rjunction.Sense(now_ns := TO_LINT(i) * LINT#10000000);
                rloads.Advance(network := rnet, now_ns := TO_LINT(i) * LINT#10000000);
                rfeed.Act(permit := TRUE);
                rjunction.Act(permit := TRUE);
            END_FOR;
            Equal(actual := rloads.Finished, expected := UDINT#3);
            Equal(actual := rloads.Defaulted, expected := UDINT#1);              // b: no route
            Equal(actual := rloads.BadRoutes, expected := UDINT#1);              // c: outlet 5
            Equal(actual := rloads.Archived(age := UDINT#2, record => record) = Status#Ok, expected := TRUE);
            Equal(actual := record.Id = UDINT#1 AND record.Sink = UINT#3, expected := TRUE);   // a: to the side
            Equal(actual := rloads.Archived(age := UDINT#1, record => record) = Status#Ok, expected := TRUE);
            Equal(actual := record.Sink = UINT#4 AND record.Issues = rloads.ISSUE_DEFAULT_ROUTE, expected := TRUE);
            Equal(actual := rloads.Archived(age := UDINT#0, record => record) = Status#Ok, expected := TRUE);
            Equal(actual := record.Sink = UINT#4 AND record.Issues = rloads.ISSUE_BAD_ROUTE, expected := TRUE);
        END_METHOD

        // 1 m/s for 10 ms scans: exactly 10 000 um per scan; nothing without permit.
        {Test}
        METHOD PUBLIC travel_is_exact_and_runs_only_when_permitted
            VAR_TEMP
                i : INT;
            END_VAR
            belt.Path.AddLine(startPoint := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.0),
                              endPoint := Point3Of(LREAL#2.0, LREAL#0.0, LREAL#0.0));
            belt.Start();
            belt.Sense(now_ns := LINT#0);
            belt.Act(permit := FALSE);
            Equal(actual := belt.Run, expected := FALSE);
            belt.Act(permit := TRUE);
            Equal(actual := belt.Run, expected := TRUE);
            FOR i := INT#1 TO INT#100 DO
                belt.Sense(now_ns := TO_LINT(i) * LINT#10000000);
                belt.Act(permit := TRUE);
            END_FOR;
            Equal(actual := belt.Travel_um, expected := LINT#1000000);          // 100 scans x 10 mm
            belt.Act(permit := FALSE);
            belt.Sense(now_ns := LINT#1010000000);
            belt.Sense(now_ns := LINT#1020000000);
            Equal(actual := belt.Travel_um, expected := LINT#1000000);
        END_METHOD

        // With position feedback the travel is what the plant moved, whatever
        // the clock or the command says (plan 2c.0). The program converts its
        // drive's counts (TravelFromCounts, its scale 100 um a count) through
        // the counter's wrap; a scan of no time still counts; a counter
        // standing still is no travel. The first valid scan, and the first
        // after the feedback was lost (the command meanwhile), only set the
        // reference: no jump.
        {Test}
        METHOD PUBLIC the_position_feedback_is_the_travel_whatever_the_clock
            encBelt.Path.AddLine(startPoint := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.0),
                                 endPoint := Point3Of(LREAL#2.0, LREAL#0.0, LREAL#0.0));
            encBelt.Start();
            encBelt.TravelStepValid := TRUE;
            encBelt.TravelStep_um := LREAL#123456.0;                         // from no reference: not counted
            encBelt.Sense(now_ns := LINT#0);
            encBelt.Act(permit := TRUE);                                     // commands 1 m/s
            Equal(actual := encBelt.Travel_um, expected := LINT#0);
            encBelt.TravelStep_um := TravelFromCounts(previous := UDINT#4294967000, current := UDINT#704,
                                                      scale := LREAL#100.0); // wrapped: 1000 counts
            encBelt.Sense(now_ns := LINT#10000000);
            Equal(actual := encBelt.Travel_um, expected := LINT#100000);     // 100 mm, though 1 m/s x 10 ms is 10 mm
            Equal(actual := encBelt.Speed_mps, expected := REAL#10.0);
            encBelt.TravelStep_um := TravelFromCounts(previous := UDINT#704, current := UDINT#714, scale := LREAL#100.0);
            encBelt.Sense(now_ns := LINT#10000000);                          // no time passed: the counts still count
            Equal(actual := encBelt.Travel_um, expected := LINT#101000);
            encBelt.TravelStep_um := LREAL#0.0;
            encBelt.Sense(now_ns := LINT#510000000);                         // 0.5 s, the counter stood still (a stall)
            Equal(actual := encBelt.Travel_um, expected := LINT#101000);
            Equal(actual := encBelt.Speed_mps, expected := REAL#0.0);
            encBelt.TravelStepValid := FALSE;                                // lost: the command, 1 m/s x 10 ms
            encBelt.Sense(now_ns := LINT#520000000);
            Equal(actual := encBelt.Travel_um, expected := LINT#111000);
            encBelt.TravelStepValid := TRUE;
            encBelt.TravelStep_um := LREAL#9000000.0;                        // back: a new reference, no jump
            encBelt.Sense(now_ns := LINT#530000000);
            Equal(actual := encBelt.Travel_um, expected := LINT#111000);
            encBelt.TravelStep_um := LREAL#1000.0;
            encBelt.Sense(now_ns := LINT#540000000);
            Equal(actual := encBelt.Travel_um, expected := LINT#112000);
        END_METHOD

        // A load standing under a jam eye while the line is stopped is not a
        // jam, and does not become one the moment the line restarts; 3 s
        // blocked while moving is.
        {Test}
        METHOD PUBLIC a_jam_is_time_blocked_while_moving
            VAR_TEMP
                i : INT;
            END_VAR
            jamBelt.Path.AddLine(startPoint := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.0),
                                 endPoint := Point3Of(LREAL#2.0, LREAL#0.0, LREAL#0.0));
            jamBelt.AddEye(s_um := LINT#500000, use := EyeUse#Jam);
            jamBelt.Start();
            jamBelt.Eyes[0].Signal := TRUE;
            FOR i := INT#0 TO INT#500 DO                                          // 5 s stopped, blocked
                jamBelt.Sense(now_ns := TO_LINT(i) * LINT#10000000);
                jamBelt.Act(permit := FALSE);
            END_FOR;
            FOR i := INT#501 TO INT#600 DO                                        // 1 s moving, still blocked
                jamBelt.Sense(now_ns := TO_LINT(i) * LINT#10000000);
                jamBelt.Act(permit := TRUE);
            END_FOR;
            Equal(actual := jamBelt.Jammed, expected := FALSE);
            FOR i := INT#601 TO INT#850 DO                                        // 2.5 s more: 3.5 s moving
                jamBelt.Sense(now_ns := TO_LINT(i) * LINT#10000000);
                jamBelt.Act(permit := TRUE);
            END_FOR;
            Equal(actual := jamBelt.Jammed, expected := TRUE);
            Equal(actual := jamBelt.State() = EquipmentState#Faulted, expected := TRUE);
        END_METHOD

        // An induction belt merging from the side: its inlet on the edge
        // (+/- Width_m / 2), on the path; a port past the edge, or no width,
        // is an invalid configuration.
        {Test}
        METHOD PUBLIC side_ports_sit_on_the_surface
            mergeBelt.Inlets := INT#2;
            mergeBelt.Path.AddLine(startPoint := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.0),
                                   endPoint := Point3Of(LREAL#4.0, LREAL#0.0, LREAL#0.0));
            // an induction belt at 45 degrees onto its left edge, 2 m along
            Equal(actual := mergeBelt.PlaceInlet(inlet := INT#1, s_um := LINT#2000000, lateral_m := REAL#0.25,
                                                 relYaw_rad := REAL#-0.7853982) = Status#Ok, expected := TRUE);
            Equal(actual := mergeBelt.ConfigurationCheck() = Status#Ok, expected := TRUE);
            Equal(actual := mergeBelt.PortS(isOutlet := FALSE, port := INT#1), expected := LINT#2000000);
            // off the path: refused
            Equal(actual := mergeBelt.PlaceInlet(inlet := INT#1, s_um := LINT#4500000, lateral_m := REAL#0.25,
                                                 relYaw_rad := REAL#0.0) = Status#OutOfRange, expected := TRUE);
            Equal(actual := mergeBelt.Refused, expected := UDINT#1);
            // narrower than where its port is: the port is off its surface
            mergeBelt.Width_m := REAL#0.4;
            Equal(actual := mergeBelt.ConfigurationCheck() = Status#Invalid, expected := TRUE);
            mergeBelt.Width_m := REAL#0.0;
            Equal(actual := mergeBelt.ConfigurationCheck() = Status#Invalid, expected := TRUE);
        END_METHOD

        // Every carrier is one segment, a line or an arc, rollers too: a second
        // segment is refused, and that carrier fails the network's Check.
        {Test}
        METHOD PUBLIC a_carrier_is_one_segment
            lineBelt.Path.AddLine(startPoint := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.0),
                                  endPoint := Point3Of(LREAL#2.0, LREAL#0.0, LREAL#0.0));
            Equal(actual := lineBelt.ConfigurationCheck() = Status#Ok, expected := TRUE);
            arcBelt.Path.AddArc(startPoint := Point3Of(LREAL#1.0, LREAL#0.0, LREAL#0.0),
                                endPoint := Point3Of(LREAL#0.0, LREAL#1.0, LREAL#0.0),
                                center := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.0), ccw := TRUE);
            Equal(actual := arcBelt.ConfigurationCheck() = Status#Ok, expected := TRUE);
            mixedBelt.Path.AddLine(startPoint := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.0),
                                   endPoint := Point3Of(LREAL#1.0, LREAL#0.0, LREAL#0.0));
            mixedBelt.Path.AddArc(startPoint := Point3Of(LREAL#1.0, LREAL#0.0, LREAL#0.0),
                                  endPoint := Point3Of(LREAL#2.0, LREAL#1.0, LREAL#0.0),
                                  center := Point3Of(LREAL#1.0, LREAL#1.0, LREAL#0.0), ccw := TRUE);
            Equal(actual := mixedBelt.ConfigurationCheck() = Status#Invalid, expected := TRUE);
            rollers.Kind := CarrierKind#Roller;
            rollers.Path.AddLine(startPoint := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.0),
                                 endPoint := Point3Of(LREAL#1.0, LREAL#0.0, LREAL#0.0));
            rollers.Path.AddArc(startPoint := Point3Of(LREAL#1.0, LREAL#0.0, LREAL#0.0),
                                endPoint := Point3Of(LREAL#2.0, LREAL#1.0, LREAL#0.0),
                                center := Point3Of(LREAL#1.0, LREAL#1.0, LREAL#0.0), ccw := TRUE);
            Equal(actual := rollers.ConfigurationCheck() = Status#Invalid, expected := TRUE);   // rollers too
            Equal(actual := noPath.ConfigurationCheck() = Status#NotConfigured, expected := TRUE);
            mixedBelt.Outlets := INT#0;
            shapeNet.Add(mixedBelt);
            Equal(actual := shapeNet.Check() = Status#Invalid, expected := TRUE);
            Equal(actual := shapeNet.FirstProblem = NetworkProblem#CarrierConfig, expected := TRUE);
            Equal(actual := shapeNet.FirstErrorCarrier, expected := UINT#1);
        END_METHOD

        // STOP wins over START; a fault stops the zone; RESET clears it but
        // does not restart; a new START does.
        {Test}
        METHOD PUBLIC zone_stop_wins_and_no_restart
            zone.Add(zbelt);
            zone.Add(zchute);
            zone.Command(start := TRUE, stop := TRUE, reset := FALSE);
            Equal(actual := zone.Running, expected := FALSE);
            Equal(actual := zone.Refused, expected := UDINT#1);
            zone.Command(start := FALSE, stop := FALSE, reset := FALSE);
            zone.Command(start := TRUE, stop := FALSE, reset := FALSE);
            Equal(actual := zone.Running, expected := TRUE);
            Equal(actual := zbelt.IsRunning(), expected := TRUE);
            zbelt.Fault(code := UINT#9);
            zone.Command(start := FALSE, stop := FALSE, reset := FALSE);
            Equal(actual := zone.Running, expected := FALSE);
            Equal(actual := zone.Faulted, expected := TRUE);
            zone.Command(start := FALSE, stop := FALSE, reset := TRUE);
            zone.Command(start := FALSE, stop := FALSE, reset := FALSE);
            Equal(actual := zone.Faulted, expected := FALSE);
            Equal(actual := zone.Running, expected := FALSE);                   // RESET never restarts
            zone.Command(start := TRUE, stop := FALSE, reset := FALSE);
            Equal(actual := zone.Running, expected := TRUE);
        END_METHOD

        {Test}
        METHOD PUBLIC panel_lamps_and_buzzer
            panel.Update(running := TRUE, faulted := FALSE, now_ns := LINT#0);
            Equal(actual := panel.RunLamp AND NOT panel.FaultLamp AND NOT panel.Buzzer, expected := TRUE);
            panel.Update(running := FALSE, faulted := TRUE, now_ns := LINT#100000000);
            Equal(actual := panel.FaultLamp AND panel.Buzzer, expected := TRUE);
            panel.Update(running := FALSE, faulted := TRUE, now_ns := LINT#300000000);
            Equal(actual := panel.FaultLamp, expected := FALSE);                  // blinking: off half the period
            panel.ResetButton := TRUE;
            panel.Update(running := FALSE, faulted := TRUE, now_ns := LINT#600000000);
            Equal(actual := panel.Buzzer, expected := FALSE);                     // acknowledged
        END_METHOD

        // A load created on a 2 m belt rides its travel, is handed over to
        // the chute (a sink) and archived there.
        {Test}
        METHOD PUBLIC loads_ride_and_finish_in_the_chute
            VAR_TEMP
                i : INT;
                slot : DINT;
                record : LoadRecord;
            END_VAR
            feed.Path.AddLine(startPoint := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.0),
                              endPoint := Point3Of(LREAL#2.0, LREAL#0.0, LREAL#0.0));
            sink.Kind := CarrierKind#Chute;
            sink.Outlets := INT#0;
            sink.Path.AddLine(startPoint := Point3Of(LREAL#2.0, LREAL#0.0, LREAL#0.0),
                              endPoint := Point3Of(LREAL#3.0, LREAL#0.0, LREAL#-0.5));
            net.Add(feed);
            net.Add(sink);
            net.Connect(fromCarrier := feed, outlet := INT#0, toCarrier := sink, inlet := INT#0);
            Equal(actual := net.Check() = Status#Ok, expected := TRUE);
            slot := loads.Create(network := net, carrierId := UINT#1, center_um := LINT#500000,
                                 atTravel_um := LINT#0, now_ns := LINT#0);
            Equal(actual := slot, expected := DINT#0);
            feed.Start();
            FOR i := INT#1 TO INT#100 DO                                          // 1 s at 1 m/s: centre at 1.5 m
                feed.Sense(now_ns := TO_LINT(i) * LINT#10000000);
                loads.Advance(network := net, now_ns := TO_LINT(i) * LINT#10000000);
                feed.Act(permit := TRUE);
            END_FOR;
            Equal(actual := loads.PositionOf(network := net, index := slot), expected := LINT#1490000);
            FOR i := INT#101 TO INT#160 DO
                feed.Sense(now_ns := TO_LINT(i) * LINT#10000000);
                loads.Advance(network := net, now_ns := TO_LINT(i) * LINT#10000000);
                feed.Act(permit := TRUE);
            END_FOR;
            Equal(actual := loads.ActiveCount, expected := INT#0);
            Equal(actual := loads.Finished, expected := UDINT#1);
            Equal(actual := loads.Archived(age := UDINT#0, record => record) = Status#Ok, expected := TRUE);
            Equal(actual := record.Id = UDINT#1 AND record.Sink = UINT#2, expected := TRUE);
        END_METHOD
    END_CLASS

END_NAMESPACE
