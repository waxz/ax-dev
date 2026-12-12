USING AxDev.Types;          // Status

NAMESPACE AxDev.Logistics

    /// What holds and moves loads, as the network and the load tracking see
    /// it: its ports. Implemented by the carriers (and later by stations that
    /// hold a load). The network numbers it when it is added.
    INTERFACE ICarrier
        /// Its number in the network (1..); 0 until added.
        METHOD CarrierId : UINT
        END_METHOD
        /// Called once by Network.Add.
        METHOD AssignCarrierId
            VAR_INPUT
                id : UINT;
            END_VAR
        END_METHOD
        METHOD InletCount : INT
        END_METHOD
        /// 0: a sink (a chute's end).
        METHOD OutletCount : INT
        END_METHOD
        /// The distance its surface has moved (um, never reset): loads ride on it.
        METHOD CurrentTravel : LINT
        END_METHOD
        /// Where a port is along its path (um).
        METHOD PortS : LINT
            VAR_INPUT
                isOutlet : BOOL;
                port : INT;
            END_VAR
        END_METHOD
        /// Its own configuration, checked by Network.Check: Ok, or why not (e.g.
        /// a path that is not one segment).
        METHOD ConfigurationCheck : Status
        END_METHOD
        /// Where s_um along its path is in the plant (ConveyorPath.PoseAt):
        /// for showing a load where the PLC has it.
        METHOD PoseAt : Status
            VAR_INPUT
                s_um : LINT;
            END_VAR
            VAR_OUTPUT
                x_m : LREAL;
                y_m : LREAL;
                yaw_rad : LREAL;
            END_VAR
        END_METHOD
        /// Where a plant point is along its path and across it
        /// (ConveyorPath.Locate): a load handed over at a side port.
        METHOD Locate : Status
            VAR_INPUT
                x_m : LREAL;
                y_m : LREAL;
            END_VAR
            VAR_OUTPUT
                s_um : LINT;
                lateral_um : LINT;
            END_VAR
        END_METHOD
    END_INTERFACE

    TYPE
        /// (FromCarrier, FromOutlet) -> (ToCarrier, ToInlet): carrier numbers
        /// are the network's (1..).
        NetworkLink : STRUCT
            FromCarrier : UINT;
            FromOutlet : INT;
            ToCarrier : UINT;
            ToInlet : INT;
        END_STRUCT;

        /// Why Network.Check failed (the first problem found).
        NetworkProblem : INT (
            None := 0,
            Empty := 1,             // no carriers added
            UnlinkedOutlet := 2,    // a carrier's outlet leads nowhere (FirstErrorCarrier, FirstErrorPort)
            CarrierConfig := 3      // a carrier's own ConfigurationCheck failed (FirstErrorCarrier)
        ) := None;
    END_TYPE

    /// The plant's topology as the application programs it in Configure,
    /// following the layout: which outlet feeds which inlet (design
    /// conveyor-network.md, section 7). Nothing is generated. Add every
    /// carrier, Connect them, then Check once; Downstream answers in O(1)
    /// from then on.
    ///
    ///   network.Add(infeed); network.Add(sorter);
    ///   network.Connect(fromCarrier := infeed, outlet := 0, toCarrier := sorter, inlet := 0);
    ///   IF network.Check() <> Status#Ok THEN (* nothing may run *) END_IF;
    CLASS PUBLIC FINAL Network
        VAR CONSTANT PUBLIC
            CARRIER_CAPACITY : INT := INT#256;
            LINK_CAPACITY : INT := INT#512;
            PORT_CAPACITY : INT := INT#4;              // inlets, and outlets, per carrier
        END_VAR
        VAR PUBLIC
            CarrierCount : INT := INT#0;
            LinkCount : INT := INT#0;
            Refused : UDINT := UDINT#0;                 // Add / Connect calls refused (the network unchanged)
            Checked : BOOL := FALSE;                    // Check found it complete
            CheckErrors : INT := INT#0;                 // problems the last Check found
            FirstProblem : NetworkProblem := NetworkProblem#None;
            FirstErrorCarrier : UINT := UINT#0;
            FirstErrorPort : INT := INT#0;
        END_VAR
        VAR PRIVATE
            _carriers : ARRAY[0..CARRIER_CAPACITY - 1] OF ICarrier;
            _links : ARRAY[0..LINK_CAPACITY - 1] OF NetworkLink;
            _outLink : ARRAY[0..CARRIER_CAPACITY * PORT_CAPACITY - 1] OF INT;   // link index + 1 per (carrier, outlet); 0: none
            _inLink : ARRAY[0..CARRIER_CAPACITY * PORT_CAPACITY - 1] OF INT;    // ... per (carrier, inlet)
        END_VAR

        /// Adds a carrier and numbers it: its number (1..), or 0 when refused
        /// (NULL, already numbered, more ports than PORT_CAPACITY, full).
        METHOD PUBLIC Add : UINT
            VAR_INPUT
                carrier : ICarrier;
            END_VAR
            Add := UINT#0;
            IF carrier = NULL THEN
                Refused := Refused + UDINT#1;
                RETURN;
            END_IF;
            IF CarrierCount >= CARRIER_CAPACITY OR carrier.CarrierId() <> UINT#0
               OR carrier.InletCount() < INT#0 OR carrier.InletCount() > PORT_CAPACITY
               OR carrier.OutletCount() < INT#0 OR carrier.OutletCount() > PORT_CAPACITY THEN
                Refused := Refused + UDINT#1;
                RETURN;
            END_IF;
            _carriers[CarrierCount] := carrier;
            CarrierCount := CarrierCount + INT#1;
            Add := TO_UINT(CarrierCount);
            carrier.AssignCarrierId(id := Add);
            Checked := FALSE;
        END_METHOD

        /// Links fromCarrier's outlet to toCarrier's inlet. Ok; NotFound (a
        /// carrier not in this network); OutOfRange (a port it doesn't have);
        /// Duplicate (that outlet or inlet already linked); Invalid (a carrier
        /// to itself); Full.
        METHOD PUBLIC Connect : Status
            VAR_INPUT
                fromCarrier : ICarrier;
                outlet : INT;
                toCarrier : ICarrier;
                inlet : INT;
            END_VAR
            VAR_TEMP
                a, b : UINT;
                link : NetworkLink;
            END_VAR
            Connect := Status#NotFound;
            IF fromCarrier = NULL OR toCarrier = NULL THEN
                Refused := Refused + UDINT#1;
                RETURN;
            END_IF;
            a := fromCarrier.CarrierId();
            b := toCarrier.CarrierId();
            IF a = UINT#0 OR b = UINT#0 OR TO_INT(a) > CarrierCount OR TO_INT(b) > CarrierCount THEN
                Refused := Refused + UDINT#1;
                RETURN;
            END_IF;
            IF a = b THEN
                Refused := Refused + UDINT#1;
                Connect := Status#Invalid;
                RETURN;
            END_IF;
            IF outlet < INT#0 OR outlet >= fromCarrier.OutletCount() OR inlet < INT#0 OR inlet >= toCarrier.InletCount() THEN
                Refused := Refused + UDINT#1;
                Connect := Status#OutOfRange;
                RETURN;
            END_IF;
            IF _outLink[THIS.Slot(a, outlet)] <> INT#0 OR _inLink[THIS.Slot(b, inlet)] <> INT#0 THEN
                Refused := Refused + UDINT#1;
                Connect := Status#Duplicate;
                RETURN;
            END_IF;
            IF LinkCount >= LINK_CAPACITY THEN
                Refused := Refused + UDINT#1;
                Connect := Status#Full;
                RETURN;
            END_IF;
            link.FromCarrier := a;
            link.FromOutlet := outlet;
            link.ToCarrier := b;
            link.ToInlet := inlet;
            _links[LinkCount] := link;
            LinkCount := LinkCount + INT#1;
            _outLink[THIS.Slot(a, outlet)] := LinkCount;
            _inLink[THIS.Slot(b, inlet)] := LinkCount;
            Checked := FALSE;
            Connect := Status#Ok;
        END_METHOD

        /// Once, after Configure built the network: Ok when every carrier passes
        /// its own ConfigurationCheck and every outlet is linked (a carrier with
        /// no outlets is a sink).
        /// Invalid otherwise, with the count and the first problem; nothing may
        /// run then.
        METHOD PUBLIC Check : Status
            VAR_TEMP
                i : INT;
                port : INT;
                id : UINT;
            END_VAR
            CheckErrors := INT#0;
            FirstProblem := NetworkProblem#None;
            FirstErrorCarrier := UINT#0;
            FirstErrorPort := INT#0;
            IF CarrierCount = INT#0 THEN
                THIS.NoteProblem(kind := NetworkProblem#Empty, carrier := UINT#0, port := INT#0);
            END_IF;
            FOR i := INT#0 TO CarrierCount - INT#1 DO
                id := TO_UINT(i + INT#1);
                IF _carriers[i].ConfigurationCheck() <> Status#Ok THEN
                    THIS.NoteProblem(kind := NetworkProblem#CarrierConfig, carrier := id, port := INT#0);
                END_IF;
                FOR port := INT#0 TO _carriers[i].OutletCount() - INT#1 DO
                    IF _outLink[THIS.Slot(id, port)] = INT#0 THEN
                        THIS.NoteProblem(kind := NetworkProblem#UnlinkedOutlet, carrier := id, port := port);
                    END_IF;
                END_FOR;
            END_FOR;
            Checked := CheckErrors = INT#0;
            IF Checked THEN
                Check := Status#Ok;
            ELSE
                Check := Status#Invalid;
            END_IF;
        END_METHOD

        /// The carrier that carrierId's outlet feeds (0: none). O(1).
        METHOD PUBLIC Downstream : UINT
            VAR_INPUT
                carrierId : UINT;
                outlet : INT;
            END_VAR
            VAR_TEMP
                k : INT;
            END_VAR
            Downstream := UINT#0;
            IF THIS.PortOk(carrierId, outlet) THEN
                k := _outLink[THIS.Slot(carrierId, outlet)];
                IF k > INT#0 THEN
                    Downstream := _links[k - INT#1].ToCarrier;
                END_IF;
            END_IF;
        END_METHOD

        /// The inlet of the carrier that carrierId's outlet feeds (-1: none). O(1).
        METHOD PUBLIC DownstreamInlet : INT
            VAR_INPUT
                carrierId : UINT;
                outlet : INT;
            END_VAR
            VAR_TEMP
                k : INT;
            END_VAR
            DownstreamInlet := INT#-1;
            IF THIS.PortOk(carrierId, outlet) THEN
                k := _outLink[THIS.Slot(carrierId, outlet)];
                IF k > INT#0 THEN
                    DownstreamInlet := _links[k - INT#1].ToInlet;
                END_IF;
            END_IF;
        END_METHOD

        /// The carrier numbered carrierId (NULL: no such carrier).
        METHOD PUBLIC CarrierRef : ICarrier
            VAR_INPUT
                carrierId : UINT;
            END_VAR
            CarrierRef := NULL;
            IF carrierId > UINT#0 AND TO_INT(carrierId) <= CarrierCount THEN
                CarrierRef := _carriers[TO_INT(carrierId) - INT#1];
            END_IF;
        END_METHOD

        METHOD PRIVATE PortOk : BOOL
            VAR_INPUT
                carrierId : UINT;
                port : INT;
            END_VAR
            PortOk := carrierId > UINT#0 AND TO_INT(carrierId) <= CarrierCount
                      AND port >= INT#0 AND port < PORT_CAPACITY;
        END_METHOD

        METHOD PRIVATE Slot : INT
            VAR_INPUT
                carrierId : UINT;
                port : INT;
            END_VAR
            Slot := (TO_INT(carrierId) - INT#1) * PORT_CAPACITY + port;
        END_METHOD

        METHOD PRIVATE NoteProblem
            VAR_INPUT
                kind : NetworkProblem;
                carrier : UINT;
                port : INT;
            END_VAR
            IF CheckErrors = INT#0 THEN
                FirstProblem := kind;
                FirstErrorCarrier := carrier;
                FirstErrorPort := port;
            END_IF;
            CheckErrors := CheckErrors + INT#1;
        END_METHOD
    END_CLASS

END_NAMESPACE
