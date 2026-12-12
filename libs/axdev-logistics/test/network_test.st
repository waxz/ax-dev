USING AxUnit.Assert;
USING AxDev.Types;
USING AxDev.Logistics;
USING System.Math;          // Abs

// The topology core (docs/design/conveyor-network-plan.md, step 1): a
// carrier's path (one line or one arc) and the network.
// tools/test_plant_topology.py checks the path's lengths in lockstep with
// its Python port as well.
NAMESPACE AxDev.Logistics.Tests

    {TestFixture}
    CLASS PathTest
        VAR CONSTANT
            PI : LREAL := LREAL#3.141592653589793;
        END_VAR
        VAR
            level, incline : ConveyorPath;          // a_line only
            ccwArc, cwArc, helix : ConveyorPath;    // an_arc only
            bad : ConveyorPath;                     // refusals only
        END_VAR

        // A level line 3-4-5 and an incline: lengths in um, the heading.
        {Test}
        METHOD PUBLIC a_line
            Equal(actual := level.AddLine(startPoint := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.0),
                                          endPoint := Point3Of(LREAL#3.0, LREAL#4.0, LREAL#0.0)) = Status#Ok, expected := TRUE);
            Equal(actual := level.Length_um, expected := LINT#5000000);
            Equal(actual := level.Defined, expected := TRUE);
            Equal(actual := level.Segment.Kind = SegmentKind#Line, expected := TRUE);
            Equal(actual := Abs(level.Segment.Yaw_rad - LREAL#0.927295218) < LREAL#1.0E-6, expected := TRUE);  // atan2(4, 3)
            Equal(actual := incline.AddLine(startPoint := Point3Of(LREAL#3.0, LREAL#4.0, LREAL#0.0),
                                            endPoint := Point3Of(LREAL#6.0, LREAL#8.0, LREAL#5.0)) = Status#Ok, expected := TRUE);
            Equal(actual := incline.Length_um, expected := LINT#7071068);          // sqrt(50)
        END_METHOD

        // A quarter circle from (1,0) to (0,1) around the origin: a quarter turn
        // counter-clockwise, three quarters clockwise; a full turn rising 2 m.
        {Test}
        METHOD PUBLIC an_arc
            Equal(actual := ccwArc.AddArc(startPoint := Point3Of(LREAL#1.0, LREAL#0.0, LREAL#0.0),
                                          endPoint := Point3Of(LREAL#0.0, LREAL#1.0, LREAL#0.0),
                                          center := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.0), ccw := TRUE) = Status#Ok, expected := TRUE);
            Equal(actual := ccwArc.Length_um, expected := LINT#1570796);
            Equal(actual := Abs(ccwArc.Segment.Sweep_rad - PI / LREAL#2.0) < LREAL#1.0E-9, expected := TRUE);
            Equal(actual := cwArc.AddArc(startPoint := Point3Of(LREAL#1.0, LREAL#0.0, LREAL#0.0),
                                         endPoint := Point3Of(LREAL#0.0, LREAL#1.0, LREAL#0.0),
                                         center := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.0), ccw := FALSE) = Status#Ok, expected := TRUE);
            Equal(actual := cwArc.Length_um, expected := LINT#4712389);
            Equal(actual := Abs(cwArc.Segment.Sweep_rad + LREAL#1.5 * PI) < LREAL#1.0E-9, expected := TRUE);
            Equal(actual := helix.AddArc(startPoint := Point3Of(LREAL#1.0, LREAL#0.0, LREAL#0.0),
                                         endPoint := Point3Of(LREAL#1.0, LREAL#0.0, LREAL#2.0),
                                         center := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.0), ccw := TRUE) = Status#Ok, expected := TRUE);
            Equal(actual := helix.Length_um, expected := LINT#6593817);           // sqrt((2 pi)^2 + 2^2)
        END_METHOD

        // What AddLine / AddArc refuse, each counted; the path unchanged.
        {Test}
        METHOD PUBLIC refusals
            // vertical: an elevator's, not a carrier's
            Equal(actual := bad.AddLine(startPoint := Point3Of(LREAL#2.0, LREAL#0.0, LREAL#0.0),
                                        endPoint := Point3Of(LREAL#2.0, LREAL#0.0, LREAL#1.0)) = Status#Invalid, expected := TRUE);
            // the end not at the start's radius
            Equal(actual := bad.AddArc(startPoint := Point3Of(LREAL#2.0, LREAL#0.0, LREAL#0.0),
                                       endPoint := Point3Of(LREAL#2.0, LREAL#3.0, LREAL#0.0),
                                       center := Point3Of(LREAL#2.0, LREAL#1.0, LREAL#0.0), ccw := TRUE) = Status#Invalid, expected := TRUE);
            Equal(actual := bad.Defined, expected := FALSE);
            Equal(actual := bad.AddLine(startPoint := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.0),
                                        endPoint := Point3Of(LREAL#2.0, LREAL#0.0, LREAL#0.0)) = Status#Ok, expected := TRUE);
            // a second segment: a turn and a straight run are two carriers
            Equal(actual := bad.AddLine(startPoint := Point3Of(LREAL#2.0, LREAL#0.0, LREAL#0.0),
                                        endPoint := Point3Of(LREAL#4.0, LREAL#0.0, LREAL#0.0)) = Status#Full, expected := TRUE);
            Equal(actual := bad.Length_um, expected := LINT#2000000);
            Equal(actual := bad.Refused, expected := UDINT#3);
        END_METHOD
    END_CLASS

    {TestFixture}
    CLASS NetworkTest
        VAR
            line : Network;                         // a_line_checks only
            infeed, diverter, chute1, chute2 : ContinuousCarrier;     // a_line_checks only
            refuse : Network;                       // refusals only
            ra, rb, rc : ContinuousCarrier;         // refusals only
            other : Network;                        // refusals only
            gap : Network;                          // check_finds_an_unlinked_outlet only
            ga, gb, gc : ContinuousCarrier;         // check_finds_an_unlinked_outlet only
        END_VAR

        // infeed -> diverter; the diverter's outlets 0 and 1 to two chutes (sinks).
        {Test}
        METHOD PUBLIC a_line_checks
            // each carrier needs a path to pass its own ConfigurationCheck (a 1 m line will do)
            infeed.Path.AddLine(startPoint := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.0), endPoint := Point3Of(LREAL#1.0, LREAL#0.0, LREAL#0.0));
            diverter.Path.AddLine(startPoint := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.0), endPoint := Point3Of(LREAL#1.0, LREAL#0.0, LREAL#0.0));
            chute1.Path.AddLine(startPoint := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.0), endPoint := Point3Of(LREAL#1.0, LREAL#0.0, LREAL#0.0));
            chute2.Path.AddLine(startPoint := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.0), endPoint := Point3Of(LREAL#1.0, LREAL#0.0, LREAL#0.0));
            diverter.Outlets := INT#2;
            chute1.Outlets := INT#0;
            chute2.Outlets := INT#0;
            Equal(actual := line.Add(infeed), expected := UINT#1);
            Equal(actual := line.Add(diverter), expected := UINT#2);
            Equal(actual := line.Add(chute1), expected := UINT#3);
            Equal(actual := line.Add(chute2), expected := UINT#4);
            Equal(actual := diverter.CarrierId(), expected := UINT#2);
            Equal(actual := line.Connect(fromCarrier := infeed, outlet := INT#0, toCarrier := diverter, inlet := INT#0) = Status#Ok, expected := TRUE);
            Equal(actual := line.Connect(fromCarrier := diverter, outlet := INT#1, toCarrier := chute1, inlet := INT#0) = Status#Ok, expected := TRUE);
            Equal(actual := line.Connect(fromCarrier := diverter, outlet := INT#0, toCarrier := chute2, inlet := INT#0) = Status#Ok, expected := TRUE);
            Equal(actual := line.Check() = Status#Ok, expected := TRUE);
            Equal(actual := line.Checked, expected := TRUE);
            Equal(actual := line.Downstream(carrierId := UINT#2, outlet := INT#1), expected := UINT#3);
            Equal(actual := line.Downstream(carrierId := UINT#2, outlet := INT#0), expected := UINT#4);
            Equal(actual := line.DownstreamInlet(carrierId := UINT#1, outlet := INT#0), expected := INT#0);
            Equal(actual := line.Downstream(carrierId := UINT#9, outlet := INT#0), expected := UINT#0);
            Equal(actual := line.LinkCount, expected := INT#3);
        END_METHOD

        // Every refusal of Add and Connect, each counted; the network unchanged.
        {Test}
        METHOD PUBLIC refusals
            rb.Outlets := INT#5;                    // more than PORT_CAPACITY
            Equal(actual := refuse.Add(rb), expected := UINT#0);
            rb.Outlets := INT#1;
            Equal(actual := refuse.Add(ra), expected := UINT#1);
            Equal(actual := refuse.Add(ra), expected := UINT#0);                  // already numbered
            Equal(actual := refuse.Add(rb), expected := UINT#2);
            Equal(actual := refuse.Connect(fromCarrier := ra, outlet := INT#0, toCarrier := rc, inlet := INT#0) = Status#NotFound, expected := TRUE);
            Equal(actual := refuse.Connect(fromCarrier := ra, outlet := INT#0, toCarrier := ra, inlet := INT#0) = Status#Invalid, expected := TRUE);
            Equal(actual := refuse.Connect(fromCarrier := ra, outlet := INT#1, toCarrier := rb, inlet := INT#0) = Status#OutOfRange, expected := TRUE);
            Equal(actual := refuse.Connect(fromCarrier := ra, outlet := INT#0, toCarrier := rb, inlet := INT#0) = Status#Ok, expected := TRUE);
            Equal(actual := refuse.Connect(fromCarrier := ra, outlet := INT#0, toCarrier := rb, inlet := INT#0) = Status#Duplicate, expected := TRUE);
            Equal(actual := refuse.LinkCount, expected := INT#1);
            Equal(actual := refuse.Refused, expected := UDINT#6);
            Equal(actual := other.Check() = Status#Invalid, expected := TRUE);   // nothing added
            Equal(actual := other.FirstProblem = NetworkProblem#Empty, expected := TRUE);
        END_METHOD

        // An outlet left unlinked: Check fails and names it.
        {Test}
        METHOD PUBLIC check_finds_an_unlinked_outlet
            ga.Path.AddLine(startPoint := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.0), endPoint := Point3Of(LREAL#1.0, LREAL#0.0, LREAL#0.0));
            gb.Path.AddLine(startPoint := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.0), endPoint := Point3Of(LREAL#1.0, LREAL#0.0, LREAL#0.0));
            gc.Path.AddLine(startPoint := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.0), endPoint := Point3Of(LREAL#1.0, LREAL#0.0, LREAL#0.0));
            gb.Outlets := INT#2;
            gc.Outlets := INT#0;
            gap.Add(ga);
            gap.Add(gb);
            gap.Add(gc);
            gap.Connect(fromCarrier := ga, outlet := INT#0, toCarrier := gb, inlet := INT#0);
            gap.Connect(fromCarrier := gb, outlet := INT#0, toCarrier := gc, inlet := INT#0);
            Equal(actual := gap.Check() = Status#Invalid, expected := TRUE);
            Equal(actual := gap.Checked, expected := FALSE);
            Equal(actual := gap.CheckErrors, expected := INT#1);
            Equal(actual := gap.FirstProblem = NetworkProblem#UnlinkedOutlet, expected := TRUE);
            Equal(actual := gap.FirstErrorCarrier, expected := UINT#2);
            Equal(actual := gap.FirstErrorPort, expected := INT#1);
        END_METHOD
    END_CLASS

END_NAMESPACE
