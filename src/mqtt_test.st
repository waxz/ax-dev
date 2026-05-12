// =============================================================================
// MQTT Connection Demo for SIMATIC AX
// Target: PLC SIM Advanced (local machine broker via Mosquitto)
// Library: @ax/simatic-communication v11.x
//
// PURPOSE:
//   Easy-to-read connection status in Watch Table / Online view:
//     StatusCode        - raw UINT from mqtt.GetStatus()
//     StatusText        - human-readable WSTRING (watch this!)
//     IsConnected       - TRUE when fully connected and ready
//     PublishCount      - increments every successful publish
//     LastErrorCode     - set whenever an error is observed
// =============================================================================

USING Siemens.Simatic.Communication.OUC;
USING Siemens.Simatic.Communication.OpenUser;
USING Siemens.Simatic.Communication.MQTT;
USING Siemens.Simatic.Communication.Util;
USING System.Strings;

// ---------------------------------------------------------------------------
// CONFIGURATION
// Task: 500 ms cycle is fine for MQTT; reduce to 100 ms if you want snappier
// reconnect. Priority 16 is standard for communication tasks.
// ---------------------------------------------------------------------------


CLASS LatestMessageSink IMPLEMENTS ITopicReceiveSink
    VAR CONSTANT
        BUFFLENGTH : UINT := UINT#16#1000;
    END_VAR

    VAR PUBLIC
        LastMsgId : INT;        // the ID can be used to check whether a new message has arrived. You just remember the last message that was processed. 
        MessageLen : UDINT;
        MessageTooLarge : BOOL;
        MessageReady : BOOL := TRUE;
        MessageBuffer : ARRAY[0..BUFFLENGTH - UINT#1] OF BYTE;
        LastTopic : WSTRING;
    END_VAR

    METHOD PUBLIC ReceiveMessage
        VAR_INPUT
            topic : WSTRING;
            dataOffset : UDINT;
            dataLength : UDINT;
            complete   : BOOL;      // all parts of a message are received
        END_VAR
        VAR_IN_OUT
            data : ARRAY [*] OF BYTE;
        END_VAR
        VAR_TEMP
            I, J : UDINT;
        END_VAR

        IF (MessageReady) THEN
            // a new message is being retrieved
            MessageLen := UDINT#0;
            MessageTooLarge := FALSE;
            MessageReady := FALSE;
            LastMsgId := LastMsgId + 1;
            LastTopic := topic;
        END_IF;

        J := dataOffset;
        FOR I := MessageLen TO THIS.Min(dataLength + MessageLen, BUFFLENGTH - UINT#1) DO
            MessageBuffer[i] := data[J];
            J := J + UDINT#1;
        END_FOR;

        MessageLen := MessageLen + dataLength;
        MessageTooLarge := MessageLen > BUFFLENGTH;

        IF (complete) THEN
            MessageReady := TRUE;
        END_IF;
    END_METHOD

    METHOD PRIVATE Min : UDINT
        VAR_INPUT x, y : UDINT; END_VAR
        IF (x < y) THEN
            MIN := x;
        ELSE
            MIN := y;
        END_IF;
    END_METHOD
END_CLASS

CONFIGURATION MqttDemoConfig
    TASK CommTask(Interval := T#2ms, Priority := 16);
    PROGRAM MainProg WITH CommTask: MqttDemoProgram;

    VAR_GLOBAL
        // --- Status flags (watch these in a Watch Table) ---
        StatusCode      : UINT  := UINT#0;          // Raw CommunicationStatus value
        StatusText      : WSTRING := "Not started"; // Human-readable state
        IsConnected     : BOOL  := FALSE;           // TRUE = ready to publish/subscribe
        PublishCount    : UDINT := UDINT#0;         // How many messages sent successfully
        SubscribeCount    : UDINT := UDINT#0;         // How many messages sent successfully

        ReceiveSink : LatestMessageSink;
        ReceiveSinkMessageText: WSTRING := "";
        ReceiveSinkMessageId : INT := 0;





        LastErrorCode   : UINT  := UINT#0;          // Non-zero on error

        // --- Control inputs (set from Watch Table to control behaviour) ---
        ForceDisconnect : BOOL  := FALSE;           // Rising edge: call Disconnect()
        ForceReconnect  : BOOL  := FALSE;           // Rising edge: call Connect() again
    END_VAR
END_CONFIGURATION

// ---------------------------------------------------------------------------
// MAIN PROGRAM
// ---------------------------------------------------------------------------
PROGRAM MqttDemoProgram
    VAR_EXTERNAL
        StatusCode      : UINT;
        StatusText      : WSTRING;
        IsConnected     : BOOL;
        PublishCount    : UDINT;
        SubscribeCount  : UDINT;
        LastErrorCode   : UINT;
        ForceDisconnect : BOOL;
        ForceReconnect  : BOOL;
        ReceiveSink: LatestMessageSink;
        ReceiveSinkMessageText: WSTRING;
        ReceiveSinkMessageId : INT;

    END_VAR

    VAR
        // ---- Network objects ----
        //
        // IMPORTANT FOR PLCSIM ADVANCED + LOCAL BROKER:
        //   - The broker IP must be the IP of your Windows PC NIC that
        //     PLC SIM Advanced uses for PROFINET simulation.
        //   - Default Mosquitto port is 1883 (no TLS).
        //   - Change only the four bytes below; everything else adapts.
        //
        brokerIp   : Siemens.Simatic.Communication.IPConfiguration.IPv4
                        := [byte#192, byte#168, byte#10, byte#11];  // <-- YOUR PC IP

        connection : Ip4AddressConnection;
        mqtt       : MQTTClient;
        // sink       : IgnoreSink;               // We only publish, no subscribe needed

        science, health, otherNews : LatestMessageSink;
        sink : TopicFilterSink;
        scienceMessage : Array[0..UDINT#255] OF BYTE; 


        // ---- Publish buffer ----
        pubBuffer  : Array[0..UDINT#255] OF BYTE;   // 256 bytes is plenty for a status msg
        pubOffset  : UDINT := UDINT#0;
        pubLen     : UDINT := UDINT#0;

        // ---- Publish state machine ----
        pubReady   : BOOL := FALSE;    // A message has been prepared and is waiting to send
        pubBusy    : BOOL := FALSE;    // mqtt.Publish() is in progress (multi-cycle)
        pubError   : BOOL := FALSE;    // Publish returned error
        pubDone    : BOOL := FALSE;    // Publish completed successfully

        // ---- Edge detection for control inputs ----
        prevDisconnect : BOOL := FALSE;
        prevReconnect  : BOOL := FALSE;
        subscribed : BOOL := FALSE;

        publishTimer   : IEC.TON;
        publishInterval : TIME := T#5S;   // ← change to whatever interval you want

        // ---- Internal state ----
        configured     : BOOL := FALSE;   // Setup() has been called at least once
    END_VAR

    VAR_TEMP
        currentStatus : UINT;
        connected     : BOOL;
        msgText       : WSTRING;
        charOffset    : DINT;
        t_pubError: BOOL;
        CRC : WORD;
        TempWCharArray  : ARRAY[0..4096] OF WCHAR;
        i : INT;
        lb, ub: UDINT;
        message_id : INT;
        message_len : INT;



    END_VAR

    // =========================================================================
    // STEP 1 – Configure connection on first scan (or after reset)
    // =========================================================================
    IF NOT configured THEN
        ConfigureConnection(connection, mqtt, sink, brokerIp);



        sink.Configure(true);
        sink.RegisterFilterWithSink(sink := science, filter := "/news/science/#");
        sink.RegisterFilterWithSink(sink := health, filter := "/news/health/#");
        sink.RegisterFilterWithSink(sink := otherNews, filter := "/news/#");
        
        sink.RegisterFilterWithSink(sink := ReceiveSink, filter := "/plcsim/input");


        // you may subscribe at any time
        // mqtt.Subscribe(topic := "/news/#");
        // mqtt.Subscribe(topic := "/plcsim/input");

        mqtt.Connect();        // Kick off the connect sequence
        configured := TRUE;
    END_IF;





    // =========================================================================
    // STEP 2 – Handle ForceDisconnect (rising edge)
    // =========================================================================
    IF ForceDisconnect AND NOT prevDisconnect THEN
        mqtt.Disconnect();
    END_IF;
    prevDisconnect := ForceDisconnect;

    // =========================================================================
    // STEP 3 – Handle ForceReconnect (rising edge)
    // =========================================================================
    IF ForceReconnect AND NOT prevReconnect THEN
        mqtt.Connect();
    END_IF;
    prevReconnect := ForceReconnect;

    // =========================================================================
    // STEP 4 – Mandatory cyclic receive (processes incoming CONNACK, PUBACK, etc.)
    // =========================================================================
    mqtt.CyclicReceive();

    // the method returns a true as soon as a new message has been received

    // science.ReceiveMessage();
    if ReceiveSink.MessageReady then

        message_id := ReceiveSink.LastMsgId;

        message_len := TO_INT(ReceiveSink.MessageLen);
        if message_len > 0 and message_id <> ReceiveSinkMessageId  then;
            SubscribeCount := SubscribeCount + UDINT#1;
            

            // 1. Structural conversion from Byte array memory space to WChar array memory space
            FOR i := 0 TO message_len DO
                TempWCharArray[i] :=  TO_WCHAR(TO_WORD(ReceiveSink.MessageBuffer[i]));
            END_FOR;
            TempWCharArray[message_len] := WCHAR#0;

            // 2. Utilize AX System String libraries to stringify the array natively
            ToWString(value := TempWCharArray, result  =>ReceiveSinkMessageText );
        END_IF;
        ReceiveSinkMessageId:= message_id;
        ;
    END_IF;

   


    // =========================================================================
    // STEP 5 – Read and decode status
    // =========================================================================
    currentStatus := mqtt.GetStatus();
    StatusCode    := currentStatus;
    connected     := (currentStatus = CommunicationStatus#Connected);
    IsConnected   := connected;

        // In cyclic code, after Step 5 status check:
    IF connected AND NOT subscribed THEN
        mqtt.Subscribe(topic := "/news/#");
        mqtt.Subscribe(topic := "/plcsim/input");
        subscribed := TRUE;
    END_IF;

    // Reset subscribed on disconnect so it re-subscribes after reconnect:
    IF NOT connected THEN
        subscribed := FALSE;
    END_IF;




    CASE currentStatus OF
        CommunicationStatus#NotActive:
            StatusText := "NOT ACTIVE – call Configure+Connect";
        CommunicationStatus#Configured:
            StatusText := "CONFIGURED – waiting for Connect()";
        CommunicationStatus#Connecting:
            StatusText := "CONNECTING – broker handshake in progress…";
        CommunicationStatus#Connected:
            StatusText := "CONNECTED  – OK, publishing";
        CommunicationStatus#Disconnecting:
            StatusText := "DISCONNECTING…";
            LastErrorCode := mqtt.GetErrorCode();
        CommunicationStatus#Disconnected:
            StatusText := "DISCONNECTED (AutoReconnect will retry)";
            LastErrorCode := mqtt.GetErrorCode();
        ELSE
            StatusText := "UNKNOWN STATUS";
    END_CASE;

    // =========================================================================
    // STEP 6 – Prepare a new publish message when connected and idle
    // =========================================================================
    IF connected AND NOT pubReady AND NOT pubBusy THEN
        // Build a compact JSON status payload, e.g.:
        //   {"status":"OK","count":42}
        msgText := WSTRING#'{"status":"OK","count":';
        AppendUdint(msgText, PublishCount + UDINT#1);
        msgText := CONCAT(msgText, WSTRING#'}');

        charOffset := DINT#0;
        WriteToBufferAsUtf8(msgText, pubBuffer, charOffset, WriteOption#noLength, UINT#0);
        pubLen    := TO_UDINT(charOffset);
        pubOffset := UDINT#0;
        pubReady  := TRUE;
    END_IF;

    // =========================================================================
    // STEP 7 – Execute publish (may take multiple cycles for large payloads)
    // =========================================================================
    //AND NOT pubReady AND NOT pubBusy
    publishTimer(IN := connected and not publishTimer.Q,
             PT := publishInterval);

    if connected and publishTimer.Q THEN
        
        pubReady := FALSE;
        mqtt.Publish(
            data        := pubBuffer,
            dataOffset  := pubOffset,
            dataLength  := pubLen,
            topic       := "/plcsim/status",
            qos         := QualityOfService#NoAck,  // QoS 0 – fire and forget
            error       => pubError,
            done        => pubDone
        );
        pubBusy := NOT (pubDone OR pubError);

        IF pubDone THEN
            PublishCount := PublishCount + UDINT#1;
        END_IF;
    END_IF;

    // =========================================================================
    // STEP 8 – Mandatory cyclic send (flushes outgoing TCP buffers)
    // =========================================================================
    mqtt.CyclicSend();
END_PROGRAM

// ---------------------------------------------------------------------------
// ConfigureConnection – called once to set up the connection and MQTT client
// ---------------------------------------------------------------------------
FUNCTION ConfigureConnection
    VAR_IN_OUT
        connection : Ip4AddressConnection;
        mqtt       : MQTTClient;
    END_VAR
    VAR_INPUT
        sink   : ITopicReceiveSink;
        ip     : Siemens.Simatic.Communication.IPConfiguration.IPv4;
    END_VAR

    // Local port must be unique per connection on this PLC.
    // Port 2001 is arbitrary – just avoid conflicts with other connections.
    connection.ConfigureLocal(connectionID := WORD#1, port := UINT#2001);

    // Remote = your Mosquitto broker (PC IP, standard MQTT port 1883)
    connection.ConfigureRemote(ip := ip, port := UINT#1883);

    // AutoReconnect lets the stack re-establish TCP + MQTT automatically
    // if the broker restarts or the network hiccups.
    connection.AutoReconnect := TRUE;
    // connection.Configure();

    // Wire everything together.  clientId must be unique on the broker.
    mqtt.Configure(
        connection := connection,
        sink       := sink,
        clientId   := "PLCSIM-MqttDemo",
        keepAlive := TIME#120S
    );
END_FUNCTION

// ---------------------------------------------------------------------------
// AppendUdint – appends a UDINT value as decimal digits to a WSTRING
// (poor-man's UDINT-to-string since TO_WSTRING may not be available)
// ---------------------------------------------------------------------------
FUNCTION AppendUdint
    VAR_IN_OUT
        s : WSTRING;
    END_VAR
    VAR_INPUT
        value : UDINT;
    END_VAR
    VAR_TEMP
        digits : Array[0..9] OF WCHAR;
        n      : INT := INT#0;
        v      : UDINT;
        i      : INT;
    END_VAR

    v := value;
    IF v = UDINT#0 THEN
        s := CONCAT(s, WSTRING#'0');
        RETURN;
    END_IF;

    // Extract digits in reverse
    WHILE v > UDINT#0 DO
        digits[n] := TO_WCHAR(TO_WORD((v MOD UDINT#10) + UDINT#16#30));
        v := v / UDINT#10;
        n := n + INT#1;
    END_WHILE;

    // Append in forward order
    i := n - INT#1;
    WHILE i >= INT#0 DO
        s := CONCAT(s, digits[i]);
        i := i - INT#1;
    END_WHILE;
END_FUNCTION

// ---------------------------------------------------------------------------
// IgnoreSink – required by MQTTClient.Configure() even if not subscribing.
// Just discard any incoming message.
// ---------------------------------------------------------------------------
CLASS IgnoreSink IMPLEMENTS ITopicReceiveSink
    METHOD PUBLIC ReceiveMessage
        VAR_INPUT
            topic      : WSTRING;
            dataOffset : UDINT;
            dataLength : UDINT;
            complete   : BOOL;
        END_VAR
        VAR_IN_OUT
            data : ARRAY [*] OF BYTE;
        END_VAR
        ;   // intentionally empty
    END_METHOD
END_CLASS