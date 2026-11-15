USING System.Math;          // Sin, Cos, Abs
USING AxDev.Types;          // Status

NAMESPACE AxDev.Logistics

    TYPE
        /// A load in process (design conveyor-network.md, 5.1; the first,
        /// minimal version). Its position is not stored: it rides on its
        /// carrier, S_um = Origin_um + (carrier travel - OffsetTravel_um).
        TrackedLoad : STRUCT
            Active : BOOL;
            Id : UDINT;
            Carrier : UINT;                 // the network's number of the carrier it is on
            Origin_um : LINT;               // its centre along the carrier's path when last placed ...
            OffsetTravel_um : LINT;         // ... and the carrier's travel then
            Length_um : LINT;               // along the travel (DEFAULT_LENGTH_UM until an eye measured it)
            LengthKnown : BOOL;
            Width_um : LINT;                // across the travel (DEFAULT_WIDTH_UM until a banner measured it)
            WidthKnown : BOOL;
            Lateral_um : LINT;              // its centre's offset across the carrier, + = left of the travel
                                            // (0: on the centre line, until a banner measured it)
            Destination : UINT;             // 0: not known
            Issues : WORD;                  // facts for the program's reject policy (ISSUE_*)
            Route : INT;                    // the outlet it takes at the next junction (set by the program's
                                            // policy, SetRoute); -1: none yet (it takes outlet 0, counted)
            Created_ns : LINT;
            Entered_ns : LINT;              // entered its current carrier
            Updated_ns : LINT;
        END_STRUCT;

        /// A finished load, archived: no tracking fields.
        LoadRecord : STRUCT
            Id : UDINT;
            Sink : UINT;                    // the carrier it finished in (a chute)
            Destination : UINT;
            Issues : WORD;
            Length_um : LINT;
            Width_um : LINT;
            Created_ns : LINT;
            Finished_ns : LINT;
        END_STRUCT;
    END_TYPE

    /// The loads (design 5.5; the first, minimal version): a running table
    /// of loads in process, and an archive ring of finished ones. Loads ride
    /// on their carriers' travel and are handed over along the network's
    /// links (Advance); a load that enters a sink (a carrier without outlets)
    /// is finished and archived.
    ///
    /// Routing is the program's code, not this class's: the policy finds the
    /// load it decides for (Leading / Trailing on a carrier, Get), sets its
    /// route (SetRoute) and drives the diverter's actuator itself:
    ///
    ///   IF loads.Leading(network, carrierId := infeed.CarrierId(), index => i, toEnd_um => d)
    ///      AND d <= DECIDE_UM THEN loads.SetRoute(index := i, outlet := ...); END_IF;
    ///
    /// A load is reached by its slot (index), which is reused once the load
    /// finishes: who keeps a slot across scans keeps the load's Id with it
    /// and checks IsLoad(index, id) before using it again - else it may write
    /// to another load that took the slot meanwhile.
    ///
    /// Every per-scan method is O(LOAD_CAPACITY).
    CLASS PUBLIC FINAL LoadManager
        VAR CONSTANT PUBLIC
            LOAD_CAPACITY : INT := INT#64;
            ARCHIVE_CAPACITY : INT := INT#128;
            DEFAULT_LENGTH_UM : LINT := LINT#400000;    // 0.4 m until an eye has measured the load
            DEFAULT_WIDTH_UM : LINT := LINT#250000;     // 0.25 m until a banner has measured it (an IR eye cannot)
            ISSUE_DEFAULT_ROUTE : WORD := WORD#16#0001; // it left a junction with no route set: outlet 0
            ISSUE_BAD_ROUTE : WORD := WORD#16#0002;     // its route was not an outlet of the junction: outlet 0
        END_VAR
        VAR PUBLIC
            ActiveCount : INT := INT#0;
            Created : UDINT := UDINT#0;
            Finished : UDINT := UDINT#0;
            HandedOver : UDINT := UDINT#0;
            Defaulted : UDINT := UDINT#0;               // left a junction with no route set (outlet 0)
            BadRoutes : UDINT := UDINT#0;               // ... with a route it does not have (outlet 0)
            Refused : UDINT := UDINT#0;                 // Create with the table full, or calls with a bad slot
            Stuck : UDINT := UDINT#0;                   // scans a load could not be handed over (no link)
            ArchiveCount : UDINT := UDINT#0;            // finished loads archived so far (the ring keeps the last ARCHIVE_CAPACITY)
        END_VAR
        VAR PRIVATE
            _loads : ARRAY[0..LOAD_CAPACITY - 1] OF TrackedLoad;
            _archive : ARRAY[0..ARCHIVE_CAPACITY - 1] OF LoadRecord;
            _nextId : UDINT := UDINT#1;
        END_VAR

        /// A new load on a carrier: its centre at center_um when the carrier's
        /// travel was atTravel_um. Its slot (0..), or -1 when full or the
        /// carrier is unknown.
        METHOD PUBLIC Create : DINT
            VAR_IN_OUT
                network : Network;
            END_VAR
            VAR_INPUT
                carrierId : UINT;
                center_um : LINT;
                atTravel_um : LINT;
                now_ns : LINT;
            END_VAR
            VAR_TEMP
                i : INT;
                c : ICarrier;
                fresh : TrackedLoad;
            END_VAR
            Create := DINT#-1;
            c := network.CarrierRef(carrierId);
            IF c = NULL THEN
                Refused := Refused + UDINT#1;
                RETURN;
            END_IF;
            FOR i := INT#0 TO LOAD_CAPACITY - INT#1 DO
                IF NOT _loads[i].Active THEN
                    fresh.Active := TRUE;
                    fresh.Id := _nextId;
                    fresh.Carrier := carrierId;
                    fresh.Origin_um := center_um;
                    fresh.OffsetTravel_um := atTravel_um;
                    fresh.Length_um := DEFAULT_LENGTH_UM;
                    fresh.Width_um := DEFAULT_WIDTH_UM;
                    fresh.Route := INT#-1;
                    fresh.Created_ns := now_ns;
                    fresh.Entered_ns := now_ns;
                    fresh.Updated_ns := now_ns;
                    _loads[i] := fresh;
                    _nextId := _nextId + UDINT#1;
                    Created := Created + UDINT#1;
                    ActiveCount := ActiveCount + INT#1;
                    Create := TO_DINT(i);
                    RETURN;
                END_IF;
            END_FOR;
            Refused := Refused + UDINT#1;
        END_METHOD

        /// The Id of the load in a slot (0: none).
        METHOD PUBLIC IdOf : UDINT
            VAR_INPUT
                index : DINT;
            END_VAR
            IdOf := UDINT#0;
            IF THIS.Valid(index) THEN
                IdOf := _loads[index].Id;
            END_IF;
        END_METHOD

        /// The slot still holds the load with this Id (a slot kept across scans).
        METHOD PUBLIC IsLoad : BOOL
            VAR_INPUT
                index : DINT;
                id : UDINT;
            END_VAR
            IsLoad := THIS.Valid(index);
            IF IsLoad THEN
                IsLoad := _loads[index].Id = id;
            END_IF;
        END_METHOD

        /// The load in a slot. Ok; NotFound (no load there).
        METHOD PUBLIC Get : Status
            VAR_INPUT
                index : DINT;
            END_VAR
            VAR_OUTPUT
                load : TrackedLoad;
            END_VAR
            IF NOT THIS.Valid(index) THEN
                Get := Status#NotFound;
                RETURN;
            END_IF;
            load := _loads[index];
            Get := Status#Ok;
        END_METHOD

        /// Where the load in a slot is now, along its carrier's path (um); -1: no load.
        METHOD PUBLIC PositionOf : LINT
            VAR_IN_OUT
                network : Network;
            END_VAR
            VAR_INPUT
                index : DINT;
            END_VAR
            VAR_TEMP
                c : ICarrier;
            END_VAR
            PositionOf := LINT#-1;
            IF NOT THIS.Valid(index) THEN
                RETURN;
            END_IF;
            c := network.CarrierRef(_loads[index].Carrier);
            IF c <> NULL THEN
                PositionOf := THIS.AlongOf(i := TO_INT(index), c := c);
            END_IF;
        END_METHOD

        /// A correction: the load's centre is at center_um when its carrier's
        /// travel was atTravel_um (an eye's edge, a stop).
        METHOD PUBLIC Place : Status
            VAR_INPUT
                index : DINT;
                center_um : LINT;
                atTravel_um : LINT;
                now_ns : LINT;
            END_VAR
            IF NOT THIS.Valid(index) THEN
                Refused := Refused + UDINT#1;
                Place := Status#NotFound;
                RETURN;
            END_IF;
            _loads[index].Origin_um := center_um;
            _loads[index].OffsetTravel_um := atTravel_um;
            _loads[index].Updated_ns := now_ns;
            Place := Status#Ok;
        END_METHOD

        /// The load's measured length along the travel.
        METHOD PUBLIC SetLength : Status
            VAR_INPUT
                index : DINT;
                length_um : LINT;
                now_ns : LINT;
            END_VAR
            IF NOT THIS.Valid(index) OR length_um <= LINT#0 THEN
                Refused := Refused + UDINT#1;
                SetLength := Status#Invalid;
                RETURN;
            END_IF;
            _loads[index].Length_um := length_um;
            _loads[index].LengthKnown := TRUE;
            _loads[index].Updated_ns := now_ns;
            SetLength := Status#Ok;
        END_METHOD

        /// The load's measured width across the travel, and where its centre is
        /// across the carrier (+ = left of the travel): a banner's measurement.
        METHOD PUBLIC SetWidth : Status
            VAR_INPUT
                index : DINT;
                width_um : LINT;
                lateral_um : LINT;
                now_ns : LINT;
            END_VAR
            IF NOT THIS.Valid(index) OR width_um <= LINT#0 THEN
                Refused := Refused + UDINT#1;
                SetWidth := Status#Invalid;
                RETURN;
            END_IF;
            _loads[index].Width_um := width_um;
            _loads[index].WidthKnown := TRUE;
            _loads[index].Lateral_um := lateral_um;
            _loads[index].Updated_ns := now_ns;
            SetWidth := Status#Ok;
        END_METHOD

        /// Where the load in a slot is in the plant: its centre (m, its lateral
        /// offset applied) and the heading of its carrier's travel there (rad).
        /// Ok; NotFound (no load); OutOfRange (its centre is off its carrier's
        /// path: before it is handed over).
        METHOD PUBLIC PoseOf : Status
            VAR_IN_OUT
                network : Network;
            END_VAR
            VAR_INPUT
                index : DINT;
            END_VAR
            VAR_OUTPUT
                x_m : LREAL;
                y_m : LREAL;
                yaw_rad : LREAL;
            END_VAR
            VAR_TEMP
                c : ICarrier;
                lateral_m : LREAL;
            END_VAR
            x_m := LREAL#0.0;
            y_m := LREAL#0.0;
            yaw_rad := LREAL#0.0;
            IF NOT THIS.Valid(index) THEN
                PoseOf := Status#NotFound;
                RETURN;
            END_IF;
            c := network.CarrierRef(_loads[index].Carrier);
            IF c = NULL THEN
                PoseOf := Status#NotFound;
                RETURN;
            END_IF;
            PoseOf := c.PoseAt(s_um := THIS.AlongOf(i := TO_INT(index), c := c), x_m => x_m, y_m => y_m, yaw_rad => yaw_rad);
            lateral_m := TO_LREAL(_loads[index].Lateral_um) * LREAL#1.0E-6;
            x_m := x_m - Sin(yaw_rad) * lateral_m;
            y_m := y_m + Cos(yaw_rad) * lateral_m;
        END_METHOD

        /// The load on a carrier whose centre is nearest s_um, and how far it is
        /// (um, + = downstream of s_um). FALSE: no load on it. O(LOAD_CAPACITY).
        METHOD PUBLIC Nearest : BOOL
            VAR_IN_OUT
                network : Network;
            END_VAR
            VAR_INPUT
                carrierId : UINT;
                s_um : LINT;
            END_VAR
            VAR_OUTPUT
                index : DINT;
                distance_um : LINT;
            END_VAR
            VAR_TEMP
                i : INT;
                c : ICarrier;
                d : LINT;
            END_VAR
            Nearest := FALSE;
            index := DINT#-1;
            distance_um := LINT#0;
            c := network.CarrierRef(carrierId);
            IF c = NULL THEN
                RETURN;
            END_IF;
            FOR i := INT#0 TO LOAD_CAPACITY - INT#1 DO
                IF _loads[i].Active AND _loads[i].Carrier = carrierId THEN
                    d := THIS.AlongOf(i := i, c := c) - s_um;
                    IF NOT Nearest OR Abs(d) < Abs(distance_um) THEN
                        Nearest := TRUE;
                        index := TO_DINT(i);
                        distance_um := d;
                    END_IF;
                END_IF;
            END_FOR;
        END_METHOD

        /// The load's destination (the program's: a rule table, a server).
        METHOD PUBLIC SetDestination : Status
            VAR_INPUT
                index : DINT;
                destination : UINT;
                now_ns : LINT;
            END_VAR
            IF NOT THIS.Valid(index) THEN
                Refused := Refused + UDINT#1;
                SetDestination := Status#NotFound;
                RETURN;
            END_IF;
            _loads[index].Destination := destination;
            _loads[index].Updated_ns := now_ns;
            SetDestination := Status#Ok;
        END_METHOD

        /// The program's routing: the outlet the load takes at the next junction
        /// it reaches (or the one it is on). Kept until it leaves that junction.
        /// Ok; NotFound; Invalid (a negative outlet).
        METHOD PUBLIC SetRoute : Status
            VAR_INPUT
                index : DINT;
                outlet : INT;
            END_VAR
            IF NOT THIS.Valid(index) THEN
                Refused := Refused + UDINT#1;
                SetRoute := Status#NotFound;
                RETURN;
            END_IF;
            IF outlet < INT#0 THEN
                Refused := Refused + UDINT#1;
                SetRoute := Status#Invalid;
                RETURN;
            END_IF;
            _loads[index].Route := outlet;
            SetRoute := Status#Ok;
        END_METHOD

        /// The load on a carrier nearest its end (the next to leave it), and how
        /// far its centre is from that end (um). FALSE: no load on it.
        /// O(LOAD_CAPACITY).
        METHOD PUBLIC Leading : BOOL
            VAR_IN_OUT
                network : Network;
            END_VAR
            VAR_INPUT
                carrierId : UINT;
            END_VAR
            VAR_OUTPUT
                index : DINT;
                toEnd_um : LINT;
            END_VAR
            VAR_TEMP
                i : INT;
                c : ICarrier;
                d : LINT;
            END_VAR
            Leading := FALSE;
            index := DINT#-1;
            toEnd_um := LINT#0;
            c := network.CarrierRef(carrierId);
            IF c = NULL THEN
                RETURN;
            END_IF;
            FOR i := INT#0 TO LOAD_CAPACITY - INT#1 DO
                IF _loads[i].Active AND _loads[i].Carrier = carrierId THEN
                    d := c.PortS(isOutlet := TRUE, port := INT#0) - THIS.AlongOf(i := i, c := c);
                    IF NOT Leading OR d < toEnd_um THEN
                        Leading := TRUE;
                        index := TO_DINT(i);
                        toEnd_um := d;
                    END_IF;
                END_IF;
            END_FOR;
        END_METHOD

        /// The load on a carrier nearest its start (the last to enter it), and
        /// how far its centre is along it (um). FALSE: no load on it.
        /// O(LOAD_CAPACITY).
        METHOD PUBLIC Trailing : BOOL
            VAR_IN_OUT
                network : Network;
            END_VAR
            VAR_INPUT
                carrierId : UINT;
            END_VAR
            VAR_OUTPUT
                index : DINT;
                fromStart_um : LINT;
            END_VAR
            VAR_TEMP
                i : INT;
                c : ICarrier;
                s : LINT;
            END_VAR
            Trailing := FALSE;
            index := DINT#-1;
            fromStart_um := LINT#0;
            c := network.CarrierRef(carrierId);
            IF c = NULL THEN
                RETURN;
            END_IF;
            FOR i := INT#0 TO LOAD_CAPACITY - INT#1 DO
                IF _loads[i].Active AND _loads[i].Carrier = carrierId THEN
                    s := THIS.AlongOf(i := i, c := c);
                    IF NOT Trailing OR s < fromStart_um THEN
                        Trailing := TRUE;
                        index := TO_DINT(i);
                        fromStart_um := s;
                    END_IF;
                END_IF;
            END_FOR;
        END_METHOD

        /// Every scan, after the carriers' Sense: each load whose centre has
        /// reached its outlet goes onto the carrier that outlet feeds, or is
        /// finished in a sink. On a junction its outlet is its Route; none set,
        /// or one the junction does not have: outlet 0, counted.
        METHOD PUBLIC Advance
            VAR_IN_OUT
                network : Network;
            END_VAR
            VAR_INPUT
                now_ns : LINT;
            END_VAR
            VAR_TEMP
                i : INT;
                c, n : ICarrier;
                s, port_um : LINT;
                k, inlet : INT;
                nextId : UINT;
                junction : BOOL;
                px, py, yaw, ahead_m, lateral_m : LREAL;
                newS, newLateral : LINT;
            END_VAR
            FOR i := INT#0 TO LOAD_CAPACITY - INT#1 DO
                IF NOT _loads[i].Active THEN
                    CONTINUE;
                END_IF;
                c := network.CarrierRef(_loads[i].Carrier);
                IF c = NULL THEN
                    Stuck := Stuck + UDINT#1;
                    CONTINUE;
                END_IF;
                s := THIS.AlongOf(i := i, c := c);
                // its outlet: on a junction, its route; else the only one
                junction := c.OutletCount() > INT#1;
                k := INT#0;
                IF junction AND _loads[i].Route >= INT#0 AND _loads[i].Route < c.OutletCount() THEN
                    k := _loads[i].Route;
                END_IF;
                port_um := c.PortS(isOutlet := TRUE, port := k);
                IF s < port_um THEN
                    CONTINUE;                               // not there yet
                END_IF;
                nextId := network.Downstream(carrierId := _loads[i].Carrier, outlet := k);
                n := network.CarrierRef(nextId);
                IF n = NULL THEN
                    Stuck := Stuck + UDINT#1;
                    CONTINUE;
                END_IF;
                IF junction THEN                            // leaving a junction: how it was routed
                    IF _loads[i].Route < INT#0 THEN
                        Defaulted := Defaulted + UDINT#1;
                        _loads[i].Issues := _loads[i].Issues OR ISSUE_DEFAULT_ROUTE;
                    ELSIF _loads[i].Route >= c.OutletCount() THEN
                        BadRoutes := BadRoutes + UDINT#1;
                        _loads[i].Issues := _loads[i].Issues OR ISSUE_BAD_ROUTE;
                    END_IF;
                    _loads[i].Route := INT#-1;              // used: the next junction needs its own
                END_IF;
                IF n.OutletCount() = INT#0 THEN
                    THIS.Finish(index := i, sink := nextId, now_ns := now_ns);
                ELSE
                    inlet := network.DownstreamInlet(carrierId := _loads[i].Carrier, outlet := k);
                    newS := n.PortS(isOutlet := FALSE, port := inlet) + (s - port_um);
                    newLateral := _loads[i].Lateral_um;         // end to end: it keeps its place across
                    IF k <> INT#0 OR inlet <> INT#0 THEN
                        // a side port (the carriers at an angle): along the next carrier, where it is in
                        // the plant - its centre (the port's pose, what it moved past it, its offset
                        // across) located on the next carrier; across it, the centre line: the side
                        // carrier pushes it on while part of it is still there, the guides hold it -
                        // where it settles no eye measures (a banner after the merge would); that
                        // fails (no paths): the inlet's S, on the centre line
                        newLateral := LINT#0;
                        IF c.PoseAt(s_um := port_um, x_m => px, y_m => py, yaw_rad => yaw) = Status#Ok THEN
                            ahead_m := TO_LREAL(s - port_um) * LREAL#1.0E-6;
                            lateral_m := TO_LREAL(_loads[i].Lateral_um) * LREAL#1.0E-6;
                            IF n.Locate(x_m := px + ahead_m * Cos(yaw) - lateral_m * Sin(yaw),
                                        y_m := py + ahead_m * Sin(yaw) + lateral_m * Cos(yaw),
                                        s_um => newS, lateral_um => newLateral) <> Status#Ok THEN
                                newS := n.PortS(isOutlet := FALSE, port := inlet) + (s - port_um);
                            END_IF;
                            newLateral := LINT#0;
                        END_IF;
                    END_IF;
                    _loads[i].Carrier := nextId;
                    _loads[i].Origin_um := newS;
                    _loads[i].OffsetTravel_um := n.CurrentTravel();
                    _loads[i].Lateral_um := newLateral;
                    _loads[i].Entered_ns := now_ns;
                    HandedOver := HandedOver + UDINT#1;
                END_IF;
            END_FOR;
        END_METHOD

        /// The newest - age archived record (age 0: the newest). Ok; NotFound.
        METHOD PUBLIC Archived : Status
            VAR_INPUT
                age : UDINT;
            END_VAR
            VAR_OUTPUT
                record : LoadRecord;
            END_VAR
            IF age >= ArchiveCount OR age >= TO_UDINT(ARCHIVE_CAPACITY) THEN
                Archived := Status#NotFound;
                RETURN;
            END_IF;
            record := _archive[TO_INT((ArchiveCount - UDINT#1 - age) MOD TO_UDINT(ARCHIVE_CAPACITY))];
            Archived := Status#Ok;
        END_METHOD

        METHOD PRIVATE Finish
            VAR_INPUT
                index : INT;
                sink : UINT;
                now_ns : LINT;
            END_VAR
            VAR_TEMP
                r : LoadRecord;
            END_VAR
            r.Id := _loads[index].Id;
            r.Sink := sink;
            r.Destination := _loads[index].Destination;
            r.Issues := _loads[index].Issues;
            r.Length_um := _loads[index].Length_um;
            r.Width_um := _loads[index].Width_um;
            r.Created_ns := _loads[index].Created_ns;
            r.Finished_ns := now_ns;
            _archive[TO_INT(ArchiveCount MOD TO_UDINT(ARCHIVE_CAPACITY))] := r;
            ArchiveCount := ArchiveCount + UDINT#1;
            _loads[index].Active := FALSE;
            ActiveCount := ActiveCount - INT#1;
            Finished := Finished + UDINT#1;
        END_METHOD

        /// Where the load in slot i is along its carrier c (um): it rides on the
        /// carrier's travel since it was last placed. The one place this is
        /// computed.
        METHOD PRIVATE AlongOf : LINT
            VAR_INPUT
                i : INT;
                c : ICarrier;
            END_VAR
            AlongOf := _loads[i].Origin_um + (c.CurrentTravel() - _loads[i].OffsetTravel_um);
        END_METHOD

        METHOD PRIVATE Valid : BOOL
            VAR_INPUT
                index : DINT;
            END_VAR
            Valid := index >= DINT#0 AND index < TO_DINT(LOAD_CAPACITY);
            IF Valid THEN
                Valid := _loads[index].Active;
            END_IF;
        END_METHOD
    END_CLASS

    /// An induction point (design 5.6, "place, then pass"): a load is created
    /// when the eye sees its leading edge, and placed exactly, with its
    /// measured length, when the trailing edge passes. An eye that sees over
    /// a length of the travel (Spot_um: its beam's width, 0 for a thin beam)
    /// is blocked that much longer: it is taken off the length, and the
    /// edges are at either side of the spot.
    CLASS PUBLIC FINAL Induct
        VAR PUBLIC
            Spot_um : LINT := LINT#0;                   // setting: the eye's beam width along the travel
            Inducted : UDINT := UDINT#0;
            LastIndex : DINT := DINT#-1;                // the load created at the last rising edge ...
            LastId : UDINT := UDINT#0;                  // ... and its Id (the slot may be reused: IsLoad)
        END_VAR

        /// Every scan, after the carrier's Sense and before LoadManager.Advance.
        METHOD PUBLIC Update
            VAR_IN_OUT
                network : Network;
                loads : LoadManager;
            END_VAR
            VAR_INPUT
                carrierId : UINT;                       // the carrier the eye is on
                eyeS_um : LINT;
                rose : BOOL;
                fell : BOOL;
                riseTravel_um : LINT;
                fallTravel_um : LINT;
                now_ns : LINT;
            END_VAR
            VAR_TEMP
                length_um : LINT;
            END_VAR
            IF rose THEN
                LastIndex := loads.Create(network := network, carrierId := carrierId,
                                          center_um := eyeS_um - Spot_um / LINT#2 - loads.DEFAULT_LENGTH_UM / LINT#2,
                                          atTravel_um := riseTravel_um, now_ns := now_ns);
                IF LastIndex >= DINT#0 THEN
                    Inducted := Inducted + UDINT#1;
                    LastId := loads.IdOf(index := LastIndex);
                END_IF;
            END_IF;
            IF fell AND loads.IsLoad(index := LastIndex, id := LastId) THEN
                length_um := fallTravel_um - riseTravel_um - Spot_um;
                IF length_um > LINT#0 THEN
                    loads.SetLength(index := LastIndex, length_um := length_um, now_ns := now_ns);
                    loads.Place(index := LastIndex, center_um := eyeS_um + Spot_um / LINT#2 + length_um / LINT#2,
                                atTravel_um := fallTravel_um, now_ns := now_ns);
                END_IF;
            END_IF;
            IF fell THEN
                LastIndex := DINT#-1;
            END_IF;
        END_METHOD
    END_CLASS

END_NAMESPACE
