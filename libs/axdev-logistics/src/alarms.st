USING AxDev.Types;

NAMESPACE AxDev.Logistics

    /// The plant's alarms: each a code and a text (AxDev.Types.Alarm), raised
    /// while its condition is present, cleared when it goes, acknowledged by an
    /// operator. An alarm stays listed until it is both cleared and
    /// acknowledged. For an HMI later: Items[0 .. Count-1].
    ///
    ///   alarms.Raise(code := 1001, level := Severity#Fault, source := 11,
    ///                text := 'Belt 1 jam at the induct', now_ns := now);
    ///   alarms.Clear(code := 1001, source := 11);
    ///   alarms.AcknowledgeAll();
    CLASS FINAL AlarmList
        VAR CONSTANT PUBLIC
            CAPACITY : INT := 32;                    // listed alarms; change here to resize
        END_VAR
        VAR PUBLIC
            Items : ARRAY[0..CAPACITY - 1] OF Alarm;
            Count : INT := INT#0;                    // listed (active or not yet acknowledged)
            ActiveCount : INT := INT#0;
            UnacknowledgedCount : INT := INT#0;
            Highest : Severity := Severity#Info;     // of the active ones
            Overflows : UDINT := UDINT#0;            // Raise refused: list full
        END_VAR

        /// The alarm's condition is present: listed and active (again).
        METHOD PUBLIC Raise : Status
            VAR_INPUT
                code : UINT;
                level : Severity;
                source : UINT := UINT#0;
                text : STRING[80];
                now_ns : LINT;
            END_VAR
            VAR_TEMP
                i : INT;
            END_VAR
            i := THIS.IndexOf(code, source);
            IF i < INT#0 THEN
                IF Count >= CAPACITY THEN
                    Overflows := Overflows + UDINT#1;
                    Raise := Status#Full;
                    RETURN;
                END_IF;
                i := Count;
                Count := Count + INT#1;
                Items[i].Code := code;
                Items[i].Source := source;
                Items[i].Active := FALSE;
            END_IF;
            IF NOT Items[i].Active THEN
                Items[i].Active := TRUE;
                Items[i].Acknowledged := FALSE;
                Items[i].RaisedAt_ns := now_ns;
            END_IF;
            Items[i].Level := level;
            Items[i].Text := text;
            THIS.Recount();
            Raise := Status#Ok;
        END_METHOD

        /// The condition is gone: inactive, and unlisted if acknowledged.
        METHOD PUBLIC Clear : Status
            VAR_INPUT
                code : UINT;
                source : UINT := UINT#0;
            END_VAR
            VAR_TEMP
                i : INT;
            END_VAR
            i := THIS.IndexOf(code, source);
            IF i < INT#0 THEN
                Clear := Status#NotFound;
                RETURN;
            END_IF;
            Items[i].Active := FALSE;
            IF Items[i].Acknowledged THEN
                THIS.RemoveAt(i);
            END_IF;
            THIS.Recount();
            Clear := Status#Ok;
        END_METHOD

        METHOD PUBLIC Acknowledge : Status
            VAR_INPUT
                code : UINT;
                source : UINT := UINT#0;
            END_VAR
            VAR_TEMP
                i : INT;
            END_VAR
            i := THIS.IndexOf(code, source);
            IF i < INT#0 THEN
                Acknowledge := Status#NotFound;
                RETURN;
            END_IF;
            Items[i].Acknowledged := TRUE;
            IF NOT Items[i].Active THEN
                THIS.RemoveAt(i);
            END_IF;
            THIS.Recount();
            Acknowledge := Status#Ok;
        END_METHOD

        METHOD PUBLIC AcknowledgeAll
            VAR_TEMP
                i : INT;
            END_VAR
            FOR i := Count - INT#1 TO INT#0 BY INT#-1 DO
                Items[i].Acknowledged := TRUE;
                IF NOT Items[i].Active THEN
                    THIS.RemoveAt(i);
                END_IF;
            END_FOR;
            THIS.Recount();
        END_METHOD

        METHOD PUBLIC IsActive : BOOL
            VAR_INPUT
                code : UINT;
                source : UINT := UINT#0;
            END_VAR
            VAR_TEMP
                i : INT;
            END_VAR
            i := THIS.IndexOf(code, source);
            IsActive := i >= INT#0;
            IF IsActive THEN
                IsActive := Items[i].Active;
            END_IF;
        END_METHOD

        /// The list position of (code, source), or -1.
        METHOD PUBLIC IndexOf : INT
            VAR_INPUT
                code : UINT;
                source : UINT;
            END_VAR
            VAR_TEMP
                i : INT;
            END_VAR
            IndexOf := INT#-1;
            FOR i := INT#0 TO Count - INT#1 DO
                IF Items[i].Code = code AND Items[i].Source = source THEN
                    IndexOf := i;
                    RETURN;
                END_IF;
            END_FOR;
        END_METHOD

        METHOD PRIVATE RemoveAt
            VAR_INPUT
                index : INT;
            END_VAR
            VAR_TEMP
                i : INT;
            END_VAR
            FOR i := index TO Count - INT#2 DO
                Items[i] := Items[i + INT#1];
            END_FOR;
            Count := Count - INT#1;
        END_METHOD

        METHOD PRIVATE Recount
            VAR_TEMP
                i : INT;
            END_VAR
            ActiveCount := INT#0;
            UnacknowledgedCount := INT#0;
            Highest := Severity#Info;
            FOR i := INT#0 TO Count - INT#1 DO
                IF Items[i].Active THEN
                    ActiveCount := ActiveCount + INT#1;
                    IF Items[i].Level > Highest THEN
                        Highest := Items[i].Level;
                    END_IF;
                END_IF;
                IF NOT Items[i].Acknowledged THEN
                    UnacknowledgedCount := UnacknowledgedCount + INT#1;
                END_IF;
            END_FOR;
        END_METHOD
    END_CLASS

END_NAMESPACE
