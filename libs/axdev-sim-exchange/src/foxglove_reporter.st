USING System.Serialization; // Deserialize (the field count in a values record)
USING AxDev.Communication;     // ITransport, RecordWriter, SoloSendState (library axdev-communication)
USING AxDev.Types;             // Status

// Sends a RecordWriter's records to plc_foxglove_bridge.py (conveyor
// simulator repo), which turns them into JSON messages on Foxglove, on
// /plc/json/<topic>:
//
//   python plc_foxglove_bridge.py test_config.json --listen 0.0.0.0:5002
//
// Over a connection of its own (an ITransport: a TcpClient the caller
// configures and runs), per connection (connect or reconnect): the field
// list once (RECORD_SCHEMA), waiting until it has gone out, then the values
// every period (RECORD_VALUES). A record with another number of fields than
// the list sent gets the list sent again.
//
//   bridge.Configure(remoteAddress := ..., remotePort := UINT#5002, connectionID := WORD#4, ...);
//   bridge.Run();                       // the TcpClient, every scan
//   reporter.Configure(transport := bridge, sendPeriod := T#100MS);
//   reporter.Run();                     // every scan
//   IF reporter.Due THEN
//       rec.Begin(topic := 'stations', withFieldList := reporter.FieldListDue);
//       rec.AddBool('link_ok', linkOk);  ...
//       IF rec.Finish() THEN
//           reporter.Send(fieldList := rec.Schema, fieldListLength := rec.SchemaLength,
//                         values := rec.Values, valuesLength := rec.ValuesLength);
//       END_IF;
//   END_IF;
//
// The MagicFrameCodec framing is the bridge's too (same as the simulator's).
NAMESPACE AxDev.SimExchange

CLASS FINAL FoxgloveReporter
    VAR CONSTANT PUBLIC
        FRAME_TYPE_RECORD_SCHEMA : BYTE := BYTE#16#0A;  // tcp_framed_transport.FrameType.RECORD_SCHEMA
        FRAME_TYPE_RECORD_VALUES : BYTE := BYTE#16#0B;  // tcp_framed_transport.FrameType.RECORD_VALUES
    END_VAR

    VAR PUBLIC
        IsConnected : BOOL := FALSE;
        Due : BOOL := FALSE;                    // this scan: write a record and Send() it
        FieldListDue : BOOL := TRUE;            // ... with its field list
        SentCount : UDINT := UDINT#0;           // frames sent to the bridge
        DroppedCount : UDINT := UDINT#0;        // too long for a frame
    END_VAR

    VAR PRIVATE
        _link : ITransport;                     // the connection (Configure)
        configured : BOOL := FALSE;
        codec : MagicFrameCodec;
        period : TIME := T#100MS;
        dueTimer : IEC.TON;
        state : SoloSendState := SoloSendState#ToSend;  // the field list's; Sent: values
        listSendDone : UDINT;
        listFieldCount : UINT;
        fieldCount : UINT;
        offset : UDINT;
    END_VAR

    /// The connection to the bridge (the PC running plc_foxglove_bridge.py,
    /// its --listen port) and how often a record goes out. Once: Ok, Busy
    /// when already configured, Invalid for a NULL transport.
    METHOD PUBLIC Configure : Status
        VAR_INPUT
            transport : ITransport;
            sendPeriod : TIME := T#100MS;
        END_VAR
        IF configured THEN
            Configure := Status#Busy;
        ELSIF transport = NULL THEN
            Configure := Status#Invalid;
        ELSE
            _link := transport;
            period := sendPeriod;
            configured := TRUE;
            Configure := Status#Ok;
        END_IF;
    END_METHOD

    /// Every scan: the connection, the field list's progress, and Due once
    /// per period while connected.
    METHOD PUBLIC Run
        IF NOT configured THEN
            RETURN;
        END_IF;
        IsConnected := _link.Connected();
        IF NOT IsConnected THEN
            state := SoloSendState#ToSend;      // a new connection gets the field list first
        ELSIF state = SoloSendState#Sending THEN
            IF _link.SendsDone() <> listSendDone THEN
                state := SoloSendState#Sent;
            ELSIF _link.SendFailed() THEN
                state := SoloSendState#ToSend;
            END_IF;
        END_IF;
        FieldListDue := state = SoloSendState#ToSend;
        dueTimer(IN := IsConnected AND NOT dueTimer.Q, PT := period);
        Due := dueTimer.Q;
        SentCount := _link.SendsDone();
    END_METHOD

    /// A RecordWriter's output: the field list while it is due (the values
    /// of that pass are not sent), then the values.
    METHOD PUBLIC Send
        VAR_IN_OUT
            fieldList : ARRAY[*] OF BYTE;
            values : ARRAY[*] OF BYTE;
        END_VAR
        VAR_INPUT
            fieldListLength : UDINT;
            valuesLength : UDINT;
        END_VAR

        IF NOT configured THEN
            RETURN;
        END_IF;
        CASE state OF
        SoloSendState#ToSend:
            // Alone in the send mailbox until it has gone out: nothing in
            // flight now, so the next completed send is this frame.
            IF fieldListLength = UDINT#0 OR _link.IsSending() THEN
                RETURN;
            END_IF;
            offset := Deserialize(UDINT#1, fieldList, listFieldCount, Endianness#Little);
            codec.SendFrameType := FRAME_TYPE_RECORD_SCHEMA;
            codec.Pack(payload := fieldList, payloadLength := fieldListLength);
            IF codec.PackedLength = UDINT#0 THEN
                DroppedCount := DroppedCount + UDINT#1;
                RETURN;
            END_IF;
            _link.QueueSend(dataLength := codec.PackedLength, data := codec.PackedBuffer);
            listSendDone := _link.SendsDone();
            state := SoloSendState#Sending;
        SoloSendState#Sending:
            ;                                   // waiting for it to go out (Run)
        SoloSendState#Sent:
            offset := Deserialize(UDINT#1, values, fieldCount, Endianness#Little);
            IF fieldCount <> listFieldCount THEN
                state := SoloSendState#ToSend;  // other fields than listed: list them again
                RETURN;
            END_IF;
            codec.SendFrameType := FRAME_TYPE_RECORD_VALUES;
            codec.Pack(payload := values, payloadLength := valuesLength);
            IF codec.PackedLength = UDINT#0 THEN
                DroppedCount := DroppedCount + UDINT#1;
                RETURN;
            END_IF;
            _link.QueueSend(dataLength := codec.PackedLength, data := codec.PackedBuffer);
        END_CASE;
    END_METHOD
END_CLASS

END_NAMESPACE
