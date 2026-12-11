USING AxDev.Types;              // Status
USING AxDev.Schedule;           // HighResClock
USING AxDev.FieldbusLink;       // FieldbusClient

// The merge demo's programs (plan step 2b), in two tasks. Whichever has the higher priority (config.st) may interrupt the
// other at any instruction, so the two never share data directly: the communication task PUBLISHES a snapshot of the
// inputs (ControlView) and READS a snapshot of the control's results (ControlResult), each guarded by a sequence
// counter (a seqlock). With equal priorities the guard is never needed; with the communication task above the control
// task a long control scan no longer delays the link (see "The hand-over" below).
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
// The hand-over (both snapshots are whole structs, copied while the writer's counter is odd):
//   writer:  seq := seq + 1 (odd);  copy the struct in;  seq := seq + 1 (even)
//   reader:  s1 := seq;  copy the struct out;  s2 := seq;  accept the copy only if s1 = s2 and s1 is even
// The control task (the LOWER priority) reads the view and may be interrupted by the writer: it simply tries again (the
// writer always finishes first). The communication task (the HIGHER priority) reads the result and must never wait for a
// writer it has interrupted: it takes the copy if it is whole, and otherwise keeps the last whole one (one control
// scan old at worst). Each task has its OWN HighResClock (a clock instance keeps state across calls: two tasks on one
// instance could corrupt it).
//
// The scans are timed on the CPU's clock: the communication task's (ScanMetrics: the debug device's cycle, dbg0, ...)
// and the control task's (real0: its execution, real1: its cycle, in ms). The link's watchdog and the line run on the
// CPU's clock (HighResClock), not the layout's clock signal (the simulator PC's wall clock).
NAMESPACE AxDev.Tests.PlantDemo

    TYPE
        // What the communication task hands the control task: the input image and the link's state, as of one scan.
        ControlView : STRUCT
            tags : Fieldbus.plc.Inputs;
            cyclic : BOOL;                              // the session is cyclic
            linkOk : BOOL;                              // input images are arriving
        END_STRUCT;

        // What the control task hands back: the output fields it owns (the communication task writes them into Out,
        // the control fields only while the session is cyclic) and its own timing for the card.
        ControlResult : STRUCT
            infeed : Fieldbus.plc.ConveyorOut;
            parcels_in : Fieldbus.plc.SourceOut;
            control_panel_1 : Fieldbus.plc.ControlPanelOut;
            clock : Fieldbus.plc.ClockOut;              // ack_ns / scan: the image the control scan acted on
            real0 : REAL;                               // the control scan's execution (ms)
            real1 : REAL;                               // its cycle (ms)
        END_STRUCT;
    END_TYPE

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
            view : ControlView;                         // published here for the control task (seqlock: viewSeq)
            viewSeq : UDINT;
            result : ControlResult;                     // published by the control task (seqlock: resultSeq)
            resultSeq : UDINT;
            resultTorn : UDINT;                         // scans that found the result being written (the last whole one was used)
            AckFromControl : BOOL;                      // whose acknowledgement the round trip uses (config.st)
        END_VAR
        VAR
            ctl : ControlResult;                        // the last whole result taken
            ctlTaken : ControlResult;
            seqA, seqB : UDINT;
            lastResultSeq : UDINT;                      // the result counter at the last NEW result (the control scan ended)
            lastResultAt : LINT;                        // when this task saw it (its clock)
            ctlCycleNs : LINT;                          // the time between two new results: the control cycle, on THIS clock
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

        // The hand-over. To the control task: the inputs and the link's state, as of this scan (the writer: it is never
        // interrupted by the control task when it has the higher priority, and with equal priority nobody interrupts).
        viewSeq := viewSeq + UDINT#1;                   // odd: being written
        view.tags := Tags;
        view.cyclic := gw.State = FieldbusState#Cyclic;
        view.linkOk := gw.LinkOk;
        viewSeq := viewSeq + UDINT#1;                   // even: whole
        // From the control task: its newest whole result. Never waits: if the control task is in the middle of writing
        // it (this task interrupted it), the last whole result stays in use.
        seqA := resultSeq;
        IF (seqA MOD UDINT#2) = UDINT#0 THEN
            ctlTaken := result;
            seqB := resultSeq;
            IF seqA = seqB THEN
                ctl := ctlTaken;
                IF seqA <> lastResultSeq THEN           // a new control result: the control cycle, timed here
                    IF lastResultAt > LINT#0 THEN
                        ctlCycleNs := now - lastResultAt;
                    END_IF;
                    lastResultAt := now;
                    lastResultSeq := seqA;
                END_IF;
            ELSE
                resultTorn := resultTorn + UDINT#1;
            END_IF;
        ELSE
            resultTorn := resultTorn + UDINT#1;
        END_IF;
        // The round trip's acknowledgement (clock/ack_ns): the image acted on. AckFromControl selects whose:
        //   FALSE  this task's: the newest image it has read, so the gateway's round trip is the TCP loop alone
        //   TRUE   the control task's: the image its last scan acted on, so the round trip is the whole reaction
        //          (the wait for the control scan and its run time included)
        IF AckFromControl THEN
            Out.clock.ack_ns := ctl.clock.ack_ns;
            Out.clock.scan := ctl.clock.scan;
        ELSE
            Out.clock.ack_ns := Tags.clock.t_ns;
            Out.clock.scan := Tags.clock.scan;
        END_IF;
        Out.debug.real0 := ctl.real0;                   // the control program's execution and cycle, for the card (ms)
        // The control cycle is timed HERE, between the control scans' results, on this task's clock: this task is never
        // interrupted, so its clock is the wall clock. The control task's own clock counts only the time the task itself
        // runs (PLCSIM): a 6 ms busy-wait read 6.00 ms and its "cycle" 6.99 ms while the wall cycle was 20.67 ms, because
        // this task took 65% of the CPU. So the control's execution (real0) is CPU time, its cycle (real1) is wall time.
        Out.debug.real1 := TO_REAL(ctlCycleNs) / REAL#1000000.0;
        IF gw.State = FieldbusState#Cyclic THEN         // the control's outputs: written only while cyclic
            Out.infeed := ctl.infeed;
            Out.parcels_in := ctl.parcels_in;
            Out.control_panel_1 := ctl.control_panel_1;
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
            ctlClock : HighResClock;                    // this task's own clock (never shared with the communication task)
            view : ControlView;                         // the inputs, published by the communication task (seqlock: viewSeq)
            viewSeq : UDINT;
            result : ControlResult;                     // this program's results, read by the communication task (resultSeq)
            resultSeq : UDINT;
            viewRetries : UDINT;                        // reads of the view that were interrupted by a write and repeated
            belt : EyeBeltControl;                      // stops the infeed at eye_1, then runs on
            panel : PanelControl;                       // start / stop buttons, fault lamp
            ControlLoad_us : UDINT;                     // the test knob (config.st): extra execution time each scan
        END_VAR
        VAR
            ctlTiming : ScanMetrics;                    // this program's own cycle (start to start) and execution
            t : LINT;
            loadUntil : LINT;
            mine : ControlView;                         // the last whole copy of the view: what this scan acts on
            snap : ControlView;
            res : ControlResult;                        // built here, published at the end of the scan
            s1, s2 : UDINT;
            tries : INT;
            whole : BOOL;
        END_VAR

        t := ctlClock.NowNs();
        ctlTiming.Begin(now_ns := t);

        // Take the inputs: a copy of the view that no write interrupted (the writer, the communication task, may have
        // the higher priority and run in the middle of the copy: then the counter moved, and the copy is repeated; the
        // writer finishes before this task goes on, so the next try succeeds). Without a whole copy (it cannot happen
        // in practice) the last whole one is used.
        tries := INT#0;
        whole := FALSE;
        WHILE NOT whole AND tries < INT#8 DO
            s1 := viewSeq;
            IF (s1 MOD UDINT#2) = UDINT#0 THEN
                snap := view;
                s2 := viewSeq;
                whole := s1 = s2;
            END_IF;
            IF NOT whole THEN
                viewRetries := viewRetries + UDINT#1;
            END_IF;
            tries := tries + INT#1;
        END_WHILE;
        IF whole THEN
            mine := snap;
        END_IF;

        // The acknowledgement: the image this scan acts on. The gateway's round trip runs from the image's sending to
        // the output that names it, so it includes the wait for this scan: the reaction time an event in the
        // simulation really gets.
        res.clock.ack_ns := mine.tags.clock.t_ns;
        res.clock.scan := mine.tags.clock.scan;

        // The demo control. The operator panel (control_panel_1) starts and stops the line: start latches it on, stop
        // (or a fault) off; the fault lamp shows a stalled link until reset. With the link up and the line on, the belt
        // runs unless a parcel is at eye_1 (then it stops for belt.StopHold_ns and runs on). Anything else: nothing
        // runs. The communication task writes these into the output image, and only while cyclic.
        panel.Update(startPressed := mine.tags.control_panel_1.start, stopPressed := mine.tags.control_panel_1.stop,
                     resetPressed := mine.tags.control_panel_1.reset,
                     faultNow := mine.cyclic AND NOT mine.linkOk);
        belt.Update(enableCmd := panel.Enabled AND mine.linkOk, eyeIsBlocked := mine.tags.eye_1.blocked, now_ns := t);
        res.infeed.run := belt.Run;
        res.infeed.speed := belt.Speed;
        res.parcels_in.onx := panel.Enabled AND mine.linkOk;
        res.control_panel_1.running := belt.Run;
        res.control_panel_1.fault := panel.FaultLamp;

        // The test knob: stands for a control program that takes longer. A busy wait, so the scan really takes this long
        // (and a lower priority task keeps the CPU for it; a higher one interrupts it). Capped, so a typo cannot hold
        // the CPU.
        IF ControlLoad_us > UDINT#20000 THEN
            ControlLoad_us := UDINT#20000;
        END_IF;
        IF ControlLoad_us > UDINT#0 THEN
            loadUntil := t + TO_LINT(ControlLoad_us) * LINT#1000;
            WHILE ctlClock.NowNs() < loadUntil DO
                ;
            END_WHILE;
        END_IF;

        res.real0 := ctlTiming.Exec_ms;                 // the last scan's execution and cycle, for the card (ms)
        res.real1 := ctlTiming.Cycle_ms;
        ctlTiming.Finish(now_ns := ctlClock.NowNs());

        // Publish the results (the writer here is the LOWER priority: the communication task may interrupt between the
        // two increments and then uses the previous whole result).
        resultSeq := resultSeq + UDINT#1;               // odd: being written
        result := res;
        resultSeq := resultSeq + UDINT#1;               // even: whole
    END_PROGRAM

END_NAMESPACE
