USING AxDev.Types;          // Status

NAMESPACE AxDev.Logistics

    /// A barcode scanner's reads: each new read (its read counter changed) of
    /// a code books the code's destination in the route book. Runs whatever
    /// the line does (reads keep coming). (The conveyor simulator's PLC
    /// program: plc_logic._scanner.)
    ///
    ///   scanner.Configure(book := routes);
    ///   scanner.Update(code := io.code, target := io.destination, readCount := io.read_count, now_ns := now);
    CLASS PUBLIC FINAL BarcodeScanner EXTENDS EquipmentModule
        VAR PUBLIC
            Reads : UDINT := UDINT#0;                   // codes booked
            NoReads : UDINT := UDINT#0;                 // new reads without a code
            LearnErrors : UDINT := UDINT#0;             // reads the route book refused
            LastCode : UDINT := UDINT#0;
        END_VAR
        VAR PRIVATE
            _book : IRouteBook;
            _lastCount : UDINT := UDINT#0;
            _seen : BOOL := FALSE;                      // a read count was seen
        END_VAR

        /// Ok, or Invalid for a NULL book.
        METHOD PUBLIC Configure : Status
            VAR_INPUT
                book : IRouteBook;
            END_VAR
            IF book = NULL THEN
                Configure := Status#Invalid;
                RETURN;
            END_IF;
            _book := book;
            Configure := Status#Ok;
        END_METHOD

        METHOD PUBLIC Update
            VAR_INPUT
                code : UDINT;                           // the last code read (0: none)
                target : UINT;                          // its destination, as read or looked up
                readCount : UDINT;                      // the scanner's read counter
                now_ns : LINT;
            END_VAR
            THIS.Tick(now_ns);
            IF _seen AND readCount = _lastCount THEN
                RETURN;
            END_IF;
            _seen := TRUE;
            _lastCount := readCount;
            IF readCount = UDINT#0 OR _book = NULL THEN
                RETURN;
            END_IF;
            IF code = UDINT#0 THEN
                NoReads := NoReads + UDINT#1;
                RETURN;
            END_IF;
            IF _book.Learn(code := code, target := target) = Status#Ok THEN
                Reads := Reads + UDINT#1;
                LastCode := code;
            ELSE
                LearnErrors := LearnErrors + UDINT#1;      // the route book refused it
            END_IF;
        END_METHOD
    END_CLASS

END_NAMESPACE
