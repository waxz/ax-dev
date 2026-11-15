USING AxDev.Types;              // Status
USING AxDev.Math;               // TravelFromCounts
USING System.Math;              // Abs
USING AxDev.Logistics;          // Network, ContinuousCarrier, CarrierKind, EyeUse, Point3Of, Zone, ControlPanel
USING AxDev.SimExchange;        // AnyBeamBlocked
USING AxDev.Schedule;           // IClock, ScanMetrics

// The merge demo (python_sim/merge_demo.json) on the network classes: plan
// step 2b.4, "the control panel runs every belt". Positions follow the layout
// as the designer gives them for AX (its "AX / PLC geometry", or
// `python ax_geometry.py merge_demo.json --st`): every path's start and end,
// every eye's distance along its belt. The topology (links, kinds, the
// wheels' leads) and the I/O are written here by hand.
//
//   belt_5_a (2.5 m) --------------------------------------> infeed inlet 0
//   belt_2_a (1.5) > _b > _c > _d > _e (0.3 each) > belt_2 (cut, 0.5) --> infeed inlet 1, left edge, 2 m
//   belt_4_a ...                                          > belt_4 ------> infeed inlet 2, right edge, 3 m
//   belt_3_a ...                                          > belt_3 ------> infeed inlet 3, left edge, 4 m
//   infeed (8 m) > wheels (1 m) -outlet 0-> belt_out > curve (arc) > belt_6 > chute2
//                                  -outlet 1, right edge, 30 deg-> belt_7 (cut start) > chute1
//
// Every belt's travel comes from its drive's encoder (ReadDrives, plan 2c.0).
// Loads are tracked (plan 2c.1b, TrackLoads): created at each induction's IR
// eye (its length measured; the width a default), measured again by the side
// inductions' laser banners (length, width, where across), carried along the
// carriers' travel and shown to the simulator, which checks them (ShowLoads).
// Not yet (plan step 3a): routing (the wheels stay straight on:
// every load to chute 2), merge scheduling (loads merging at the inductions
// may collide: the simulator counts them). The metering belts are declared
// speed-select in the design (review 22); the simulator drives every belt by
// run bit and speed, so here every belt gets its design speed.
NAMESPACE AxDev.Tests.PlantDemo

    CLASS PUBLIC FINAL MergeLine
        VAR CONSTANT PUBLIC
            Z_M : LREAL := LREAL#0.75;                  // the belts' top (the simulator's BELT_TOP)
            V_MAIN_MPS : REAL := REAL#2.0;
            V_SYNC_MPS : REAL := REAL#2.3094;           // the belts at 30 degrees: 2 m/s along the infeed (2 / cos 30)
            HZ_PER_MPS : REAL := REAL#20.0;             // the belt commanded in Hz (belt_2): 50 Hz = 2.5 m/s: 46.2 Hz
            // the drives' position feedback: every belt has a measuring wheel of 10 000 counts per metre
            // (the simulator's countsPerM), so one scale; on a real line: each belt's measured value
            BELT_UM_PER_COUNT : LREAL := LREAL#100.0;
            CARRIERS : INT := INT#27;                   // every carrier, registered once (List)
            SLOTS : INT := INT#16;                      // the layout's trackedLoads: the loads shown at a time
            BANNER_BEAMS : INT := INT#16;               // the gates' laser banners: the layout's laserCount
            BANNER_PITCH_UM : LINT := LINT#30000;       // ... and beamDistance (30 mm); test_plant_demo checks both
            GAUGE_MATCH_UM : LINT := LINT#400000;       // a banner's pass belongs to the load this near it
            EYE_SPOT_UM : LINT := LINT#50000;           // the layout's IR eyes see 50 mm along the travel (their width)
            FAULT_LAMP_BLINK : BYTE := BYTE#2;          // panel_fault is a lamp mode: 0 off, 1 on, 2 blink
            HELD_BLINK_NS : LINT := LINT#500000000;     // held (a chute full): RUN blinks, 0.5 s on, 0.5 s off
            // the eyes' numbers (AddEye's eye: Eyes[EYE_GATE] is the gate, whatever the order of the calls)
            EYE_INDUCT : INT := INT#0;                  // on each induction's metering belt
            EYE_GATE : INT := INT#1;
            EYE_JAM : INT := INT#0;                     // infeed, belt_6, belt_7
            EYE_FULL : INT := INT#0;                    // the chutes
            // the side induction a carrier belongs to: its client's Hold stops it (ActAll)
            SIDE_NONE : INT := INT#0;
            SIDE_2 : INT := INT#2;
            SIDE_4 : INT := INT#4;
            SIDE_3 : INT := INT#3;
            NO_DRIVE : INT := INT#-1;                   // Put: a chute (no drive in the tags)
        END_VAR
        VAR CONSTANT PUBLIC
            // Run's stages, timed in Timing (the program times the link around it)
            STAGE_LINK_IN : INT := INT#0;               // the program: receive, the tags, the heartbeat
            STAGE_INPUTS : INT := INT#1;                // the tags into the line, the drives' travel
            STAGE_SENSE : INT := INT#2;                 // the zone, every carrier's eyes
            STAGE_TRACK : INT := INT#3;                 // the loads: inductions, gates, advance, requests
            STAGE_ACT : INT := INT#4;                   // every carrier's command, the panel
            STAGE_OUTPUTS : INT := INT#5;               // the drives, the loads shown, the lamps
            STAGE_LINK_OUT : INT := INT#6;              // the program: the tags out, send
        END_VAR
        VAR PUBLIC
            // the scan's timing (the program: Begin, Finish, the link's stages); Run marks its own
            // stages on Clock - none without one (the tests' frames)
            Clock : IClock;
            Timing : ScanMetrics;
            network : Network;
            zone : Zone;
            panel : ControlPanel;
            // the straight induction
            belt_5_a : ContinuousCarrier;
            // the side inductions: metering, the sync section, the cut belt onto the infeed's edge
            belt_2_a, belt_2_b, belt_2_c, belt_2_d, belt_2_e, belt_2 : ContinuousCarrier;
            belt_4_a, belt_4_b, belt_4_c, belt_4_d, belt_4_e, belt_4 : ContinuousCarrier;
            belt_3_a, belt_3_b, belt_3_c, belt_3_d, belt_3_e, belt_3 : ContinuousCarrier;
            // the main line, the wheels and the two ways out
            infeed, wheels, belt_out, curve, belt_6, belt_7 : ContinuousCarrier;
            chute1, chute2 : ContinuousCarrier;
            Configured : Status := Status#NotConfigured;
            ChuteFull : BOOL := FALSE;                  // a chute is full: the line holds until it is emptied
            PlantStalled : BOOL := FALSE;               // the simulator's heartbeat stands still: the line holds
            // the loads (plan 2c.1b)
            loads : LoadManager;
            induct_5, induct_2, induct_4, induct_3 : Induct;           // the IR eyes: create, length
            gate_2, gate_4, gate_3 : BannerGate;                       // the laser banners: length, width, across, place
            Gauged : UDINT := UDINT#0;                  // banner passes applied to a load (the gates' sum)
            GaugeMisses : UDINT := UDINT#0;             // ... with no load at the banner when the pass began
            EyeGated : UDINT := UDINT#0;                // the straight induction's IR gate: loads re-measured and placed
            EyeGateMisses : UDINT := UDINT#0;           // ... a pass with no load near it
            Shown : INT := INT#0;                       // loads shown this scan (ShowLoads)
            // the side inductions ask the slot server before a load goes into the merge (plan 2c.2,
            // design 4.8): no server yet, so a client that asked holds its induction (Hold)
            UseScheduler : BOOL := TRUE;                // FALSE: the side inductions run on unscheduled
            exchange : SlotExchange;                    // Requests / Responses (no server writes Responses yet)
            client_2, client_4, client_3 : InductionController;
            NotShown : UDINT := UDINT#0;                // scans with more loads than SLOTS
        END_VAR
        VAR PRIVATE
            _scan : ARRAY[0..CARRIERS - 1] OF ICarrierScan;     // every carrier, upstream first (List)
            _side : ARRAY[0..CARRIERS - 1] OF INT;              // ... its side induction (SIDE_*)
            _drive : ARRAY[0..CARRIERS - 1] OF INT;             // ... its drive in the tag arrays (Plant_TagIndex)
            _hz : ARRAY[0..CARRIERS - 1] OF BOOL;               // ... commanded in Hz (beltFreq*), else m/s (beltVfd*)
            _counts : ARRAY[0..CARRIERS - 1] OF UDINT;          // ... its encoder count last scan
            _n : INT := INT#0;
            ix : Plant_TagIndex;                        // the devices' places in the tag arrays (generated)
            _drivesValid : BOOL := FALSE;               // ReadDrives: the counts are the plant's (link, heartbeat)
            _frame : UINT := UINT#0;                    // ShowLoads: the simulator step the loads are of
            _cursor : INT := INT#0;                     // ShowLoads: the next load slot to look at
        END_VAR

        /// The topology, following the layout; then the network's Check.
        METHOD PUBLIC Configure : Status
            // -- the straight induction --------------------------------------------------------------
            belt_5_a.Path.AddLine(startPoint := Point3Of(LREAL#-2.5, LREAL#0.0, Z_M),
                                  endPoint := Point3Of(LREAL#0.0, LREAL#0.0, Z_M));
            belt_5_a.AddEye(s_um := LINT#500000, use := EyeUse#Occupied, eye := EYE_INDUCT);       // belt_5_induct
            belt_5_a.AddEye(s_um := LINT#1250000, use := EyeUse#Occupied, eye := EYE_GATE);      // belt_5_gate
            // -- induction 2, onto the infeed's left edge at 2 m ----------------------------------------
            belt_2_a.Path.AddLine(startPoint := Point3Of(LREAL#-0.771281, LREAL#1.85, Z_M),
                                  endPoint := Point3Of(LREAL#0.527757, LREAL#1.1, Z_M));
            belt_2_a.AddEye(s_um := LINT#400000, use := EyeUse#Occupied, eye := EYE_INDUCT);       // belt_2_induct
            belt_2_a.AddEye(s_um := LINT#1500000, use := EyeUse#Presence, eye := EYE_GATE);      // belt_2_gate: a laser banner, at the joint
            belt_2_b.Path.AddLine(startPoint := Point3Of(LREAL#0.527757, LREAL#1.1, Z_M),
                                  endPoint := Point3Of(LREAL#0.787564, LREAL#0.95, Z_M));
            belt_2_c.Path.AddLine(startPoint := Point3Of(LREAL#0.787564, LREAL#0.95, Z_M),
                                  endPoint := Point3Of(LREAL#1.047372, LREAL#0.8, Z_M));
            belt_2_d.Path.AddLine(startPoint := Point3Of(LREAL#1.047372, LREAL#0.8, Z_M),
                                  endPoint := Point3Of(LREAL#1.30718, LREAL#0.65, Z_M));
            belt_2_e.Path.AddLine(startPoint := Point3Of(LREAL#1.30718, LREAL#0.65, Z_M),
                                  endPoint := Point3Of(LREAL#1.566987, LREAL#0.5, Z_M));
            belt_2.Path.AddLine(startPoint := Point3Of(LREAL#1.566987, LREAL#0.5, Z_M),      // its end cut
                                endPoint := Point3Of(LREAL#2.0, LREAL#0.25, Z_M));               // along the edge
            // -- induction 4, onto the infeed's right edge at 3 m ---------------------------------------
            belt_4_a.Path.AddLine(startPoint := Point3Of(LREAL#0.228719, LREAL#-1.85, Z_M),
                                  endPoint := Point3Of(LREAL#1.527757, LREAL#-1.1, Z_M));
            belt_4_a.AddEye(s_um := LINT#400000, use := EyeUse#Occupied, eye := EYE_INDUCT);       // belt_4_induct
            belt_4_a.AddEye(s_um := LINT#1500000, use := EyeUse#Presence, eye := EYE_GATE);      // belt_4_gate
            belt_4_b.Path.AddLine(startPoint := Point3Of(LREAL#1.527757, LREAL#-1.1, Z_M),
                                  endPoint := Point3Of(LREAL#1.787564, LREAL#-0.95, Z_M));
            belt_4_c.Path.AddLine(startPoint := Point3Of(LREAL#1.787564, LREAL#-0.95, Z_M),
                                  endPoint := Point3Of(LREAL#2.047372, LREAL#-0.8, Z_M));
            belt_4_d.Path.AddLine(startPoint := Point3Of(LREAL#2.047372, LREAL#-0.8, Z_M),
                                  endPoint := Point3Of(LREAL#2.30718, LREAL#-0.65, Z_M));
            belt_4_e.Path.AddLine(startPoint := Point3Of(LREAL#2.30718, LREAL#-0.65, Z_M),
                                  endPoint := Point3Of(LREAL#2.566987, LREAL#-0.5, Z_M));
            belt_4.Path.AddLine(startPoint := Point3Of(LREAL#2.566987, LREAL#-0.5, Z_M),
                                endPoint := Point3Of(LREAL#3.0, LREAL#-0.25, Z_M));
            // -- induction 3, onto the infeed's left edge at 4 m ----------------------------------------
            belt_3_a.Path.AddLine(startPoint := Point3Of(LREAL#1.228719, LREAL#1.85, Z_M),
                                  endPoint := Point3Of(LREAL#2.527757, LREAL#1.1, Z_M));
            belt_3_a.AddEye(s_um := LINT#400000, use := EyeUse#Occupied, eye := EYE_INDUCT);       // belt_3_induct
            belt_3_a.AddEye(s_um := LINT#1500000, use := EyeUse#Presence, eye := EYE_GATE);      // belt_3_gate
            belt_3_b.Path.AddLine(startPoint := Point3Of(LREAL#2.527757, LREAL#1.1, Z_M),
                                  endPoint := Point3Of(LREAL#2.787564, LREAL#0.95, Z_M));
            belt_3_c.Path.AddLine(startPoint := Point3Of(LREAL#2.787564, LREAL#0.95, Z_M),
                                  endPoint := Point3Of(LREAL#3.047372, LREAL#0.8, Z_M));
            belt_3_d.Path.AddLine(startPoint := Point3Of(LREAL#3.047372, LREAL#0.8, Z_M),
                                  endPoint := Point3Of(LREAL#3.30718, LREAL#0.65, Z_M));
            belt_3_e.Path.AddLine(startPoint := Point3Of(LREAL#3.30718, LREAL#0.65, Z_M),
                                  endPoint := Point3Of(LREAL#3.566987, LREAL#0.5, Z_M));
            belt_3.Path.AddLine(startPoint := Point3Of(LREAL#3.566987, LREAL#0.5, Z_M),
                                endPoint := Point3Of(LREAL#4.0, LREAL#0.25, Z_M));
            // -- the infeed: four inlets, the side ones on its edges ------------------------------------
            infeed.Path.AddLine(startPoint := Point3Of(LREAL#0.0, LREAL#0.0, Z_M),
                                endPoint := Point3Of(LREAL#8.0, LREAL#0.0, Z_M));
            infeed.Inlets := INT#4;                     // 0: belt_5_a (its start); 1-3: belt_2, belt_4, belt_3
            infeed.PlaceInlet(inlet := INT#1, s_um := LINT#2000000, lateral_m := REAL#0.25, relYaw_rad := REAL#-0.5235988);
            infeed.PlaceInlet(inlet := INT#2, s_um := LINT#3000000, lateral_m := REAL#-0.25, relYaw_rad := REAL#0.5235988);
            infeed.PlaceInlet(inlet := INT#3, s_um := LINT#4000000, lateral_m := REAL#0.25, relYaw_rad := REAL#-0.5235988);
            infeed.AddEye(s_um := LINT#7750000, use := EyeUse#Jam, eye := EYE_JAM);             // infeed_jam
            // -- the wheel diverter: a 1 m carrier of its own (review 18; 1 m: belt_7 meets it at 30 deg) -
            wheels.Kind := CarrierKind#Diverter;
            wheels.Path.AddLine(startPoint := Point3Of(LREAL#8.0, LREAL#0.0, Z_M),
                                endPoint := Point3Of(LREAL#9.0, LREAL#0.0, Z_M));
            wheels.Outlets := INT#2;                    // 0: straight on; 1: its right edge, 30 degrees, to belt_7
            wheels.PlaceOutlet(outlet := INT#1, s_um := LINT#500000, lateral_m := REAL#-0.25,
                               relYaw_rad := REAL#-0.5235988);
            // no routing yet (plan step 3a): every load straight on (no route: outlet 0), to chute 2
            // -- straight on: belt_out, the arc, belt_6, chute 2 ----------------------------------------
            belt_out.Path.AddLine(startPoint := Point3Of(LREAL#9.0, LREAL#0.0, Z_M),
                                  endPoint := Point3Of(LREAL#11.0, LREAL#0.0, Z_M));
            curve.Path.AddArc(startPoint := Point3Of(LREAL#11.0, LREAL#0.0, Z_M),
                              endPoint := Point3Of(LREAL#12.0, LREAL#1.0, Z_M),
                              center := Point3Of(LREAL#11.0, LREAL#1.0, Z_M), ccw := TRUE);
            belt_6.Path.AddLine(startPoint := Point3Of(LREAL#12.0, LREAL#1.0, Z_M),
                                endPoint := Point3Of(LREAL#12.0, LREAL#2.5, Z_M));
            belt_6.AddEye(s_um := LINT#1250000, use := EyeUse#Jam, eye := EYE_JAM);             // chute_2_eye: chute 2 backing up
            chute2.Kind := CarrierKind#Chute;
            chute2.Outlets := INT#0;
            chute2.Path.AddLine(startPoint := Point3Of(LREAL#12.0, LREAL#2.5, Z_M),
                                endPoint := Point3Of(LREAL#12.0, LREAL#2.875, Z_M));
            chute2.AddEye(s_um := LINT#375000, use := EyeUse#Full, eye := EYE_FULL);             // chute_2_full (the simulator's count)
            chute2.FullTime_ns := LINT#0;               // the simulator's full signal is the bin's state: no delay
            // -- the branch: belt_7, its start cut along the wheels' edge, to chute 1 -------------------
            belt_7.Path.AddLine(startPoint := Point3Of(LREAL#8.5, LREAL#-0.25, Z_M),
                                endPoint := Point3Of(LREAL#10.491858, LREAL#-1.4, Z_M));
            belt_7.AddEye(s_um := LINT#2050169, use := EyeUse#Jam, eye := EYE_JAM);             // chute_1_eye: chute 1 backing up
            chute1.Kind := CarrierKind#Chute;
            chute1.Outlets := INT#0;
            chute1.Path.AddLine(startPoint := Point3Of(LREAL#10.491858, LREAL#-1.4, Z_M),       // on from belt_7,
                                endPoint := Point3Of(LREAL#10.751666, LREAL#-1.55, Z_M));      // 0.3 m into the bin
            chute1.AddEye(s_um := LINT#300000, use := EyeUse#Full, eye := EYE_FULL);             // chute_1_full
            chute1.FullTime_ns := LINT#0;
            // -- the sensors' settings, the slot clients ----------------------------------------------------
            induct_5.Spot_um := EYE_SPOT_UM;
            induct_2.Spot_um := EYE_SPOT_UM;
            induct_4.Spot_um := EYE_SPOT_UM;
            induct_3.Spot_um := EYE_SPOT_UM;
            THIS.SetBanner(gate := gate_2);
            THIS.SetBanner(gate := gate_4);
            THIS.SetBanner(gate := gate_3);
            client_2.Index := INT#0;                    // the slot exchange's entries
            client_4.Index := INT#1;
            client_3.Index := INT#2;
            panel.Placement := Point3Of(LREAL#-2.0, LREAL#-3.0, LREAL#1.2);
            // -- every carrier once: its design speed, the network, the zone, the scan; then the links --
            THIS.List();
            network.Connect(fromCarrier := belt_5_a, outlet := INT#0, toCarrier := infeed, inlet := INT#0);
            network.Connect(fromCarrier := belt_2_a, outlet := INT#0, toCarrier := belt_2_b, inlet := INT#0);
            network.Connect(fromCarrier := belt_2_b, outlet := INT#0, toCarrier := belt_2_c, inlet := INT#0);
            network.Connect(fromCarrier := belt_2_c, outlet := INT#0, toCarrier := belt_2_d, inlet := INT#0);
            network.Connect(fromCarrier := belt_2_d, outlet := INT#0, toCarrier := belt_2_e, inlet := INT#0);
            network.Connect(fromCarrier := belt_2_e, outlet := INT#0, toCarrier := belt_2, inlet := INT#0);
            network.Connect(fromCarrier := belt_2, outlet := INT#0, toCarrier := infeed, inlet := INT#1);
            network.Connect(fromCarrier := belt_4_a, outlet := INT#0, toCarrier := belt_4_b, inlet := INT#0);
            network.Connect(fromCarrier := belt_4_b, outlet := INT#0, toCarrier := belt_4_c, inlet := INT#0);
            network.Connect(fromCarrier := belt_4_c, outlet := INT#0, toCarrier := belt_4_d, inlet := INT#0);
            network.Connect(fromCarrier := belt_4_d, outlet := INT#0, toCarrier := belt_4_e, inlet := INT#0);
            network.Connect(fromCarrier := belt_4_e, outlet := INT#0, toCarrier := belt_4, inlet := INT#0);
            network.Connect(fromCarrier := belt_4, outlet := INT#0, toCarrier := infeed, inlet := INT#2);
            network.Connect(fromCarrier := belt_3_a, outlet := INT#0, toCarrier := belt_3_b, inlet := INT#0);
            network.Connect(fromCarrier := belt_3_b, outlet := INT#0, toCarrier := belt_3_c, inlet := INT#0);
            network.Connect(fromCarrier := belt_3_c, outlet := INT#0, toCarrier := belt_3_d, inlet := INT#0);
            network.Connect(fromCarrier := belt_3_d, outlet := INT#0, toCarrier := belt_3_e, inlet := INT#0);
            network.Connect(fromCarrier := belt_3_e, outlet := INT#0, toCarrier := belt_3, inlet := INT#0);
            network.Connect(fromCarrier := belt_3, outlet := INT#0, toCarrier := infeed, inlet := INT#3);
            network.Connect(fromCarrier := infeed, outlet := INT#0, toCarrier := wheels, inlet := INT#0);
            network.Connect(fromCarrier := wheels, outlet := INT#0, toCarrier := belt_out, inlet := INT#0);
            network.Connect(fromCarrier := wheels, outlet := INT#1, toCarrier := belt_7, inlet := INT#0);
            network.Connect(fromCarrier := belt_out, outlet := INT#0, toCarrier := curve, inlet := INT#0);
            network.Connect(fromCarrier := curve, outlet := INT#0, toCarrier := belt_6, inlet := INT#0);
            network.Connect(fromCarrier := belt_6, outlet := INT#0, toCarrier := chute2, inlet := INT#0);
            network.Connect(fromCarrier := belt_7, outlet := INT#0, toCarrier := chute1, inlet := INT#0);
            Configured := network.Check();
            Configure := Configured;
        END_METHOD

        /// Every scan: the panel and the safety relay start and stop the zone;
        /// every carrier senses, then acts (downstream first); the I/O through
        /// the layout's tags (plant_io.st). linkOk FALSE stops the line like the
        /// safety circuit: no belt runs on a stale image.
        METHOD PUBLIC Run
            VAR_INPUT
                now_ns : LINT;
                linkOk : BOOL;
                plantAlive : BOOL := TRUE;              // the simulator's heartbeat moves (SimHeartbeat.PeerAlive)
            END_VAR
            VAR_IN_OUT
                tags : Plant_Tags;
            END_VAR
            VAR_TEMP
                permit : BOOL;
            END_VAR
            IF Configured <> Status#Ok THEN
                RETURN;                                 // a topology that failed its check never runs (S1)
            END_IF;
            THIS.Mark(stage := STAGE_LINK_IN);
            // -- inputs ---------------------------------------------------------------------------------
            panel.StartButton := tags.panel_start;
            panel.StopButton := tags.panel_stop OR tags.panel_estop;
            panel.ResetButton := tags.panel_reset;
            belt_5_a.Eyes[EYE_INDUCT].Signal := tags.belt_5_induct;
            belt_5_a.Eyes[EYE_GATE].Signal := tags.belt_5_gate;
            belt_2_a.Eyes[EYE_INDUCT].Signal := tags.belt_2_induct;
            belt_2_a.Eyes[EYE_GATE].Signal := AnyBeamBlocked(beams := tags.belt_2_gate);
            belt_4_a.Eyes[EYE_INDUCT].Signal := tags.belt_4_induct;
            belt_4_a.Eyes[EYE_GATE].Signal := AnyBeamBlocked(beams := tags.belt_4_gate);
            belt_3_a.Eyes[EYE_INDUCT].Signal := tags.belt_3_induct;
            belt_3_a.Eyes[EYE_GATE].Signal := AnyBeamBlocked(beams := tags.belt_3_gate);
            infeed.Eyes[EYE_JAM].Signal := tags.infeed_jam;
            belt_6.Eyes[EYE_JAM].Signal := tags.chute_2_eye;
            belt_7.Eyes[EYE_JAM].Signal := tags.chute_1_eye;
            chute1.Eyes[EYE_FULL].Signal := tags.chute_1_full;
            chute2.Eyes[EYE_FULL].Signal := tags.chute_2_full;
            _drivesValid := linkOk AND plantAlive;
            THIS.ReadDrives(tags := tags);
            THIS.Mark(stage := STAGE_INPUTS);
            // -- the zone, then every carrier -----------------------------------------------------------
            zone.Command(start := panel.StartButton, stop := panel.StopButton, reset := panel.ResetButton,
                         safetyOk := tags.safety_1_ok AND linkOk);
            THIS.SenseAll(now_ns := now_ns);
            THIS.Mark(stage := STAGE_SENSE);
            THIS.TrackLoads(now_ns := now_ns, tags := tags);
            THIS.Mark(stage := STAGE_TRACK);
            // a full chute holds the whole line: its belts carry loads without accumulating, so a load
            // waiting in front of the chute with the belts running would block the jam eye there
            // (chute_X_eye) and fault the line after JamTime_ns. Held, nothing moves and nothing jams;
            // the line runs on by itself once the bin is emptied.
            ChuteFull := chute1.Full OR chute2.Full;
            // the plant not moving (the simulation paused or stalled; frames may still come): hold the
            // same way - nothing commanded to move, no jam timed - and run on when its heartbeat moves
            PlantStalled := NOT plantAlive;
            permit := zone.Running AND NOT ChuteFull AND NOT PlantStalled;
            THIS.ActAll(permit := permit);
            panel.Update(running := zone.Running, faulted := zone.Faulted, now_ns := now_ns);
            THIS.Mark(stage := STAGE_ACT);
            // -- outputs --------------------------------------------------------------------------------
            THIS.WriteDrives(tags := tags);
            THIS.ShowLoads(tags := tags);
            // RUN: on while running; blinking while held by a full chute (running, but nothing moves:
            // the operator sees it waits, not that it stopped); off when stopped
            tags.panel_run := panel.RunLamp
                              AND NOT ((ChuteFull OR PlantStalled) AND (now_ns / HELD_BLINK_NS) MOD LINT#2 = LINT#1);
            tags.panel_buzzer := panel.Buzzer;
            IF zone.Faulted THEN
                tags.panel_fault := FAULT_LAMP_BLINK;
            ELSE
                tags.panel_fault := BYTE#0;
            END_IF;
            tags.safety_1_reset := panel.ResetButton;
            tags.div_1_divert := FALSE;                 // no routing yet (plan step 3a)
            tags.div_1_commandSpeed := wheels.DesignSpeed_mps;
            tags.div_1_commandAngle := REAL#0.0;
            tags.chute_1_empty := FALSE;
            tags.chute_2_empty := FALSE;
            THIS.Mark(stage := STAGE_OUTPUTS);
        END_METHOD

        // -- helpers ----------------------------------------------------------------------------------

        /// The scan around Run, one sequence for the PLC (PlantDemoProgram) and the
        /// tests' frames (PlantFrames), after the input image is in the tags:
        /// the heartbeat both ways (ours counts every scan, the simulator stops
        /// our commands when it stands still; the simulator's standing still
        /// holds the line), Run, the echo of the simulator's step these outputs
        /// answer (its latency measurement), the performance values.
        METHOD PUBLIC Cycle
            VAR_INPUT
                now_ns : LINT;
                linkOk : BOOL;
                inputFrames : UDINT;
            END_VAR
            VAR_IN_OUT
                heartbeat : SimHeartbeat;
                frameTiming : EventInterval;
                tags : Plant_Tags;
            END_VAR
            heartbeat.Update(now_ns := now_ns, peer := tags.watchdog_simHeartbeat);
            THIS.Run(now_ns := now_ns, linkOk := linkOk, plantAlive := heartbeat.PeerAlive, tags := tags);
            tags.watchdog_plcHeartbeat := heartbeat.Out;
            tags.watchdog_simHeartbeatEcho := tags.watchdog_simHeartbeat;
            THIS.ShowMetrics(frameTiming := frameTiming, inputFrames := inputFrames, tags := tags);
        END_METHOD

        // A stage of Run ends: its time on Clock (no clock: not timed).
        METHOD PRIVATE Mark
            VAR_INPUT
                stage : INT;
            END_VAR
            IF Clock <> NULL THEN
                Timing.Mark(stage := stage, now_ns := Clock.NowNs());
            END_IF;
        END_METHOD

        // The scan's performance into the layout's exchange table (its values, plotted by the
        // simulator's tag monitor): the previous scan's execution (this one is still running).
        METHOD PUBLIC ShowMetrics
            VAR_INPUT
                inputFrames : UDINT;
            END_VAR
            VAR_IN_OUT
                frameTiming : EventInterval;            // the input frames' (the program's; only read)
                tags : Plant_Tags;
            END_VAR
            tags.scan_cycle_ms := Timing.Cycle_ms;
            tags.scan_cycle_min_ms := Timing.CycleMin_ms;
            tags.scan_cycle_max_ms := Timing.CycleMax_ms;
            tags.scan_exec_ms := Timing.Exec_ms;
            tags.scan_exec_max_ms := Timing.ExecMax_ms;
            tags.scan_count := Timing.Scans;
            tags.scan_overruns := Timing.Overruns;
            tags.stage_link_in_ms := Timing.Stage_ms[STAGE_LINK_IN];
            tags.stage_inputs_ms := Timing.Stage_ms[STAGE_INPUTS];
            tags.stage_sense_ms := Timing.Stage_ms[STAGE_SENSE];
            tags.stage_track_ms := Timing.Stage_ms[STAGE_TRACK];
            tags.stage_act_ms := Timing.Stage_ms[STAGE_ACT];
            tags.stage_outputs_ms := Timing.Stage_ms[STAGE_OUTPUTS];
            tags.stage_link_out_ms := Timing.Stage_ms[STAGE_LINK_OUT];
            tags.link_interval_ms := frameTiming.Last_ms;
            tags.link_interval_max_ms := frameTiming.Max_ms;
            tags.link_frames := inputFrames;
        END_METHOD

        /// Every carrier, once, upstream first (the network numbers them in this
        /// order): its design speed (0: none, a chute), the side induction whose
        /// client's Hold stops it, its drive in the tag arrays (ix: generated
        /// from the layout; belt_2 is commanded in Hz). Every belt is 0.5 m wide
        /// (Width_m's default).
        METHOD PRIVATE List
            THIS.Put(carrier := belt_5_a, speed := V_MAIN_MPS, side := SIDE_NONE, drive := ix.belt_5_a);
            THIS.Put(carrier := belt_2_a, speed := V_SYNC_MPS, side := SIDE_2, drive := ix.belt_2_a);
            THIS.Put(carrier := belt_2_b, speed := V_SYNC_MPS, side := SIDE_2, drive := ix.belt_2_b);
            THIS.Put(carrier := belt_2_c, speed := V_SYNC_MPS, side := SIDE_2, drive := ix.belt_2_c);
            THIS.Put(carrier := belt_2_d, speed := V_SYNC_MPS, side := SIDE_2, drive := ix.belt_2_d);
            THIS.Put(carrier := belt_2_e, speed := V_SYNC_MPS, side := SIDE_2, drive := ix.belt_2_e);
            THIS.Put(carrier := belt_2, speed := V_SYNC_MPS, side := SIDE_2, drive := ix.belt_2, hz := TRUE);
            THIS.Put(carrier := belt_4_a, speed := V_SYNC_MPS, side := SIDE_4, drive := ix.belt_4_a);
            THIS.Put(carrier := belt_4_b, speed := V_SYNC_MPS, side := SIDE_4, drive := ix.belt_4_b);
            THIS.Put(carrier := belt_4_c, speed := V_SYNC_MPS, side := SIDE_4, drive := ix.belt_4_c);
            THIS.Put(carrier := belt_4_d, speed := V_SYNC_MPS, side := SIDE_4, drive := ix.belt_4_d);
            THIS.Put(carrier := belt_4_e, speed := V_SYNC_MPS, side := SIDE_4, drive := ix.belt_4_e);
            THIS.Put(carrier := belt_4, speed := V_SYNC_MPS, side := SIDE_4, drive := ix.belt_4);
            THIS.Put(carrier := belt_3_a, speed := V_SYNC_MPS, side := SIDE_3, drive := ix.belt_3_a);
            THIS.Put(carrier := belt_3_b, speed := V_SYNC_MPS, side := SIDE_3, drive := ix.belt_3_b);
            THIS.Put(carrier := belt_3_c, speed := V_SYNC_MPS, side := SIDE_3, drive := ix.belt_3_c);
            THIS.Put(carrier := belt_3_d, speed := V_SYNC_MPS, side := SIDE_3, drive := ix.belt_3_d);
            THIS.Put(carrier := belt_3_e, speed := V_SYNC_MPS, side := SIDE_3, drive := ix.belt_3_e);
            THIS.Put(carrier := belt_3, speed := V_SYNC_MPS, side := SIDE_3, drive := ix.belt_3);
            THIS.Put(carrier := infeed, speed := V_MAIN_MPS, side := SIDE_NONE, drive := ix.infeed);
            THIS.Put(carrier := wheels, speed := V_MAIN_MPS, side := SIDE_NONE, drive := ix.wheels);
            THIS.Put(carrier := belt_out, speed := V_MAIN_MPS, side := SIDE_NONE, drive := ix.belt_out);
            THIS.Put(carrier := curve, speed := V_MAIN_MPS, side := SIDE_NONE, drive := ix.curve);
            THIS.Put(carrier := belt_6, speed := V_MAIN_MPS, side := SIDE_NONE, drive := ix.belt_6);
            THIS.Put(carrier := belt_7, speed := V_SYNC_MPS, side := SIDE_NONE, drive := ix.belt_7);
            THIS.Put(carrier := chute1, speed := REAL#0.0, side := SIDE_NONE, drive := NO_DRIVE);
            THIS.Put(carrier := chute2, speed := REAL#0.0, side := SIDE_NONE, drive := NO_DRIVE);
        END_METHOD

        METHOD PRIVATE Put
            VAR_INPUT
                carrier : ICarrierScan;                 // the instance itself (an interface: no copy)
                speed : REAL;
                side : INT;
                drive : INT;
                hz : BOOL := FALSE;
            END_VAR
            IF _n > CARRIERS - INT#1 THEN
                RETURN;                                 // more than CARRIERS: network.Check then misses it
            END_IF;
            IF speed > REAL#0.0 THEN
                carrier.SetDesignSpeed(design_mps := speed);
            END_IF;
            network.Add(carrier);
            zone.Add(carrier);
            _scan[_n] := carrier;
            _side[_n] := side;
            _drive[_n] := drive;
            _hz[_n] := hz;
            _n := _n + INT#1;
        END_METHOD

        /// A gate's laser banner as the layout has it (laserCount, beamDistance).
        METHOD PRIVATE SetBanner
            VAR_IN_OUT
                gate : BannerGate;
            END_VAR
            gate.Gauge.BeamCount := BANNER_BEAMS;
            gate.Gauge.Pitch_um := BANNER_PITCH_UM;
            gate.MatchWithin_um := GAUGE_MATCH_UM;
        END_METHOD

        METHOD PRIVATE SenseAll
            VAR_INPUT
                now_ns : LINT;
            END_VAR
            VAR_TEMP
                i : INT;
            END_VAR
            FOR i := INT#0 TO _n - INT#1 DO
                _scan[i].Sense(now_ns := now_ns);
            END_FOR;
        END_METHOD

        /// Downstream first: the list backwards (each induction's chain, then
        /// the main line, are listed upstream first). A side induction whose
        /// client waits for a slot (Hold) stops: its cut belt, sync section and
        /// metering belt.
        METHOD PRIVATE ActAll
            VAR_INPUT
                permit : BOOL;
            END_VAR
            VAR_TEMP
                i : INT;
            END_VAR
            FOR i := _n - INT#1 TO INT#0 BY INT#-1 DO
                _scan[i].Act(permit := permit AND NOT THIS.Held(side := _side[i]));
            END_FOR;
        END_METHOD

        METHOD PRIVATE Held : BOOL
            VAR_INPUT
                side : INT;
            END_VAR
            CASE side OF
                SIDE_2: Held := client_2.Hold;
                SIDE_4: Held := client_4.Hold;
                SIDE_3: Held := client_3.Hold;
            ELSE
                Held := FALSE;
            END_CASE;
        END_METHOD

        /// The loads, every scan after the carriers' Sense (design 5.6): each
        /// induction's IR eye creates a load at its leading edge and places it,
        /// with its measured length, at its trailing edge; each side
        /// induction's laser banner measures it again (length, width, where
        /// across); then every load rides on and is handed over (Advance).
        METHOD PRIVATE TrackLoads
            VAR_INPUT
                now_ns : LINT;
            END_VAR
            VAR_IN_OUT
                tags : Plant_Tags;
            END_VAR
            THIS.InductAtEye(eyes := induct_5, carrier := belt_5_a, now_ns := now_ns);
            THIS.InductAtEye(eyes := induct_2, carrier := belt_2_a, now_ns := now_ns);
            THIS.InductAtEye(eyes := induct_4, carrier := belt_4_a, now_ns := now_ns);
            THIS.InductAtEye(eyes := induct_3, carrier := belt_3_a, now_ns := now_ns);
            THIS.MeasureAtEyeGate(carrier := belt_5_a, now_ns := now_ns);
            gate_2.Update(network := network, loads := loads, beams := tags.belt_2_gate, carrier := belt_2_a,
                          next := belt_2_b, eye := EYE_GATE, now_ns := now_ns);
            gate_4.Update(network := network, loads := loads, beams := tags.belt_4_gate, carrier := belt_4_a,
                          next := belt_4_b, eye := EYE_GATE, now_ns := now_ns);
            gate_3.Update(network := network, loads := loads, beams := tags.belt_3_gate, carrier := belt_3_a,
                          next := belt_3_b, eye := EYE_GATE, now_ns := now_ns);
            Gauged := gate_2.Gauged + gate_4.Gauged + gate_3.Gauged;
            GaugeMisses := gate_2.Misses + gate_4.Misses + gate_3.Misses;
            loads.Advance(network := network, now_ns := now_ns);
            THIS.Ask(client := client_2, passed := gate_2.Passed, now_ns := now_ns);
            THIS.Ask(client := client_4, passed := gate_4.Passed, now_ns := now_ns);
            THIS.Ask(client := client_3, passed := gate_3.Passed, now_ns := now_ns);
        END_METHOD

        /// A side induction's client: the load its banner has just measured
        /// (passed: its slot, else -1) is the one it asks a slot for; until
        /// granted it holds its induction (its belts stop, the load waits past
        /// the gate). UseScheduler FALSE: it never asks.
        METHOD PRIVATE Ask
            VAR_INPUT
                passed : DINT;
                now_ns : LINT;
            END_VAR
            VAR_IN_OUT
                client : InductionController;
            END_VAR
            VAR_TEMP
                load : TrackedLoad;
                found : BOOL;
            END_VAR
            found := FALSE;
            IF UseScheduler AND passed >= DINT#0 THEN
                found := loads.Get(index := passed, load => load) = Status#Ok;
            END_IF;
            client.Update(exchange := exchange, loadPassed := found, load := load.Id, length_um := load.Length_um,
                          destination := load.Destination, now_ns := now_ns);
        END_METHOD

        /// An induction's IR eye (the carrier's EYE_INDUCT): a load per object.
        METHOD PRIVATE InductAtEye
            VAR_INPUT
                now_ns : LINT;
            END_VAR
            VAR_IN_OUT
                eyes : AxDev.Logistics.Induct;
                carrier : ContinuousCarrier;
            END_VAR
            eyes.Update(network := network, loads := loads, carrierId := carrier.CarrierId(),
                        eyeS_um := carrier.Eyes[EYE_INDUCT].S_um,
                        rose := carrier.Eyes[EYE_INDUCT].Rose, fell := carrier.Eyes[EYE_INDUCT].Fell,
                        riseTravel_um := carrier.Eyes[EYE_INDUCT].RiseTravel_um,
                        fallTravel_um := carrier.Eyes[EYE_INDUCT].FallTravel_um, now_ns := now_ns);
        END_METHOD

        /// An IR eye at a gate (the carrier's EYE_GATE): one dimension again.
        /// When a load's tail clears it, its length (the eye's spot taken off,
        /// as at an induction) and its place: its centre half its length past
        /// the eye's far edge, when the carrier's travel was the fall's.
        METHOD PRIVATE MeasureAtEyeGate
            VAR_INPUT
                now_ns : LINT;
            END_VAR
            VAR_IN_OUT
                carrier : ContinuousCarrier;
            END_VAR
            VAR_TEMP
                length_um, centre_um, d : LINT;
                found : DINT;
            END_VAR
            IF NOT carrier.Eyes[EYE_GATE].Fell THEN
                RETURN;
            END_IF;
            length_um := carrier.Eyes[EYE_GATE].FallTravel_um - carrier.Eyes[EYE_GATE].RiseTravel_um - EYE_SPOT_UM;
            centre_um := carrier.Eyes[EYE_GATE].S_um + EYE_SPOT_UM / LINT#2 + length_um / LINT#2;
            IF length_um <= LINT#0 OR NOT loads.Nearest(network := network, carrierId := carrier.CarrierId(),
                    s_um := centre_um + (carrier.Travel_um - carrier.Eyes[EYE_GATE].FallTravel_um),
                    index => found, distance_um => d) THEN
                EyeGateMisses := EyeGateMisses + UDINT#1;
                RETURN;
            END_IF;
            IF Abs(d) > GAUGE_MATCH_UM THEN
                EyeGateMisses := EyeGateMisses + UDINT#1;
                RETURN;
            END_IF;
            loads.SetLength(index := found, length_um := length_um, now_ns := now_ns);
            loads.Place(index := found, center_um := centre_um, atTravel_um := carrier.Eyes[EYE_GATE].FallTravel_um,
                        now_ns := now_ns);
            EyeGated := EyeGated + UDINT#1;
        END_METHOD

        /// The loads to the simulator, which draws and checks them: one slot
        /// each (the layout's trackedLoads), in the load table's order, with
        /// the heartbeat of the input frame they were computed from.
        METHOD PRIVATE ShowLoads
            VAR_IN_OUT
                tags : Plant_Tags;
            END_VAR
            VAR_TEMP
                slot : INT;
            END_VAR
            _cursor := INT#0;
            _frame := tags.watchdog_simHeartbeat;       // the step of the input frame they were computed from
            Shown := INT#0;
            FOR slot := INT#0 TO SLOTS - INT#1 DO
                THIS.ShowNext(slot := tags.trackedLoadCommands[slot]);
            END_FOR;
            IF loads.ActiveCount > Shown THEN
                NotShown := NotShown + UDINT#1;
            END_IF;
        END_METHOD

        /// One slot: the next load in the table that has a pose, or empty.
        /// At most LOAD_CAPACITY steps over all the slots of a scan.
        METHOD PRIVATE ShowNext
            VAR_IN_OUT
                slot : TrackedLoad_Command;
            END_VAR
            VAR_TEMP
                load : TrackedLoad;
                px, py, pyaw : LREAL;
            END_VAR
            slot.active := FALSE;
            WHILE _cursor < loads.LOAD_CAPACITY DO
                IF loads.Get(index := TO_DINT(_cursor), load => load) = Status#Ok THEN
                    IF loads.PoseOf(network := network, index := TO_DINT(_cursor),
                                    x_m => px, y_m => py, yaw_rad => pyaw) = Status#Ok THEN
                        slot.active := TRUE;
                        slot.loadId := load.Id;
                        slot.loadX := TO_REAL(px);
                        slot.loadY := TO_REAL(py);
                        slot.loadYaw := TO_REAL(pyaw * LREAL#57.29577951308232);    // degrees, as every angle on the exchange
                        slot.loadLength := TO_REAL(TO_LREAL(load.Length_um) * LREAL#1.0E-6);
                        slot.loadWidth := TO_REAL(TO_LREAL(load.Width_um) * LREAL#1.0E-6);
                        slot.frame := _frame;
                        Shown := Shown + INT#1;
                        _cursor := _cursor + INT#1;
                        RETURN;
                    END_IF;
                END_IF;
                _cursor := _cursor + INT#1;
            END_WHILE;
        END_METHOD

        /// Each belt's drive feedback (design 3.4, plan 2c.0): its travel from its
        /// encoder's counts (the measuring wheel), whatever the clock; its fault.
        /// Not valid (no link, or the simulator stands still): the carriers fall
        /// back to their command and take the next counts as a new reference.
        METHOD PRIVATE ReadDrives
            VAR_IN_OUT
                tags : Plant_Tags;
            END_VAR
            VAR_TEMP
                i, d : INT;
                counts : UDINT;
                faulted : BOOL;
            END_VAR
            FOR i := INT#0 TO _n - INT#1 DO
                d := _drive[i];
                IF d >= INT#0 THEN
                    IF _hz[i] THEN
                        counts := tags.beltFreqFeedbacks[d].encoderCount;
                        faulted := tags.beltFreqFeedbacks[d].fault;
                    ELSE
                        counts := tags.beltDriveFeedbacks[d].encoderCount;
                        faulted := tags.beltDriveFeedbacks[d].fault;
                    END_IF;
                    _scan[i].SetDriveFeedback(
                        delta_um := TravelFromCounts(previous := _counts[i], current := counts, scale := BELT_UM_PER_COUNT),
                        valid := _drivesValid, faulted := faulted);
                    _counts[i] := counts;
                END_IF;
            END_FOR;
        END_METHOD

        /// Each belt's drive: run, never reverse, its speed command (in m/s, or
        /// in Hz for a belt commanded in Hz).
        METHOD PRIVATE WriteDrives
            VAR_IN_OUT
                tags : Plant_Tags;
            END_VAR
            VAR_TEMP
                i, d : INT;
                running : BOOL;
                speed : REAL;
            END_VAR
            FOR i := INT#0 TO _n - INT#1 DO
                d := _drive[i];
                IF d >= INT#0 THEN
                    running := _scan[i].DriveCommand(command_mps => speed);
                    IF _hz[i] THEN
                        tags.beltFreqCommands[d].run := running;
                        tags.beltFreqCommands[d].frequency := speed * HZ_PER_MPS;
                    ELSE
                        tags.beltVfdCommands[d].run := running;
                        tags.beltVfdCommands[d].speed := speed;
                    END_IF;
                END_IF;
            END_FOR;
        END_METHOD
    END_CLASS

END_NAMESPACE
