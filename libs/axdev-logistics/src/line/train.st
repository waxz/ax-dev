// The slot train of a merge line, as data and functions (design 4.7 item 4,
// 4.8, reviews 35-36): the slot server's schedule in this PLC.
//
//   the train   slots one pitch apart, riding the merge line like the cars of
//               a train: every scan each slot moves by the line's travel - its
//               belt's measured speed integrated over the scan (BeltSense's
//               ScanTravel_um, exact in um) - a new slot couples on at the
//               line's start as the last one moves a pitch on, and a slot
//               uncouples past the line's end
//   a client    one per induction (a side induction's sync section, or the
//               straight one at the line's start): its load at its gate asks
//               for a slot (Ask); the server grants it a free slot of the
//               train that it can reach (between MinLead_um and MaxLead_um
//               before its port), and then tells it every scan where that
//               slot is (D_um before its port, at V_mps); the client drives
//               its load into it (its sync tracker) and reports Landed - or
//               Missed when it stopped at its commit point
//
// The clients are one array (a group one policy runs over, guide P1/P3),
// their entries named by the program's constants. Every scan, after the merge
// line's BeltSense and the clients' own requests and reports:
//
//   TrainAdvance(train := infeed_train, step_um := infeed.ScanTravel_um, speed_mps := infeed_speed);
//   TrainServe(train := infeed_train, clients := infeed_clients);
//
// Policy: first come, first served (by the order of asking); each gets the
// nearest slot it can reach, so the slots fill from the front. A request that
// cannot be served this scan waits (Requesting) and is asked again next scan.
NAMESPACE AxDev.Logistics.Line

    TYPE
        TrainSlotState : INT (
            Free := 0,          // no load will be in it
            Granted := 1,       // a client is driving its load into it
            Occupied := 2       // its load is on the line in it
        ) := Free;

        SlotClientState : INT (
            Idle := 0,          // no request
            Requesting := 1,    // asked; waiting for a slot it can reach
            Tracking := 2,      // granted: its load is driven into the slot
            Landed := 3,        // the load is in its slot (until the client stops asking)
            Missed := 4         // the slot is gone without its load (until the client stops asking)
        ) := Idle;

        /// One car of the train.
        TrainSlot : STRUCT
            InTrain : BOOL;                     // coupled (on the line, or about to enter it)
            S_um : LINT;                        // its centre along the line from the line's start
            State : TrainSlotState;
            Client : DINT := DINT#-1;           // the client it is granted to (its index in the clients' array; -1 none)
            Load : UDINT;                       // the load in it (or driven into it)
        END_STRUCT;

        /// The merge line's train of slots. Its capacity (16) must exceed the
        /// line's length over the pitch, plus one.
        SlotTrain : STRUCT
            // settings
            Pitch_um : LINT := LINT#1200000;    // a slot's length: the longest load plus the gap to the next
            Length_um : LINT := LINT#8000000;   // the merge line's: a slot uncouples past it
            // state
            Slots : ARRAY[0..15] OF TrainSlot;
            Newest : DINT := DINT#-1;           // the slot coupled last (-1: no train yet)
            Speed_mps : REAL;                   // the line's speed now (what the clients are told)
            Seq : UDINT;                        // the last request's order number
            Grants : UDINT;
            Landings : UDINT;
            Misses : UDINT;
            Overruns : UDINT;                   // a slot that could not couple on: the capacity is too small
        END_STRUCT;

        /// An induction, as the train sees it: its request and report (written
        /// by the client) and the server's answer.
        SlotClient : STRUCT
            // setting
            Port_um : LINT;                     // where its loads land on the line (their centre), from the line's start
            // request and report (the client's)
            Ask : BOOL;                         // a load at its gate wants a slot; held until Landed / Missed is seen
            Load : UDINT;                       // that load's id
            MinLead_um : LINT;                  // the slot at least this far before the port (the load can't be sooner)
            MaxLead_um : LINT;                  // ... and at most this far (0: any)
            ReportLanded : BOOL;                // its load is on the line, in its slot (the tracker's hand-over)
            ReportMissed : BOOL;                // it gave the slot up (stopped at its commit point)
            // answer (the server's)
            State : SlotClientState;
            Slot : DINT := DINT#-1;             // the slot granted (-1: none)
            D_um : LINT;                        // that slot's centre before the port (> 0: still to come)
            V_mps : REAL;                       // its speed there (the line's)
            Seq : UDINT;                        // its request's order (first come, first served)
            Tried : BOOL;                       // served or tried this scan (the server's own)
        END_STRUCT;
    END_TYPE

    /// Every scan, after the merge line's BeltSense: the train moves by the
    /// line's travel this scan; slots couple on at the start and uncouple past
    /// the end (a granted one leaving: its client sees it Missed in TrainServe).
    FUNCTION TrainAdvance
        VAR_IN_OUT
            train : SlotTrain;
        END_VAR
        VAR_INPUT
            step_um : LINT;                     // the line's travel this scan (its belt's ScanTravel_um)
            speed_mps : REAL;                   // its speed now
        END_VAR
        VAR_TEMP
            i, next : DINT;
            k : INT;
        END_VAR
        train.Speed_mps := speed_mps;
        FOR i := DINT#0 TO DINT#15 DO
            IF train.Slots[i].InTrain THEN
                train.Slots[i].S_um := train.Slots[i].S_um + step_um;
                IF train.Slots[i].S_um > train.Length_um + train.Pitch_um / LINT#2 THEN
                    train.Slots[i].InTrain := FALSE;            // past the end: it uncouples
                    IF train.Slots[i].State = TrainSlotState#Occupied THEN
                        train.Slots[i].State := TrainSlotState#Free;
                    END_IF;
                END_IF;
            END_IF;
        END_FOR;
        IF train.Newest < DINT#0 THEN                           // the first car, at the line's start
            train.Newest := DINT#0;
            train.Slots[0].InTrain := TRUE;
            train.Slots[0].S_um := LINT#0;
            train.Slots[0].State := TrainSlotState#Free;
            train.Slots[0].Client := DINT#-1;
            train.Slots[0].Load := UDINT#0;
        END_IF;
        // couple a car on behind the newest each time it has moved half a pitch on
        // past the start: the start is always covered, the cars exactly a pitch apart
        FOR k := INT#1 TO INT#16 DO
            IF train.Slots[train.Newest].S_um < train.Pitch_um / LINT#2 THEN
                EXIT;
            END_IF;
            next := (train.Newest + DINT#1) MOD DINT#16;
            IF train.Slots[next].InTrain THEN
                train.Overruns := train.Overruns + UDINT#1;     // the capacity is too small for the line
                EXIT;
            END_IF;
            train.Slots[next].InTrain := TRUE;
            train.Slots[next].S_um := train.Slots[train.Newest].S_um - train.Pitch_um;
            train.Slots[next].State := TrainSlotState#Free;
            train.Slots[next].Client := DINT#-1;
            train.Slots[next].Load := UDINT#0;
            train.Newest := next;
        END_FOR;
    END_FUNCTION

    /// Every scan, after TrainAdvance and the clients' requests and reports:
    /// each client's request taken, its report acted on, its slot's place
    /// told; then the waiting requests granted, first come first served, each
    /// the nearest free slot it can reach.
    FUNCTION TrainServe
        VAR_IN_OUT
            train : SlotTrain;
            clients : ARRAY[*] OF SlotClient;
        END_VAR
        VAR_TEMP
            c, s, first, best : DINT;
            d, bestD : LINT;
            k : INT;
            gone : BOOL;
        END_VAR
        FOR c := LOWER_BOUND(clients, 1) TO UPPER_BOUND(clients, 1) DO
            clients[c].Tried := FALSE;
            CASE clients[c].State OF
                SlotClientState#Idle:
                    IF clients[c].Ask THEN
                        train.Seq := train.Seq + UDINT#1;
                        clients[c].Seq := train.Seq;
                        clients[c].State := SlotClientState#Requesting;
                    END_IF;
                SlotClientState#Requesting:
                    IF NOT clients[c].Ask THEN
                        clients[c].State := SlotClientState#Idle;       // it no longer wants one
                    END_IF;
                SlotClientState#Tracking:
                    s := clients[c].Slot;
                    gone := NOT train.Slots[s].InTrain OR train.Slots[s].Client <> c
                            OR train.Slots[s].State <> TrainSlotState#Granted;
                    IF NOT gone THEN
                        clients[c].D_um := clients[c].Port_um - train.Slots[s].S_um;
                        clients[c].V_mps := train.Speed_mps;
                    END_IF;
                    IF clients[c].ReportLanded AND NOT gone THEN
                        train.Slots[s].State := TrainSlotState#Occupied;
                        train.Slots[s].Load := clients[c].Load;
                        train.Landings := train.Landings + UDINT#1;
                        clients[c].State := SlotClientState#Landed;
                    ELSIF clients[c].ReportMissed OR NOT clients[c].Ask OR gone
                          OR clients[c].D_um < -train.Pitch_um / LINT#2 THEN
                        IF NOT gone THEN                        // the slot is given back
                            train.Slots[s].State := TrainSlotState#Free;
                            train.Slots[s].Client := DINT#-1;
                            train.Slots[s].Load := UDINT#0;
                        END_IF;
                        train.Misses := train.Misses + UDINT#1;
                        clients[c].State := SlotClientState#Missed;
                    END_IF;
                SlotClientState#Landed, SlotClientState#Missed:
                    IF NOT clients[c].Ask THEN                  // the client has seen it
                        clients[c].State := SlotClientState#Idle;
                        clients[c].Slot := DINT#-1;
                    END_IF;
            END_CASE;
        END_FOR;
        // grants: the waiting requests in the order they came, each the nearest
        // free slot it can reach (bounded: one pass per client)
        FOR k := INT#1 TO TO_INT(UPPER_BOUND(clients, 1) - LOWER_BOUND(clients, 1) + DINT#1) DO
            first := LOWER_BOUND(clients, 1) - DINT#1;
            FOR c := LOWER_BOUND(clients, 1) TO UPPER_BOUND(clients, 1) DO
                IF clients[c].State = SlotClientState#Requesting AND NOT clients[c].Tried THEN
                    IF first < LOWER_BOUND(clients, 1) THEN
                        first := c;
                    ELSIF clients[c].Seq < clients[first].Seq THEN
                        first := c;
                    END_IF;
                END_IF;
            END_FOR;
            IF first < LOWER_BOUND(clients, 1) THEN
                EXIT;                                           // no request waiting
            END_IF;
            clients[first].Tried := TRUE;
            best := DINT#-1;
            bestD := LINT#0;
            FOR s := DINT#0 TO DINT#15 DO
                IF train.Slots[s].InTrain AND train.Slots[s].State = TrainSlotState#Free THEN
                    d := clients[first].Port_um - train.Slots[s].S_um;
                    IF d >= clients[first].MinLead_um
                       AND (clients[first].MaxLead_um <= LINT#0 OR d <= clients[first].MaxLead_um) THEN
                        IF best < DINT#0 OR d < bestD THEN
                            best := s;
                            bestD := d;
                        END_IF;
                    END_IF;
                END_IF;
            END_FOR;
            IF best >= DINT#0 THEN
                train.Slots[best].State := TrainSlotState#Granted;
                train.Slots[best].Client := first;
                train.Slots[best].Load := clients[first].Load;
                train.Grants := train.Grants + UDINT#1;
                clients[first].Slot := best;
                clients[first].D_um := bestD;
                clients[first].V_mps := train.Speed_mps;
                clients[first].State := SlotClientState#Tracking;
            END_IF;
        END_FOR;
    END_FUNCTION

END_NAMESPACE
