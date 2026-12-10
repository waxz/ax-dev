USING AxDev.Types;              // Status
USING AxDev.Schedule;           // HighResClock
USING AxDev.FieldbusLink;       // FieldbusClient

// The merge demo's program (plan step 2b): the exchange, the tags, the line.
//
//   gw.Receive            the connection and the session (libs/axdev-fieldbus): check, HOLD, cyclic
//   ReadTags              the image -> the layout's tags (plant_io.st, generated)
//   line.Run              the panel runs every belt (merge_line.st)
//   line.ShowMetrics      the scan's timing -> the layout's exchange table (its values)
//   WriteTags             the tags -> the output image
//   gw.Send               the requests until cyclic, then the output image
//
// The scan is timed on the CPU's clock (line.Timing, a ScanMetrics): the
// cycle, the execution, Run's stages (MergeLine.STAGE_*) and the link's, and
// the time between input frames (inputTiming).
//
// Both the link's watchdog and the line run on the CPU's clock (HighResClock):
// the layout's clock signal is the simulator PC's wall clock, which a PLC
// should not time its plant by. (tools/test_plant_demo.py, which steps the
// physics faster than real time, gives PlantFrames the simulated time.)
NAMESPACE AxDev.Tests.PlantDemo

    PROGRAM PlantDemoProgram
        VAR_EXTERNAL                                    // config.st's globals (monitored by name)
            clock : HighResClock;
            gw : FieldbusClient;
            Tags : Fieldbus.plc.Inputs;                 // the input image (the layout's tags)
            Out : Fieldbus.plc.Outputs;                 // the output image
            Configured : Status;
            configureDone : BOOL;
            now : LINT;
            inputTiming : EventInterval;
        END_VAR
        VAR
            contract : Fieldbus.plc.FieldbusContract;
            gatewayIp : Siemens.Simatic.Communication.IPConfiguration.IPv4 := [BYTE#192, BYTE#168, BYTE#10, BYTE#11];
            used : UDINT;
            length : UDINT;
        END_VAR

        now := clock.NowNs();
        IF Configured <> Status#Ok THEN
            Configured := gw.Configure(remoteAddress := gatewayIp, remotePort := contract.PORT, connectionId := WORD#3,
                                       hardwareId := UINT#64, nodeId := contract.NODE,
                                       inputsFingerprint := contract.INPUTS_FINGERPRINT,
                                       inputsSize := contract.INPUTS_SIZE,
                                       outputsFingerprint := contract.OUTPUTS_FINGERPRINT,
                                       outputsSize := contract.OUTPUTS_SIZE);
        END_IF;

        gw.Receive(now_ns := now);

        IF gw.NewInput THEN
            used := Fieldbus.plc.DeserializeFromBytes(startOffset := UDINT#0, source := gw.InputPayload, value := Tags);
            gw.CheckSerialized(used := used, expected := contract.INPUTS_SIZE);     // a layout bug is a counter (gw.SerdeErrors)
            inputTiming.Tick(now_ns := now);
            gw.NoteSimClock(simTime_ns := TO_LINT(Tags.clock.t_ns));   // the image's age above the best (gw.SimDelay)
            Out.clock.ack_ns := Tags.clock.t_ns;        // the round trip: the simulation's clock back
            Out.clock.scan := Tags.clock.scan;
        END_IF;
        IF gw.HoldNew THEN                               // the line as it is: the first outputs
            used := Fieldbus.plc.DeserializeFromBytes(startOffset := UDINT#0, source := gw.HoldPayload, value := Out);
            gw.CheckSerialized(used := used, expected := contract.OUTPUTS_SIZE);
        END_IF;

        length := Fieldbus.plc.SerializeToBytes(startOffset := UDINT#0, value := Out, dest := gw.OutputPayload);
        gw.CheckSerialized(used := length, expected := contract.OUTPUTS_SIZE);
        gw.Send(payloadLength := length);
    END_PROGRAM

END_NAMESPACE
