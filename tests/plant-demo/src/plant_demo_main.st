USING AxDev.Types;              // Status
USING AxDev.Schedule;           // HighResClock
USING AxDev.FieldbusLink;       // FieldbusClient

// The merge demo's programs (plan step 2b), in two tasks of one priority (tasks of equal priority do not preempt each
// other, so neither sees a half-written Tags / Out):
//
//   PlantDemoComm       the fast task (config.st, 2 ms): ALL traffic with the gateway
//                         gw.Receive  the connection and the session (libs/axdev-fieldbus): check, HOLD, cyclic
//                         ReadTags    the image -> the layout's tags (plant_io.st, generated), the ping-pong
//                         WriteTags   the output image (Out: the control's fields and the debug device) -> bytes
//                         gw.Send     the requests until cyclic, then the output image
//                       The CPU moves TCP data once per scan, in the scan's own boundary: the fast task makes that
//                       boundary 2 ms, whatever the control program's cycle is.
//   PlantDemoProgram    the control task (5 ms): the operator panel and the belt (panel_control.st, eye_belt_control.st).
//                       It reads Tags and writes Out's fields (and the round trip's acknowledgement, clock.ack_ns, so the
//                       gateway's round trip is the whole reaction); it calls nothing on gw but reads its state.
//
// The scans are timed on the CPU's clock: the communication task's (ScanMetrics: the debug device's cycle, dbg0, ...)
// and the control task's (real0: its execution, real1: its cycle, in ms). The link's watchdog and the line run on the
// CPU's clock (HighResClock), not the layout's clock signal (the simulator PC's wall clock).
NAMESPACE AxDev.Tests.PlantDemo

    PROGRAM PlantDemoComm
        
            VAR_EXTERNAL                                    // config.st's globals (monitored by name)
            clock : HighResClock;
            gw : FieldbusClient;
            Tags : Fieldbus.plc.Inputs;                 // the input image (the layout's tags)
            Out : Fieldbus.plc.Outputs;                 // the output image
            Configured : Status;
            configureDone : BOOL;
            now : LINT;
            inputTiming : EventInterval;
            belt : EyeBeltControl;                      // stops the infeed at eye_1, then runs on
            panel : PanelControl;                       // start / stop buttons, fault lamp
        END_VAR
        VAR
            scanTiming : ScanMetrics;                   // this program's own cycle (start to start) and execution
            pingIndex : UDINT;                          // counted up each scan, written as debug.ping; the gateway echoes it as debug.pong
            pingAt : ARRAY[0..31] OF LINT;              // when each of the last 32 ping indexes was sent (this CPU's clock)
            lastPong : UDINT;
            inputScans : UDINT;                         // scans that took an input image (against the cycle counter: every scan, or every other)
            firstPong : UDINT;
            k : INT;
            contract : Fieldbus.plc.FieldbusContract;
            gatewayIp : Siemens.Simatic.Communication.IPConfiguration.IPv4 := [BYTE#192, BYTE#168, BYTE#10, BYTE#11];
            used : UDINT;
            length : UDINT;
        END_VAR

        ;
        now := clock.NowNs();
        scanTiming.Begin(now_ns := now);
        gw.PollReceiveTwice := FALSE;                   // a measuring aid (a second receive call at the end of the scan, counted in rx_late_hits): off
        // Every scan: the first call configures, later ones answer Busy; after a program is loaded into a RUNNING CPU
        // (the instance of gw is kept, with the old layout) the new layout of the contract is taken over, and the
        // session checks it again.
        Configured := gw.Configure(remoteAddress := gatewayIp, remotePort := contract.PORT, connectionId := WORD#3,
                                   hardwareId := UINT#64, nodeId := contract.NODE,
                                   inputsFingerprint := contract.INPUTS_FINGERPRINT,
                                   inputsSize := contract.INPUTS_SIZE,
                                   outputsFingerprint := contract.OUTPUTS_FINGERPRINT,
                                   outputsSize := contract.OUTPUTS_SIZE);

        gw.Receive(now_ns := now);

        IF gw.NewInput THEN
            used := Fieldbus.plc.DeserializeFromBytes(startOffset := UDINT#0, source := gw.InputPayload, value := Tags);
            gw.CheckSerialized(used := used, expected := contract.INPUTS_SIZE);     // a layout bug is a counter (gw.SerdeErrors)
            inputTiming.Tick(now_ns := now);
            inputScans := inputScans + UDINT#1;
            gw.NoteSimClock(simTime_ns := TO_LINT(Tags.clock.t_ns));   // the image's age above the best (gw.SimDelay)
            // (clock.ack_ns / scan, the round trip's acknowledgement, are written by the control program: it names the
            // image IT acted on, so the gateway's round trip is event -> control -> output, not just the link)
            // Ping-pong: the echo of an index this program sent, timed on its own clock (no clock to synchronise): the loop
            // PLC -> gateway -> PLC, up to the scan that reads the echo. The program reads only the newest image, so
            // an echo can jump from k to k+3: the indexes in between are matched from the history (pingAt), not lost.
            IF Tags.debug.pong <> UDINT#0 AND Tags.debug.pong <> lastPong AND pingIndex - Tags.debug.pong < UDINT#32 THEN
                IF lastPong = UDINT#0 OR Tags.debug.pong < lastPong THEN
                    firstPong := Tags.debug.pong;                       // the first one, or the gateway / PLC restarted
                ELSE
                    firstPong := lastPong + UDINT#1;                    // everything since the last echo read
                END_IF;
                IF Tags.debug.pong - firstPong > UDINT#30 THEN
                    firstPong := Tags.debug.pong - UDINT#30;            // older than the history holds
                END_IF;
                k := TO_INT(Tags.debug.pong MOD UDINT#32);
                Out.debug.ping_rtt_us := TO_UDINT((now - pingAt[k]) / LINT#1000);          // the newest index: the least wait
                k := TO_INT(firstPong MOD UDINT#32);
                Out.debug.ping_rtt_max_us := TO_UDINT((now - pingAt[k]) / LINT#1000);      // the oldest not read before
                Out.debug.ping_skipped := Out.debug.ping_skipped + (Tags.debug.pong - firstPong);   // read only through a later echo
                Out.debug.ping_seq := Tags.debug.pong;
                lastPong := Tags.debug.pong;
            END_IF;
        END_IF;
        IF gw.HoldNew THEN                               // the line as it is: the first outputs
            used := Fieldbus.plc.DeserializeFromBytes(startOffset := UDINT#0, source := gw.HoldPayload, value := Out);
            gw.CheckSerialized(used := used, expected := contract.OUTPUTS_SIZE);
        END_IF;


        // What the PLC reports to the studio's Fieldbus card (the channel's debug device): the program's real cycle and
        // the exchange's round trip (ns -> us), a cycle counter and the link's state. Written every scan, whatever the
        // state, so the card shows a link that is not yet cyclic.
        // (the program's own ScanMetrics, in ms as a REAL: the cycle is start to start, so the first scan reads 0)
        Out.debug.cycle_us := TO_UDINT(scanTiming.Cycle_ms * REAL#1000.0);
        Out.debug.cycle_max_us := TO_UDINT(scanTiming.CycleMax_ms * REAL#1000.0);
        Out.debug.exchange_us := TO_UDINT(gw.LoopLatency.Last / LINT#1000);
        Out.debug.dbg0 := TO_UDINT(scanTiming.Exec_ms * REAL#1000.0);          // the last scan's execution
        Out.debug.send_us := gw.SendLatencyUs();                                // the TCP send job: started -> done
        Out.debug.send_max_us := gw.SendLatencyMaxUs();
        Out.debug.rx_wait_scans := gw.RxWaitScans();                            // scans from the receive restart to its data
        Out.debug.rx_late_hits := gw.RxLateHits();                              // data a second receive call found (PollReceiveTwice)
        Out.debug.dbg1 := scanTiming.Overruns;
        Out.debug.dbg2 := TO_UDINT(inputTiming.Last_ms * REAL#1000.0);          // the time between input images, us
        Out.debug.dbg3 := inputScans;                                           // scans that took one
        Out.debug.cycles := Out.debug.cycles + UDINT#1;
        Out.debug.state := gw.StateCode();
        Out.debug.fault := gw.FaultCode();

        pingIndex := pingIndex + UDINT#1;               // the index goes out with this scan's image
        k := TO_INT(pingIndex MOD UDINT#32);
        pingAt[k] := now;
        Out.debug.ping := pingIndex;

        length := Fieldbus.plc.SerializeToBytes(startOffset := UDINT#0, value := Out, dest := gw.OutputPayload);
        gw.CheckSerialized(used := length, expected := contract.OUTPUTS_SIZE);
        gw.Send(payloadLength := length);
        scanTiming.Finish(now_ns := clock.NowNs());
    END_PROGRAM

    PROGRAM PlantDemoProgram
        VAR_EXTERNAL                                    // config.st's globals (monitored by name)
            clock : HighResClock;
            gw : FieldbusClient;
            Tags : Fieldbus.plc.Inputs;                 // the input image (the layout's tags), read here
            Out : Fieldbus.plc.Outputs;                 // the output image: this program writes its control fields
            belt : EyeBeltControl;                      // stops the infeed at eye_1, then runs on
            panel : PanelControl;                       // start / stop buttons, fault lamp
            ControlLoad_us : UDINT;                     // the test knob (config.st): extra execution time each scan
        END_VAR
        VAR
            ctlTiming : ScanMetrics;                    // this program's own cycle (start to start) and execution
            t : LINT;
            loadUntil : LINT;
        END_VAR

        t := clock.NowNs();
        ctlTiming.Begin(now_ns := t);
        // The acknowledgement: the image this scan acts on (the newest the communication task has read). The gateway's
        // round trip runs from the image's sending to the output that names it, so it includes the wait for this
        // (5 ms) scan: the reaction time an event in the simulation really gets.
        Out.clock.ack_ns := Tags.clock.t_ns;
        Out.clock.scan := Tags.clock.scan;

        // The demo control. The operator panel (control_panel_1) starts and stops the line: start latches it on, stop
        // (or a fault) off; the fault lamp shows a stalled link until reset. With the link up and the line on, the belt
        // runs unless a parcel is at eye_1 (then it stops for belt.StopHold_ns and runs on). Anything else: nothing
        // runs. Written only here, and only while cyclic: the infeed's run and speed, the parcel source, the lamps.
        panel.Update(startPressed := Tags.control_panel_1.start, stopPressed := Tags.control_panel_1.stop,
                     resetPressed := Tags.control_panel_1.reset,
                     faultNow := gw.State = FieldbusState#Cyclic AND NOT gw.LinkOk);
        belt.Update(enableCmd := panel.Enabled AND gw.LinkOk, eyeIsBlocked := Tags.eye_1.blocked, now_ns := t);
        IF gw.State = FieldbusState#Cyclic THEN
            Out.infeed.run := belt.Run;
            Out.infeed.speed := belt.Speed;
            Out.parcels_in.onx := panel.Enabled AND gw.LinkOk;
            Out.control_panel_1.running := belt.Run;
            Out.control_panel_1.fault := panel.FaultLamp;
        END_IF;

        // The test knob: stands for a control program that takes longer. A busy wait, so the scan really takes this long
        // (and the equal-priority communication task waits for it). Capped, so a typo cannot hold the CPU.
        IF ControlLoad_us > UDINT#20000 THEN
            ControlLoad_us := UDINT#20000;
        END_IF;
        IF ControlLoad_us > UDINT#0 THEN
            loadUntil := t + TO_LINT(ControlLoad_us) * LINT#1000;
            WHILE clock.NowNs() < loadUntil DO
                ;
            END_WHILE;
        END_IF;

        Out.debug.real0 := ctlTiming.Exec_ms;           // the control program's execution and cycle, for the card (ms)
        Out.debug.real1 := ctlTiming.Cycle_ms;
        ctlTiming.Finish(now_ns := clock.NowNs());
    END_PROGRAM

END_NAMESPACE
