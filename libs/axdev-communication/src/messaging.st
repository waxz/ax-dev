USING AxDev.Types;          // Status

// Message plumbing on top of a connection, whatever carries it:
//
//   (ITransport, the send side a sender needs, is in axdev-tcp: TcpClient implements it)
//   IMessageHandler   handles the messages of one type
//   MessageRouter     a message type to its handler: replaces
//                     IF frameType = ... ELSIF ... chains in programs
//   LinkWatchdog      is the link alive: connected, and messages arriving
NAMESPACE AxDev.Communication

    /// Handles the messages of the type(s) it was registered for.
    INTERFACE IMessageHandler
        /// payload[0..length-1] (offsets from its lower bound): Ok, or a
        /// failure the router counts.
        METHOD Handle : Status
            VAR_INPUT
                messageType : BYTE;
                length : UDINT;
            END_VAR
            VAR_IN_OUT
                payload : ARRAY[*] OF BYTE;
            END_VAR
        END_METHOD
    END_INTERFACE

END_NAMESPACE
