USING AxDev.Types;          // Status
USING AxDev.Logistics;      // PathSegment, CarrierKind, EyeUse

// A carrier, its eyes and its loads as data, and the functions of a scan
// (design section 15, review 31). Every piece of equipment is a named
// variable of these types, named as in the layout:
//
//   belt_2_a : Carrier;  belt_2_gate : Eye;
//
//   SenseCarrier(c := belt_2_a, now_ns := now);                 // its travel
//   EyeUpdate(eye := belt_2_gate, c := belt_2_a, now_ns := now); // its edges, jam, full
//   ... the loads: HandOver (handover.st) ...
//   ActCarrier(c := belt_2_a, permit := run);                    // its drive's command
//
// The program writes a carrier's settings while configuring, its drive's
// feedback (TravelStep_um, TravelStepValid, DriveFault) before Sense, and
// reads its command (Run, SpeedCommand_mps) after Act. The rest is the
// functions'. Units are in the names.
NAMESPACE AxDev.Logistics.Line

    TYPE
        /// A load riding on a carrier (in its Loads). Its place is not stored:
        /// it moves with the carrier's travel, along = Origin_um + (travel -
        /// OffsetTravel_um) (LoadAlong).
        Load : STRUCT
            Used : BOOL;                    // the slot holds a load
            Id : UDINT;                     // its identity (the program's numbering: CreateLoad)
            Origin_um : LINT;               // its centre along the carrier when last placed ...
            OffsetTravel_um : LINT;         // ... and the carrier's travel then
            Length_um : LINT;               // along the travel (a default until an eye measured it)
            LengthKnown : BOOL;
            Width_um : LINT;                // across it (a default until a banner measured it)
            WidthKnown : BOOL;
            Lateral_um : LINT;              // its centre across the carrier, + = left of the travel
            Destination : UINT;             // 0: not known
            Route : INT;                    // the way it takes at the next junction (the program's
                                            // policy); 0: straight on
            Created_ns : LINT;
            Entered_ns : LINT;              // entered this carrier
        END_STRUCT;

        /// A photo-eye along a carrier, named as the layout's sensor. A raw
        /// edge is dated in the middle between the scan that saw it and the
        /// one before (the error at most half a scan's travel); a change
        /// counts once it held Filter_um of travel while moving, or Filter_ns
        /// while standing.
        Eye : STRUCT
            // settings
            S_um : LINT;                    // along its carrier
            Use : EyeUse;                   // Occupied, Jam, Full, Presence
            Filter_um : LINT := LINT#5000;
            Filter_ns : LINT := LINT#20000000;
            // input
            Signal : BOOL;                  // TRUE = blocked (the final state, NO / NC applied)
            // outputs
            State : BOOL;                   // filtered
            Rose : BOOL;                    // blocked this scan
            Fell : BOOL;                    // cleared this scan
            RiseTravel_um : LINT;           // the carrier's travel at the raw edge
            FallTravel_um : LINT;
            Rise_ns : LINT;
            Fall_ns : LINT;
            Edges : UDINT;
            Flicker : UDINT;
            BlockedMoving_ns : LINT;        // blocked while its carrier moved (a jam's time)
            // the functions' own
            Raw : BOOL;
            RawTravel_um : LINT;
            Raw_ns : LINT;
            LastTravel_um : LINT;
            Last_ns : LINT;
            Updated : BOOL;
        END_STRUCT;

        /// A carrier: belt, roller, chute, diverter (its Kind), one path.
        Carrier : STRUCT
            // settings (while configuring)
            Kind : CarrierKind;
            Path : PathSegment;             // LinePath / ArcPath
            Width_m : REAL := REAL#0.5;
            DesignSpeed_mps : REAL := REAL#1.0;
            JamTime_ns : LINT := LINT#3000000000;
            FullTime_ns : LINT := LINT#2000000000;
            // inputs: its drive's feedback, before SenseCarrier
            TravelStep_um : LREAL;          // its travel since the last scan (position feedback)
            TravelStepValid : BOOL;         // FALSE: the travel is the command's (the first valid scan is the reference)
            DriveFault : BOOL;
            // outputs: its drive's command, after ActCarrier
            Run : BOOL;
            SpeedCommand_mps : REAL;
            // state
            Travel_um : LINT;               // the surface's distance moved (exact, never reset)
            ScanTravel_um : LINT;           // ... of it this scan
            Speed_mps : REAL;
            Moving : BOOL;                  // permitted and not faulted (ActCarrier)
            Jammed : BOOL;                  // a jam eye blocked JamTime_ns while moving, until it clears
            Full : BOOL;                    // a full eye blocked FullTime_ns (this scan)
            Faulted : BOOL;                 // a jam or a drive fault, until reset (SenseCarrier's reset)
            Jams : UDINT;
            Dt_ns : LINT;                   // this scan's time step
            Remainder_um : LREAL;
            StepArmed : BOOL;
            Last_ns : LINT;
            Updated : BOOL;
            // its loads: anonymous slots (any order); LOADS_PER_CARRIER = 16
            Loads : ARRAY[0..15] OF Load;
            LoadCount : INT;
            Stuck : UDINT;                  // scans a load at its end found no room on the next carrier
            Finished : UDINT;               // a chute: loads that ended in it
            LastFinishedId : UDINT;
        END_STRUCT;
    END_TYPE

    /// Every scan, first: the carrier's travel - its drive's position
    /// feedback when valid (no clock in it), else its command over the scan's
    /// time - and its fault latch. reset: a fault whose cause is gone clears.
    FUNCTION SenseCarrier
        VAR_IN_OUT
            c : Carrier;
        END_VAR
        VAR_INPUT
            now_ns : LINT;
            reset : BOOL := FALSE;
        END_VAR
        VAR_TEMP
            moved_um, step_um : LREAL;
            whole_um : LINT;
        END_VAR
        c.Dt_ns := LINT#0;
        IF c.Updated THEN
            c.Dt_ns := now_ns - c.Last_ns;
        END_IF;
        c.Last_ns := now_ns;
        c.Updated := TRUE;
        IF c.TravelStepValid THEN
            moved_um := LREAL#0.0;
            IF c.StepArmed THEN
                moved_um := c.TravelStep_um;
            END_IF;
            c.StepArmed := TRUE;
            IF c.Dt_ns > LINT#0 THEN
                c.Speed_mps := TO_REAL(moved_um * LREAL#1.0E3 / TO_LREAL(c.Dt_ns));
            END_IF;
        ELSE
            c.StepArmed := FALSE;                       // lost: the next valid scan is a new reference
            c.Speed_mps := c.SpeedCommand_mps;
            moved_um := TO_LREAL(c.Speed_mps) * TO_LREAL(c.Dt_ns) * LREAL#1.0E-3;
        END_IF;
        step_um := moved_um + c.Remainder_um;
        whole_um := TO_LINT(step_um);
        c.Remainder_um := step_um - TO_LREAL(whole_um);
        c.Travel_um := c.Travel_um + whole_um;
        c.ScanTravel_um := whole_um;
        c.Full := FALSE;                                // its full eyes set it again (EyeUpdate)
        IF c.DriveFault THEN
            c.Faulted := TRUE;
        END_IF;
        IF reset AND NOT c.Jammed AND NOT c.DriveFault THEN
            c.Faulted := FALSE;
        END_IF;
    END_FUNCTION

    /// Every scan, after its carrier's SenseCarrier: the eye's edges on the
    /// carrier's travel; a jam eye blocked JamTime_ns while the carrier moves
    /// jams it (faulted until reset), a full eye blocked FullTime_ns makes it
    /// full.
    FUNCTION EyeUpdate
        VAR_IN_OUT
            eye : Eye;
            c : Carrier;
        END_VAR
        VAR_INPUT
            now_ns : LINT;
        END_VAR
        eye.Rose := FALSE;
        eye.Fell := FALSE;
        IF eye.Signal <> eye.Raw THEN
            IF eye.Signal = eye.State THEN
                eye.Flicker := eye.Flicker + UDINT#1;   // back before it was accepted
            END_IF;
            eye.Raw := eye.Signal;
            eye.RawTravel_um := c.Travel_um;
            eye.Raw_ns := now_ns;
            IF eye.Updated THEN
                eye.RawTravel_um := (eye.LastTravel_um + c.Travel_um) / LINT#2;
                eye.Raw_ns := (eye.Last_ns + now_ns) / LINT#2;
            END_IF;
        END_IF;
        IF eye.Raw <> eye.State THEN
            IF c.Travel_um - eye.RawTravel_um >= eye.Filter_um
               OR (c.Travel_um = eye.RawTravel_um AND now_ns - eye.Raw_ns >= eye.Filter_ns) THEN
                eye.State := eye.Raw;
                eye.Edges := eye.Edges + UDINT#1;
                IF eye.State THEN
                    eye.Rose := TRUE;
                    eye.RiseTravel_um := eye.RawTravel_um;
                    eye.Rise_ns := eye.Raw_ns;
                ELSE
                    eye.Fell := TRUE;
                    eye.FallTravel_um := eye.RawTravel_um;
                    eye.Fall_ns := eye.Raw_ns;
                END_IF;
            END_IF;
        END_IF;
        eye.LastTravel_um := c.Travel_um;
        eye.Last_ns := now_ns;
        eye.Updated := TRUE;
        // a jam is time blocked while moving: a load standing under it while the line stops is none
        IF NOT eye.State THEN
            eye.BlockedMoving_ns := LINT#0;
        ELSIF c.Moving THEN
            eye.BlockedMoving_ns := eye.BlockedMoving_ns + c.Dt_ns;
        END_IF;
        IF eye.Use = EyeUse#Jam THEN
            IF NOT c.Jammed AND c.Moving AND eye.BlockedMoving_ns > c.JamTime_ns THEN
                c.Jammed := TRUE;
                c.Faulted := TRUE;
                c.Jams := c.Jams + UDINT#1;
            ELSIF c.Jammed AND NOT eye.State THEN
                c.Jammed := FALSE;                      // cleared: a reset may restart it
            END_IF;
        END_IF;
        IF eye.Use = EyeUse#Full AND eye.State AND now_ns - eye.Rise_ns > c.FullTime_ns THEN
            c.Full := TRUE;
        END_IF;
    END_FUNCTION

    /// Every scan, last, downstream first: the drive runs at its design speed
    /// while permitted and not faulted; a chute has no drive.
    FUNCTION ActCarrier
        VAR_IN_OUT
            c : Carrier;
        END_VAR
        VAR_INPUT
            permit : BOOL;
        END_VAR
        c.Moving := permit AND NOT c.Faulted;
        c.Run := c.Moving AND c.Kind <> CarrierKind#Chute;
        IF c.Run THEN
            c.SpeedCommand_mps := c.DesignSpeed_mps;
        ELSE
            c.SpeedCommand_mps := REAL#0.0;
        END_IF;
    END_FUNCTION

END_NAMESPACE
