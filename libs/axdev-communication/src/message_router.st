USING AxDev.Types;          // Status

NAMESPACE AxDev.Communication

    /// A message type (a BYTE: a frame type) to its handler, O(1): a table of
    /// all 256 types.
    ///
    ///   router.Register(messageType := FRAME_TYPE_IO_MAPPING, handler := ioHandler);
    ///   WHILE parser.NextFrame() ... DO
    ///       router.Dispatch(messageType := codec.ReceivedFrameType,
    ///                       length := TO_UDINT(parser.ExtractedLength), payload := parser.ExtractedPayload);
    CLASS FINAL MessageRouter
        VAR PUBLIC
            Routed : UDINT := UDINT#0;          // messages a handler took (Ok)
            Failed : UDINT := UDINT#0;          // ... and returned a failure
            Unrouted : UDINT := UDINT#0;        // no handler for the type
            Rejected : UDINT := UDINT#0;        // Register refused
        END_VAR
        VAR PRIVATE
            _handlers : ARRAY[0..255] OF IMessageHandler;
            _count : INT := INT#0;
        END_VAR

        /// Ok; Invalid for a NULL handler; Duplicate when the type has one
        /// (Unregister first). Refusals are counted in Rejected.
        METHOD PUBLIC Register : Status
            VAR_INPUT
                messageType : BYTE;
                handler : IMessageHandler;
            END_VAR
            IF handler = NULL THEN
                Register := Status#Invalid;
            ELSIF _handlers[TO_INT(messageType)] <> NULL THEN
                Register := Status#Duplicate;
            ELSE
                _handlers[TO_INT(messageType)] := handler;
                _count := _count + INT#1;
                Register := Status#Ok;
                RETURN;
            END_IF;
            Rejected := Rejected + UDINT#1;
        END_METHOD

        /// Ok, or NotFound when the type had no handler.
        METHOD PUBLIC Unregister : Status
            VAR_INPUT
                messageType : BYTE;
            END_VAR
            VAR_TEMP
                none : IMessageHandler;                 // never assigned: NULL
            END_VAR
            IF _handlers[TO_INT(messageType)] = NULL THEN
                Unregister := Status#NotFound;
                RETURN;
            END_IF;
            _handlers[TO_INT(messageType)] := none;
            _count := _count - INT#1;
            Unregister := Status#Ok;
        END_METHOD

        /// The types with a handler.
        METHOD PUBLIC Count : INT
            Count := _count;
        END_METHOD

        /// Hands the message to its type's handler: the handler's Status
        /// (counted in Routed or Failed), or NotFound (counted in Unrouted).
        METHOD PUBLIC Dispatch : Status
            VAR_INPUT
                messageType : BYTE;
                length : UDINT;
            END_VAR
            VAR_IN_OUT
                payload : ARRAY[*] OF BYTE;
            END_VAR
            IF _handlers[TO_INT(messageType)] = NULL THEN
                Unrouted := Unrouted + UDINT#1;
                Dispatch := Status#NotFound;
                RETURN;
            END_IF;
            Dispatch := _handlers[TO_INT(messageType)].Handle(messageType := messageType, length := length,
                                                              payload := payload);
            IF IsError(Dispatch) THEN
                Failed := Failed + UDINT#1;
            ELSE
                Routed := Routed + UDINT#1;
            END_IF;
        END_METHOD
    END_CLASS

END_NAMESPACE
