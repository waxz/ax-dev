USING AxDev.Types;          // Status, Handle

NAMESPACE AxDev.Logistics

    /// Code -> destination, for up to RouteTable.CAPACITY (1024) codes:
    /// learning one more forgets the oldest (counted). Find is a binary
    /// search, O(log n); a new code O(n) (the sorted index), n <= CAPACITY -
    /// once per read, not per scan. (The conveyor simulator's PLC program
    /// keeps the same map: plc_logic._scanner / _diverter.)
    CLASS PUBLIC FINAL RouteBook IMPLEMENTS IRouteBook
        VAR PUBLIC
            Learned : UDINT := UDINT#0;                 // Learn calls taken
            Forgotten : UDINT := UDINT#0;               // oldest codes dropped for new ones
        END_VAR
        VAR PRIVATE
            _routes : RouteTable;                       // code -> destination
            _order : CodeQueue;                         // the codes, oldest first
        END_VAR

        METHOD PUBLIC Learn : Status
            VAR_INPUT
                code : UDINT;
                target : UINT;
            END_VAR
            VAR_TEMP
                h : Handle;
                r : RouteRecord;
                oldest : UDINT;
            END_VAR
            IF code = UDINT#0 THEN
                Learn := Status#Invalid;
                RETURN;
            END_IF;
            r.Destination := target;
            h := _routes.Find(code);
            IF h.Index >= DINT#0 THEN
                Learn := _routes.Update(handle := h, record := r);   // keeps its place
            ELSE
                IF _routes.Count >= _routes.CAPACITY THEN
                    IF _order.PopFront(value => oldest) = Status#Ok THEN
                        _routes.RemoveKey(oldest);
                        Forgotten := Forgotten + UDINT#1;
                    END_IF;
                END_IF;
                Learn := _routes.Insert(key := code, record := r, handle => h);
                IF Learn = Status#Ok THEN
                    // The queue has the table's CAPACITY and the oldest went
                    // first, so this can't be full; if it ever is, the code
                    // could never be forgotten: take it back out and refuse.
                    IF _order.PushBack(code) <> Status#Ok THEN
                        _routes.RemoveKey(code);
                        Learn := Status#Full;
                    END_IF;
                END_IF;
            END_IF;
            IF Learn = Status#Ok THEN
                Learned := Learned + UDINT#1;
            END_IF;
        END_METHOD

        METHOD PUBLIC DestinationOf : Status
            VAR_INPUT
                code : UDINT;
            END_VAR
            VAR_OUTPUT
                target : UINT;
            END_VAR
            VAR_TEMP
                h : Handle;
                r : RouteRecord;
            END_VAR
            target := UINT#0;
            h := _routes.Find(code);
            IF h.Index < DINT#0 THEN                     // not booked (Get would count it as stale)
                DestinationOf := Status#NotFound;
                RETURN;
            END_IF;
            IF _routes.Get(handle := h, record => r) <> Status#Ok THEN
                DestinationOf := Status#NotFound;
                RETURN;
            END_IF;
            target := r.Destination;
            DestinationOf := Status#Ok;
        END_METHOD

        /// The codes booked now.
        METHOD PUBLIC Count : DINT
            Count := _routes.Count;
        END_METHOD
    END_CLASS

END_NAMESPACE
