USING AxDev.Types;          // Status

NAMESPACE AxDev.Logistics

    /// One conveyor line under its operator panel: START / STOP / RESET, its
    /// photo-eyes (a parcel blocked on one longer than JamTime_ns while the
    /// line moves is a jam: the line stops; RESET or START clears the jam
    /// once that eye is clear, and START runs it again), its drives (a new fault stops it; START is refused until all
    /// are clear) and, for a feeder, its merge into the line it feeds (it
    /// holds its parcels at its end eye while that line isn't moving or its
    /// merge eye is busy). (The conveyor simulator's PLC program:
    /// plc_logic.LineController, per line.)
    ///
    /// Every scan, in three phases over all lines - each phase for every line
    /// before the next, as the simulator's program does:
    ///
    ///   FOR each line: line.Sense(eyes := lineEyes, eyeCount := n, driveFault := anyDriveFault, now_ns := now);
    ///   FOR each line: line.Command(start := ..., stop := ..., reset := ..., feedsRunning := main.Running);
    ///   FOR each feeder: feeder.Merge(feedsMoving := main.Moving(), atMerge := endEye, mergeBusy := mainMergeEye);
    ///   belts of the line run while line.Moving()
    CLASS PUBLIC FINAL ConveyorLine
        VAR CONSTANT PUBLIC
            EYE_CAPACITY : INT := INT#16;                   // photo-eyes per line
        END_VAR
        VAR PUBLIC
            JamTime_ns : LINT := LINT#5000000000;       // setting (Configure)
            IsFeeder : BOOL := FALSE;                   // setting (Configure): merges into another line
            Running : BOOL := FALSE;                    // started (and not stopped since)
            Jammed : BOOL := FALSE;
            JamEye : INT := INT#-1;                     // the eye that jammed (index into eyes)
            Faulted : BOOL := FALSE;                    // a drive of the line is faulted
            Holding : BOOL := FALSE;                    // a feeder holding at its merge
            ResetPulse : BOOL := FALSE;                 // RESET pressed this scan (robots, safety)
            Yields : UDINT := UDINT#0;                  // feeder: times it gave way at the merge
            Jams : UDINT := UDINT#0;
            Refused : UDINT := UDINT#0;                 // START refused (STOP held, jam, fault, the main line stopped)
            BadEyeCounts : UDINT := UDINT#0;            // Sense calls with eyeCount outside 0..EYE_CAPACITY / the array (clamped)
            TimeErrors : UDINT := UDINT#0;              // Sense calls with time earlier than the last (jam timers restarted)
            Counts : ARRAY[0..EYE_CAPACITY - 1] OF UDINT;   // parcels seen per eye (rising edges)
            Waiting : ARRAY[0..EYE_CAPACITY - 1] OF BOOL;   // setting: a part waits there on purpose (no jam)
        END_VAR
        VAR PRIVATE
            _blocked : ARRAY[0..EYE_CAPACITY - 1] OF BOOL;  // last scan's
            _since_ns : ARRAY[0..EYE_CAPACITY - 1] OF LINT; // blocked (moving) since
            _faultSeen : BOOL := FALSE;
            _last_ns : LINT := LINT#0;
            _timed : BOOL := FALSE;
            _startWas : BOOL := FALSE;
            _resetWas : BOOL := FALSE;
        END_VAR

        /// Ok, or Invalid (unchanged) for a jam time <= 0.
        METHOD PUBLIC Configure : Status
            VAR_INPUT
                jamLimit_ns : LINT;
                feeder : BOOL := FALSE;
            END_VAR
            IF jamLimit_ns <= LINT#0 THEN
                Configure := Status#Invalid;
                RETURN;
            END_IF;
            JamTime_ns := jamLimit_ns;
            IsFeeder := feeder;
            Configure := Status#Ok;
        END_METHOD

        /// Its belts run: started, no jam, no fault, not holding.
        METHOD PUBLIC Moving : BOOL
            Moving := Running AND NOT Jammed AND NOT Faulted AND NOT Holding;
        END_METHOD

        /// Eye i is blocked now (as of the last Sense).
        METHOD PUBLIC Blocked : BOOL
            VAR_INPUT
                eye : INT;
            END_VAR
            Blocked := FALSE;
            IF eye >= INT#0 AND eye < EYE_CAPACITY THEN
                Blocked := _blocked[eye];
            END_IF;
        END_METHOD

        /// Phase 1: the eyes (eyes[0..eyeCount-1] from the lower bound, TRUE =
        /// blocked; at most EYE_CAPACITY) and the drives. O(eyeCount).
        METHOD PUBLIC Sense
            VAR_IN_OUT
                eyes : ARRAY[*] OF BOOL;
            END_VAR
            VAR_INPUT
                eyeCount : INT;
                driveFault : BOOL;                      // any drive of the line reports a fault
                now_ns : LINT;
            END_VAR
            VAR_TEMP
                i : INT;
                n : INT;
                base : DINT;
                isBlocked : BOOL;
                isMoving : BOOL;
            END_VAR
            ResetPulse := FALSE;
            base := LOWER_BOUND(eyes, 1);
            n := eyeCount;
            IF n > EYE_CAPACITY THEN
                n := EYE_CAPACITY;
            END_IF;
            IF TO_DINT(n) > UPPER_BOUND(eyes, 1) - base + DINT#1 THEN
                n := TO_INT(UPPER_BOUND(eyes, 1) - base + DINT#1);
            END_IF;
            IF n < INT#0 THEN
                n := INT#0;
            END_IF;
            IF n <> eyeCount THEN
                BadEyeCounts := BadEyeCounts + UDINT#1;     // clamped: counted, never read past
            END_IF;
            FOR i := n TO EYE_CAPACITY - INT#1 DO
                _blocked[i] := FALSE;                        // an eye no longer sensed: no stale "blocked"
            END_FOR;
            // The clock went back (e.g. the simulator restarted): every
            // blocked eye's jam timer starts again from now, rather than
            // jams going undetected until the clock passes the old stamps.
            IF _timed AND now_ns < _last_ns THEN
                TimeErrors := TimeErrors + UDINT#1;
                FOR i := INT#0 TO EYE_CAPACITY - INT#1 DO
                    _since_ns[i] := now_ns;
                END_FOR;
            END_IF;
            _last_ns := now_ns;
            _timed := TRUE;
            isMoving := THIS.Moving();
            FOR i := INT#0 TO n - INT#1 DO
                isBlocked := eyes[base + TO_DINT(i)];
                IF isBlocked AND NOT _blocked[i] THEN
                    Counts[i] := Counts[i] + UDINT#1;
                    _since_ns[i] := now_ns;
                ELSIF isBlocked AND (NOT isMoving OR Waiting[i]) THEN
                    _since_ns[i] := now_ns;             // stopped or holding, or waiting on purpose: not a jam
                END_IF;
                _blocked[i] := isBlocked;
                IF isBlocked AND NOT Jammed AND isMoving AND now_ns - _since_ns[i] > JamTime_ns THEN
                    Jammed := TRUE;
                    JamEye := i;
                    Jams := Jams + UDINT#1;
                    Running := FALSE;                   // after the jam is cleared, START runs it again (S3)
                END_IF;
            END_FOR;

            IF driveFault AND NOT _faultSeen THEN
                Running := FALSE;                       // a new fault stops the line
            END_IF;
            _faultSeen := driveFault;
            Faulted := driveFault;
        END_METHOD

        /// Phase 2: the panel's buttons (pressed = TRUE). START and RESET act
        /// when they go TRUE; STOP is a level: while it is held (STOP, an
        /// E-stop's status, a lost link) the line is stopped and START is
        /// refused - a held stop can never be overridden. feedsRunning: for a
        /// feeder, whether the line it feeds runs. (The simulator's program
        /// takes STOP on its edge only; this one deliberately doesn't.)
        METHOD PUBLIC Command
            VAR_INPUT
                start : BOOL;
                stop : BOOL;
                reset : BOOL;
                feedsRunning : BOOL := TRUE;
            END_VAR
            IF stop THEN
                Running := FALSE;
            END_IF;
            IF start AND NOT _startWas THEN
                THIS.ClearJam();
                IF NOT Running THEN
                    IF stop OR Jammed OR Faulted OR (IsFeeder AND NOT feedsRunning) THEN
                        Refused := Refused + UDINT#1;
                    ELSE
                        Running := TRUE;
                    END_IF;
                END_IF;
            END_IF;
            IF reset AND NOT _resetWas THEN
                THIS.ClearJam();
                ResetPulse := TRUE;
            END_IF;
            _startWas := start;
            _resetWas := reset;
        END_METHOD

        /// Phase 3, feeders: hold at the merge. atMerge: the feeder's end eye
        /// is blocked; mergeBusy: the main line's eye at the merge is. A hold
        /// latches until the main line moves and the merge is free.
        METHOD PUBLIC Merge
            VAR_INPUT
                feedsMoving : BOOL;
                atMerge : BOOL;
                mergeBusy : BOOL;
            END_VAR
            VAR_TEMP
                queued : BOOL;                          // a parcel waits at, or is held for, the merge
                blockedTarget : BOOL;
                hold : BOOL;
            END_VAR
            IF NOT IsFeeder THEN
                RETURN;
            END_IF;
            queued := Running AND (atMerge OR Holding);
            blockedTarget := queued AND NOT feedsMoving;
            hold := blockedTarget OR (queued AND mergeBusy);
            IF hold <> Holding THEN
                Holding := hold;
                IF hold AND NOT blockedTarget THEN
                    Yields := Yields + UDINT#1;
                END_IF;
            END_IF;
        END_METHOD

        /// A jam clears only once its eye is clear (the parcel removed).
        METHOD PRIVATE ClearJam
            IF NOT Jammed THEN
                RETURN;
            END_IF;
            IF JamEye >= INT#0 AND JamEye < EYE_CAPACITY THEN
                IF _blocked[JamEye] THEN
                    RETURN;
                END_IF;
            END_IF;
            Jammed := FALSE;
            JamEye := INT#-1;
        END_METHOD
    END_CLASS

END_NAMESPACE
