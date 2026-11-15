USING AxDev.Types;          // Status
USING AxDev.Logistics;      // Network, ContinuousCarrier, CarrierKind, Point3Of, ControlPanel

// A small programmed topology for tools/plant_topology.py and its tests
// (docs/design/conveyor-network-plan.md, step 1): an infeed belt, a wheel
// diverter (a 0.6 m module, a carrier of its own) with a side outlet at 45
// degrees to chute 1, a run belt, a curved belt and a straight one (every
// carrier is one segment), and chute 2 at the end; an induction belt merging
// onto the infeed's left edge at 45 degrees (a side inlet: Width_m matters); a
// control panel beside the infeed. Topology only: nothing is run here.
NAMESPACE AxDev.Fixtures

    CLASS DemoPlant
        VAR PUBLIC
            network : Network;
            panel : ControlPanel;
            induction : ContinuousCarrier;
            infeed : ContinuousCarrier;
            diverter : ContinuousCarrier;
            run : ContinuousCarrier;
            curve : ContinuousCarrier;
            straight : ContinuousCarrier;
            chute1 : ContinuousCarrier;
            chute2 : ContinuousCarrier;
        END_VAR

        METHOD PUBLIC Configure : Status
            // paths, following the layout (z = 0.8 m: the belts' height)
            infeed.Kind := CarrierKind#Belt;
            infeed.Path.AddLine(startPoint := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.8),
                                endPoint := Point3Of(LREAL#4.0, LREAL#0.0, LREAL#0.8));
            infeed.AddEye(s_um := LINT#600000, use := EyeUse#Occupied);
            infeed.Inlets := INT#2;                 // 0: its start; 1: the induction belt, on its left edge
            infeed.PlaceInlet(inlet := INT#1, s_um := LINT#2000000, lateral_m := REAL#0.25,
                              relYaw_rad := REAL#-0.7853982);   // arriving at 45 degrees: 0.71 m of the edge
            induction.Kind := CarrierKind#Belt;
            induction.Path.AddLine(startPoint := Point3Of(LREAL#0.9393398, LREAL#1.3106602, LREAL#0.8),
                                   endPoint := Point3Of(LREAL#2.0, LREAL#0.25, LREAL#0.8));
            induction.AddEye(s_um := LINT#300000, use := EyeUse#Occupied);   // its induction eye
            diverter.Kind := CarrierKind#Diverter;  // the wheel module
            diverter.Outlets := INT#2;              // 0: straight on, 1: the side branch to chute 1
            diverter.Path.AddLine(startPoint := Point3Of(LREAL#4.0, LREAL#0.0, LREAL#0.8),
                                  endPoint := Point3Of(LREAL#4.6, LREAL#0.0, LREAL#0.8));
            diverter.PlaceOutlet(outlet := INT#1, s_um := LINT#300000, lateral_m := REAL#-0.25,      // its right edge
                                 relYaw_rad := REAL#-0.7853982);                                  // wheels, 45 degrees
            run.Kind := CarrierKind#Belt;
            run.Path.AddLine(startPoint := Point3Of(LREAL#4.6, LREAL#0.0, LREAL#0.8),
                             endPoint := Point3Of(LREAL#8.0, LREAL#0.0, LREAL#0.8));
            run.AddEye(s_um := LINT#500000, use := EyeUse#Jam);
            curve.Kind := CarrierKind#Belt;         // one arc
            curve.Path.AddArc(startPoint := Point3Of(LREAL#8.0, LREAL#0.0, LREAL#0.8),
                              endPoint := Point3Of(LREAL#10.0, LREAL#2.0, LREAL#0.8),
                              center := Point3Of(LREAL#8.0, LREAL#2.0, LREAL#0.8), ccw := TRUE);
            straight.Kind := CarrierKind#Roller;    // one line
            straight.Path.AddLine(startPoint := Point3Of(LREAL#10.0, LREAL#2.0, LREAL#0.8),
                                  endPoint := Point3Of(LREAL#10.0, LREAL#4.0, LREAL#0.8));
            chute1.Kind := CarrierKind#Chute;
            chute1.Outlets := INT#0;                // sinks
            chute1.Width_m := REAL#0.4;             // 0.4 m at 45 degrees: 0.57 m of the 0.6 m module's edge
            chute1.Path.AddLine(startPoint := Point3Of(LREAL#4.3, LREAL#-0.25, LREAL#0.8),
                                endPoint := Point3Of(LREAL#5.3606602, LREAL#-1.3106602, LREAL#0.3));
            chute1.AddEye(s_um := LINT#1300000, use := EyeUse#Full);
            chute2.Kind := CarrierKind#Chute;
            chute2.Outlets := INT#0;
            chute2.Path.AddLine(startPoint := Point3Of(LREAL#10.0, LREAL#4.0, LREAL#0.8),
                                endPoint := Point3Of(LREAL#10.0, LREAL#5.5, LREAL#0.3));
            chute2.AddEye(s_um := LINT#1300000, use := EyeUse#Full);
            panel.Placement := Point3Of(LREAL#1.0, LREAL#-1.5, LREAL#1.2);
            // the network
            network.Add(infeed);
            network.Add(induction);
            network.Add(diverter);
            network.Add(run);
            network.Add(curve);
            network.Add(straight);
            network.Add(chute1);
            network.Add(chute2);
            network.Connect(fromCarrier := induction, outlet := INT#0, toCarrier := infeed, inlet := INT#1);
            network.Connect(fromCarrier := infeed, outlet := INT#0, toCarrier := diverter, inlet := INT#0);
            network.Connect(fromCarrier := diverter, outlet := INT#0, toCarrier := run, inlet := INT#0);
            network.Connect(fromCarrier := run, outlet := INT#0, toCarrier := curve, inlet := INT#0);
            network.Connect(fromCarrier := diverter, outlet := INT#1, toCarrier := chute1, inlet := INT#0);
            network.Connect(fromCarrier := curve, outlet := INT#0, toCarrier := straight, inlet := INT#0);
            network.Connect(fromCarrier := straight, outlet := INT#0, toCarrier := chute2, inlet := INT#0);
            Configure := network.Check();
        END_METHOD
    END_CLASS

END_NAMESPACE
