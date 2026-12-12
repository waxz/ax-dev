USING Siemens.Simatic.Communication.OUC;
USING Siemens.Simatic.Communication.OpenUser;
USING Siemens.Simatic.Communication.MQTT;
USING AxDev.Types;          // Status

// A reusable MQTT client on Siemens' OpenUser MQTT (simatic-communication).
NAMESPACE AxDev.Communication

/// One MQTT connection on Siemens' MQTTClient (OpenUser): Configure once,
/// then Run every scan; Subscribe (with an ITopicReceiveSink, e.g.
/// LatestMessageSink) and QueuePublish. Not called MqttClient: names are
/// case-insensitive, and Siemens' MQTTClient is used here.
///
/// MQTTClient keeps up to 8 subscriptions and subscribes them again itself
/// after every (auto) reconnect, so each topic is handed to it once.
CLASS FINAL MqttConnection
    VAR CONSTANT PUBLIC
        MAX_PUBLISH_LENGTH : UINT := UINT#256;
        SUBSCRIBE_CAPACITY : UINT := UINT#8;        // MQTTClient's subscription slots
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
        Subscribed : BOOL := FALSE;                 // every listed topic is with MQTTClient
        SubscribeError : BOOL := FALSE;             // the last Subscribe was refused
        DroppedSubscribeCount : UDINT := UDINT#0;   // Subscribe refused: the topic list was full
        PublishErrorCount : UDINT := UDINT#0;       // publishes the broker / client reported failed
        Reconnects : UDINT := UDINT#0;              // connection drops seen (MQTTClient re-subscribes itself)

        SubscribeTopics : ARRAY[0..SUBSCRIBE_CAPACITY - UINT#1] OF WSTRING;
        SubscribePending : ARRAY[0..SUBSCRIBE_CAPACITY - UINT#1] OF BOOL;   // listed before Configure
        SubscribeCount : UINT := UINT#0;
    END_VAR

    VAR PRIVATE
        connection : Ip4AddressConnection;
        mqtt : MQTTClient;
        topicSink : TopicFilterSink;
        configured : BOOL := FALSE;
        wasConnected : BOOL := FALSE;
        connectStarted : BOOL := FALSE;
        prevDisconnect : BOOL := FALSE;
        prevReconnect : BOOL := FALSE;
        publishTopic : WSTRING := "";
        publishBuffer : ARRAY[0..MAX_PUBLISH_LENGTH - UINT#1] OF BYTE;
        publishLen : UDINT := UDINT#0;
        publishOffset : UDINT := UDINT#0;
        publishReady : BOOL := FALSE;
    END_VAR

    /// Lists a topic and its sink: handed to MQTTClient now when configured,
    /// else by Configure. A full list refuses the topic (counted) rather
    /// than overwriting the first one.
    METHOD PUBLIC Subscribe
        VAR_INPUT
            receiveTopic : WSTRING;
            receiveSink : ITopicReceiveSink;
        END_VAR
        VAR_TEMP
            index : UINT;
        END_VAR
        IF SubscribeCount >= SUBSCRIBE_CAPACITY THEN
            DroppedSubscribeCount := DroppedSubscribeCount + UDINT#1;
            SubscribeError := TRUE;
            RETURN;
        END_IF;
        index := SubscribeCount;
        SubscribeCount := SubscribeCount + UINT#1;
        topicSink.RegisterFilterWithSink(sink := receiveSink, filter := receiveTopic);
        SubscribeTopics[index] := receiveTopic;
        SubscribePending[index] := TRUE;
        SubscribeError := FALSE;
        IF configured THEN
            THIS.SubscribeAt(index);
        END_IF;
        THIS.UpdateSubscribed();
    END_METHOD

    /// Once, before the first Run: Ok; Busy when already configured (the
    /// first settings stay); Invalid for a zero port or connection id. The
    /// defaults are the values this client always used. Topics listed
    /// before are handed to MQTTClient here.
    METHOD PUBLIC Configure : Status
        VAR_INPUT
            brokerIp : Siemens.Simatic.Communication.IPConfiguration.IPv4;
            clientId : WSTRING[32];               // MQTTClient takes at most 32 characters
            keepAlive : TIME := TIME#120S;
            connectionId : WORD := WORD#1;        // unique per OUC connection on the PLC
            localPort : UINT := UINT#2001;
            brokerPort : UINT := UINT#1883;
        END_VAR
        VAR_TEMP
            index : UINT;
        END_VAR
        IF configured THEN
            Configure := Status#Busy;
            RETURN;
        END_IF;
        IF connectionId = WORD#0 OR localPort = UINT#0 OR brokerPort = UINT#0 THEN
            Configure := Status#Invalid;
            RETURN;
        END_IF;

        connection.ConfigureLocal(connectionID := connectionId, port := localPort);
        connection.ConfigureRemote(ip := brokerIp, port := brokerPort);
        connection.AutoReconnect := TRUE;
        topicSink.Configure(TRUE);                  // filter mode: MQTT wildcards in the topics
        mqtt.Configure(connection := connection, sink := topicSink, clientId := clientId, keepAlive := keepAlive);
        configured := TRUE;

        FOR index := UINT#0 TO SUBSCRIBE_CAPACITY - UINT#1 DO
            IF SubscribePending[index] THEN
                THIS.SubscribeAt(index);
            END_IF;
        END_FOR;
        THIS.UpdateSubscribed();
        Configure := Status#Ok;
    END_METHOD

    METHOD PRIVATE SubscribeAt
        VAR_INPUT
            index : UINT;
        END_VAR
        VAR_TEMP
            refused : BOOL;
        END_VAR
        mqtt.Subscribe(topic := SubscribeTopics[index], error => refused);
        SubscribePending[index] := refused;
        IF refused THEN
            SubscribeError := TRUE;
        END_IF;
    END_METHOD

    METHOD PRIVATE UpdateSubscribed
        VAR_TEMP
            index : UINT;
        END_VAR
        Subscribed := configured;
        FOR index := UINT#0 TO SUBSCRIBE_CAPACITY - UINT#1 DO
            IF SubscribePending[index] THEN
                Subscribed := FALSE;
            END_IF;
        END_FOR;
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

        // Refused (counted): too long for the buffer or for data itself;
        // one already waiting; or not connected (a publish queued now would
        // go out on a later connection, stale).
        IF dataLength > TO_UDINT(MAX_PUBLISH_LENGTH)
           OR TO_DINT(dataLength) > UPPER_BOUND(data, 1) - LOWER_BOUND(data, 1) + DINT#1
           OR publishReady OR PublishBusy OR NOT IsConnected THEN
            DroppedPublishCount := DroppedPublishCount + UDINT#1;
            RETURN;
        END_IF;
        IF CopyBytes(source := data, dest := publishBuffer, srcOffset := UDINT#0, dstOffset := UDINT#0,
                     count := dataLength) <> WORD#16#0000 THEN
            DroppedPublishCount := DroppedPublishCount + UDINT#1;
            RETURN;
        END_IF;

        publishTopic := topic;
        publishLen := dataLength;
        publishOffset := UDINT#0;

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

        // The connection dropped: a publish waiting or in flight is dropped
        // (counted), never sent late. Topics are not subscribed again here:
        // MQTTClient keeps its subscription slots and subscribes them again
        // itself on every (auto) reconnect; calling Subscribe again would
        // fill its 8 slots with duplicates.
        IF wasConnected AND NOT IsConnected THEN
            IF publishReady OR PublishBusy THEN
                DroppedPublishCount := DroppedPublishCount + UDINT#1;
            END_IF;
            publishReady := FALSE;
            PublishBusy := FALSE;
            Reconnects := Reconnects + UDINT#1;
        END_IF;
        wasConnected := IsConnected;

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
                PublishErrorCount := PublishErrorCount + UDINT#1;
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


END_NAMESPACE
