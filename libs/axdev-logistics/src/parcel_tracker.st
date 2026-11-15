USING System.Math;
USING AxDev.Types;

NAMESPACE AxDev.Logistics

    /// LEGACY - before the network design (docs/design/conveyor-network.md); kept
    /// for its own tests. A new line uses LoadManager (loads ride on their carrier's travel; Induct, Place, Advance).
    ///
    /// The parcels on a belt line: inducted with an id, positions from the
    /// belt's travel (BeltTracker.Travel_m), corrected when a photo-eye sees
    /// them, removed when they leave. On a ParcelTable (CAPACITY parcels;
    /// regenerate it to change).
    ///
    ///   tracker.Induct(size := dims, origin_m := 0.0, beltTravel_m := belt.Travel_m,
    ///                  now_ns := now, id => id, handle => h);
    ///   st := tracker.PositionOf(handle := h, beltTravel_m := belt.Travel_m, position_m => pos);
    ///   h := tracker.FindAt(position_m := EYE_2_M, tolerance_m := 0.1, beltTravel_m := belt.Travel_m);
    CLASS FINAL ParcelTracker
        VAR PUBLIC
            Inducted : UDINT := UDINT#0;
            Resyncs : UDINT := UDINT#0;
            Unexpected : UDINT := UDINT#0;             // a photo-eye saw a parcel none was expected at
        END_VAR
        VAR PRIVATE
            _parcels : ParcelTable;
            _nextId : UDINT := UDINT#1;
        END_VAR

        /// The parcels tracked now.
        METHOD PUBLIC Count : DINT
            Count := _parcels.Count;
        END_METHOD

        /// Copies the record of handle's parcel: Ok, or Invalid for a stale handle.
        METHOD PUBLIC Get : Status
            VAR_INPUT
                handle : Handle;
            END_VAR
            VAR_OUTPUT
                record : ParcelRecord;
            END_VAR
            Get := _parcels.Get(handle := handle, record => record);
        END_METHOD

        /// A new parcel at origin_m on its belt: Ok, its id and handle; Full
        /// when the table is.
        METHOD PUBLIC Induct : Status
            VAR_INPUT
                size : Dimensions;
                origin_m : LREAL;
                beltTravel_m : LREAL;
                now_ns : LINT;
                belt : UINT := UINT#0;
            END_VAR
            VAR_OUTPUT
                id : UDINT;
                handle : Handle;
            END_VAR
            VAR_TEMP
                r : ParcelRecord;
            END_VAR
            r.Id := _nextId;
            r.Size := size;
            r.Belt := belt;
            r.Origin_m := origin_m;
            r.Offset_m := beltTravel_m;
            r.State := ParcelState#Inducted;
            r.Inducted_ns := now_ns;
            Induct := _parcels.Insert(key := _nextId, record := r, handle => handle);
            IF Induct = Status#Ok THEN
                id := _nextId;
                _nextId := _nextId + UDINT#1;
                Inducted := Inducted + UDINT#1;
            ELSE
                id := UDINT#0;
            END_IF;
        END_METHOD

        /// The parcel's position on its belt (m): Ok, or Invalid for a stale
        /// handle (position 0).
        METHOD PUBLIC PositionOf : Status
            VAR_INPUT
                handle : Handle;
                beltTravel_m : LREAL;
            END_VAR
            VAR_OUTPUT
                position_m : LREAL;
            END_VAR
            VAR_TEMP
                r : ParcelRecord;
            END_VAR
            position_m := LREAL#0.0;
            PositionOf := _parcels.Get(handle := handle, record => r);
            IF PositionOf = Status#Ok THEN
                position_m := r.Origin_m + (beltTravel_m - r.Offset_m);
            END_IF;
        END_METHOD

        /// A photo-eye at actual_m saw the parcel: from now on its position
        /// counts from there (corrects slip and drift).
        METHOD PUBLIC Resync : Status
            VAR_INPUT
                handle : Handle;
                actual_m : LREAL;
                beltTravel_m : LREAL;
            END_VAR
            VAR_TEMP
                r : ParcelRecord;
            END_VAR
            Resync := _parcels.Get(handle := handle, record => r);
            IF Resync <> Status#Ok THEN
                RETURN;
            END_IF;
            r.Origin_m := actual_m;
            r.Offset_m := beltTravel_m;
            Resync := _parcels.Update(handle := handle, record := r);
            Resyncs := Resyncs + UDINT#1;
        END_METHOD

        /// The parcel nearest position_m within tolerance_m (Index -1: none).
        /// A query: changes nothing (a photo-eye that saw a parcel none was
        /// expected at reports it with ReportUnexpected). O(Count).
        METHOD PUBLIC FindAt : Handle
            VAR_INPUT
                position_m : LREAL;
                tolerance_m : LREAL;
                beltTravel_m : LREAL;
            END_VAR
            VAR_TEMP
                i : DINT;
                h : Handle;
                pos, d, best : LREAL;
            END_VAR
            FindAt.Index := DINT#-1;
            best := tolerance_m;
            FOR i := DINT#0 TO _parcels.Count - DINT#1 DO
                h := _parcels.HandleAt(i);
                IF THIS.PositionOf(handle := h, beltTravel_m := beltTravel_m, position_m => pos) <> Status#Ok THEN
                    CONTINUE;
                END_IF;
                d := ABS(pos - position_m);
                IF d <= best THEN
                    best := d;
                    FindAt := h;
                END_IF;
            END_FOR;
        END_METHOD

        /// A photo-eye saw a parcel where none was expected (FindAt found
        /// none): counted in Unexpected.
        METHOD PUBLIC ReportUnexpected
            Unexpected := Unexpected + UDINT#1;
        END_METHOD

        /// The parcel left the line (chute, sink, removed by hand).
        METHOD PUBLIC Leave : Status
            VAR_INPUT
                handle : Handle;
            END_VAR
            Leave := _parcels.Remove(handle);
        END_METHOD
    END_CLASS

END_NAMESPACE
