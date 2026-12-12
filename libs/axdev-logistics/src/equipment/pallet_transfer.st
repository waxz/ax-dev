USING AxDev.Types;          // EquipmentState

NAMESPACE AxDev.Logistics

    /// A transfer (a lifting cross-conveyor for pallets): lifts once a pallet
    /// stands centred, and keeps running until it has left. (The conveyor
    /// simulator's PLC program: plc_logic._transfer.)
    ///
    ///   xfer.Update(centered := ..., present := ..., now_ns := now);
    ///   io.transfer := xfer.Lift;
    CLASS PUBLIC FINAL PalletTransfer EXTENDS EquipmentModule
        VAR PUBLIC
            Lift : BOOL := FALSE;                       // output: lift and run
            Transfers : UDINT := UDINT#0;
        END_VAR

        METHOD PUBLIC Update
            VAR_INPUT
                centered : BOOL;                        // a pallet stands centred on it
                present : BOOL;                         // a pallet is (still) on it
                now_ns : LINT;
            END_VAR
            VAR_TEMP
                next : BOOL;
            END_VAR
            THIS.Tick(now_ns);
            next := _state = EquipmentState#Running AND (centered OR (Lift AND present));
            IF next AND NOT Lift THEN
                Transfers := Transfers + UDINT#1;
            END_IF;
            Lift := next;
        END_METHOD
    END_CLASS

END_NAMESPACE
