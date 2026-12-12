USING AxDev.Logistics;      // PathSegment

// The load tracker's view of the plant, as data and functions (design
// section 15, review 32): only the tracker knows where things are - each
// tracked belt's path and travel, each eye's place along it, the loads on it.
// Belt control (belt.st) knows none of it. A program tracks loads only where
// it needs to (routing, merging); its tracked belts and eyes are named
// variables, named as in the layout:
//
//   track_belt_2_a : TrackedBelt;  track_belt_2_gate : Eye;
//
//   TrackTravel(belt := track_belt_2_a, travel_um := belt_2_a.Travel_um);  // the belt's own travel
//   EyeUpdate(eye := track_belt_2_gate, belt := track_belt_2_a, now_ns := now);
//   ... loads created and measured at the eyes, HandOver (loads.st) ...
NAMESPACE AxDev.Logistics.Line

    TYPE
        /// A load riding on a tracked belt (in its Loads). Its place is not
        /// stored: it moves with the belt's travel, along = Origin_um +
        /// (travel - OffsetTravel_um) (LoadAlong).
        Load : STRUCT
            Used : BOOL;                    // the slot holds a load
            Id : UDINT;                     // its identity (the program's numbering: CreateLoad)
            Origin_um : LINT;               // its centre along the belt when last placed ...
            OffsetTravel_um : LINT;         // ... and the belt's travel then
            Length_um : LINT;               // along the travel (a default until an eye measured it)
            LengthKnown : BOOL;
            Width_um : LINT;                // across it (a default until a banner measured it)
            WidthKnown : BOOL;
            Lateral_um : LINT;              // its centre across the belt, + = left of the travel
            Destination : UINT;             // 0: not known
            Route : INT;                    // the way it takes at the next junction (the program's
                                            // policy); 0: straight on
            Created_ns : LINT;
            Entered_ns : LINT;              // entered this belt
        END_STRUCT;

        /// An eye as the tracker sees it: where it is along its belt, and its
        /// edges on the belt's travel. A raw edge is dated in the middle between
        /// the scan that saw it and the one before (the error at most half a
        /// scan's travel); a change counts once it held Filter_um of travel
        /// while moving, or Filter_ns while standing.
        Eye : STRUCT
            // settings
            S_um : LINT;                    // along its belt
            Filter_um : LINT := LINT#5000;
            Filter_ns : LINT := LINT#20000000;
            // input
            Signal : BOOL;                  // TRUE = blocked
            // outputs
            State : BOOL;                   // filtered
            Rose : BOOL;                    // blocked this scan
            Fell : BOOL;                    // cleared this scan
            RiseTravel_um : LINT;           // the belt's travel at the raw edge
            FallTravel_um : LINT;
            Rise_ns : LINT;
            Fall_ns : LINT;
            Edges : UDINT;
            Flicker : UDINT;
            // the function's own
            Raw : BOOL;
            RawTravel_um : LINT;
            Raw_ns : LINT;
            LastTravel_um : LINT;
            Last_ns : LINT;
            Updated : BOOL;
        END_STRUCT;

        /// A belt as the tracker sees it: its path, its travel, its loads.
        TrackedBelt : STRUCT
            // settings (while configuring)
            Path : PathSegment;             // LinePath / ArcPath
            Width_m : REAL := REAL#0.5;
            Sink : BOOL;                    // a chute: a load handed onto it ends there (counted)
            // state
            Travel_um : LINT;               // the belt's travel (its control measures it: Belt.Travel_um)
            ScanTravel_um : LINT;           // ... of it this scan
            Updated : BOOL;
            // its loads: anonymous slots (any order); LOADS_PER_BELT = 16
            Loads : ARRAY[0..15] OF Load;
            LoadCount : INT;
            Stuck : UDINT;                  // scans a load at its end found no room on the next belt
            Finished : UDINT;               // a sink: loads that ended in it
            LastFinishedId : UDINT;
        END_STRUCT;
    END_TYPE

    /// Every scan, first: the tracked belt takes its travel from the belt's
    /// control (one measurement: Belt.Travel_um, from its drive's feedback).
    FUNCTION TrackTravel
        VAR_IN_OUT
            belt : TrackedBelt;
        END_VAR
        VAR_INPUT
            travel_um : LINT;                           // the belt's Travel_um
        END_VAR
        belt.ScanTravel_um := LINT#0;
        IF belt.Updated THEN
            belt.ScanTravel_um := travel_um - belt.Travel_um;
        END_IF;
        belt.Travel_um := travel_um;
        belt.Updated := TRUE;
    END_FUNCTION

    /// Every scan, after its belt's TrackTravel: the eye's edges on the
    /// belt's travel.
    FUNCTION EyeUpdate
        VAR_IN_OUT
            eye : Eye;
            belt : TrackedBelt;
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
            eye.RawTravel_um := belt.Travel_um;
            eye.Raw_ns := now_ns;
            IF eye.Updated THEN
                eye.RawTravel_um := (eye.LastTravel_um + belt.Travel_um) / LINT#2;
                eye.Raw_ns := (eye.Last_ns + now_ns) / LINT#2;
            END_IF;
        END_IF;
        IF eye.Raw <> eye.State THEN
            IF belt.Travel_um - eye.RawTravel_um >= eye.Filter_um
               OR (belt.Travel_um = eye.RawTravel_um AND now_ns - eye.Raw_ns >= eye.Filter_ns) THEN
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
        eye.LastTravel_um := belt.Travel_um;
        eye.Last_ns := now_ns;
        eye.Updated := TRUE;
    END_FUNCTION

END_NAMESPACE
