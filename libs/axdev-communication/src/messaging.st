USING AxDev.Types;          // Status

// Message plumbing on top of a connection, whatever carries it:
//
//   ITransport        the send side a sender needs (TcpClient implements it;
//                     a test double stands in for it in tests)
//   IMessageHandler   handles the messages of one type
//   MessageRouter     a message type to its handler: replaces
//                     IF frameType = ... ELSIF ... chains in programs
//   LinkWatchdog      is the link alive: connected, and messages arriving
NAMESPACE AxDev.Communication

    /// A connection's send side, as a sender (a reporter, a protocol) uses it:
    /// it queues whole frames; the owner runs the connection.
    INTERFACE ITransport
        /// Connected now.
        METHOD Connected : BOOL
        END_METHOD
        /// A send is starting or in flight: a frame that must go alone waits.
        METHOD IsSending : BOOL
        END_METHOD
        /// Sends completed so far: queued with nothing in flight, the next
        /// increase is that frame.
        METHOD SendsDone : UDINT
        END_METHOD
        /// The last send failed.
        METHOD SendFailed : BOOL
        END_METHOD
        /// Queues data[0..dataLength-1] to be sent (the latest replaces an
        /// unsent one).
        METHOD QueueSend
            VAR_INPUT
                dataLength : UDINT;
            END_VAR
            VAR_IN_OUT
                data : ARRAY[*] OF BYTE;
            END_VAR
        END_METHOD
    END_INTERFACE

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
