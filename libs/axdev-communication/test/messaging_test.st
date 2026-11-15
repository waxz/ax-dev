USING AxUnit.Assert;
USING AxDev.Types;
USING AxDev.Communication;

NAMESPACE AxDev.Communication.Tests

    // A handler that remembers what it got, and fails when told.
    CLASS FINAL RecordingHandler IMPLEMENTS IMessageHandler
        VAR PUBLIC
            Calls : INT := INT#0;
            LastType : BYTE;
            LastLength : UDINT;
            FirstByte : BYTE;
            Fail : BOOL := FALSE;
        END_VAR

        METHOD PUBLIC Handle : Status
            VAR_INPUT
                messageType : BYTE;
                length : UDINT;
            END_VAR
            VAR_IN_OUT
                payload : ARRAY[*] OF BYTE;
            END_VAR
            Calls := Calls + INT#1;
            LastType := messageType;
            LastLength := length;
            FirstByte := payload[LOWER_BOUND(payload, 1)];
            IF Fail THEN
                Handle := Status#Fault;
            ELSE
                Handle := Status#Ok;
            END_IF;
        END_METHOD
    END_CLASS

    {TestFixture}
    CLASS MessagingTest
        VAR
            router : MessageRouter;                 // router_dispatches_by_type only
            io : RecordingHandler;
            other : RecordingHandler;
            none : IMessageHandler;                 // never assigned: NULL
            dog : LinkWatchdog;                     // watchdog_needs_messages only
            st : Status;
        END_VAR

        // Each type to its handler; no handler: counted, NotFound; a
        // handler's failure: counted; a type once.
        {Test}
        METHOD PUBLIC router_dispatches_by_type
            VAR_TEMP
                frame : ARRAY[3..6] OF BYTE := [BYTE#16#11, BYTE#16#22, BYTE#16#33, BYTE#16#44];
            END_VAR
            Equal(actual := router.Register(messageType := BYTE#1, handler := io) = Status#Ok, expected := TRUE);
            Equal(actual := router.Register(messageType := BYTE#7, handler := other) = Status#Ok, expected := TRUE);
            Equal(actual := router.Register(messageType := BYTE#1, handler := other) = Status#Duplicate, expected := TRUE);
            Equal(actual := router.Register(messageType := BYTE#2, handler := none) = Status#Invalid, expected := TRUE);
            Equal(actual := router.Rejected, expected := UDINT#2);
            Equal(actual := router.Count(), expected := INT#2);

            st := router.Dispatch(messageType := BYTE#1, length := UDINT#4, payload := frame);
            Equal(actual := io.Calls, expected := INT#1);
            Equal(actual := io.LastLength, expected := UDINT#4);
            Equal(actual := io.FirstByte, expected := BYTE#16#11);
            Equal(actual := other.Calls, expected := INT#0);
            Equal(actual := router.Dispatch(messageType := BYTE#9, length := UDINT#4, payload := frame) = Status#NotFound,
                  expected := TRUE);
            Equal(actual := router.Unrouted, expected := UDINT#1);
            other.Fail := TRUE;
            Equal(actual := router.Dispatch(messageType := BYTE#7, length := UDINT#4, payload := frame) = Status#Fault,
                  expected := TRUE);
            Equal(actual := router.Failed, expected := UDINT#1);
            Equal(actual := router.Routed, expected := UDINT#1);

            Equal(actual := router.Unregister(BYTE#1) = Status#Ok, expected := TRUE);
            Equal(actual := router.Unregister(BYTE#1) = Status#NotFound, expected := TRUE);
            Equal(actual := router.Register(messageType := BYTE#1, handler := other) = Status#Ok, expected := TRUE);
        END_METHOD

        // Ok while connected and messages keep coming (1 s timeout); a gap,
        // or a disconnect, drops it; a new connection needs a message first.
        {Test}
        METHOD PUBLIC watchdog_needs_messages
            Equal(actual := dog.Configure(limit_ns := LINT#0) = Status#Invalid, expected := TRUE);
            Equal(actual := dog.Update(connected := TRUE, received := FALSE, now_ns := LINT#0), expected := FALSE);
            Equal(actual := dog.Update(connected := TRUE, received := TRUE, now_ns := LINT#100), expected := TRUE);
            Equal(actual := dog.Update(connected := TRUE, received := FALSE, now_ns := LINT#1000000100), expected := TRUE);
            Equal(actual := dog.Update(connected := TRUE, received := FALSE, now_ns := LINT#1000000101), expected := FALSE);
            Equal(actual := dog.Drops, expected := UDINT#1);
            Equal(actual := dog.Update(connected := TRUE, received := TRUE, now_ns := LINT#2000000000), expected := TRUE);
            Equal(actual := dog.Update(connected := FALSE, received := FALSE, now_ns := LINT#2000000001), expected := FALSE);
            Equal(actual := dog.Drops, expected := UDINT#2);
            Equal(actual := dog.Update(connected := TRUE, received := FALSE, now_ns := LINT#2000000002), expected := FALSE);
            Equal(actual := dog.Messages, expected := UDINT#2);
        END_METHOD
    END_CLASS

    // CopyBytes: offsets from each lower bound; what doesn't fit is not
    // copied, with CopyArray's error.
    {TestFixture}
    CLASS CopyBytesTest
        {Test}
        METHOD PUBLIC copies_between_arrays
            VAR_TEMP
                source : ARRAY[5..9] OF BYTE := [BYTE#1, BYTE#2, BYTE#3, BYTE#4, BYTE#5];
                dest : ARRAY[0..4] OF BYTE;
                status : WORD;
            END_VAR
            status := CopyBytes(source := source, dest := dest, srcOffset := UDINT#1, dstOffset := UDINT#2, count := UDINT#2);
            Equal(actual := status, expected := WORD#16#0000);
            Equal(actual := dest[2], expected := BYTE#2);
            Equal(actual := dest[3], expected := BYTE#3);
            status := CopyBytes(source := source, dest := dest, srcOffset := UDINT#0, dstOffset := UDINT#4, count := UDINT#2);
            Equal(actual := status <> WORD#16#0000, expected := TRUE);                // 2 bytes at offset 4 of 5
            Equal(actual := dest[4], expected := BYTE#0);
            Equal(actual := CopyBytes(source := source, dest := dest, srcOffset := UDINT#0, dstOffset := UDINT#0,
                                      count := UDINT#0), expected := WORD#16#0000);
        END_METHOD
    END_CLASS

    // LatestMessageSink: chunks are appended; an offset or length past the
    // data is clipped and counted, never read.
    {TestFixture}
    CLASS LatestMessageSinkTest
        VAR
            sink : LatestMessageSink;               // chunks_and_bad_offsets only
            fresh : LatestMessageSink;              // nothing_is_ready_before_a_message only
        END_VAR

        {Test}
        METHOD PUBLIC nothing_is_ready_before_a_message
            Equal(actual := fresh.MessageReady, expected := FALSE);
            Equal(actual := fresh.LastMsgId, expected := UDINT#0);
        END_METHOD

        {Test}
        METHOD PUBLIC chunks_and_bad_offsets
            VAR_TEMP
                data : ARRAY[0..3] OF BYTE := [BYTE#16#A1, BYTE#16#A2, BYTE#16#A3, BYTE#16#A4];
            END_VAR
            sink.ReceiveMessage(topic := "t", dataOffset := UDINT#0, dataLength := UDINT#2, complete := FALSE, data := data);
            sink.ReceiveMessage(topic := "t", dataOffset := UDINT#2, dataLength := UDINT#2, complete := TRUE, data := data);
            Equal(actual := sink.MessageReady, expected := TRUE);
            Equal(actual := sink.MessageLen, expected := UDINT#4);
            Equal(actual := sink.MessageBuffer[3], expected := BYTE#16#A4);
            Equal(actual := sink.BadChunkCount, expected := UDINT#0);
            // the next message: 3 bytes from offset 2 of 4, then an offset past the end
            sink.ReceiveMessage(topic := "t", dataOffset := UDINT#2, dataLength := UDINT#3, complete := FALSE, data := data);
            Equal(actual := sink.BadChunkCount, expected := UDINT#1);
            Equal(actual := sink.MessageLen, expected := UDINT#2);                 // what is stored, not what was claimed
            Equal(actual := sink.MessageReady, expected := FALSE);                 // a new message in progress
            Equal(actual := sink.MessageBuffer[0], expected := BYTE#16#A3);
            Equal(actual := sink.MessageBuffer[1], expected := BYTE#16#A4);
            sink.ReceiveMessage(topic := "t", dataOffset := UDINT#9, dataLength := UDINT#1, complete := TRUE, data := data);
            Equal(actual := sink.BadChunkCount, expected := UDINT#2);
        END_METHOD
    END_CLASS

    // TcpClient.Configure refuses nonsense and keeps its first settings
    // (no OUC block is involved: nothing connects in this test).
    {TestFixture}
    CLASS TcpClientConfigureTest
        VAR
            client : TcpClient;
            peer : Siemens.Simatic.Communication.IPConfiguration.IPv4 := [BYTE#127, BYTE#0, BYTE#0, BYTE#1];
            sender : TcpClient;                     // an_empty_frame_is_refused only
        END_VAR

        {Test}
        METHOD PUBLIC configure_validates_once
            Equal(actual := client.Configure(remoteAddress := peer, remotePort := UINT#0) = Status#Invalid, expected := TRUE);
            Equal(actual := client.IsConfigured, expected := FALSE);
            Equal(actual := client.Configure(remoteAddress := peer, remotePort := UINT#5001, connectionID := WORD#0)
                  = Status#Invalid, expected := TRUE);
            Equal(actual := client.Configure(remoteAddress := peer, remotePort := UINT#5001) = Status#Ok, expected := TRUE);
            Equal(actual := client.Configure(remoteAddress := peer, remotePort := UINT#6000) = Status#Busy, expected := TRUE);
        END_METHOD

        // An empty frame (a codec refused to pack it) is refused, counted.
        {Test}
        METHOD PUBLIC an_empty_frame_is_refused
            VAR_TEMP
                frame : ARRAY[0..3] OF BYTE;
            END_VAR
            sender.QueueSend(dataLength := UDINT#0, data := frame);
            Equal(actual := sender.DroppedSendCount, expected := UDINT#1);
        END_METHOD
    END_CLASS

END_NAMESPACE
