// A belt's and a chute's control, as data and functions (design section 15,
// review 32): start / stop, the jam and full eyes, the drive's fault - no
// geometry, no loads (that is the tracker's: track.st). Every belt is a named
// variable, named as in the layout:
//
//   belt_2_a : Belt;  chute_1 : ChuteBin;
//
//   belt_2_a.JamEye := tags.belt_2_jam;  belt_2_a.DriveFault := tags.belt_2_a_fault;
//   BeltControl(belt := belt_2_a, permit := run, reset := resetPressed, now_ns := now);
//   tags.belt_2_a_run := belt_2_a.Run;  tags.belt_2_a_speed := belt_2_a.Speed_mps;
NAMESPACE AxDev.Logistics.Line

    TYPE
        /// A belt (or a roller conveyor): its drive and its own eyes.
        Belt : STRUCT
            // settings (while configuring)
            DesignSpeed_mps : REAL := REAL#1.0;
            JamTime_ns : LINT := LINT#3000000000;   // the jam eye blocked this long while running: a jam
            // inputs, from the I/O, before BeltControl
            JamEye : BOOL;                          // TRUE = blocked (FALSE: the belt has none)
            DriveFault : BOOL;
            // outputs, to the I/O, after BeltControl
            Run : BOOL;
            Speed_mps : REAL;                       // its speed command
            // state
            Jammed : BOOL;                          // the jam eye blocked JamTime_ns while running, until it clears
            Faulted : BOOL;                         // a jam or a drive fault, until reset
            Jams : UDINT;
            JamTimer_ns : LINT;                     // blocked while running (a load standing while the line stops is no jam)
            Last_ns : LINT;
            Updated : BOOL;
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

    /// Every scan: the belt runs at its design speed while permitted and not
    /// faulted. A jam (the jam eye blocked JamTime_ns while running) or a
    /// drive fault faults it; reset clears a fault whose cause is gone.
    FUNCTION BeltControl
        VAR_IN_OUT
            belt : Belt;
        END_VAR
        VAR_INPUT
            permit : BOOL;
            reset : BOOL := FALSE;
            now_ns : LINT;
        END_VAR
        VAR_TEMP
            dt_ns : LINT;
        END_VAR
        dt_ns := LINT#0;
        IF belt.Updated THEN
            dt_ns := now_ns - belt.Last_ns;
        END_IF;
        belt.Last_ns := now_ns;
        belt.Updated := TRUE;
        IF NOT belt.JamEye THEN
            belt.JamTimer_ns := LINT#0;
            belt.Jammed := FALSE;
        ELSIF belt.Run THEN                         // last scan's: it was running
            belt.JamTimer_ns := belt.JamTimer_ns + dt_ns;
        END_IF;
        IF NOT belt.Jammed AND belt.JamTimer_ns > belt.JamTime_ns THEN
            belt.Jammed := TRUE;
            belt.Jams := belt.Jams + UDINT#1;
        END_IF;
        IF belt.Jammed OR belt.DriveFault THEN
            belt.Faulted := TRUE;
        ELSIF reset THEN
            belt.Faulted := FALSE;
        END_IF;
        belt.Run := permit AND NOT belt.Faulted;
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
