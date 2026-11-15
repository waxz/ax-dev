USING System.Math;          // Abs, Sin, Cos
USING AxDev.Types;          // Status
USING AxDev.Logistics;      // CarrierKind

// Loads ride inside their carrier (review 31): a carrier's Loads are its
// loads, a load is reached by its carrier and its Id, and HandOver moves it
// to the next carrier - no network, no global table. The flow is written out
// by name, in flow order:
//
//   HandOver(fromCarrier := belt_2_a, toCarrier := belt_2_b);                       // end to end
//   HandOver(fromCarrier := belt_2, toCarrier := infeed, side := TRUE);              // onto a side: where it is
//   HandOver(fromCarrier := wheels, toCarrier := belt_7, route := 1,                 // out of a junction's side,
//            atS_um := LINT#500000, side := TRUE);                     // the loads routed 1
//   HandOver(fromCarrier := wheels, toCarrier := belt_out);                          // the others, at its end
//   HandOver(fromCarrier := belt_6, toCarrier := chute2);                            // a chute: finished there
NAMESPACE AxDev.Logistics.Line

    // -- slots (the bounds from the array: LOADS_PER_CARRIER is written once, in Carrier) --

    /// A free slot (-1: none).
    FUNCTION FreeLoadSlot : DINT
        VAR_IN_OUT
            loads : ARRAY[*] OF Load;
        END_VAR
        VAR_TEMP
            i : DINT;
        END_VAR
        FreeLoadSlot := DINT#-1;
        FOR i := LOWER_BOUND(loads, 1) TO UPPER_BOUND(loads, 1) DO
            IF NOT loads[i].Used THEN
                FreeLoadSlot := i;
                RETURN;
            END_IF;
        END_FOR;
    END_FUNCTION

    /// The slot of the load with this Id (-1: not on this carrier).
    FUNCTION LoadSlot : DINT
        VAR_IN_OUT
            loads : ARRAY[*] OF Load;
        END_VAR
        VAR_INPUT
            id : UDINT;
        END_VAR
        VAR_TEMP
            i : DINT;
        END_VAR
        LoadSlot := DINT#-1;
        IF id = UDINT#0 THEN
            RETURN;
        END_IF;
        FOR i := LOWER_BOUND(loads, 1) TO UPPER_BOUND(loads, 1) DO
            IF loads[i].Used AND loads[i].Id = id THEN
                LoadSlot := i;
                RETURN;
            END_IF;
        END_FOR;
    END_FUNCTION

    /// The used slot after `after` (-1: none): the loop over a carrier's loads,
    ///   k := NextLoadSlot(loads := c.Loads, after := -1); WHILE k >= 0 DO ... k := NextLoadSlot(c.Loads, k); END_WHILE;
    FUNCTION NextLoadSlot : DINT
        VAR_IN_OUT
            loads : ARRAY[*] OF Load;
        END_VAR
        VAR_INPUT
            after : DINT;
        END_VAR
        VAR_TEMP
            i : DINT;
        END_VAR
        NextLoadSlot := DINT#-1;
        FOR i := MAX(after + DINT#1, LOWER_BOUND(loads, 1)) TO UPPER_BOUND(loads, 1) DO
            IF loads[i].Used THEN
                NextLoadSlot := i;
                RETURN;
            END_IF;
        END_FOR;
    END_FUNCTION

    // -- one load ------------------------------------------------------------------------------

    /// Where a load is along its carrier now (um).
    FUNCTION LoadAlong : LINT
        VAR_INPUT
            load : Load;
            travel_um : LINT;                           // its carrier's Travel_um
        END_VAR
        LoadAlong := load.Origin_um + (travel_um - load.OffsetTravel_um);
    END_FUNCTION

    /// A new load on a carrier, its centre at center_um when the carrier's
    /// travel was atTravel_um; its Id from the program's counter (nextId,
    /// counted up). The Id, or 0: the carrier holds LOADS_PER_CARRIER already.
    FUNCTION CreateLoad : UDINT
        VAR_IN_OUT
            c : Carrier;
            nextId : UDINT;
        END_VAR
        VAR_INPUT
            center_um : LINT;
            atTravel_um : LINT;
            length_um : LINT;                           // a default until an eye has measured it
            width_um : LINT;                            // a default until a banner has measured it
            now_ns : LINT;
        END_VAR
        VAR_TEMP
            k : DINT;
            fresh : Load;
        END_VAR
        CreateLoad := UDINT#0;
        k := FreeLoadSlot(loads := c.Loads);
        IF k < DINT#0 THEN
            RETURN;
        END_IF;
        IF nextId = UDINT#0 THEN
            nextId := UDINT#1;                          // 0 is "no load"
        END_IF;
        fresh.Used := TRUE;
        fresh.Id := nextId;
        fresh.Origin_um := center_um;
        fresh.OffsetTravel_um := atTravel_um;
        fresh.Length_um := length_um;
        fresh.Width_um := width_um;
        fresh.Created_ns := now_ns;
        fresh.Entered_ns := now_ns;
        c.Loads[k] := fresh;
        c.LoadCount := c.LoadCount + INT#1;
        nextId := nextId + UDINT#1;
        CreateLoad := fresh.Id;
    END_FUNCTION

    /// A correction: the load's centre is at center_um when its carrier's
    /// travel was atTravel_um. FALSE: no such load on the carrier.
    FUNCTION PlaceLoad : BOOL
        VAR_IN_OUT
            c : Carrier;
        END_VAR
        VAR_INPUT
            id : UDINT;
            center_um : LINT;
            atTravel_um : LINT;
        END_VAR
        VAR_TEMP
            k : DINT;
        END_VAR
        k := LoadSlot(loads := c.Loads, id := id);
        PlaceLoad := k >= DINT#0;
        IF PlaceLoad THEN
            c.Loads[k].Origin_um := center_um;
            c.Loads[k].OffsetTravel_um := atTravel_um;
        END_IF;
    END_FUNCTION

    /// The load's measured length along the travel. FALSE: no such load, or
    /// not a length.
    FUNCTION SetLoadLength : BOOL
        VAR_IN_OUT
            c : Carrier;
        END_VAR
        VAR_INPUT
            id : UDINT;
            length_um : LINT;
        END_VAR
        VAR_TEMP
            k : DINT;
        END_VAR
        k := LoadSlot(loads := c.Loads, id := id);
        SetLoadLength := k >= DINT#0 AND length_um > LINT#0;
        IF SetLoadLength THEN
            c.Loads[k].Length_um := length_um;
            c.Loads[k].LengthKnown := TRUE;
        END_IF;
    END_FUNCTION

    /// The load's measured width and its centre across the carrier (+ left):
    /// a banner's measurement. FALSE: no such load, or not a width.
    FUNCTION SetLoadWidth : BOOL
        VAR_IN_OUT
            c : Carrier;
        END_VAR
        VAR_INPUT
            id : UDINT;
            width_um : LINT;
            lateral_um : LINT;
        END_VAR
        VAR_TEMP
            k : DINT;
        END_VAR
        k := LoadSlot(loads := c.Loads, id := id);
        SetLoadWidth := k >= DINT#0 AND width_um > LINT#0;
        IF SetLoadWidth THEN
            c.Loads[k].Width_um := width_um;
            c.Loads[k].WidthKnown := TRUE;
            c.Loads[k].Lateral_um := lateral_um;
        END_IF;
    END_FUNCTION

    /// The program's routing: the way the load takes at the next junction
    /// (HandOver's route). FALSE: no such load.
    FUNCTION SetLoadRoute : BOOL
        VAR_IN_OUT
            c : Carrier;
        END_VAR
        VAR_INPUT
            id : UDINT;
            route : INT;
        END_VAR
        VAR_TEMP
            k : DINT;
        END_VAR
        k := LoadSlot(loads := c.Loads, id := id);
        SetLoadRoute := k >= DINT#0;
        IF SetLoadRoute THEN
            c.Loads[k].Route := route;
        END_IF;
    END_FUNCTION

    // -- the loads on a carrier ------------------------------------------------------------------

    /// The load whose centre is nearest s_um (its Id; distance_um + =
    /// downstream of s_um). FALSE: no load on the carrier.
    FUNCTION NearestLoad : BOOL
        VAR_IN_OUT
            c : Carrier;
        END_VAR
        VAR_INPUT
            s_um : LINT;
        END_VAR
        VAR_OUTPUT
            id : UDINT;
            distance_um : LINT;
        END_VAR
        VAR_TEMP
            k : DINT;
            d : LINT;
        END_VAR
        NearestLoad := FALSE;
        id := UDINT#0;
        distance_um := LINT#0;
        k := NextLoadSlot(loads := c.Loads, after := DINT#-1);
        WHILE k >= DINT#0 DO
            d := LoadAlong(load := c.Loads[k], travel_um := c.Travel_um) - s_um;
            IF NOT NearestLoad OR Abs(d) < Abs(distance_um) THEN
                NearestLoad := TRUE;
                id := c.Loads[k].Id;
                distance_um := d;
            END_IF;
            k := NextLoadSlot(loads := c.Loads, after := k);
        END_WHILE;
    END_FUNCTION

    /// The load nearest the carrier's end (the next to leave it; its Id) and
    /// how far its centre is from the end. FALSE: no load on the carrier.
    FUNCTION LeadingLoad : BOOL
        VAR_IN_OUT
            c : Carrier;
        END_VAR
        VAR_OUTPUT
            id : UDINT;
            toEnd_um : LINT;
        END_VAR
        VAR_TEMP
            k : DINT;
            d : LINT;
        END_VAR
        LeadingLoad := FALSE;
        id := UDINT#0;
        toEnd_um := LINT#0;
        k := NextLoadSlot(loads := c.Loads, after := DINT#-1);
        WHILE k >= DINT#0 DO
            d := c.Path.Length_um - LoadAlong(load := c.Loads[k], travel_um := c.Travel_um);
            IF NOT LeadingLoad OR d < toEnd_um THEN
                LeadingLoad := TRUE;
                id := c.Loads[k].Id;
                toEnd_um := d;
            END_IF;
            k := NextLoadSlot(loads := c.Loads, after := k);
        END_WHILE;
    END_FUNCTION

    /// Where a load is in the plant: its centre (m, its offset across applied)
    /// and the travel's heading there (rad). Ok; NotFound (not on this
    /// carrier); OutOfRange (its centre off the path: not yet handed over).
    FUNCTION PoseOfLoad : Status
        VAR_IN_OUT
            c : Carrier;
        END_VAR
        VAR_INPUT
            id : UDINT;
        END_VAR
        VAR_OUTPUT
            x_m : LREAL;
            y_m : LREAL;
            yaw_rad : LREAL;
        END_VAR
        VAR_TEMP
            k : DINT;
            lateral_m : LREAL;
        END_VAR
        x_m := LREAL#0.0;
        y_m := LREAL#0.0;
        yaw_rad := LREAL#0.0;
        k := LoadSlot(loads := c.Loads, id := id);
        IF k < DINT#0 THEN
            PoseOfLoad := Status#NotFound;
            RETURN;
        END_IF;
        PoseOfLoad := PathPoseAt(path := c.Path, s_um := LoadAlong(load := c.Loads[k], travel_um := c.Travel_um),
                                 x_m => x_m, y_m => y_m, yaw_rad => yaw_rad);
        lateral_m := TO_LREAL(c.Loads[k].Lateral_um) * LREAL#1.0E-6;
        x_m := x_m - Sin(yaw_rad) * lateral_m;
        y_m := y_m + Cos(yaw_rad) * lateral_m;
    END_FUNCTION

    // -- the flow ----------------------------------------------------------------------------------

    /// Every load on `fromCarrier` routed `route` (0: straight on; a load with no
    /// route set goes 0) whose centre has reached atS_um (-1: from's end)
    /// goes onto `toCarrier` - or, it a chute, ends there (counted in its
    /// Finished). End to end it keeps its place: as far past its start as it
    /// is past fromCarrier's exit, and across. side: the carriers meet at an angle -
    /// it goes where it is in the plant (located on toCarrier), on its centre
    /// line across (the guides hold it; no eye measures where it settles).
    /// No room on toCarrier: it stays, counted in fromCarrier's Stuck. Its route is used:
    /// the next junction needs its own. Call once per link, every scan, after
    /// the carriers' Sense, in flow order.
    FUNCTION HandOver
        VAR_IN_OUT
            fromCarrier : Carrier;
            toCarrier : Carrier;
        END_VAR
        VAR_INPUT
            route : INT := INT#0;
            atS_um : LINT := LINT#-1;
            side : BOOL := FALSE;
            now_ns : LINT := LINT#0;
        END_VAR
        VAR_TEMP
            i, k : DINT;
            exit_um, s, newS, newLateral : LINT;
            px, py, yaw, ahead_m, lateral_m : LREAL;
            moved : Load;
        END_VAR
        exit_um := atS_um;
        IF exit_um < LINT#0 THEN
            exit_um := fromCarrier.Path.Length_um;
        END_IF;
        i := NextLoadSlot(loads := fromCarrier.Loads, after := DINT#-1);
        WHILE i >= DINT#0 DO
            IF MAX(fromCarrier.Loads[i].Route, INT#0) = route THEN
                s := LoadAlong(load := fromCarrier.Loads[i], travel_um := fromCarrier.Travel_um);
                IF s >= exit_um THEN
                    moved := fromCarrier.Loads[i];
                    moved.Route := INT#0;
                    moved.Entered_ns := now_ns;
                    IF toCarrier.Kind = CarrierKind#Chute THEN
                        toCarrier.Finished := toCarrier.Finished + UDINT#1;
                        toCarrier.LastFinishedId := moved.Id;
                        fromCarrier.Loads[i].Used := FALSE;
                        fromCarrier.LoadCount := fromCarrier.LoadCount - INT#1;
                    ELSE
                        k := FreeLoadSlot(loads := toCarrier.Loads);
                        IF k < DINT#0 THEN
                            fromCarrier.Stuck := fromCarrier.Stuck + UDINT#1;
                        ELSE
                            newS := s - exit_um;
                            newLateral := moved.Lateral_um;
                            IF side THEN
                                newLateral := LINT#0;
                                IF PathPoseAt(path := fromCarrier.Path, s_um := exit_um,
                                              x_m => px, y_m => py, yaw_rad => yaw) = Status#Ok THEN
                                    ahead_m := TO_LREAL(s - exit_um) * LREAL#1.0E-6;
                                    lateral_m := TO_LREAL(moved.Lateral_um) * LREAL#1.0E-6;
                                    IF PathLocate(path := toCarrier.Path,
                                                  x_m := px + ahead_m * Cos(yaw) - lateral_m * Sin(yaw),
                                                  y_m := py + ahead_m * Sin(yaw) + lateral_m * Cos(yaw),
                                                  s_um => newS, lateral_um => newLateral) <> Status#Ok THEN
                                        newS := s - exit_um;
                                    END_IF;
                                    newLateral := LINT#0;
                                END_IF;
                            END_IF;
                            moved.Origin_um := newS;
                            moved.OffsetTravel_um := toCarrier.Travel_um;
                            moved.Lateral_um := newLateral;
                            toCarrier.Loads[k] := moved;
                            toCarrier.LoadCount := toCarrier.LoadCount + INT#1;
                            fromCarrier.Loads[i].Used := FALSE;
                            fromCarrier.LoadCount := fromCarrier.LoadCount - INT#1;
                        END_IF;
                    END_IF;
                END_IF;
            END_IF;
            i := NextLoadSlot(loads := fromCarrier.Loads, after := i);
        END_WHILE;
    END_FUNCTION

END_NAMESPACE
