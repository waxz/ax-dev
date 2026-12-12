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

    /// What a byte-stream application (a session over TCP: FieldbusClient) needs of its transport, as an interface, so
    /// the same session runs on a TcpClient (a PLC) and on a LoopbackStreamTransport (a test, no PLC, no licence).
    /// It adds to ITransport (Connected, IsSending, SendsDone, SendFailed, QueueSend) what a session needs beyond a
    /// send: the scan's Run, the received bytes, a send that goes once, the clock for the metrics.
    ///
    /// The calling order is the scan: SetClock, Run, FeedParser (receive), ..., QueueSend / QueueSendOnce (send).
    INTERFACE IStreamTransport EXTENDS ITransport
        /// Called every scan, first: connects, reconnects, takes this scan's chunk of received bytes.
        METHOD Run
        END_METHOD

        /// Called after the scan's QueueSend / QueueSendOnce: the queued frame goes to the send job now (at the end of the
        /// scan) instead of at the next Run. A transport with no send job of its own does nothing.
        METHOD Flush
        END_METHOD

        /// This scan's received chunk (if any) appended to the parser's stream buffer. Nothing when none arrived.
        METHOD FeedParser
            VAR_IN_OUT
                parser : TcpStreamParser;
            END_VAR
        END_METHOD

        /// Queues a frame that is sent ONCE (a request, a command); QueueSend (ITransport) repeats the latest every
        /// period (cyclic I/O).
        METHOD QueueSendOnce
            VAR_INPUT
                dataLength : UDINT;
            END_VAR
            VAR_IN_OUT
                data : ARRAY[*] OF BYTE;
            END_VAR
        END_METHOD

        /// FALSE closes the connection (and keeps it closed: no reconnect attempts, nothing queued is sent); TRUE opens
        /// it again (the first attempt at once). A transport starts enabled.
        METHOD SetEnabled
            VAR_INPUT
                enabled : BOOL;
            END_VAR
        END_METHOD

        /// The scan's time in ns (a monotonic clock), before Run; the transport's own timing metrics use it.
        METHOD SetClock
            VAR_INPUT
                now_ns : LINT;
            END_VAR
        END_METHOD

        /// How long the current connection has been up (ns; 0 when down; needs SetClock).
        METHOD ConnectedForNs : LINT
        END_METHOD

        /// The memory the transport holds, in bytes.
        METHOD FootprintBytes : UDINT
        END_METHOD
    END_INTERFACE

END_NAMESPACE
