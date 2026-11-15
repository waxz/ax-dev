// A belt's control, as data and functions (design section 15, reviews 32-33):
// its travel, its end eyes, its jam and drive fault, and a control policy -
// no geometry, no loads (the tracker's: track.st). Every belt is a named
// variable, named as in the layout. Per scan, per belt, in three steps:
//
//   belt_2_a.EntryEye := ...; belt_2_a.ExitEye := ...; belt_2_a.JamEye := ...;   // its eyes
//   belt_2_a.TravelStep_um := ...; belt_2_a.TravelStepValid := ...;              // its drive's feedback
//   BeltSense(belt := belt_2_a, now_ns := now);          // travel, eye edges, jam
//   GapPolicy(feeder := belt_2_a, receiverTravel_um := belt_2_b.Travel_um);       // its policy, if any
//   BeltAct(belt := belt_2_a, permit := run, reset := reset);                    // run / stop
//   tags.belt_2_a_run := belt_2_a.Run;  tags.belt_2_a_speed := belt_2_a.Speed_mps;
//
// The policies (a belt has one, or none: it runs while permitted):
//   GapPolicy    a feeder makes a pitch between the loads it hands to the next belt
//   IndexPolicy  a belt fills itself with loads a pitch apart, and runs out when released
//   MergeFeeder  one of several feeders onto one belt (merge.st): a lock, a pitch, a fair turn
NAMESPACE AxDev.Logistics.Line

    TYPE
        /// A belt (or a roller conveyor): its drive, its eyes at its ends, its
        /// travel and its policy's state.
        Belt : STRUCT
            // settings (while configuring)
            DesignSpeed_mps : REAL := REAL#1.0;
            JamTime_ns : LINT := LINT#3000000000;   // the jam eye blocked this long while running: a jam
            Pitch_um : LINT := LINT#600000;         // the policy's distance between loads (head to head)
            // inputs, from the I/O, before BeltSense
            EntryEye : BOOL;                        // at its start, TRUE = blocked (FALSE: none)
            ExitEye : BOOL;                         // at its end
            JamEye : BOOL;
            DriveFault : BOOL;
            TravelStep_um : LREAL;                  // its drive's position feedback: the travel since the last scan
            TravelStepValid : BOOL;                 // FALSE: the travel is the command's (the first valid scan is the reference)
            // outputs, to the I/O, after BeltAct
            Run : BOOL;
            Speed_mps : REAL;                       // its speed command
            // state: its travel (the tracker reads it)
            Travel_um : LINT;                       // the surface's distance moved (exact, never reset)
            ScanTravel_um : LINT;
            Remainder_um : LREAL;
            StepArmed : BOOL;
            // state: its eyes' edges this scan
            EntryRose : BOOL;
            ExitRose : BOOL;
            ExitFell : BOOL;
            EntryWas : BOOL;
            ExitWas : BOOL;
            // state: jam and fault
            Jammed : BOOL;                          // the jam eye blocked JamTime_ns while running, until it clears
            Faulted : BOOL;                         // a jam or a drive fault, until reset
            Jams : UDINT;
            JamTimer_ns : LINT;
            Dt_ns : LINT;
            Last_ns : LINT;
            Updated : BOOL;
            // state: its policy
            Hold : BOOL;                            // the policy stops it (a hold: no fault, it runs on by itself)
            Ref_um : LINT;                          // GapPolicy: the receiver's travel at the last load; IndexPolicy: the target travel
            Passed : UDINT;                         // loads the policy let through (Gap, Merge) or took in (Index)
            // a feeder of a merge (MergeFeeder)
            Share : REAL := REAL#1.0;               // setting: its share of the merge's turns (2.0: twice another's)
            Waiting_ns : LINT;                      // how long its load has waited at its end for the merge
            Pass : LREAL;                           // its turns so far, each 1 / Share (the lowest waiting goes next)
            Granted : BOOL;                         // the merge let its load go; until the load has left it
        END_STRUCT;

        /// A chute: no drive; full while its full eye is blocked FullTime_ns.
        ChuteBin : STRUCT
            FullTime_ns : LINT := LINT#2000000000;  // setting
            FullEye : BOOL;                         // input: TRUE = blocked
            Full : BOOL;                            // output
            Blocked_ns : LINT;                      // state
            Last_ns : LINT;
            Updated : BOOL;
        END_STRUCT;
    END_TYPE

    /// Every scan, first: the belt's travel - its drive's position feedback
    /// when valid (no clock in it), else its last command over the scan's
    /// time -, its eyes' edges, the jam (the jam eye blocked JamTime_ns while
    /// running) and the drive's fault.
    FUNCTION BeltSense
        VAR_IN_OUT
            belt : Belt;
        END_VAR
        VAR_INPUT
            now_ns : LINT;
        END_VAR
        VAR_TEMP
            moved_um, step_um : LREAL;
            whole_um : LINT;
        END_VAR
        belt.Dt_ns := LINT#0;
        IF belt.Updated THEN
            belt.Dt_ns := now_ns - belt.Last_ns;
        END_IF;
        belt.Last_ns := now_ns;
        belt.Updated := TRUE;
        // travel
        IF belt.TravelStepValid THEN
            moved_um := LREAL#0.0;
            IF belt.StepArmed THEN
                moved_um := belt.TravelStep_um;
            END_IF;
            belt.StepArmed := TRUE;
        ELSE
            belt.StepArmed := FALSE;
            moved_um := TO_LREAL(belt.Speed_mps) * TO_LREAL(belt.Dt_ns) * LREAL#1.0E-3;
        END_IF;
        step_um := moved_um + belt.Remainder_um;
        whole_um := TO_LINT(step_um);
        belt.Remainder_um := step_um - TO_LREAL(whole_um);
        belt.Travel_um := belt.Travel_um + whole_um;
        belt.ScanTravel_um := whole_um;
        // the eyes at its ends
        belt.EntryRose := belt.EntryEye AND NOT belt.EntryWas;
        belt.ExitRose := belt.ExitEye AND NOT belt.ExitWas;
        belt.ExitFell := belt.ExitWas AND NOT belt.ExitEye;
        belt.EntryWas := belt.EntryEye;
        belt.ExitWas := belt.ExitEye;
        // jam: time blocked while running (a load standing while the line stops is none)
        IF NOT belt.JamEye THEN
            belt.JamTimer_ns := LINT#0;
            belt.Jammed := FALSE;
        ELSIF belt.Run THEN
            belt.JamTimer_ns := belt.JamTimer_ns + belt.Dt_ns;
        END_IF;
        IF NOT belt.Jammed AND belt.JamTimer_ns > belt.JamTime_ns THEN
            belt.Jammed := TRUE;
            belt.Jams := belt.Jams + UDINT#1;
        END_IF;
        IF belt.Jammed OR belt.DriveFault THEN
            belt.Faulted := TRUE;
        END_IF;
    END_FUNCTION

    /// A feeder's policy: it hands its loads to the next belt a pitch apart
    /// (head to head, Pitch_um on the receiver's travel). When a load's head
    /// reaches its exit eye before the receiver has moved a pitch since the
    /// last one, it holds; it runs on once the receiver has.
    FUNCTION GapPolicy
        VAR_IN_OUT
            feeder : Belt;
        END_VAR
        VAR_INPUT
            receiverTravel_um : LINT;               // the next belt's Travel_um
        END_VAR
        IF feeder.ExitRose AND NOT feeder.Hold THEN
            IF receiverTravel_um - feeder.Ref_um < feeder.Pitch_um AND feeder.Passed > UDINT#0 THEN
                feeder.Hold := TRUE;                // too close to the last one: wait
            ELSE
                feeder.Ref_um := receiverTravel_um; // it goes now
                feeder.Passed := feeder.Passed + UDINT#1;
            END_IF;
        ELSIF feeder.Hold AND receiverTravel_um - feeder.Ref_um >= feeder.Pitch_um THEN
            feeder.Hold := FALSE;                   // a pitch since the last one: it goes
            feeder.Ref_um := receiverTravel_um;
            feeder.Passed := feeder.Passed + UDINT#1;
        END_IF;
    END_FUNCTION

    /// A belt's policy to fill itself: each load arriving at its entry eye
    /// moves it on a pitch, then it stops - its loads lie a pitch apart. Full
    /// (its exit eye blocked) it holds; released (the next belt can take them)
    /// it runs and empties.
    FUNCTION IndexPolicy
        VAR_IN_OUT
            belt : Belt;
        END_VAR
        VAR_INPUT
            release : BOOL;                         // the next belt takes its loads: run out
        END_VAR
        IF belt.EntryRose THEN
            belt.Ref_um := belt.Travel_um + belt.Pitch_um;     // a pitch on from where it is
            belt.Passed := belt.Passed + UDINT#1;
        END_IF;
        IF release THEN
            belt.Hold := FALSE;
        ELSIF belt.ExitEye THEN
            belt.Hold := TRUE;                      // full: the first load at its end
        ELSE
            belt.Hold := belt.Travel_um >= belt.Ref_um;        // moved its pitch: wait for the next load
        END_IF;
    END_FUNCTION

    /// Every scan, last: the belt runs at its design speed while permitted,
    /// not faulted and not held by its policy. reset: a fault whose cause is
    /// gone clears.
    FUNCTION BeltAct
        VAR_IN_OUT
            belt : Belt;
        END_VAR
        VAR_INPUT
            permit : BOOL;
            reset : BOOL := FALSE;
        END_VAR
        IF reset AND NOT belt.Jammed AND NOT belt.DriveFault THEN
            belt.Faulted := FALSE;
        END_IF;
        belt.Run := permit AND NOT belt.Faulted AND NOT belt.Hold;
        IF belt.Run THEN
            belt.Speed_mps := belt.DesignSpeed_mps;
        ELSE
            belt.Speed_mps := REAL#0.0;
        END_IF;
    END_FUNCTION

    /// Every scan: the chute is full while its full eye has been blocked
    /// FullTime_ns.
    FUNCTION ChuteControl
        VAR_IN_OUT
            chute : ChuteBin;
        END_VAR
        VAR_INPUT
            now_ns : LINT;
        END_VAR
        IF chute.FullEye AND chute.Updated THEN
            chute.Blocked_ns := chute.Blocked_ns + (now_ns - chute.Last_ns);
        ELSIF NOT chute.FullEye THEN
            chute.Blocked_ns := LINT#0;
        END_IF;
        chute.Last_ns := now_ns;
        chute.Updated := TRUE;
        chute.Full := chute.FullEye AND chute.Blocked_ns >= chute.FullTime_ns;
    END_FUNCTION

END_NAMESPACE
