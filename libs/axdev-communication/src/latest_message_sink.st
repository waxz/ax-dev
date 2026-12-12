USING Siemens.Simatic.Communication.MQTT;

NAMESPACE AxDev.Communication

    /// An MQTT sink that keeps the latest message: its bytes in
    /// MessageBuffer (MessageLen of them; a longer message is cut off and
    /// flagged MessageTooLarge), its topic, and MessageReady once complete.
    /// Chunks whose offset / length point outside data are clipped and
    /// counted (BadChunkCount). Register it with MqttConnection.Subscribe.
    CLASS FINAL LatestMessageSink IMPLEMENTS ITopicReceiveSink
        VAR CONSTANT PUBLIC
            BUFFLENGTH : UINT := UINT#16#1000;
        END_VAR

        VAR PUBLIC
            LastMsgId : UDINT := UDINT#0;       // messages begun
            MessageLen : UDINT;                 // bytes stored in MessageBuffer (never more than it holds)
            MessageTooLarge : BOOL;             // the message had more bytes than MessageBuffer: cut off
            BadChunkCount : UDINT := UDINT#0;   // chunks whose offset/length pointed outside data (clipped)
            MessageReady : BOOL := FALSE;       // a complete message is in MessageBuffer
            MessageBuffer : ARRAY[0..BUFFLENGTH - UINT#1] OF BYTE;
            LastTopic : WSTRING;
        END_VAR
        VAR PRIVATE
            _startNew : BOOL := TRUE;           // the next chunk begins a message
        END_VAR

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
                dataSize : UDINT;
            END_VAR

            IF _startNew THEN                   // the first chunk of a message
                MessageLen := UDINT#0;
                MessageTooLarge := FALSE;
                MessageReady := FALSE;
                _startNew := FALSE;
                LastMsgId := LastMsgId + UDINT#1;
                LastTopic := topic;
            END_IF;

            IF MessageLen < TO_UDINT(BUFFLENGTH) THEN
                availableSpace := TO_UDINT(BUFFLENGTH) - MessageLen;
            ELSE
                availableSpace := UDINT#0;
            END_IF;
            actualLength := THIS.Min(dataLength, availableSpace);
            // Never read past data, whatever dataOffset / dataLength claim (an
            // index out of range can stop the PLC).
            dataSize := TO_UDINT(UPPER_BOUND(data, 1) - LOWER_BOUND(data, 1) + DINT#1);
            IF dataOffset >= dataSize THEN
                IF actualLength > UDINT#0 THEN
                    BadChunkCount := BadChunkCount + UDINT#1;
                END_IF;
                actualLength := UDINT#0;
            ELSIF actualLength > dataSize - dataOffset THEN
                BadChunkCount := BadChunkCount + UDINT#1;
                actualLength := dataSize - dataOffset;
            END_IF;

            IF actualLength > UDINT#0 THEN
                CopyBytes(
                    source := data,
                    dest := MessageBuffer,
                    srcOffset := dataOffset,
                    dstOffset := MessageLen,
                    count := actualLength
                );
            END_IF;

            MessageLen := MessageLen + actualLength;        // what is stored, so a reader never reads past it
            IF actualLength < dataLength THEN
                MessageTooLarge := TRUE;
            END_IF;

            IF complete THEN
                MessageReady := TRUE;
                _startNew := TRUE;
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

END_NAMESPACE
