USING AxDev.Types;          // Status

NAMESPACE AxDev.Logistics

    /// LEGACY - before the network design (docs/design/conveyor-network.md); kept
    /// for its own tests. A new line uses InductionController / SlotExchange (network/induction.st, design 4.8).
    ///
    /// "Slave" side of a simple master/slave request service: scanners submit
    /// parcel-detection requests via SubmitRequest (the request queue is a
    /// ParcelRequestVector used as a FIFO message buffer), and
    /// this dispatcher drains that queue each cycle, admits new parcels into
    /// a small tracking table, and advances every tracked parcel's position
    /// by belt travel until it leaves the monitored section.
    CLASS PUBLIC FINAL ParcelDispatcher

        VAR CONSTANT PUBLIC
            TRACK_CAPACITY : INT := INT#8;
            // Once a tracked parcel's PosX has advanced this far past its
            // detection point, it's considered handled and the slot is freed.
            TRACK_LENGTH : REAL := REAL#5.0;
        END_VAR

        VAR PRIVATE
            _requestQueue : ParcelRequestVector;
            _nextParcelId : UDINT := UDINT#1;
            _last_ns : LINT := LINT#0;
            _timed : BOOL := FALSE;                 // the first Update only starts the clock

            _tracked : ARRAY[0..TRACK_CAPACITY - INT#1] OF TrackedParcel;
        END_VAR

        VAR PUBLIC
            ActiveCount : INT := INT#0;
            // Request queue was full when a scanner tried to submit.
            DroppedRequestCount : UDINT := UDINT#0;
            // Queue had a pending request but every tracking slot was busy.
            DroppedTrackingCount : UDINT := UDINT#0;
        END_VAR

        /// Called by the "master" (a scanner) each time it detects a parcel.
        /// Returns the assigned ParcelId, or 0 if the request queue is full.
        METHOD PUBLIC SubmitRequest : UDINT
            VAR_INPUT
                posX : REAL;
                posY : REAL;
                width : REAL;
                length : REAL;
            END_VAR
            VAR_TEMP
                req : ParcelRequest;
            END_VAR

            req.ParcelId := THIS._nextParcelId;
            req.PosX := posX;
            req.PosY := posY;
            req.Width := width;
            req.Length := length;

            IF THIS._requestQueue.PushBack(req) = Status#Ok THEN
                SubmitRequest := THIS._nextParcelId;
                THIS._nextParcelId := THIS._nextParcelId + UDINT#1;
            ELSE
                SubmitRequest := UDINT#0;
                THIS.DroppedRequestCount := THIS.DroppedRequestCount + UDINT#1;
            END_IF;
        END_METHOD

        /// Cyclic service call: drains pending requests into free tracking
        /// slots, then advances every tracked parcel's position by
        /// beltVel * (the time since the last Update) and retires it once it
        /// clears TRACK_LENGTH.
        METHOD PUBLIC Update
            VAR_INPUT
                beltVel : REAL;                     // m/s
                now_ns : LINT;
            END_VAR
            VAR_TEMP
                dtS : REAL;
                req : ParcelRequest;
                i : INT;
                slot : INT;
                active : INT;
            END_VAR

            dtS := REAL#0.0;
            IF _timed AND now_ns > _last_ns THEN
                dtS := TO_REAL(now_ns - _last_ns) * REAL#1.0E-9;
            END_IF;
            _last_ns := now_ns;
            _timed := TRUE;

            // 1. Admit all pending requests into free tracking slots.
            WHILE THIS._requestQueue.PopFront(value => req) = Status#Ok DO   // at most CAPACITY passes

                slot := INT#-1;
                FOR i := INT#0 TO TRACK_CAPACITY - INT#1 DO
                    IF NOT _tracked[i].Active THEN
                        slot := i;
                        EXIT;
                    END_IF;
                END_FOR;

                IF slot >= INT#0 THEN
                    _tracked[slot].Active := TRUE;
                    _tracked[slot].Parcel := req;
                ELSE
                    THIS.DroppedTrackingCount := THIS.DroppedTrackingCount + UDINT#1;
                END_IF;
            END_WHILE;

            // 2. Advance every tracked parcel's position; retire once it has
            //    traveled past TRACK_LENGTH.
            active := INT#0;
            FOR i := INT#0 TO TRACK_CAPACITY - INT#1 DO
                IF _tracked[i].Active THEN
                    _tracked[i].Parcel.PosX := _tracked[i].Parcel.PosX + beltVel * dtS;
                    IF _tracked[i].Parcel.PosX >= TRACK_LENGTH THEN
                        _tracked[i].Active := FALSE;
                    ELSE
                        active := active + INT#1;
                    END_IF;
                END_IF;
            END_FOR;
            THIS.ActiveCount := active;
        END_METHOD

        /// Read-only accessor for watch-table / downstream consumers - AX ST
        /// methods can't return a whole array, so tracked slots are read one
        /// at a time by index.
        METHOD PUBLIC GetTracked
            VAR_INPUT
                slot : INT;
            END_VAR
            VAR_OUTPUT
                active : BOOL;
                parcelId : UDINT;
                posX : REAL;
                posY : REAL;
            END_VAR

            IF slot >= INT#0 AND slot < TRACK_CAPACITY THEN
                active := _tracked[slot].Active;
                parcelId := _tracked[slot].Parcel.ParcelId;
                posX := _tracked[slot].Parcel.PosX;
                posY := _tracked[slot].Parcel.PosY;
            ELSE
                active := FALSE;
                parcelId := UDINT#0;
                posX := REAL#0.0;
                posY := REAL#0.0;
            END_IF;
        END_METHOD

    END_CLASS

END_NAMESPACE
