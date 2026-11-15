USING System.Math;          // Abs
USING AxDev.Types;          // Status, EquipmentState

NAMESPACE AxDev.Logistics

    TYPE
        /// The kinds of carrier, one set of names everywhere (design
        /// conveyor-network.md, section 4). A Chute has no drive; a Diverter
        /// has several outlets and an actuator (ActiveOutlet).
        CarrierKind : INT (
            Belt := 0,
            Roller := 1,
            Chute := 2,
            Stopper := 3,
            Merge := 4,
            Diverter := 5
        ) := Belt;

        /// What a carrier does with one of its eyes.
        EyeUse : INT (
            Occupied := 0,      // the zone at it is taken; its edges correct positions
            Jam := 1,           // blocked longer than JamTime_ns while moving: a jam
            Full := 2,          // blocked longer than FullTime_ns: a chute is full
            Presence := 3       // counted only
        ) := Occupied;

        /// Where a port is on its carrier: along the path, across it (+ left),
        /// and the direction loads cross it, relative to the path (+ left).
        /// An outlet with S_um <= 0 is the path's end.
        PortPlace : STRUCT
            S_um : LINT;
            Lateral_m : REAL;
            RelYaw_rad : REAL;
        END_STRUCT;
    END_TYPE

    /// An IR eye on a carrier: the filtered state, and each edge's time and
    /// the carrier's travel at the raw edge (so the filter adds no position
    /// error). The raw edge happened between the scan that saw it and the one
    /// before: its travel and time are the middle of the two (the error is
    /// then at most half a scan's travel, either way, not up to a whole one
    /// always late). A change counts once it has held for Filter_um of travel
    /// while the carrier moves, or Filter_ns while it stands; shorter ones
    /// are flicker (counted).
    CLASS PUBLIC FINAL CarrierEye
        VAR PUBLIC
            S_um : LINT := LINT#0;                      // setting: where it is along the carrier's path
            Use : EyeUse := EyeUse#Occupied;            // setting
            Filter_um : LINT := LINT#5000;              // setting: 5 mm of travel
            Filter_ns : LINT := LINT#20000000;          // setting: 20 ms standing
            Signal : BOOL := FALSE;                     // input: TRUE = blocked (the final state, NO / NC applied)
            State : BOOL := FALSE;                      // output: filtered
            Rose : BOOL := FALSE;                       // output: blocked this scan
            Fell : BOOL := FALSE;                       // output: cleared this scan
            RiseTravel_um : LINT := LINT#0;             // the carrier's travel at the raw rising edge
            FallTravel_um : LINT := LINT#0;
            Rise_ns : LINT := LINT#0;
            Fall_ns : LINT := LINT#0;
            Edges : UDINT := UDINT#0;
            Flicker : UDINT := UDINT#0;
        END_VAR
        VAR PRIVATE
            _raw : BOOL := FALSE;
            _rawTravel_um : LINT := LINT#0;
            _raw_ns : LINT := LINT#0;
            _lastTravel_um : LINT := LINT#0;            // the previous scan's (the edge is between it and this one)
            _last_ns : LINT := LINT#0;
            _updated : BOOL := FALSE;                   // a previous scan exists
        END_VAR

        METHOD PUBLIC Update
            VAR_INPUT
                travel_um : LINT;
                now_ns : LINT;
            END_VAR
            Rose := FALSE;
            Fell := FALSE;
            IF Signal <> _raw THEN
                IF Signal = State THEN
                    Flicker := Flicker + UDINT#1;       // back before it was accepted
                END_IF;
                _raw := Signal;
                _rawTravel_um := travel_um;
                _raw_ns := now_ns;
                IF _updated THEN
                    _rawTravel_um := (_lastTravel_um + travel_um) / LINT#2;
                    _raw_ns := (_last_ns + now_ns) / LINT#2;
                END_IF;
            END_IF;
            IF _raw <> State THEN
                IF travel_um - _rawTravel_um >= Filter_um
                   OR (travel_um = _rawTravel_um AND now_ns - _raw_ns >= Filter_ns) THEN
                    State := _raw;
                    Edges := Edges + UDINT#1;
                    IF State THEN
                        Rose := TRUE;
                        RiseTravel_um := _rawTravel_um;
                        Rise_ns := _raw_ns;
                    ELSE
                        Fell := TRUE;
                        FallTravel_um := _rawTravel_um;
                        Fall_ns := _raw_ns;
                    END_IF;
                END_IF;
            END_IF;
            _lastTravel_um := travel_um;
            _last_ns := now_ns;
            _updated := TRUE;
        END_METHOD

        /// How long it has been blocked (0 when clear).
        METHOD PUBLIC BlockedFor_ns : LINT
            VAR_INPUT
                now_ns : LINT;
            END_VAR
            BlockedFor_ns := LINT#0;
            IF State THEN
                BlockedFor_ns := now_ns - Rise_ns;
            END_IF;
        END_METHOD
    END_CLASS

    /// A carrier whose loads flow while it runs (design 4.2): belt, roller,
    /// chute, stopper, merge, diverter, by its Kind and configuration. Its
    /// path, ports, eyes, one transport drive (speed command and feedback).
    /// Per scan: Sense (travel, eyes, jam, full), then Act (permit -> drive).
    /// Which way a load goes is the program's policy code: it sets the load's
    /// route (LoadManager.SetRoute) and a diverter's ActiveOutlet.
    ///
    ///   belt.Path.AddLine(startPoint := ..., endPoint := ...);
    ///   belt.AddEye(s_um := LINT#600000, use := EyeUse#Occupied);
    ///   belt.Sense(now_ns := now);   ...   belt.Act(permit := zone.Running);
    CLASS PUBLIC FINAL ContinuousCarrier EXTENDS EquipmentModule IMPLEMENTS ICarrierScan
        VAR CONSTANT PUBLIC
            PORT_CAPACITY : INT := INT#4;
            EYE_CAPACITY : INT := INT#8;
            PORT_EDGE_TOLERANCE_M : REAL := REAL#0.005;  // a side port this far past its edge is still on it
            FAULT_JAM : UINT := UINT#1;
            FAULT_DRIVE : UINT := UINT#2;
        END_VAR
        VAR PUBLIC
            // configuration (Configure)
            Kind : CarrierKind := CarrierKind#Belt;
            Path : ConveyorPath;
            Inlets : INT := INT#1;
            Outlets : INT := INT#1;                     // 0: a sink (a chute)
            InletPlace : ARRAY[0..PORT_CAPACITY - 1] OF PortPlace;
            OutletPlace : ARRAY[0..PORT_CAPACITY - 1] OF PortPlace;
            EyeCount : INT := INT#0;
            Eyes : ARRAY[0..EYE_CAPACITY - 1] OF CarrierEye;
            Width_m : REAL := REAL#0.5;                 // the surface's width (a side port sits at +/- Width_m / 2;
                                                        // a carrier joining it there covers its width / sin(angle) of the edge)
            DesignSpeed_mps : REAL := REAL#1.0;
            JamTime_ns : LINT := LINT#3000000000;       // 3 s
            FullTime_ns : LINT := LINT#2000000000;      // 2 s
            // inputs, in plant units: the program converts its drive's feedback
            // (AxDev.Math, drive_feedback.st: TravelFromCounts, SpeedFromRpm, ...).
            // The travel's source, best first (design 3.4): the position (no
            // clock), the speed, the command
            TravelStep_um : LREAL := LREAL#0.0;         // position mode: the surface's travel since the last scan
            TravelStepValid : BOOL := FALSE;            // the first valid scan only sets the reference (its step is not counted)
            SpeedFeedback_mps : REAL := REAL#0.0;       // velocity mode: the surface's speed
            FeedbackValid : BOOL := FALSE;              // FALSE (and no travel step): the travel is integrated from the command
            DriveFault : BOOL := FALSE;
            // outputs (to the I/O image)
            Run : BOOL := FALSE;
            SpeedCommand_mps : REAL := REAL#0.0;
            ActiveOutlet : INT := INT#0;                // a diverter's actuator: the outlet it is set to (0: straight on);
                                                        // written by the program's routing policy
            Indicator : BOOL := FALSE;                  // a lamp: a chute's "full"
            // state
            Travel_um : LINT := LINT#0;                 // the surface's distance moved (exact integer, never reset)
            ScanTravel_um : LINT := LINT#0;             // ... of it this scan
            Speed_mps : REAL := REAL#0.0;
            Moving : BOOL := FALSE;
            Jammed : BOOL := FALSE;
            JamEye : INT := INT#-1;
            Full : BOOL := FALSE;
            Jams : UDINT := UDINT#0;
            Refused : UDINT := UDINT#0;                 // configuration calls refused
        END_VAR
        VAR PRIVATE
            _id : UINT := UINT#0;
            _remainder_um : LREAL := LREAL#0.0;         // the part of a micrometre carried to the next scan
            _stepArmed : BOOL := FALSE;                 // TravelStepValid last scan: this scan's step is from a valid reference
            _driveFaultWas : BOOL := FALSE;
            _jamTimer_ns : ARRAY[0..EYE_CAPACITY - 1] OF LINT;   // blocked while moving, per eye (a stop does not count)
            _eyeSet : ARRAY[0..EYE_CAPACITY - 1] OF BOOL;        // AddEye placed it (a number skipped: ConfigurationCheck)
        END_VAR

        /// An eye at s_um along the path, as Eyes[eye]: name its number (a
        /// program's constant, EYE_GATE) so the order of the calls does not
        /// matter; -1 (left out): the next number. Ok; Full; OutOfRange (off
        /// the path, or a number past EYE_CAPACITY); Duplicate (that number is
        /// placed). A number skipped fails ConfigurationCheck (Network.Check).
        METHOD PUBLIC AddEye : Status
            VAR_INPUT
                s_um : LINT;
                use : EyeUse;
                eye : INT := INT#-1;
            END_VAR
            VAR_TEMP
                k : INT;
            END_VAR
            k := eye;
            IF k < INT#0 THEN
                k := EyeCount;
            END_IF;
            IF k >= EYE_CAPACITY THEN
                Refused := Refused + UDINT#1;
                IF eye < INT#0 THEN
                    AddEye := Status#Full;
                ELSE
                    AddEye := Status#OutOfRange;
                END_IF;
                RETURN;
            END_IF;
            IF s_um < LINT#0 OR s_um > Path.Length_um THEN
                Refused := Refused + UDINT#1;
                AddEye := Status#OutOfRange;
                RETURN;
            END_IF;
            IF _eyeSet[k] THEN
                Refused := Refused + UDINT#1;
                AddEye := Status#Duplicate;
                RETURN;
            END_IF;
            Eyes[k].S_um := s_um;
            Eyes[k].Use := use;
            _eyeSet[k] := TRUE;
            IF k >= EyeCount THEN
                EyeCount := k + INT#1;
            END_IF;
            AddEye := Status#Ok;
        END_METHOD

        /// Where an outlet is: s_um along the path (<= 0: the end), lateral_m
        /// across (+ left), relYaw_rad the direction loads leave in (+ left).
        METHOD PUBLIC PlaceOutlet : Status
            VAR_INPUT
                outlet : INT;
                s_um : LINT;
                lateral_m : REAL;
                relYaw_rad : REAL;
            END_VAR
            IF outlet < INT#0 OR outlet >= PORT_CAPACITY OR s_um > Path.Length_um THEN
                Refused := Refused + UDINT#1;
                PlaceOutlet := Status#OutOfRange;
                RETURN;
            END_IF;
            OutletPlace[outlet].S_um := s_um;
            OutletPlace[outlet].Lateral_m := lateral_m;
            OutletPlace[outlet].RelYaw_rad := relYaw_rad;
            PlaceOutlet := Status#Ok;
        END_METHOD

        /// Where an inlet is: s_um along the path (inlet 0 at 0: the start),
        /// lateral_m across (+ left; a side merge: +/- Width_m / 2, its edge),
        /// relYaw_rad the direction loads arrive in (+ left). Ok; OutOfRange.
        METHOD PUBLIC PlaceInlet : Status
            VAR_INPUT
                inlet : INT;
                s_um : LINT;
                lateral_m : REAL;
                relYaw_rad : REAL;
            END_VAR
            IF inlet < INT#0 OR inlet >= PORT_CAPACITY OR s_um < LINT#0 OR s_um > Path.Length_um THEN
                Refused := Refused + UDINT#1;
                PlaceInlet := Status#OutOfRange;
                RETURN;
            END_IF;
            InletPlace[inlet].S_um := s_um;
            InletPlace[inlet].Lateral_m := lateral_m;
            InletPlace[inlet].RelYaw_rad := relYaw_rad;
            PlaceInlet := Status#Ok;
        END_METHOD

        /// Phase 1, every scan: the travel (from the position feedback's step,
        /// else the speed feedback, else the command), the eyes, jam and full.
        METHOD PUBLIC Sense
            VAR_INPUT
                now_ns : LINT;
            END_VAR
            VAR_TEMP
                i : INT;
                moved_um : LREAL;
                step_um : LREAL;
                whole_um : LINT;
            END_VAR
            THIS.Tick(now_ns);
            IF TravelStepValid THEN
                // what the plant moved since the last scan, whatever the clock
                moved_um := LREAL#0.0;
                IF _stepArmed THEN
                    moved_um := TravelStep_um;
                END_IF;
                _stepArmed := TRUE;
                IF _dt_ns > LINT#0 THEN
                    Speed_mps := TO_REAL(moved_um * LREAL#1.0E3 / TO_LREAL(_dt_ns));
                END_IF;
            ELSE
                _stepArmed := FALSE;                    // lost: the next valid scan is a new reference
                IF FeedbackValid THEN
                    Speed_mps := SpeedFeedback_mps;
                ELSE
                    Speed_mps := SpeedCommand_mps;
                END_IF;
                moved_um := TO_LREAL(Speed_mps) * TO_LREAL(_dt_ns) * LREAL#1.0E-3;
            END_IF;
            // exact integer travel: what the scan moved, with the rounding carried
            step_um := moved_um + _remainder_um;
            whole_um := TO_LINT(step_um);
            _remainder_um := step_um - TO_LREAL(whole_um);
            Travel_um := Travel_um + whole_um;
            ScanTravel_um := whole_um;
            Full := FALSE;
            FOR i := INT#0 TO EyeCount - INT#1 DO
                Eyes[i].Update(travel_um := Travel_um, now_ns := now_ns);
                // a jam is time blocked *while moving*: a load standing under the
                // eye while the line is stopped is not a jam (and must not become
                // one the moment the line restarts)
                IF NOT Eyes[i].State THEN
                    _jamTimer_ns[i] := LINT#0;
                ELSIF Moving THEN
                    _jamTimer_ns[i] := _jamTimer_ns[i] + _dt_ns;
                END_IF;
                IF Eyes[i].Use = EyeUse#Jam AND Moving AND NOT Jammed AND _jamTimer_ns[i] > JamTime_ns THEN
                    Jammed := TRUE;
                    JamEye := i;
                    Jams := Jams + UDINT#1;
                    THIS.Fault(FAULT_JAM);
                END_IF;
                IF Eyes[i].Use = EyeUse#Full AND Eyes[i].BlockedFor_ns(now_ns) > FullTime_ns THEN
                    Full := TRUE;
                END_IF;
            END_FOR;
            // a jam clears once its eye is clear; until then a Reset faults it again
            IF Jammed AND JamEye >= INT#0 THEN
                IF NOT Eyes[JamEye].State THEN
                    Jammed := FALSE;
                    JamEye := INT#-1;
                ELSIF _state <> EquipmentState#Faulted THEN
                    THIS.Fault(FAULT_JAM);
                END_IF;
            END_IF;
            IF DriveFault AND NOT _driveFaultWas THEN
                THIS.Fault(FAULT_DRIVE);
            END_IF;
            _driveFaultWas := DriveFault;
            Indicator := Full;
        END_METHOD

        /// Phase 2, every scan: the drive runs while the zone permits and the
        /// carrier is running and not jammed. A chute has no drive.
        METHOD PUBLIC Act
            VAR_INPUT
                permit : BOOL;
            END_VAR
            Moving := permit AND _state = EquipmentState#Running AND NOT Jammed AND NOT DriveFault;
            Run := Moving AND Kind <> CarrierKind#Chute;
            IF Run THEN
                SpeedCommand_mps := DesignSpeed_mps;
            ELSE
                SpeedCommand_mps := REAL#0.0;
            END_IF;
        END_METHOD

        /// Checked once by Network.Check: it has its path (one line or one
        /// arc, ConveyorPath), a positive width, and every port on its surface
        /// (across, no further out than its edge, Width_m / 2).
        /// Ok; NotConfigured (no path); Invalid.
        METHOD PUBLIC ConfigurationCheck : Status
            VAR_TEMP
                i : INT;
                edge_m : REAL;
            END_VAR
            edge_m := Width_m * REAL#0.5 + PORT_EDGE_TOLERANCE_M;
            FOR i := INT#0 TO PORT_CAPACITY - INT#1 DO
                IF (i < Inlets AND Abs(InletPlace[i].Lateral_m) > edge_m)
                   OR (i < Outlets AND Abs(OutletPlace[i].Lateral_m) > edge_m) THEN
                    ConfigurationCheck := Status#Invalid;
                    RETURN;
                END_IF;
            END_FOR;
            FOR i := INT#0 TO EyeCount - INT#1 DO
                IF NOT _eyeSet[i] THEN
                    ConfigurationCheck := Status#Invalid;      // an eye number skipped: Eyes[i] is no eye
                    RETURN;
                END_IF;
            END_FOR;
            IF Width_m <= REAL#0.0 OR Path.Refused > UDINT#0 THEN
                ConfigurationCheck := Status#Invalid;      // no width, or a path call refused (a second segment)
            ELSIF NOT Path.Defined THEN
                ConfigurationCheck := Status#NotConfigured;
            ELSE
                ConfigurationCheck := Status#Ok;
            END_IF;
        END_METHOD

        // -- ICarrierScan ----------------------------------------------------------------
        METHOD PUBLIC SetDriveFeedback
            VAR_INPUT
                delta_um : LREAL;
                valid : BOOL;
                faulted : BOOL;
            END_VAR
            TravelStep_um := delta_um;
            TravelStepValid := valid;
            DriveFault := faulted;
        END_METHOD

        METHOD PUBLIC DriveCommand : BOOL
            VAR_OUTPUT
                command_mps : REAL;
            END_VAR
            command_mps := SpeedCommand_mps;
            DriveCommand := Run;
        END_METHOD

        METHOD PUBLIC SetDesignSpeed
            VAR_INPUT
                design_mps : REAL;
            END_VAR
            DesignSpeed_mps := design_mps;
        END_METHOD

        METHOD PUBLIC CarrierId : UINT
            CarrierId := _id;
        END_METHOD

        METHOD PUBLIC AssignCarrierId
            VAR_INPUT
                id : UINT;
            END_VAR
            _id := id;
        END_METHOD

        METHOD PUBLIC InletCount : INT
            InletCount := Inlets;
        END_METHOD

        METHOD PUBLIC OutletCount : INT
            OutletCount := Outlets;
        END_METHOD

        METHOD PUBLIC CurrentTravel : LINT
            CurrentTravel := Travel_um;
        END_METHOD

        METHOD PUBLIC PoseAt : Status
            VAR_INPUT
                s_um : LINT;
            END_VAR
            VAR_OUTPUT
                x_m : LREAL;
                y_m : LREAL;
                yaw_rad : LREAL;
            END_VAR
            PoseAt := Path.PoseAt(s_um := s_um, x_m => x_m, y_m => y_m, yaw_rad => yaw_rad);
        END_METHOD

        METHOD PUBLIC Locate : Status
            VAR_INPUT
                x_m : LREAL;
                y_m : LREAL;
            END_VAR
            VAR_OUTPUT
                s_um : LINT;
                lateral_um : LINT;
            END_VAR
            Locate := Path.Locate(x_m := x_m, y_m := y_m, s_um => s_um, lateral_um => lateral_um);
        END_METHOD

        METHOD PUBLIC PortS : LINT
            VAR_INPUT
                isOutlet : BOOL;
                port : INT;
            END_VAR
            PortS := LINT#0;
            IF port < INT#0 OR port >= PORT_CAPACITY THEN
                RETURN;
            END_IF;
            IF isOutlet THEN
                PortS := OutletPlace[port].S_um;
                IF PortS <= LINT#0 THEN
                    PortS := Path.Length_um;
                END_IF;
            ELSE
                PortS := InletPlace[port].S_um;
            END_IF;
        END_METHOD
    END_CLASS

    /// A carrier as a line holds it in one list: registered once (its design
    /// speed, the network as an ICarrier, a zone as an IEquipment), then every
    /// scan its drive's feedback in, Sense (its eyes, its travel), Act (its
    /// drive) downstream first, its drive's command out. A class instance
    /// passed as it is a reference, not a copy.
    INTERFACE ICarrierScan EXTENDS ICarrier, IEquipment
        /// The drive's position feedback this scan (TravelStep_um,
        /// TravelStepValid) and its fault (DriveFault).
        METHOD SetDriveFeedback
            VAR_INPUT
                delta_um : LREAL;
                valid : BOOL;
                faulted : BOOL;
            END_VAR
        END_METHOD
        /// The drive's command after Act: run (Run), at command_mps (SpeedCommand_mps).
        METHOD DriveCommand : BOOL
            VAR_OUTPUT
                command_mps : REAL;
            END_VAR
        END_METHOD
        METHOD SetDesignSpeed
            VAR_INPUT
                design_mps : REAL;
            END_VAR
        END_METHOD
        METHOD Sense
            VAR_INPUT
                now_ns : LINT;
            END_VAR
        END_METHOD
        METHOD Act
            VAR_INPUT
                permit : BOOL;
            END_VAR
        END_METHOD
    END_INTERFACE

END_NAMESPACE
