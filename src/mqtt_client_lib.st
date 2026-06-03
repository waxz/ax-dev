USING Siemens.Simatic.Communication.OUC;
USING Siemens.Simatic.Communication.OpenUser;
USING Siemens.Simatic.Communication.MQTT;

FUNCTION BlockMove
    VAR_IN_OUT
        source : ARRAY[*] OF BYTE;
        dest : ARRAY[*] OF BYTE;
    END_VAR
    VAR_INPUT
        srcOffset : UDINT;
        dstOffset : UDINT;
        count : UDINT;
    END_VAR
    VAR_TEMP
        I : UDINT;
        srcIdx : DINT;
        dstIdx : DINT;
    END_VAR

    srcIdx := LOWER_BOUND(source, 1) + TO_DINT(srcOffset);
    dstIdx := LOWER_BOUND(dest, 1) + TO_DINT(dstOffset);

    FOR I := UDINT#0 TO count - UDINT#1 DO
        dest[dstIdx] := source[srcIdx];
        srcIdx := srcIdx + DINT#1;
        dstIdx := dstIdx + DINT#1;
    END_FOR;
END_FUNCTION

CLASS LatestMessageSink IMPLEMENTS ITopicReceiveSink
    VAR CONSTANT
        BUFFLENGTH : UINT := UINT#16#1000;
    END_VAR

    VAR PUBLIC
        LastMsgId : INT;
        MessageLen : UDINT;
        MessageTooLarge : BOOL;
        MessageReady : BOOL := TRUE;
        MessageBuffer : ARRAY[0..BUFFLENGTH - UINT#1] OF BYTE;
        LastTopic : WSTRING;
    END_VAR

    METHOD PUBLIC NewMessage:BOOL

        VAR_OUTPUT
        END_VAR
        NewMessage:=FALSE;
        
    END_METHOD
    METHOD PUBLIC ReceiveMessage
        VAR_INPUT
            topic : WSTRING;
            dataOffset : UDINT;
            dataLength : UDINT;
            complete : BOOL;
        END_VAR
        VAR_IN_OUT
            data : ARRAY[*] OF BYTE;
        END_VAR
        VAR_TEMP
            actualLength : UDINT;
            availableSpace : UDINT;
        END_VAR

        IF MessageReady THEN
            MessageLen := UDINT#0;
            MessageTooLarge := FALSE;
            MessageReady := FALSE;
            LastMsgId := LastMsgId + 1;
            LastTopic := topic;
        END_IF;

        IF MessageLen < TO_UDINT(BUFFLENGTH) THEN
            availableSpace := TO_UDINT(BUFFLENGTH) - MessageLen;
        ELSE
            availableSpace := UDINT#0;
        END_IF;
        actualLength := THIS.Min(dataLength, availableSpace);

        IF actualLength > UDINT#0 THEN
            BlockMove(
                source := data,
                dest := MessageBuffer,
                srcOffset := dataOffset,
                dstOffset := MessageLen,
                count := actualLength
            );
        END_IF;

        MessageLen := MessageLen + dataLength;
        MessageTooLarge := (MessageLen > TO_UDINT(BUFFLENGTH));

        IF complete THEN
            MessageReady := TRUE;
        END_IF;
    END_METHOD

    METHOD PRIVATE Min : UDINT
        VAR_INPUT
            x : UDINT;
            y : UDINT;
        END_VAR

        IF x < y THEN
            Min := x;
        ELSE
            Min := y;
        END_IF;
    END_METHOD
END_CLASS



CLASS ReusableMqttClient
    VAR CONSTANT
        MAX_PUBLISH_LENGTH : UINT := UINT#256;
        MAX_SUBSCRIBE_TOPIC : UINT := UINT#7;
    END_VAR

    VAR PUBLIC
        StatusCode : UINT := UINT#0;
        StatusText : WSTRING := "Not started";
        IsConnected : BOOL := FALSE;
        LastErrorCode : UINT := UINT#0;
        PublishCount : UDINT := UDINT#0;
        DroppedPublishCount : UDINT := UDINT#0;
        QueueAccepted : BOOL := FALSE;
        PublishBusy : BOOL := FALSE;
        PublishError : BOOL := FALSE;
        PublishDone : BOOL := FALSE;
        Subscribed : BOOL := FALSE;
        SubscribeError : BOOL := FALSE;

        //In SIMATIC AX, string and wide-string (WSTRING) variables automatically default to an empty string ("") upon startup if no explicit initialization assignment is declared. You can cleanly drop the assignment operator entirely

        SubscribTopicList : ARRAY[0..MAX_SUBSCRIBE_TOPIC] of WSTRING;
        SubscribTopicPending : ARRAY[0..MAX_SUBSCRIBE_TOPIC] of BOOL;
        SubscribTopicListLen : UINT := UINT#0;
    END_VAR

    VAR PRIVATE
        connection : Ip4AddressConnection;
        mqtt : MQTTClient;
        topicSink : TopicFilterSink;
        configured : BOOL := FALSE;
        connectStarted : BOOL := FALSE;
        prevDisconnect : BOOL := FALSE;
        prevReconnect : BOOL := FALSE;
        subscribeTopic : WSTRING := "";
        publishTopic : WSTRING := "";
        publishBuffer : ARRAY[0..MAX_PUBLISH_LENGTH - UINT#1] OF BYTE;
        publishLen : UDINT := UDINT#0;
        publishOffset : UDINT := UDINT#0;
        publishReady : BOOL := FALSE;
    END_VAR


    METHOD PUBLIC Subscribe

        VAR_INPUT
            receiveTopic : WSTRING;
            receiveSink : ITopicReceiveSink;
        END_VAR
        VAR_TEMP
            topicIndex : UINT;
        END_VAR

            topicIndex := SubscribTopicListLen;

            topicSink.RegisterFilterWithSink(sink := receiveSink, filter := receiveTopic);
            SubscribTopicList[topicIndex] := receiveTopic;
            SubscribTopicPending[topicIndex] := TRUE;

            IF configured THEN
                mqtt.Subscribe(topic := receiveTopic, error => SubscribeError);
                SubscribTopicPending[topicIndex] := SubscribeError;
            END_IF;

            IF SubscribTopicListLen >= MAX_SUBSCRIBE_TOPIC THEN
                SubscribTopicListLen := UINT#0;
            ELSE
                SubscribTopicListLen := SubscribTopicListLen + UINT#1;
            END_IF;
            Subscribed := NOT SubscribeError;

        END_METHOD

    METHOD PUBLIC Configure
        VAR_INPUT
            brokerIp : Siemens.Simatic.Communication.IPConfiguration.IPv4;
            // receiveTopic : WSTRING;
            // receiveSink : ITopicReceiveSink;
            clientId : WSTRING;
            keepAlive : TIME := TIME#120S;
        END_VAR

        VAR_TEMP
            i: UINT;
            END_VAR

        IF NOT configured THEN
            connection.ConfigureLocal(connectionID := WORD#1, port := UINT#2001);
            connection.ConfigureRemote(ip := brokerIp, port := UINT#1883);
            connection.AutoReconnect := TRUE;

            topicSink.Configure(TRUE);
            // topicSink.RegisterFilterWithSink(sink := receiveSink, filter := receiveTopic);

            mqtt.Configure(
                connection := connection,
                sink       := topicSink,
                clientId   := clientId,
                keepAlive  := keepAlive
            );

            configured := TRUE;
        END_IF;
    END_METHOD

    METHOD PUBLIC QueuePublish
        VAR_INPUT
            topic : WSTRING;
            dataLength : UDINT;
        END_VAR
        VAR_IN_OUT
            data : ARRAY[*] OF BYTE;
        END_VAR

        QueueAccepted := FALSE;

        IF dataLength > TO_UDINT(MAX_PUBLISH_LENGTH) THEN
            DroppedPublishCount := DroppedPublishCount + UDINT#1;
            RETURN;
        END_IF;

        IF publishReady OR PublishBusy THEN
            DroppedPublishCount := DroppedPublishCount + UDINT#1;
            RETURN;
        END_IF;

        publishTopic := topic;
        publishLen := dataLength;
        publishOffset := UDINT#0;

        IF dataLength > UDINT#0 THEN
            BlockMove(
                source := data,
                dest := publishBuffer,
                srcOffset := UDINT#0,
                dstOffset := UDINT#0,
                count := dataLength
            );
        END_IF;

        publishReady := TRUE;
        QueueAccepted := TRUE;
    END_METHOD

    METHOD PUBLIC Run
        VAR_INPUT
            ForceDisconnect : BOOL;
            ForceReconnect : BOOL;
        END_VAR
        VAR_TEMP
            currentStatus : UINT;
            i : UINT;
            pendingFound : BOOL;
        END_VAR

        IF NOT configured THEN
            StatusText := "NOT ACTIVE - configure MQTT client";
            RETURN;
        END_IF;

        IF ForceDisconnect AND NOT prevDisconnect THEN
            mqtt.Disconnect();
        END_IF;
        prevDisconnect := ForceDisconnect;

        IF ForceReconnect AND NOT prevReconnect THEN
            mqtt.Connect();
            connectStarted := TRUE;
        END_IF;
        prevReconnect := ForceReconnect;

        IF NOT connectStarted THEN
            mqtt.Connect();
            connectStarted := TRUE;
        END_IF;

        mqtt.CyclicReceive();

        currentStatus := mqtt.GetStatus();
        StatusCode := currentStatus;
        IsConnected := (currentStatus = CommunicationStatus#Connected);

        IF IsConnected THEN
            pendingFound := FALSE;

            for i:=0 to MAX_SUBSCRIBE_TOPIC DO
                subscribeTopic:=SubscribTopicList[i];
                if SubscribTopicPending[i] and subscribeTopic <> "" THEN
                    mqtt.Subscribe(topic := subscribeTopic, error => SubscribeError);
                    SubscribTopicPending[i] := SubscribeError;
                    pendingFound := TRUE;
                END_IF;
            END_FOR;

            IF pendingFound OR Subscribed THEN
                Subscribed := TRUE;
            END_IF;
        END_IF;

        IF NOT IsConnected THEN
            Subscribed := FALSE;
        END_IF;

        IF IsConnected AND (publishReady OR PublishBusy) THEN
            publishReady := FALSE;

            mqtt.Publish(
                data        := publishBuffer,
                dataOffset  := publishOffset,
                dataLength  := publishLen,
                topic       := publishTopic,
                qos         := QualityOfService#NoAck,
                error       => PublishError,
                done        => PublishDone
            );

            PublishBusy := NOT (PublishDone OR PublishError);

            IF PublishDone THEN
                PublishCount := PublishCount + UDINT#1;
            END_IF;

            IF PublishError THEN
                LastErrorCode := mqtt.GetErrorCode();
            END_IF;
        END_IF;

        CASE currentStatus OF
            CommunicationStatus#NotActive:
                StatusText := "NOT ACTIVE - call Configure";
            CommunicationStatus#Configured:
                StatusText := "CONFIGURED - waiting for Connect()";
            CommunicationStatus#Connecting:
                StatusText := "CONNECTING - broker handshake in progress";
            CommunicationStatus#Connected:
                StatusText := "CONNECTED - OK";
            CommunicationStatus#Disconnecting:
                StatusText := "DISCONNECTING";
                LastErrorCode := mqtt.GetErrorCode();
            CommunicationStatus#Disconnected:
                StatusText := "DISCONNECTED - AutoReconnect will retry";
                LastErrorCode := mqtt.GetErrorCode();
            ELSE
                StatusText := "UNKNOWN STATUS";
        END_CASE;

        mqtt.CyclicSend();
    END_METHOD
END_CLASS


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
