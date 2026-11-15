USING AxDev.Types;          // Status
USING AxDev.Logistics;

// The sorting demo (docs/design/conveyor-network-plan.md), laid out like the
// simulator's demo layout. The wheel diverter is a short carrier of its own
// (the module), between the carrier feeding it and the one leaving straight
// on; its side outlet leaves its edge at 45 degrees onto belt_1, to chute 1.
// Straight on: belt_out, the arc belt curve, belt_2, to chute 2. Every carrier
// is one segment, a line or an arc. A control panel starts and stops the
// line. The routing is the policy below, plain program code: a load's
// route is decided 1.5 m before the wheels (even ids to chute 1, odd ids to
// chute 2), and the wheels are set for it 0.3 m before them.
// tools/sort_demo.py runs it against a plant model; tools/plant_topology.py
// draws and checks it.
//
//   accumulation (5 m) --> wheels (0.6 m) --outlet 0--> belt_out (3.4 m) --> curve (arc) --> belt_2 --> chute2
//                                         --outlet 1, 45 deg right--> belt_1 (2 m) --> chute1
NAMESPACE AxDev.Logistics.Demo

    CLASS SortDemo
        VAR CONSTANT PUBLIC
            INDUCT_EYE_UM : LINT := LINT#600000;        // the induction eye on the accumulation belt, 0.6 m
            CHUTE_EVEN : INT := INT#1;                  // the wheels' outlets
            CHUTE_ODD : INT := INT#0;                   // straight on
            DECIDE_UM : LINT := LINT#1500000;           // a load's route is decided 1.5 m before the wheels
            SWITCH_UM : LINT := LINT#300000;            // ... and the wheels set for it 0.3 m before them
        END_VAR
        VAR PUBLIC
            network : Network;
            loads : LoadManager;
            zone : Zone;
            panel : ControlPanel;
            induct : Induct;
            accumulation : ContinuousCarrier;
            wheels : ContinuousCarrier;
            belt_out : ContinuousCarrier;
            belt_1 : ContinuousCarrier;
            curve : ContinuousCarrier;
            belt_2 : ContinuousCarrier;
            chute1 : ContinuousCarrier;
            chute2 : ContinuousCarrier;
            Configured : Status;
            ToChute1 : UDINT := UDINT#0;                // the policy's answers
            ToChute2 : UDINT := UDINT#0;
        END_VAR

        /// The topology, following the layout; then Check.
        METHOD PUBLIC Configure : Status
            // the accumulation belt: 5 m, the induction eye at 0.6 m, a jam eye near its end
            accumulation.Kind := CarrierKind#Belt;
            accumulation.Path.AddLine(startPoint := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.8),
                                      endPoint := Point3Of(LREAL#5.0, LREAL#0.0, LREAL#0.8));
            accumulation.AddEye(s_um := INDUCT_EYE_UM, use := EyeUse#Occupied);
            accumulation.AddEye(s_um := LINT#4600000, use := EyeUse#Jam);
            // the wheel diverter: a 0.6 m module, a carrier of its own. Outlet 1 leaves
            // its right edge at 45 degrees (the wheels steer the load off gradually: it
            // cannot turn square, or change speed, at once); outlet 0 is straight on.
            // Which way each load goes, and when the wheels turn: Policy, below.
            wheels.Kind := CarrierKind#Diverter;
            wheels.Path.AddLine(startPoint := Point3Of(LREAL#5.0, LREAL#0.0, LREAL#0.8),
                                endPoint := Point3Of(LREAL#5.6, LREAL#0.0, LREAL#0.8));
            wheels.Outlets := INT#2;
            wheels.PlaceOutlet(outlet := INT#1, s_um := LINT#300000, lateral_m := REAL#-0.25,        // its right edge
                               relYaw_rad := REAL#-0.7853982);                                     // -45 degrees
            // straight on: belt_out, then the arc belt curve, then belt_2 to chute 2
            belt_out.Kind := CarrierKind#Belt;
            belt_out.Path.AddLine(startPoint := Point3Of(LREAL#5.6, LREAL#0.0, LREAL#0.8),
                                  endPoint := Point3Of(LREAL#9.0, LREAL#0.0, LREAL#0.8));
            curve.Kind := CarrierKind#Belt;
            curve.Path.AddArc(startPoint := Point3Of(LREAL#9.0, LREAL#0.0, LREAL#0.8),
                              endPoint := Point3Of(LREAL#10.0, LREAL#1.0, LREAL#0.8),
                              center := Point3Of(LREAL#9.0, LREAL#1.0, LREAL#0.8), ccw := TRUE);
            belt_2.Kind := CarrierKind#Belt;
            belt_2.Path.AddLine(startPoint := Point3Of(LREAL#10.0, LREAL#1.0, LREAL#0.8),
                                endPoint := Point3Of(LREAL#10.0, LREAL#2.5, LREAL#0.8));
            // the side: belt_1, 2 m at 45 degrees from the wheels' edge, to chute 1
            belt_1.Kind := CarrierKind#Belt;
            belt_1.Width_m := REAL#0.4;                 // 0.4 m at 45 degrees: 0.57 m of the 0.6 m wheels' edge
            belt_1.Path.AddLine(startPoint := Point3Of(LREAL#5.3, LREAL#-0.25, LREAL#0.8),
                                endPoint := Point3Of(LREAL#6.7142136, LREAL#-1.6642136, LREAL#0.8));
            // the chutes: short sinks, each with a full eye and its lamp
            chute1.Kind := CarrierKind#Chute;
            chute1.Width_m := REAL#0.4;
            chute1.Outlets := INT#0;
            chute1.Path.AddLine(startPoint := Point3Of(LREAL#6.7142136, LREAL#-1.6642136, LREAL#0.8),
                                endPoint := Point3Of(LREAL#7.1384776, LREAL#-2.0884776, LREAL#0.4));
            chute1.AddEye(s_um := LINT#500000, use := EyeUse#Full);
            chute2.Kind := CarrierKind#Chute;
            chute2.Outlets := INT#0;
            chute2.Path.AddLine(startPoint := Point3Of(LREAL#10.0, LREAL#2.5, LREAL#0.8),
                                endPoint := Point3Of(LREAL#10.0, LREAL#3.1, LREAL#0.4));
            chute2.AddEye(s_um := LINT#500000, use := EyeUse#Full);
            panel.Placement := Point3Of(LREAL#1.0, LREAL#-1.5, LREAL#1.2);
            // the network and the zone
            network.Add(accumulation);
            network.Add(wheels);
            network.Add(belt_out);
            network.Add(belt_1);
            network.Add(curve);
            network.Add(belt_2);
            network.Add(chute1);
            network.Add(chute2);
            network.Connect(fromCarrier := accumulation, outlet := INT#0, toCarrier := wheels, inlet := INT#0);
            network.Connect(fromCarrier := wheels, outlet := CHUTE_EVEN, toCarrier := belt_1, inlet := INT#0);
            network.Connect(fromCarrier := belt_1, outlet := INT#0, toCarrier := chute1, inlet := INT#0);
            network.Connect(fromCarrier := wheels, outlet := CHUTE_ODD, toCarrier := belt_out, inlet := INT#0);
            network.Connect(fromCarrier := belt_out, outlet := INT#0, toCarrier := curve, inlet := INT#0);
            network.Connect(fromCarrier := curve, outlet := INT#0, toCarrier := belt_2, inlet := INT#0);
            network.Connect(fromCarrier := belt_2, outlet := INT#0, toCarrier := chute2, inlet := INT#0);
            zone.Add(accumulation);
            zone.Add(wheels);
            zone.Add(belt_out);
            zone.Add(belt_1);
            zone.Add(curve);
            zone.Add(belt_2);
            zone.Add(chute1);
            zone.Add(chute2);
            Configured := network.Check();
            Configure := Configured;
        END_METHOD

        /// Every scan: inputs are in the carriers' and the panel's fields.
        METHOD PUBLIC Run
            VAR_INPUT
                now_ns : LINT;
            END_VAR
            IF Configured <> Status#Ok THEN
                RETURN;                                 // a topology that failed its check never runs (S1)
            END_IF;
            zone.Command(start := panel.StartButton, stop := panel.StopButton, reset := panel.ResetButton);
            accumulation.Sense(now_ns := now_ns);
            wheels.Sense(now_ns := now_ns);
            belt_out.Sense(now_ns := now_ns);
            belt_1.Sense(now_ns := now_ns);
            curve.Sense(now_ns := now_ns);
            belt_2.Sense(now_ns := now_ns);
            chute1.Sense(now_ns := now_ns);
            chute2.Sense(now_ns := now_ns);
            induct.Update(network := network, loads := loads, carrierId := accumulation.CarrierId(),
                          eyeS_um := INDUCT_EYE_UM, rose := accumulation.Eyes[0].Rose, fell := accumulation.Eyes[0].Fell,
                          riseTravel_um := accumulation.Eyes[0].RiseTravel_um,
                          fallTravel_um := accumulation.Eyes[0].FallTravel_um, now_ns := now_ns);
            loads.Advance(network := network, now_ns := now_ns);
            THIS.Policy();
            chute1.Act(permit := zone.Running);         // downstream first
            chute2.Act(permit := zone.Running);
            belt_1.Act(permit := zone.Running);
            belt_2.Act(permit := zone.Running);
            curve.Act(permit := zone.Running);
            belt_out.Act(permit := zone.Running);
            wheels.Act(permit := zone.Running);
            accumulation.Act(permit := zone.Running);
            panel.Update(running := zone.Running, faulted := zone.Faulted, now_ns := now_ns);
        END_METHOD

        /// The routing policy: program code (design 4.4).
        /// 1. Decide: the next load to reach the wheels gets its route once it is
        ///    DECIDE_UM before them: even ids to chute 1, odd ids to chute 2.
        /// 2. The wheels follow the load that is physically there, in rising
        ///    priority (the last that applies wins): the next load, once it is
        ///    SWITCH_UM before them; a load whose tail is still on them; the load
        ///    on them. With none, straight on.
        METHOD PRIVATE Policy
            VAR_TEMP
                i : DINT;
                d : LINT;
                load : TrackedLoad;
            END_VAR
            // 1. decide
            IF loads.Leading(network := network, carrierId := accumulation.CarrierId(), index => i, toEnd_um => d)
               AND d <= DECIDE_UM THEN
                loads.Get(index := i, load => load);
                IF load.Route < INT#0 THEN
                    IF load.Id MOD UDINT#2 = UDINT#0 THEN
                        loads.SetRoute(index := i, outlet := CHUTE_EVEN);
                        ToChute1 := ToChute1 + UDINT#1;
                    ELSE
                        loads.SetRoute(index := i, outlet := CHUTE_ODD);
                        ToChute2 := ToChute2 + UDINT#1;
                    END_IF;
                END_IF;
            END_IF;
            // 2. the wheels
            wheels.ActiveOutlet := CHUTE_ODD;
            IF loads.Leading(network := network, carrierId := accumulation.CarrierId(), index => i, toEnd_um => d)
               AND d <= SWITCH_UM THEN
                loads.Get(index := i, load => load);
                IF load.Route >= INT#0 THEN
                    wheels.ActiveOutlet := load.Route;
                END_IF;
            END_IF;
            IF loads.Trailing(network := network, carrierId := belt_out.CarrierId(), index => i, fromStart_um => d) THEN
                loads.Get(index := i, load => load);
                IF d < load.Length_um / LINT#2 THEN
                    wheels.ActiveOutlet := CHUTE_ODD;
                END_IF;
            END_IF;
            IF loads.Trailing(network := network, carrierId := belt_1.CarrierId(), index => i, fromStart_um => d) THEN
                loads.Get(index := i, load => load);
                IF d < load.Length_um / LINT#2 THEN
                    wheels.ActiveOutlet := CHUTE_EVEN;
                END_IF;
            END_IF;
            IF loads.Leading(network := network, carrierId := wheels.CarrierId(), index => i, toEnd_um => d) THEN
                loads.Get(index := i, load => load);
                IF load.Route >= INT#0 THEN
                    wheels.ActiveOutlet := load.Route;
                END_IF;
            END_IF;
        END_METHOD
    END_CLASS

END_NAMESPACE
