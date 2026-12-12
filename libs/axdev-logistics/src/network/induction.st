USING AxDev.Types;          // Status

NAMESPACE AxDev.Logistics

    TYPE
        /// The client's side of a slot request (design 4.8.2): states only go forward.
        SlotRequestState : INT (
            Idle := 0,              // no request
            Requesting := 1,        // asked; waiting for the server's answer (its induction holds)
            Tracking := 2,          // granted: the load goes on (its sync control: plan 3a.4)
            Committed := 3,
            Landed := 4,
            Missed := 5,
            Cancelled := 6
        ) := Idle;

        /// The server's side (design 4.8.2).
        SlotResult : INT (
            NoAnswer := 0,          // nothing written yet
            Seen := 1,              // read, not decided yet
            Granted := 2,
            Wait := 3,
            Refused := 4,
            Revoked := 5,
            Closed := 6
        ) := NoAnswer;

        /// Requests[i]: induction i's one request, written by its controller
        /// every scan (state, not an event).
        SlotRequest : STRUCT
            Id : UDINT;                     // this request; a new load, a new id (never 0). 0: no request
            State : SlotRequestState;
            Rank : USINT;                   // what the schedule may weigh (the design's Priority: a reserved word in AX)
            Destination : UINT;
            Load : UDINT;                   // the load's id
            Length_um : DINT;               // its extent along the line; 0: unknown, the default slot
            EarliestIn_ms : UINT;           // from now: the soonest it can reach the port
            LatestIn_ms : UINT;             // from now: the latest it can wait (0: any)
            EchoSample : UDINT;             // the last Responses[i].Sample it read (the round trip)
            IdCheck : UDINT;                // Id again, written last (a torn read shows)
        END_STRUCT;

        /// Responses[i]: the server's answer to induction i, written every scan.
        SlotResponse : STRUCT
            Id : UDINT;                     // the request it answers: the client acts only on its own
            Result : SlotResult;
            Slot : USINT;
            RoundTrip_ms : UINT;
            D_um : DINT;                    // the slot's centre: how far before the port (> 0: still to come)
            V_mps : REAL;                   // its speed at the port
            Length_um : DINT;
            Sample : UDINT;                 // the server's counter, +1 each scan it writes: fresh data
            IdCheck : UDINT;                // Id again, written last
        END_STRUCT;
    END_TYPE

    /// The two arrays the inductions and the slot server share (design 4.8.2):
    /// Requests[i] written only by induction i's controller, Responses[i] only
    /// by the server. In one PLC an instance both use; across PLCs the same
    /// arrays in PROFINET cyclic data.
    CLASS PUBLIC FINAL SlotExchange
        VAR CONSTANT PUBLIC
            INDUCTION_CAPACITY : INT := INT#8;
        END_VAR
        VAR PUBLIC
            Requests : ARRAY[0..INDUCTION_CAPACITY - 1] OF SlotRequest;
            Responses : ARRAY[0..INDUCTION_CAPACITY - 1] OF SlotResponse;
        END_VAR
    END_CLASS

    /// An induction's client of the slot server (design 4.8.3; its first
    /// version, plan 2c.2): when its gate has measured a load, it asks for a
    /// slot and holds its induction - no load into the merge - until the
    /// server grants its request with a fresh answer. With no server (no
    /// answer with its id, or the server's Sample not moving), it holds:
    /// the program stops its induction's belts (Hold), a waiting condition,
    /// not a fault (design D5).
    ///
    ///   client.Update(exchange := exchange, loadPassed := (gate's load passed),
    ///                 load := id, length_um := ..., destination := ..., now_ns := now);
    ///   belt_2_b.Act(permit := zone.Running AND NOT client.Hold);
    CLASS PUBLIC FINAL InductionController
        VAR PUBLIC
            Index : INT := INT#0;                       // setting: its entry in the exchange
            MaxAge_ns : LINT := LINT#500000000;         // setting: an answer not refreshed this long is stale
            State : SlotRequestState := SlotRequestState#Idle;   // output
            Hold : BOOL := FALSE;                       // output: its induction's belts stop (waiting for a grant)
            LoadId : UDINT := UDINT#0;                  // output: the load it asks for
            RequestId : UDINT := UDINT#0;               // output: its request
            Fresh : BOOL := FALSE;                      // output: the server's Sample moves
            Waited_ns : LINT := LINT#0;                 // output: how long the current request has waited
            Requests : UDINT := UDINT#0;                // requests made
            Grants : UDINT := UDINT#0;
            Refused : UDINT := UDINT#0;                 // calls refused (an Index outside the exchange)
        END_VAR
        VAR PRIVATE
            _nextId : UDINT := UDINT#1;
            _request : SlotRequest;
            _lastSample : UDINT := UDINT#0;
            _sampleSeen : BOOL := FALSE;
            _sample_ns : LINT := LINT#0;
            _last_ns : LINT := LINT#0;
            _started : BOOL := FALSE;
        END_VAR

        /// Every scan, after the gate: a load that passed its gate this scan
        /// (loadPassed) starts a request when idle; the answer is read, the
        /// request written (state, every scan), Hold set.
        METHOD PUBLIC Update
            VAR_IN_OUT
                exchange : SlotExchange;
            END_VAR
            VAR_INPUT
                loadPassed : BOOL;
                load : UDINT;
                length_um : LINT;
                destination : UINT;
                now_ns : LINT;
            END_VAR
            VAR_TEMP
                answer : SlotResponse;
                ours : BOOL;
            END_VAR
            IF Index < INT#0 OR Index >= exchange.INDUCTION_CAPACITY THEN
                Refused := Refused + UDINT#1;
                Hold := TRUE;                               // misconfigured: nothing moves into the merge
                RETURN;
            END_IF;
            answer := exchange.Responses[Index];
            // the server is alive while its Sample moves
            IF NOT _sampleSeen OR answer.Sample <> _lastSample THEN
                IF _sampleSeen OR answer.Sample <> UDINT#0 THEN
                    _sample_ns := now_ns;
                END_IF;
                _sampleSeen := _sampleSeen OR answer.Sample <> UDINT#0;
                _lastSample := answer.Sample;
            END_IF;
            Fresh := _sampleSeen AND now_ns - _sample_ns <= MaxAge_ns;
            ours := RequestId <> UDINT#0 AND answer.Id = RequestId AND answer.IdCheck = RequestId;
            CASE State OF
                SlotRequestState#Idle:
                    IF loadPassed THEN
                        RequestId := _nextId;
                        _nextId := _nextId + UDINT#1;
                        IF _nextId = UDINT#0 THEN
                            _nextId := UDINT#1;                 // 0 is "no request"
                        END_IF;
                        LoadId := load;
                        _request.Load := load;
                        _request.Destination := destination;
                        _request.Length_um := TO_DINT(length_um);
                        _request.Rank := USINT#0;
                        _request.EarliestIn_ms := UINT#0;
                        _request.LatestIn_ms := UINT#0;
                        State := SlotRequestState#Requesting;
                        Waited_ns := LINT#0;
                        Requests := Requests + UDINT#1;
                    END_IF;
                SlotRequestState#Requesting:
                    IF _started THEN
                        Waited_ns := Waited_ns + (now_ns - _last_ns);
                    END_IF;
                    IF ours AND Fresh AND answer.Result = SlotResult#Granted THEN
                        State := SlotRequestState#Tracking;     // the load goes on (its sync control: 3a.4)
                        Grants := Grants + UDINT#1;
                    END_IF;
                ELSE
                    IF ours AND answer.Result = SlotResult#Closed THEN
                        State := SlotRequestState#Idle;          // the server has closed it: free for the next
                        RequestId := UDINT#0;
                    END_IF;
            END_CASE;
            // the request, as state, every scan: Id first, IdCheck last
            IF State = SlotRequestState#Idle THEN
                exchange.Requests[Index].Id := UDINT#0;
                exchange.Requests[Index].State := SlotRequestState#Idle;
                exchange.Requests[Index].IdCheck := UDINT#0;
            ELSE
                _request.Id := RequestId;
                _request.State := State;
                _request.EchoSample := answer.Sample;
                _request.IdCheck := UDINT#0;
                exchange.Requests[Index] := _request;
                exchange.Requests[Index].IdCheck := RequestId;
            END_IF;
            Hold := State = SlotRequestState#Requesting;
            _last_ns := now_ns;
            _started := TRUE;
        END_METHOD
    END_CLASS

END_NAMESPACE
