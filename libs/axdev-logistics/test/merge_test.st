USING AxUnit.Assert;
USING System.Math;          // MAX, MIN
USING AxDev.Logistics.Line;

// A merge (review 34): several feeding belts onto one receiving belt - one
// turn at a time (the lock), a pitch between the merged loads, a fair turn by
// weighted wait. The feeders always have a load: each brings the next one to
// its end 3 scans after the last has left (a load blocks the exit eye for 5
// scans of running).
NAMESPACE AxDev.Logistics.Tests

    {TestFixture}
    CLASS MergeTest
        VAR
            m1 : Merge;                                 // turns_are_locked_pitched_and_fair only
            a1, b1, c1, r1 : Belt;                      // ... only
            pa1, pb1, pc1 : INT;                        // ... only: each feeder's load phase
            m2 : Merge;                                 // a_share_and_a_busy_receiver only
            a2, b2, r2 : Belt;                          // ... only
            pa2, pb2 : INT;                             // ... only
        END_VAR

        // A feeder's next load: while it runs its load moves; the exit eye is
        // blocked for 5 scans of running, then clear for 3, then the next load.
        METHOD PRIVATE Feed
            VAR_IN_OUT
                feeder : Belt;
                phase : INT;
            END_VAR
            IF feeder.Run THEN
                phase := phase + INT#1;
                IF phase >= INT#8 THEN
                    phase := INT#0;
                END_IF;
            END_IF;
            feeder.ExitEye := phase < INT#5;
        END_METHOD

        // Three feeders, all busy, a receiver at 10 mm a scan, a pitch of 0.6 m:
        // never two loads going at once; every turn a pitch after the last on
        // the receiver; the turns shared evenly.
        {Test}
        METHOD PUBLIC turns_are_locked_pitched_and_fair
            VAR_TEMP
                i, going : INT;
                now, lastRef : LINT;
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
                now := TO_LINT(i) * LINT#10000000;
                THIS.Feed(feeder := a1, phase := pa1);
                THIS.Feed(feeder := b1, phase := pb1);
                THIS.Feed(feeder := c1, phase := pc1);
                BeltSense(belt := a1, now_ns := now);
                BeltSense(belt := b1, now_ns := now);
                BeltSense(belt := c1, now_ns := now);
                BeltSense(belt := r1, now_ns := now);
                MergeFeeder(merge := m1, feeder := a1, input := INT#1);
                MergeFeeder(merge := m1, feeder := b1, input := INT#2);
                MergeFeeder(merge := m1, feeder := c1, input := INT#3);
                MergeDecide(merge := m1, receiverTravel_um := r1.Travel_um);
                BeltAct(belt := a1, permit := TRUE);
                BeltAct(belt := b1, permit := TRUE);
                BeltAct(belt := c1, permit := TRUE);
                BeltAct(belt := r1, permit := TRUE);
                going := INT#0;                                                     // feeders letting a load go now
                IF a1.Run AND a1.ExitEye THEN going := going + INT#1; END_IF;
                IF b1.Run AND b1.ExitEye THEN going := going + INT#1; END_IF;
                IF c1.Run AND c1.ExitEye THEN going := going + INT#1; END_IF;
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
            Equal(actual := a1.Passed + b1.Passed + c1.Passed, expected := m1.Turns);
            Equal(actual := MAX(a1.Passed, b1.Passed, c1.Passed) - MIN(a1.Passed, b1.Passed, c1.Passed) <= UDINT#1,
                  expected := TRUE);                                                // even turns
        END_METHOD

        // A feeder of Share 2.0 gets clearly more turns than one of 1.0, and
        // none goes while the receiver is busy at the merge point.
        {Test}
        METHOD PUBLIC a_share_and_a_busy_receiver
            VAR_TEMP
                i : INT;
                now : LINT;
                before : UDINT;
            END_VAR
            m2.Pitch_um := LINT#600000;
            a2.Share := REAL#2.0;
            r2.TravelStepValid := TRUE;
            r2.TravelStep_um := LREAL#10000.0;
            FOR i := INT#0 TO INT#2999 DO
                now := TO_LINT(i) * LINT#10000000;
                THIS.Feed(feeder := a2, phase := pa2);
                THIS.Feed(feeder := b2, phase := pb2);
                BeltSense(belt := a2, now_ns := now);
                BeltSense(belt := b2, now_ns := now);
                BeltSense(belt := r2, now_ns := now);
                MergeFeeder(merge := m2, feeder := a2, input := INT#1);
                MergeFeeder(merge := m2, feeder := b2, input := INT#2);
                MergeDecide(merge := m2, receiverTravel_um := r2.Travel_um);
                BeltAct(belt := a2, permit := TRUE);
                BeltAct(belt := b2, permit := TRUE);
                BeltAct(belt := r2, permit := TRUE);
            END_FOR;
            Equal(actual := a2.Passed + UDINT#2 >= UDINT#2 * b2.Passed AND a2.Passed <= UDINT#2 * b2.Passed + UDINT#2,
                  expected := TRUE);                                                // twice the turns (Share 2.0)
            Equal(actual := b2.Passed > UDINT#0, expected := TRUE);                // but not starved
            before := m2.Turns;
            FOR i := INT#3000 TO INT#3299 DO                                        // 3 s busy at the merge point
                now := TO_LINT(i) * LINT#10000000;
                THIS.Feed(feeder := a2, phase := pa2);
                THIS.Feed(feeder := b2, phase := pb2);
                BeltSense(belt := a2, now_ns := now);
                BeltSense(belt := b2, now_ns := now);
                BeltSense(belt := r2, now_ns := now);
                MergeFeeder(merge := m2, feeder := a2, input := INT#1);
                MergeFeeder(merge := m2, feeder := b2, input := INT#2);
                MergeDecide(merge := m2, receiverTravel_um := r2.Travel_um, blocked := TRUE);
                BeltAct(belt := a2, permit := TRUE);
                BeltAct(belt := b2, permit := TRUE);
                BeltAct(belt := r2, permit := TRUE);
            END_FOR;
            Equal(actual := m2.Turns, expected := before);
        END_METHOD
    END_CLASS

END_NAMESPACE
