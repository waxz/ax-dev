USING AxUnit.Assert;
USING System.Math;          // Abs
USING AxDev.Types;
USING AxDev.Logistics;

// Plan step 2c.1b: where a load is in the plant (ConveyorPath.PoseAt,
// LoadManager.PoseOf), its shape from a laser banner (BannerGauge), and the
// load a measurement belongs to (LoadManager.Nearest).
NAMESPACE AxDev.Logistics.Tests

    {TestFixture}
    CLASS TrackingTest
        VAR
            line, ccwArc, cwArc, unset : ConveyorPath;    // a_path_gives_the_pose_along_it only
            gauge, flipped : BannerGauge;                 // a_banner_measures_length_width_and_lateral only
            beams : ARRAY[0..1] OF BYTE;                  // ... only
            net : Network;                                // a_load_is_shown_where_it_rides only
            belt : ContinuousCarrier;                     // ... only
            loads : LoadManager;                          // ... only
        END_VAR

        // A line along +x at 30 degrees; a quarter circle of radius 1 around
        // the origin, counter-clockwise from (1, 0) and clockwise from (0, 1):
        // half way, at 45 degrees, heading 135 / -45 degrees. Off the path:
        // OutOfRange; no path: NotConfigured.
        {Test}
        METHOD PUBLIC a_path_gives_the_pose_along_it
            VAR_TEMP
                x, y, yaw : LREAL;
                quarter_um : LINT;
            END_VAR
            line.AddLine(startPoint := Point3Of(LREAL#1.0, LREAL#2.0, LREAL#0.75),
                         endPoint := Point3Of(LREAL#1.0 + LREAL#2.0 * Cos(LREAL#0.5235987755982988),
                                              LREAL#2.0 + LREAL#2.0 * Sin(LREAL#0.5235987755982988), LREAL#0.75));
            Equal(actual := line.PoseAt(s_um := LINT#1000000, x_m => x, y_m => y, yaw_rad => yaw) = Status#Ok,
                  expected := TRUE);
            Equal(actual := Abs(x - (LREAL#1.0 + Cos(LREAL#0.5235987755982988))) < LREAL#1.0E-6, expected := TRUE);
            Equal(actual := Abs(y - LREAL#2.5) < LREAL#1.0E-6, expected := TRUE);
            Equal(actual := Abs(yaw - LREAL#0.5235987755982988) < LREAL#1.0E-9, expected := TRUE);
            Equal(actual := line.PoseAt(s_um := LINT#2000001, x_m => x, y_m => y, yaw_rad => yaw) = Status#OutOfRange,
                  expected := TRUE);
            Equal(actual := unset.PoseAt(s_um := LINT#0, x_m => x, y_m => y, yaw_rad => yaw) = Status#NotConfigured,
                  expected := TRUE);

            ccwArc.AddArc(startPoint := Point3Of(LREAL#1.0, LREAL#0.0, LREAL#0.0),
                          endPoint := Point3Of(LREAL#0.0, LREAL#1.0, LREAL#0.0),
                          center := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.0), ccw := TRUE);
            quarter_um := ccwArc.Length_um;
            ccwArc.PoseAt(s_um := quarter_um / LINT#2, x_m => x, y_m => y, yaw_rad => yaw);
            Equal(actual := Abs(x - LREAL#0.7071067811865476) < LREAL#1.0E-6, expected := TRUE);
            Equal(actual := Abs(y - LREAL#0.7071067811865476) < LREAL#1.0E-6, expected := TRUE);
            Equal(actual := Abs(yaw - LREAL#2.356194490192345) < LREAL#1.0E-6, expected := TRUE);

            cwArc.AddArc(startPoint := Point3Of(LREAL#0.0, LREAL#1.0, LREAL#0.0),
                         endPoint := Point3Of(LREAL#1.0, LREAL#0.0, LREAL#0.0),
                         center := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.0), ccw := FALSE);
            cwArc.PoseAt(s_um := cwArc.Length_um / LINT#2, x_m => x, y_m => y, yaw_rad => yaw);
            Equal(actual := Abs(x - LREAL#0.7071067811865476) < LREAL#1.0E-6, expected := TRUE);
            Equal(actual := Abs(yaw + LREAL#0.7853981633974483) < LREAL#1.0E-6, expected := TRUE);
        END_METHOD

        // 16 beams, 40 mm apart, beam i at (i - 7.5) x 40 mm, + = left. A pass:
        // beams 9..14 blocked at travel 100 mm (clear at 0), 8..14 at 110 mm,
        // clear at 400 mm: its ends in the middle, 50 and 255 mm: length 205 mm, width 7 beams (the widest scan) = 280 mm, the
        // envelope 8..14 centred at beam 11 = 3.5 pitches = 140 mm to the left.
        // Beam 0 on the left: the same pass is 140 mm to the right.
        {Test}
        METHOD PUBLIC a_banner_measures_length_width_and_lateral
            beams[0] := BYTE#16#00;
            beams[1] := BYTE#16#00;
            gauge.Update(beams := beams, travel_um := LINT#0);
            Equal(actual := gauge.Active, expected := FALSE);
            beams[1] := BYTE#2#01111110;                                      // beams 9..14
            gauge.Update(beams := beams, travel_um := LINT#100000);
            Equal(actual := gauge.Active, expected := TRUE);
            beams[1] := BYTE#2#01111111;                                      // beams 8..14
            gauge.Update(beams := beams, travel_um := LINT#110000);
            Equal(actual := gauge.Done, expected := FALSE);
            beams[1] := BYTE#16#00;
            gauge.Update(beams := beams, travel_um := LINT#400000);
            Equal(actual := gauge.Done, expected := TRUE);
            Equal(actual := gauge.Length_um, expected := LINT#205000);
            Equal(actual := gauge.Width_um, expected := LINT#280000);
            Equal(actual := gauge.Lateral_um, expected := LINT#140000);
            Equal(actual := gauge.Passes, expected := UDINT#1);
            gauge.Update(beams := beams, travel_um := LINT#410000);
            Equal(actual := gauge.Done, expected := FALSE);                   // one scan only
            Equal(actual := gauge.Width_um, expected := LINT#280000);         // the results stay

            flipped.Beam0Left := TRUE;
            beams[1] := BYTE#2#01111111;
            flipped.Update(beams := beams, travel_um := LINT#0);
            beams[1] := BYTE#16#00;
            flipped.Update(beams := beams, travel_um := LINT#200000);
            Equal(actual := flipped.Lateral_um, expected := LINT#-140000);
        END_METHOD

        // A belt along +x: a load created at 1.5 m with the default width on
        // the centre line; a banner's width and lateral (0.1 m left) moves it
        // to y = 0.1; Nearest finds it from either side.
        {Test}
        METHOD PUBLIC a_load_is_shown_where_it_rides
            VAR_TEMP
                slot, found : DINT;
                d : LINT;
                x, y, yaw : LREAL;
                load : TrackedLoad;
            END_VAR
            belt.Path.AddLine(startPoint := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.75),
                              endPoint := Point3Of(LREAL#4.0, LREAL#0.0, LREAL#0.75));
            net.Add(belt);
            slot := loads.Create(network := net, carrierId := UINT#1, center_um := LINT#1500000,
                                 atTravel_um := LINT#0, now_ns := LINT#0);
            loads.Get(index := slot, load => load);
            Equal(actual := load.Width_um, expected := loads.DEFAULT_WIDTH_UM);
            Equal(actual := load.WidthKnown, expected := FALSE);
            Equal(actual := loads.PoseOf(network := net, index := slot, x_m => x, y_m => y, yaw_rad => yaw) = Status#Ok,
                  expected := TRUE);
            Equal(actual := Abs(x - LREAL#1.5) < LREAL#1.0E-9 AND Abs(y) < LREAL#1.0E-9, expected := TRUE);
            Equal(actual := loads.SetWidth(index := slot, width_um := LINT#280000, lateral_um := LINT#100000,
                                           now_ns := LINT#0) = Status#Ok, expected := TRUE);
            loads.PoseOf(network := net, index := slot, x_m => x, y_m => y, yaw_rad => yaw);
            Equal(actual := Abs(y - LREAL#0.1) < LREAL#1.0E-9, expected := TRUE);
            Equal(actual := loads.SetWidth(index := slot, width_um := LINT#0, lateral_um := LINT#0,
                                           now_ns := LINT#0) = Status#Invalid, expected := TRUE);
            Equal(actual := loads.Nearest(network := net, carrierId := UINT#1, s_um := LINT#1700000,
                                          index => found, distance_um => d), expected := TRUE);
            Equal(actual := found, expected := slot);
            Equal(actual := d, expected := LINT#-200000);
            Equal(actual := loads.Nearest(network := net, carrierId := UINT#2, s_um := LINT#0,
                                          index => found, distance_um => d), expected := FALSE);
        END_METHOD
    END_CLASS

END_NAMESPACE
