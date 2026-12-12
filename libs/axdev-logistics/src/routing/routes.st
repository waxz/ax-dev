USING AxDev.Types;          // Status

NAMESPACE AxDev.Logistics

    TYPE
        /// A parcel's destination, by its code (RouteBook's table record).
        RouteRecord : STRUCT
            Destination : UINT;             // a chute / branch number
        END_STRUCT;
    END_TYPE

    /// Where parcels go, by code: what the scanners learn (from the host, a
    /// sort plan, or the read itself) and the diverters ask.
    INTERFACE IRouteBook
        /// Books code to target: Ok (a code already booked keeps its place);
        /// Invalid for code 0.
        METHOD Learn : Status
            VAR_INPUT
                code : UDINT;
                target : UINT;
            END_VAR
        END_METHOD
        /// The destination booked for code: Ok, or NotFound.
        METHOD DestinationOf : Status
            VAR_INPUT
                code : UDINT;
            END_VAR
            VAR_OUTPUT
                target : UINT;
            END_VAR
        END_METHOD
    END_INTERFACE

END_NAMESPACE
