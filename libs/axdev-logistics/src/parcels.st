USING AxDev.Types;

// AxDev.Logistics - the building blocks of a warehouse logistics line:
// equipment (control box, laser banner scanner, belt tracker), flow (merge
// / sync control), parcel tracking and alarms. No plant layout: that is the
// application's (apps/).
NAMESPACE AxDev.Logistics

    TYPE
        /// Where a parcel is in its life on the line.
        ParcelState : INT (
            Inducted := 0,          // seen at the induct, nothing known yet
            Identified := 1,        // measured / barcode read
            Routed := 2,            // destination known, route armed
            Diverted := 3,          // left the main line at its diverter
            Lost := 4,              // not seen where it was expected
            Done := 5               // delivered (chute / sink)
        ) := Inducted;

        /// A parcel on the line. Its position is not stored but computed from
        /// its belt's travel: Origin_m + (belt Travel_m now - Offset_m)
        /// (see ParcelTracker), so tracking costs nothing per scan.
        ParcelRecord : STRUCT
            Id : UDINT;
            Size : Dimensions;
            Code : Barcode;
            Destination : UINT;     // 0: not known yet
            Belt : UINT;            // the belt (equipment id) it is on
            Origin_m : LREAL;       // where on the belt it was last seen (m from the belt's start)
            Offset_m : LREAL;       // the belt's Travel_m at that moment
            State : ParcelState;
            Inducted_ns : LINT;
        END_STRUCT;

        /// A detection request from a scanner to ParcelDispatcher.SubmitRequest
        /// (queued in a ParcelRequestVector).
        ParcelRequest : STRUCT
            ParcelId : UDINT;
            PosX : REAL;            // belt-relative position at detection (m)
            PosY : REAL;            // cross-belt centre (m)
            Width : REAL;           // m
            Length : REAL;          // m
        END_STRUCT;

        /// A slot of ParcelDispatcher's tracking table.
        TrackedParcel : STRUCT
            Active : BOOL;          // the slot holds a parcel
            Parcel : ParcelRequest; // as submitted; Parcel.PosX advances with the belt
        END_STRUCT;
    END_TYPE

END_NAMESPACE
