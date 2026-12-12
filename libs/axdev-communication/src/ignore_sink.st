USING Siemens.Simatic.Communication.MQTT;

NAMESPACE AxDev.Communication

    /// A sink that discards every message: for an MQTTClient.Configure that
    /// needs a sink but subscribes nothing.
    CLASS FINAL IgnoreSink IMPLEMENTS ITopicReceiveSink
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

END_NAMESPACE
