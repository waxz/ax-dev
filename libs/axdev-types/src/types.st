// AxDev.Types - the data shared by every axdev library and application.
// Definitions only, no logic beyond the status helpers below.
NAMESPACE AxDev.Types

    TYPE
        /// The result of an operation that can fail. A WORD (named values), so it
        /// can be sent in a frame or shown on an HMI as a number: 16#0xxx is
        /// success or progress, 16#8xxx a failure.
        Status : WORD (
            Ok := WORD#16#0000,
            Pending := WORD#16#0001,
            Full := WORD#16#8001,
            Empty := WORD#16#8002,
            NotFound := WORD#16#8003,
            Duplicate := WORD#16#8004,
            Invalid := WORD#16#8005,
            OutOfRange := WORD#16#8006,
            Timeout := WORD#16#8007,
            Busy := WORD#16#8008,
            Fault := WORD#16#8009,
            NotConfigured := WORD#16#800A
        ) := Fault;                 // an unset result fails safe: a path that forgets to set it reports a failure, not success

        /// A reference to a record in a table (AxDev.Database): the slot, and the
        /// slot's generation when the handle was made. Removing the record bumps
        /// the generation, so a handle kept after that is recognised as stale
        /// instead of reading whatever reuses the slot. Index -1: no record.
        Handle : STRUCT
            Index : DINT := DINT#-1;
            Generation : UINT := UINT#0;
        END_STRUCT;

        /// A parcel's measured size (m).
        Dimensions : STRUCT
            Length_m : REAL;
            Width_m : REAL;
            Height_m : REAL;
        END_STRUCT;

        /// A position and heading in the plane of the conveyors (m, degrees).
        Pose2D : STRUCT
            X_m : REAL;
            Y_m : REAL;
            Heading_deg : REAL;
        END_STRUCT;

        /// A barcode as read: binary-safe, fixed size.
        Barcode : STRUCT
            Length : USINT;
            Data : ARRAY[0..47] OF BYTE;
        END_STRUCT;

        /// The state of an equipment module (PackML-like).
        EquipmentState : INT (
            Stopped := 0,
            Starting := 1,
            Running := 2,
            Stopping := 3,
            Held := 4,
            Faulted := 5,
            Maintenance := 6
        ) := Stopped;

        /// How the plant is operated.
        OperatingMode : INT (
            Manual := 0,
            Auto := 1,
            Maintenance := 2
        ) := Manual;

        /// How serious an alarm is.
        Severity : INT (
            Info := 0,
            Warning := 1,
            Fault := 2
        ) := Info;

        /// One alarm, as an HMI (later) or a report shows it: its code and text,
        /// where it comes from, and its state.
        Alarm : STRUCT
            Code : UINT;                    // unique per kind of alarm, e.g. 1001 "belt 1 jam"
            Level : Severity;
            Source : UINT;                  // the equipment it concerns (0: the plant)
            Text : STRING[80];
            Active : BOOL;                  // the condition is present
            Acknowledged : BOOL;            // an operator has seen it
            RaisedAt_ns : LINT;             // when it last became active
        END_STRUCT;
    END_TYPE

    /// TRUE for a failure (16#8xxx), FALSE for success or progress.
    FUNCTION IsError : BOOL
        VAR_INPUT
            value : Status;
        END_VAR
        IsError := TO_WORD(value) >= WORD#16#8000;
    END_FUNCTION

    /// A barcode's length within its Data array (0..48): Length is a plain
    /// USINT and may hold more than the array (a bad read, a bad frame).
    FUNCTION BarcodeLength : INT
        VAR_INPUT
            code : Barcode;
        END_VAR
        VAR_TEMP
            size : INT;
        END_VAR
        size := INT#48;                     // Barcode.Data is ARRAY[0..47] (UPPER_BOUND only takes ARRAY[*])
        BarcodeLength := TO_INT(code.Length);
        IF BarcodeLength > size THEN
            BarcodeLength := size;
        END_IF;
    END_FUNCTION

    /// TRUE when the operation succeeded (Ok).
    FUNCTION IsOk : BOOL
        VAR_INPUT
            value : Status;
        END_VAR
        IsOk := value = Status#Ok;
    END_FUNCTION

    /// What every equipment module (belt, diverter, scanner, ...) offers its
    /// unit and the plant: start, stop, reset after a fault, its state.
    INTERFACE IEquipment
        METHOD Start : Status
        END_METHOD
        METHOD Stop : Status
        END_METHOD
        METHOD Reset : Status
        END_METHOD
        METHOD State : EquipmentState
        END_METHOD
    END_INTERFACE

END_NAMESPACE
