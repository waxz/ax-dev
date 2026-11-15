USING AxDev.Types;          // EquipmentState, Status

NAMESPACE AxDev.Logistics

    /// A diverter (pop-up wheels, a swivel arm): fires while the code in its
    /// zone is booked to its destination, at its speed and as-designed angle.
    /// (The conveyor simulator's PLC program: plc_logic._diverter.)
    ///
    ///   d1.Configure(branch := UINT#1, speed := REAL#1.0, book := routes);
    ///   d1.Update(presentCode := io.d1_present_code, now_ns := now);
    ///   io.d1_divert := d1.Divert;
    CLASS PUBLIC FINAL Diverter EXTENDS EquipmentModule
        VAR PUBLIC
            Destination : UINT := UINT#0;               // setting (Configure): its branch / chute
            Speed_mps : REAL := REAL#1.0;               // setting (Configure)
            Divert : BOOL := FALSE;                     // output
            CommandSpeed : REAL := REAL#0.0;            // output
            CommandAngle : REAL := REAL#0.0;            // output: correction to the design angle (0)
            Diverted : UDINT := UDINT#0;                // fires (rising edges)
            Unknown : UDINT := UDINT#0;                 // codes in the zone with no route (new ones)
        END_VAR
        VAR PRIVATE
            _book : IRouteBook;
            _lastCode : UDINT := UDINT#0;
        END_VAR

        /// Ok, or Invalid for a NULL book.
        METHOD PUBLIC Configure : Status
            VAR_INPUT
                branch : UINT;
                speed : REAL;                           // m/s
                book : IRouteBook;
            END_VAR
            IF book = NULL THEN
                Configure := Status#Invalid;
                RETURN;
            END_IF;
            Destination := branch;
            Speed_mps := speed;
            _book := book;
            Configure := Status#Ok;
        END_METHOD

        METHOD PUBLIC Update
            VAR_INPUT
                presentCode : UDINT;                    // the code in its zone (0: none)
                now_ns : LINT;
            END_VAR
            VAR_TEMP
                target : UINT;
                known : BOOL;
                fire : BOOL;
            END_VAR
            THIS.Tick(now_ns);
            // Its wheels / arm move only while it runs (S1: stopped is still).
            IF _state = EquipmentState#Running THEN
                CommandSpeed := Speed_mps;
            ELSE
                CommandSpeed := REAL#0.0;
            END_IF;
            CommandAngle := REAL#0.0;
            fire := FALSE;
            IF presentCode <> UDINT#0 AND _book <> NULL THEN
                known := _book.DestinationOf(code := presentCode, target => target) = Status#Ok;
                IF NOT known AND presentCode <> _lastCode THEN
                    Unknown := Unknown + UDINT#1;
                END_IF;
                fire := _state = EquipmentState#Running AND known AND target = Destination;
            END_IF;
            _lastCode := presentCode;
            IF fire AND NOT Divert THEN
                Diverted := Diverted + UDINT#1;
            END_IF;
            Divert := fire;
        END_METHOD
    END_CLASS

END_NAMESPACE
