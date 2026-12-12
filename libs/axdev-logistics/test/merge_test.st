USING AxUnit.Assert;
USING System.Math;          // MAX, MIN
USING AxDev.Logistics.Line;

// A merge (review 34): several feeding belts - one array - onto one receiving
// belt: one turn at a time (the lock), a pitch between the merged loads, turns
// in proportion to each feeder's Share. The feeders always have a load: each
// brings the next one to its end 3 scans after the last has left (a load
// blocks the exit eye for 5 scans of running).
NAMESPACE AxDev.Logistics.Tests

    {TestFixture}
    CLASS MergeTest
        VAR
            m1 : Merge;                                 // turns_are_locked_pitched_and_fair only
            f1 : ARRAY[1..3] OF Belt;                   // ... only: its feeders
            p1 : ARRAY[1..3] OF INT;                    // ... only: each feeder's load phase
            r1 : Belt;                                  // ... only: the receiver
            m2 : Merge;                                 // a_share_and_a_busy_receiver only
            f2 : ARRAY[1..2] OF Belt;                   // ... only
            p2 : ARRAY[1..2] OF INT;                    // ... only
            r2 : Belt;                                  // ... only
        END_VAR

        // One scan of a merge: each feeder's next load, the belts' Sense, the
        // policy, the belts' Act - over the feeders' array.
        METHOD PRIVATE Scan
            VAR_IN_OUT
                merge : Merge;
                feeders : ARRAY[*] OF Belt;
                phases : ARRAY[*] OF INT;
                receiver : Belt;
            END_VAR
            VAR_INPUT
                now : LINT;
                blocked : BOOL;
            END_VAR
            VAR_TEMP
                i : DINT;
            END_VAR
            FOR i := LOWER_BOUND(feeders, 1) TO UPPER_BOUND(feeders, 1) DO
                IF feeders[i].Run THEN                                              // its load moves on
                    phases[i] := phases[i] + INT#1;
                    IF phases[i] >= INT#8 THEN
                        phases[i] := INT#0;                                         // the next load at its end
                    END_IF;
                END_IF;
                feeders[i].ExitEye := phases[i] < INT#5;
                BeltSense(belt := feeders[i], now_ns := now);
            END_FOR;
            BeltSense(belt := receiver, now_ns := now);
            MergePolicy(merge := merge, feeders := feeders, receiverTravel_um := receiver.Travel_um, blocked := blocked);
            FOR i := LOWER_BOUND(feeders, 1) TO UPPER_BOUND(feeders, 1) DO
                BeltAct(belt := feeders[i], permit := TRUE);
            END_FOR;
            BeltAct(belt := receiver, permit := TRUE);
        END_METHOD

        // Three feeders, all busy, a receiver at 10 mm a scan, a pitch of 0.6 m:
        // never two loads going at once; every turn a pitch after the last on
        // the receiver; the turns shared evenly.
        {Test}
        METHOD PUBLIC turns_are_locked_pitched_and_fair
            VAR_TEMP
                i, k, going : INT;
                lastRef : LINT;
                turns : UDINT;
                lockOk, pitchOk : BOOL;
            END_VAR
            m1.Pitch_um := LINT#600000;
            r1.TravelStepValid := TRUE;
            r1.TravelStep_um := LREAL#10000.0;
            lockOk := TRUE;
            pitchOk := TRUE;
            turns := UDINT#0;
            lastRef := LINT#0;
            FOR i := INT#0 TO INT#2999 DO                                           // 30 s
                THIS.Scan(merge := m1, feeders := f1, phases := p1, receiver := r1,
                          now := TO_LINT(i) * LINT#10000000, blocked := FALSE);
                going := INT#0;                                                     // feeders letting a load go now
                FOR k := INT#1 TO INT#3 DO
                    IF f1[k].Run AND f1[k].ExitEye THEN
                        going := going + INT#1;
                    END_IF;
                END_FOR;
                lockOk := lockOk AND going <= INT#1;
                IF m1.Turns > turns THEN
                    IF turns > UDINT#0 THEN
                        pitchOk := pitchOk AND m1.Ref_um - lastRef >= m1.Pitch_um;
                    END_IF;
                    turns := m1.Turns;
                    lastRef := m1.Ref_um;
                END_IF;
            END_FOR;
            Equal(actual := lockOk, expected := TRUE);
            Equal(actual := pitchOk, expected := TRUE);
            Equal(actual := m1.Turns > UDINT#30, expected := TRUE);                // the merge kept going
            Equal(actual := f1[1].Passed + f1[2].Passed + f1[3].Passed, expected := m1.Turns);
            Equal(actual := MAX(f1[1].Passed, f1[2].Passed, f1[3].Passed) - MIN(f1[1].Passed, f1[2].Passed, f1[3].Passed)
                            <= UDINT#1, expected := TRUE);                          // even turns
        END_METHOD

        // A feeder of Share 2.0 gets twice the turns of one of 1.0, the other is
        // not starved, and none goes while the receiver is busy at the merge point.
        {Test}
        METHOD PUBLIC a_share_and_a_busy_receiver
            VAR_TEMP
                i : INT;
                before : UDINT;
            END_VAR
            m2.Pitch_um := LINT#600000;
            f2[1].Share := REAL#2.0;
            r2.TravelStepValid := TRUE;
            r2.TravelStep_um := LREAL#10000.0;
            FOR i := INT#0 TO INT#2999 DO
                THIS.Scan(merge := m2, feeders := f2, phases := p2, receiver := r2,
                          now := TO_LINT(i) * LINT#10000000, blocked := FALSE);
            END_FOR;
            Equal(actual := f2[1].Passed + UDINT#2 >= UDINT#2 * f2[2].Passed AND f2[1].Passed <= UDINT#2 * f2[2].Passed + UDINT#2,
                  expected := TRUE);                                                // twice the turns (Share 2.0)
            Equal(actual := f2[2].Passed > UDINT#0, expected := TRUE);              // not starved
            before := m2.Turns;
            FOR i := INT#3000 TO INT#3299 DO                                        // 3 s busy at the merge point
                THIS.Scan(merge := m2, feeders := f2, phases := p2, receiver := r2,
                          now := TO_LINT(i) * LINT#10000000, blocked := TRUE);
            END_FOR;
            Equal(actual := m2.Turns, expected := before);
        END_METHOD
    END_CLASS

END_NAMESPACE
