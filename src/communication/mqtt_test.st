// =============================================================================
// MQTT Connection Demo for SIMATIC AX
// Target: PLC SIM Advanced (local machine broker via Mosquitto)
// Library: @ax/simatic-communication v11.x
//
// PURPOSE:
// Easy-to-read connection status in Watch Table / Online view:
// StatusCode - raw UINT from mqtt.GetStatus()
// StatusText - human-readable WSTRING (watch this!)
// IsConnected - TRUE when fully connected and ready
// PublishCount - increments every successful publish
// LastErrorCode - set whenever an error is observed
// =============================================================================

USING Siemens.Simatic.Communication.OUC;
USING Siemens.Simatic.Communication.OpenUser;
USING Siemens.Simatic.Communication.MQTT;
USING Siemens.Simatic.Communication.Util;
USING System.Strings;
USING System.Serialization;

USING Simatic.Ax.IO.Input;
USING Simatic.Ax.IO.Output;





CONFIGURATION MqttDemoConfig
    // TASK CommTask(Interval := T#2ms, Priority := 16);
    // PROGRAM MainProg WITH CommTask: MqttDemoProgram;

    VAR_GLOBAL
        // --- Status flags (watch these in a Watch Table) ---
        StatusCode: UINT := UINT#0; // Raw CommunicationStatus value
        StatusText: WSTRING := "Not started"; // Human-readable state
        IsConnected: BOOL := FALSE; // TRUE = ready to publish/subscribe
        PublishCount: UDINT := UDINT#0; // How many messages sent successfully
        DroppedPublishCount: UDINT := UDINT#0; // Queue attempts dropped while busy or too large
        SubscribeError: BOOL := FALSE; // TRUE when MQTT subscribe slots are full
        SubscribeCount: UDINT := UDINT#0; // How many messages sent successfully

        ReceiveSink: LatestMessageSink;
        ReceiveSinkMessageText: WSTRING := "";
        ReceiveSinkMessageId: INT := 0;

        MI_IR_1: BYTE;
        MI_IR_2: BYTE;
        MI_IR_3: BYTE;
        MI_IR_4: BYTE;
        MI_SC_1: ARRAY[0..1] OF REAL;
        MO_SC_1: ARRAY[0..1] OF REAL;
        MI_staion_1: Station_1_Input;
        MO_staion_1: Station_1_Output;
        MO_pubBuffer: ARRAY[0..UDINT#255] OF BYTE; // 256 bytes is plenty for a status msg
        MO_pubLen: UDINT := UDINT#0;
        MO_pubMirror: Station_1_Output;
        MO_outputQueueAccepted: BOOL := FALSE;



        SC_DIRECTION: ARRAY[0..2] OF REAL := [REAL#45.0, REAL#90.0, REAL#135.0];
        SC_DIRECTION_ID: DINT := 0;
        SC_DIRECTION_TRIGGER: BOOL := FALSE;


    MI_BUFFER_1 AT %MB0: BYTE; // Byte 0
    MI_BUFFER_2 AT %MB1: BYTE; // Byte 1
    MI_BUFFER_3 AT %MB2: BYTE; // Byte 2
    // Skips Byte 3 to align the 4-byte DWORD cleanly on a 4-byte boundary
    MI_BUFFER_4 AT %MD4: DWORD; // Bytes 4, 5, 6, 7
    MI_BUFFER_5 AT %MD8: DWORD; // Bytes 8, 9, 10, 11

    // Corrected Input Memory address for a 4-byte REAL
    // myULInt AT %ID8: REAL; // Input Bytes 8, 9, 10, 11
    // Declare the physical address as a supported DWORD type
    myRawInputMemory AT %ID8: DWORD;

    // Declare your target variable normally
    myULInt: REAL;



        LastErrorCode: UINT := UINT#0; // Non-zero on error

        // --- Control inputs (set from Watch Table to control behaviour) ---
        ForceDisconnect: BOOL := FALSE; // Rising edge: call Disconnect()
        ForceReconnect: BOOL := FALSE; // Rising edge: call Connect() again
    END_VAR
END_CONFIGURATION


// ---------------------------------------------------------------------------
// MAIN PROGRAM
// ---------------------------------------------------------------------------
PROGRAM MqttDemoProgram
    VAR_EXTERNAL
        StatusCode: UINT;
        StatusText: WSTRING;
        IsConnected: BOOL;
        PublishCount: UDINT;
        DroppedPublishCount: UDINT;
        SubscribeError: BOOL;
        SubscribeCount: UDINT;
        LastErrorCode: UINT;
        ForceDisconnect: BOOL;
        ForceReconnect: BOOL;
        ReceiveSink: LatestMessageSink;
        ReceiveSinkMessageText: WSTRING;
        ReceiveSinkMessageId: INT;

        MI_IR_1: BYTE;
        MI_IR_2: BYTE;
        MI_IR_3: BYTE;
        MI_IR_4: BYTE;
        MI_staion_1: Station_1_Input;
        MO_staion_1: Station_1_Output;
       MO_pubBuffer: ARRAY[0..UDINT#255] OF BYTE;
       MO_pubLen: UDINT;
       MO_pubMirror: Station_1_Output;
       MO_outputQueueAccepted: BOOL;

            MI_BUFFER_1: BYTE; // Byte 0
    MI_BUFFER_2: BYTE; // Byte 1
    MI_BUFFER_3: BYTE; // Byte 2
    // Skips Byte 3 to align the 4-byte DWORD cleanly on a 4-byte boundary
    MI_BUFFER_4: DWORD; // Bytes 4, 5, 6, 7
    MI_BUFFER_5: DWORD; // Bytes 4, 5, 6, 7

    // Corrected Input Memory address for a 4-byte REAL
    // myULInt AT %ID8: REAL; // Input Bytes 8, 9, 10, 11
    // Declare the physical address as a supported DWORD type
    myRawInputMemory: DWORD;

    // Declare your target variable normally
    myULInt: REAL;


        MI_SC_1: ARRAY[0..1] OF REAL;
        MO_SC_1: ARRAY[0..1] OF REAL;

        SC_DIRECTION: ARRAY[0..2] OF REAL ;
        SC_DIRECTION_ID: DINT ;
        SC_DIRECTION_TRIGGER: BOOL;


    END_VAR

    VAR
        // ---- Network objects ----
        //
        // IMPORTANT FOR PLCSIM ADVANCED + LOCAL BROKER:
        // - The broker IP must be the IP of your Windows PC NIC that
        // PLC SIM Advanced uses for PROFINET simulation.
        // - Default Mosquitto port is 1883 (no TLS).
        // - Change only the four bytes below; everything else adapts.
        //
        brokerIp: Siemens.Simatic.Communication.IPConfiguration.IPv4
                        := [BYTE#192, BYTE#168, BYTE#10, BYTE#11]; // <-- YOUR PC IP44

        statusTopic: WSTRING := "/plcsim/status";
        outputTopic: WSTRING := "/plcsim/output";
        inputTopic: WSTRING := "/plcsim/input";

        outputPublishInterval: TIME := T#10ms; // ← change to whatever interval you want
        outputPublishTimer: IEC.TON;

        mqttClient: ReusableMqttClient;


        // ---- Publish buffer ----
        pubBuffer: ARRAY[0..UDINT#255] OF BYTE; // 256 bytes is plenty for a status msg
        pubOffset: UDINT := UDINT#0;
        pubLen: UDINT := UDINT#0;
        previousOutput: Station_1_Output;
        forceFullOutputPublish: BOOL := TRUE;

        publishTimer: IEC.TON;
        publishInterval: TIME := T#5s; // ← change to whatever interval you want

        // ---- Internal state ----
        configured: BOOL := FALSE; // Setup() has been called at least once
    END_VAR

    VAR_TEMP
        currentStatus: UINT;
        connected: BOOL;
        msgText: WSTRING;
        charOffset: DINT;
        t_pubError: BOOL;
        CRC: WORD;
        TempWCharArray: ARRAY[0..4096] OF WCHAR;
        i: INT;
        lb, ub: UDINT;
        message_id: INT;
        message_len: INT;
        ir: REAL;
        is_updated: BOOL := FALSE;

    statByteArray: ARRAY[0..3] OF BYTE;
    statByteView: REAL;
    // Create a temporary reference pointer to a REAL
    pReal: REF_TO REAL;
    select_directoin: REAL := REAL#0.0;




    END_VAR


    // =========================================================================
    // STEP 1 – Configure connection on first scan (or after reset)
    // =========================================================================
    IF NOT configured THEN
        mqttClient.Configure(
            brokerIp := brokerIp,
            clientId := "PLCSIM-MqttDemo",
            keepAlive := TIME#120S
        );
        mqttClient.Subscribe(
            receiveTopic := inputTopic,
            receiveSink := ReceiveSink
        );

        configured := TRUE;
    END_IF;

    // =========================================================================
    // STEP 2 – Run MQTT client state machine
    // =========================================================================
    mqttClient.Run(
        ForceDisconnect := ForceDisconnect,
        ForceReconnect := ForceReconnect
    );
    // =========================================================================
    // STEP 3 – Read and decode status
    // =========================================================================
    currentStatus := mqttClient.StatusCode;
    StatusCode := currentStatus;
    connected := mqttClient.IsConnected;
    IsConnected := connected;
    StatusText := mqttClient.StatusText;
    LastErrorCode := mqttClient.LastErrorCode;
    PublishCount := mqttClient.PublishCount;
    DroppedPublishCount := mqttClient.DroppedPublishCount;
    SubscribeError := mqttClient.SubscribeError;


    is_updated := FALSE;

    IF ReceiveSink.MessageReady THEN
            DeserializeFromBytes(startOffset := UDINT#0, source := ReceiveSink.MessageBuffer, value := MI_staion_1);
            
            // IF MI_staion_1.sensor_1 <> BYTE#0 OR MI_staion_1.sensor_2 <> BYTE#0 OR MI_staion_1.sensor_3 <> BYTE#0 THEN;
            //     SC_DIRECTION_TRIGGER := TRUE;
            // END_IF;
            // IF (SC_DIRECTION_TRIGGER AND MI_staion_1.sensor_1 = BYTE#0 AND MI_staion_1.sensor_2 = BYTE#0 AND MI_staion_1.sensor_3 = BYTE#0) THEN;

            //     SC_DIRECTION_ID := SC_DIRECTION_ID + 1;
            //     SC_DIRECTION_ID := SC_DIRECTION_ID MOD 3;
            //     SC_DIRECTION_TRIGGER := FALSE;
            // END_IF;
    END_IF;


    // control logic
    
    // MO_staion_1.sc_1_speed := REAL#1.2;
    // select_directoin := SC_DIRECTION[SC_DIRECTION_ID] ;
    // MO_staion_1.sc_1_direction := select_directoin;


    if MI_staion_1.button_1_1_1 = TRUE THEN
    
        MO_staion_1.led_1_1_1 := TRUE;
        MO_staion_1.led_1_1_2 := FALSE;

    MO_staion_1.belt_1_1_1[0] := REAL#1.0;
    MO_staion_1.belt_1_1_2[0] := REAL#1.0;
    MO_staion_1.belt_1_1_3[0] := REAL#1.0;
    MO_staion_1.belt_1_1_4[0] := REAL#1.0;
    MO_staion_1.belt_1_1_5[0] := REAL#1.0;
    else
         MO_staion_1.led_1_1_1 := FALSE;
        MO_staion_1.led_1_1_2 := TRUE;
    MO_staion_1.belt_1_1_1[0] := REAL#0.0;
    MO_staion_1.belt_1_1_2[0] := REAL#0.0;
    MO_staion_1.belt_1_1_3[0] := REAL#0.0;
    MO_staion_1.belt_1_1_4[0] := REAL#0.0;
    MO_staion_1.belt_1_1_5[0] := REAL#0.0;
    END_IF;

    MO_pubLen := SerializeToBytes(
        startOffset := UDINT#0,
        value := MO_staion_1,
        dest := MO_pubBuffer
    );
    DeserializeFromBytes(startOffset := UDINT#0, source := MO_pubBuffer, value := MO_pubMirror);



    // the method returns a true as soon as a new message has been received

    // science.ReceiveMessage();
//     is_updated := FALSE;
//     IF ReceiveSink.MessageReady THEN

//         message_id := ReceiveSink.LastMsgId;

//         message_len := TO_INT(ReceiveSink.MessageLen);
//         IF message_len > 0 AND message_id <> ReceiveSinkMessageId

//             THEN;

//             SubscribeCount := SubscribeCount + UDINT#1;
//             is_updated := TRUE;

//             // ====== NEW DATA

//             // 1. Structural conversion from Byte array memory space to WChar array memory space
//             FOR i := 0 TO message_len DO
//                 TempWCharArray[i] := TO_WCHAR(TO_WORD(ReceiveSink.MessageBuffer[i]));
//             END_FOR;
//             TempWCharArray[message_len] := WCHAR#0;

//             // 2. Utilize AX System String libraries to stringify the array natively
//             ToWString(value := TempWCharArray, result => ReceiveSinkMessageText );



//             MI_IR_1 := ReceiveSink.MessageBuffer[0];
//             MI_IR_2 := ReceiveSink.MessageBuffer[1];
//             MI_IR_3 := ReceiveSink.MessageBuffer[2];

//             IF MI_IR_1 <> BYTE#0 OR MI_IR_2 <> BYTE#0 OR MI_IR_3 <> BYTE#0 THEN;
//                 SC_DIRECTION_TRIGGER := TRUE;
//             END_IF;


//             IF (SC_DIRECTION_TRIGGER AND MI_IR_1 = BYTE#0 AND MI_IR_2 = BYTE#0 AND MI_IR_3 = BYTE#0) THEN;

//                 SC_DIRECTION_ID := SC_DIRECTION_ID + 1;
//                 SC_DIRECTION_ID := SC_DIRECTION_ID MOD 3;
//                 SC_DIRECTION_TRIGGER := FALSE;
//             END_IF;


// // BlockMove(
// // source := ReceiveSink.MessageBuffer,
// // dest := MI_BUFFER_1,
// // srcOffset := dataOffset,
// // dstOffset := MessageLen,
// // count := actualLength

// // );
//             Deserialize(UINT#3, ReceiveSink.MessageBuffer, MI_SC_1[0]);
//             Deserialize(UINT#7, ReceiveSink.MessageBuffer, MI_SC_1[1]);
//             // MI_SC_1[0] := ReceiveSink.MessageBuffer[3..6];
//             // MI_staion_1;
//             DeserializeFromBytes(startOffset := UDINT#0, source := ReceiveSink.MessageBuffer, value := MI_staion_1);



//         END_IF;
//         ReceiveSinkMessageId := message_id;
//         ;
//     END_IF;


        outputPublishTimer(IN := connected AND NOT outputPublishTimer.Q,
             PT := outputPublishInterval);

    IF connected AND outputPublishTimer.Q
        THEN;

        MO_outputQueueAccepted := FALSE;
        IF MO_pubLen > UDINT#0 AND NOT mqttClient.PublishBusy THEN
            mqttClient.QueuePublish(
                topic := outputTopic,
                dataLength := MO_pubLen,
                data := MO_pubBuffer
            );
            MO_outputQueueAccepted := mqttClient.QueueAccepted;
        END_IF;

    END_IF;





    // =========================================================================
    // STEP 4 – Queue status publish when the command channel is idle
    // =========================================================================
    // publishTimer(IN := connected AND NOT publishTimer.Q,
    //          PT := publishInterval);


    // IF connected AND publishTimer.Q AND NOT mqttClient.PublishBusy THEN


    //     // Build a compact JSON status payload, e.g.:
    //     // {"status":"OK","count":42}
    //     msgText := WSTRING#'{"status":"OK","count":';
    //     AppendUdint(msgText, PublishCount + UDINT#1);
    //     msgText := CONCAT(msgText, WSTRING#'}');

    //     charOffset := DINT#0;
    //     WriteToBufferAsUtf8(msgText, pubBuffer, charOffset, WriteOption#noLength, UINT#0);
    //     pubLen := TO_UDINT(charOffset);
    //     pubOffset := UDINT#0;

    //     mqttClient.QueuePublish(
    //         topic := statusTopic,
    //         dataLength := pubLen,
    //         data := pubBuffer
    //     );
    // END_IF;

END_PROGRAM
