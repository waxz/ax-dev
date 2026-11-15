USING System.Math;          // MAX

// A merge: several feeding belts onto one receiving belt, as data and
// functions (design section 15, review 34). It gives the feeders their turns:
//
//   lock     one feeder at a time: the next turn waits until the load let go
//            has left its feeder (its exit eye cleared)
//   pitch    and until the receiving belt has moved Pitch_um since the last
//            turn: the merged loads lie a pitch apart, whichever feeder
//   balance  turns in proportion to the feeders' Share (2.0: twice another's):
//            each turn costs a feeder 1 / Share of its Pass, and the waiting
//            feeder with the lowest Pass goes next; a tie goes round the inputs.
//            A feeder that was idle starts from the merge's current Pass (no
//            burst of turns for its idle time); none starves
//   blocked  no turn while the receiver is busy at the merge point (a window
//            eye just upstream of it, or the tracker): a feeder joining a
//            moving line cannot see the loads already on it
//
// A merge's feeders are one array (two, three or more belts): the policy, and
// the feeders' own control, run over that array. Every scan, after the
// feeders' BeltSense and before their BeltAct:
//
//   merge_out_feeders : ARRAY[1..3] OF Belt;      // 1 belt_a, 2 belt_b, 3 belt_c
//   FOR i := 1 TO 3 DO BeltSense(belt := merge_out_feeders[i], now_ns := now); END_FOR;
//   MergePolicy(merge := merge_out, feeders := merge_out_feeders,
//               receiverTravel_um := belt_out.Travel_um, blocked := out_window);
//   FOR i := 1 TO 3 DO BeltAct(belt := merge_out_feeders[i], permit := run); END_FOR;
//
// A feeder's input number at the merge is its place in the array (the first
// element 1). (MergePolicy is MergeFeeder for each feeder, then MergeDecide.)
//
// A feeder holds its load at its end until its turn (its Hold), then runs and
// hands it on; a turn given in MergeDecide is acted on in the next scan.
NAMESPACE AxDev.Logistics.Line

    TYPE
        Merge : STRUCT
            // setting
            Pitch_um : LINT := LINT#600000;     // on the receiver's travel, between two merged loads (head to head)
            // state
            Owner : INT;                        // the input whose load is going (0: none)
            OwnerLeft : BOOL;                   // ... and it has left its feeder
            Ref_um : LINT;                      // the receiver's travel at the last turn
            LastInput : INT;                    // the last turn's input (round the inputs on a tie)
            Turns : UDINT;
            Pass : LREAL;                       // the Pass of the last turn (where an idle feeder starts from)
            Best : INT;                         // this scan's candidate (MergeFeeder): 0 none
            BestPass : LREAL;
        END_STRUCT;
    END_TYPE

    /// Every scan, for each feeder of the merge, after its BeltSense: a load at
    /// its end waits (Hold) unless its feeder has the turn; a waiting feeder
    /// is a candidate for the next turn, by its Pass.
    FUNCTION MergeFeeder
        VAR_IN_OUT
            merge : Merge;
            feeder : Belt;
        END_VAR
        VAR_INPUT
            input : INT;                        // its number at this merge (1, 2, ...)
        END_VAR
        VAR_TEMP
            better : BOOL;
        END_VAR
        IF merge.Owner = input AND NOT merge.OwnerLeft THEN   // its load is going (once it left: a feeder as any)
            IF NOT feeder.Granted THEN          // its turn starts: it costs it 1 / Share
                feeder.Granted := TRUE;
                feeder.Passed := feeder.Passed + UDINT#1;
                merge.Pass := feeder.Pass;
                feeder.Pass := feeder.Pass + LREAL#1.0 / MAX(TO_LREAL(feeder.Share), LREAL#0.001);
            END_IF;
            feeder.Hold := FALSE;               // its turn: it runs, its load goes
            IF feeder.ExitFell THEN             // the load has left it: the lock can go on
                merge.OwnerLeft := TRUE;
                feeder.Granted := FALSE;
                feeder.Waiting_ns := LINT#0;
            END_IF;
            RETURN;
        END_IF;
        feeder.Granted := FALSE;
        IF NOT feeder.ExitEye THEN
            feeder.Hold := FALSE;               // no load at its end: it brings the next one up
            feeder.Waiting_ns := LINT#0;
            RETURN;
        END_IF;
        IF feeder.Waiting_ns = LINT#0 THEN      // it starts waiting: no turns owed for its idle time
            feeder.Pass := MAX(feeder.Pass, merge.Pass);
        END_IF;
        feeder.Hold := TRUE;                    // a load at its end: it waits for its turn
        feeder.Waiting_ns := feeder.Waiting_ns + MAX(feeder.Dt_ns, LINT#1);
        better := merge.Best = INT#0 OR feeder.Pass < merge.BestPass;
        IF NOT better AND feeder.Pass = merge.BestPass THEN
            // a tie: the next input after the last turn's goes first (round the inputs)
            better := (input > merge.LastInput AND (merge.Best <= merge.LastInput OR input < merge.Best))
                      OR (input <= merge.LastInput AND merge.Best <= merge.LastInput AND input < merge.Best);
        END_IF;
        IF better THEN
            merge.Best := input;
            merge.BestPass := feeder.Pass;
        END_IF;
    END_FUNCTION

    /// Every scan, after its feeders' MergeFeeder: the lock goes on once the
    /// going load has left its feeder; then the best candidate gets the turn
    /// when the receiver has moved a pitch since the last turn and is not
    /// busy at the merge point.
    FUNCTION MergeDecide
        VAR_IN_OUT
            merge : Merge;
        END_VAR
        VAR_INPUT
            receiverTravel_um : LINT;           // the receiving belt's Travel_um
            blocked : BOOL := FALSE;            // the receiver is busy at the merge point
        END_VAR
        IF merge.Owner <> INT#0 AND merge.OwnerLeft THEN
            merge.Owner := INT#0;               // the lock is free
        END_IF;
        IF merge.Owner = INT#0 AND merge.Best <> INT#0 AND NOT blocked
           AND (merge.Turns = UDINT#0 OR receiverTravel_um - merge.Ref_um >= merge.Pitch_um) THEN
            merge.Owner := merge.Best;
            merge.OwnerLeft := FALSE;
            merge.Ref_um := receiverTravel_um;
            merge.LastInput := merge.Best;
            merge.Turns := merge.Turns + UDINT#1;
        END_IF;
        merge.Best := INT#0;                    // the next scan's candidates
        merge.BestPass := LREAL#0.0;
    END_FUNCTION

    /// A merge's policy over its feeders (an array: two, three or more): every
    /// scan, after the feeders' BeltSense, before their BeltAct.
    FUNCTION MergePolicy
        VAR_IN_OUT
            merge : Merge;
            feeders : ARRAY[*] OF Belt;
        END_VAR
        VAR_INPUT
            receiverTravel_um : LINT;           // the receiving belt's Travel_um
            blocked : BOOL := FALSE;            // the receiver is busy at the merge point
        END_VAR
        VAR_TEMP
            i : DINT;
        END_VAR
        FOR i := LOWER_BOUND(feeders, 1) TO UPPER_BOUND(feeders, 1) DO
            MergeFeeder(merge := merge, feeder := feeders[i], input := TO_INT(i - LOWER_BOUND(feeders, 1) + DINT#1));
        END_FOR;
        MergeDecide(merge := merge, receiverTravel_um := receiverTravel_um, blocked := blocked);
    END_FUNCTION

END_NAMESPACE
