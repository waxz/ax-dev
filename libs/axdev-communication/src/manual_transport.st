NAMESPACE AxDev.Communication

    /// An ITransport for tests (as ManualClock is an IClock): connected when
    /// told, keeps the last frame queued, completes a send when told.
    ///
    ///   t.IsUp := TRUE;  reporter.Run();  ... t.LastFrame ...;  t.CompleteSend();
    CLASS FINAL ManualTransport IMPLEMENTS ITransport
        VAR CONSTANT PUBLIC
            CAPACITY : UDINT := UDINT#1024;     // the bytes of a frame kept
        END_VAR
        VAR PUBLIC
            IsUp : BOOL := FALSE;               // Connected()
            Busy : BOOL := FALSE;               // IsSending()
            Done : UDINT := UDINT#0;            // SendsDone()
            Failed : BOOL := FALSE;             // SendFailed()
            Queued : UDINT := UDINT#0;          // QueueSend calls
            LastLength : UDINT := UDINT#0;      // the last frame's length (at most CAPACITY)
            LastFrame : ARRAY[0..CAPACITY - UDINT#1] OF BYTE;
        END_VAR

        METHOD PUBLIC Connected : BOOL
            Connected := IsUp;
        END_METHOD

        METHOD PUBLIC IsSending : BOOL
            IsSending := Busy;
        END_METHOD

        METHOD PUBLIC SendsDone : UDINT
            SendsDone := Done;
        END_METHOD

        METHOD PUBLIC SendFailed : BOOL
            SendFailed := Failed;
        END_METHOD

        METHOD PUBLIC QueueSend
            VAR_INPUT
                dataLength : UDINT;
            END_VAR
            VAR_IN_OUT
                data : ARRAY[*] OF BYTE;
            END_VAR
            Queued := Queued + UDINT#1;
            LastLength := dataLength;
            IF LastLength > CAPACITY THEN
                LastLength := CAPACITY;
            END_IF;
            CopyBytes(source := data, dest := LastFrame, srcOffset := UDINT#0, dstOffset := UDINT#0,
                      count := LastLength);
        END_METHOD

        /// The queued frame went out.
        METHOD PUBLIC CompleteSend
            Done := Done + UDINT#1;
            Busy := FALSE;
        END_METHOD
    END_CLASS

END_NAMESPACE
