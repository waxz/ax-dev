USING AxDev.Tests.FieldbusDemo;
USING AxDev.Types;              // Status
USING AxDev.Schedule;           // HighResClock
USING AxDev.FieldbusLink;       // FieldbusClient

// The fieldbus demo's program, each scan in this order (the order is the protocol, see libs/axdev-fieldbus):
//
//   gw.Receive          the connection, this scan's frames; the session moves on (check -> HOLD -> cyclic)
//   take the inputs     the generated DeserializeFromBytes, when an input image arrived
//   take HOLD           the line as it is: the first outputs; change only what the logic decides
//   the logic           (here: start/stop the infeed, stop it while the curtain is blocked; echo the clock)
//   put the outputs     the generated SerializeToBytes into gw.OutputPayload
//   gw.Send             the check / HOLD requests until cyclic, then the output image every scan
//
// The channel's STRUCTs and serializers are in Fieldbus.plcdemo (src/plc.st, generated): they are called by their
// full name, because they live in their own namespace.
NAMESPACE AxDev.Tests.FieldbusDemo

    PROGRAM FieldbusDemoProgram
        VAR_EXTERNAL                                     // config.st's globals
            clock : HighResClock;
            gw : FieldbusClient;
            inputs : Fieldbus.plcdemo.Inputs;
            outputs : Fieldbus.plcdemo.Outputs;
            configured : Status;
            Enable : BOOL;
            BeltSpeed : REAL;
            now : LINT;
        END_VAR
        VAR
            contract : Fieldbus.plcdemo.FieldbusContract;
            gatewayIp : Siemens.Simatic.Communication.IPConfiguration.IPv4 := [BYTE#192, BYTE#168, BYTE#10, BYTE#11];
            used : UDINT;
            length : UDINT;
        END_VAR

        now := clock.NowNs();
        IF configured <> Status#Ok THEN
            configured := gw.Configure(remoteAddress := gatewayIp, remotePort := contract.PORT,
                                       connectionId := WORD#3, hardwareId := UINT#64, nodeId := contract.NODE,
                                       inputsFingerprint := contract.INPUTS_FINGERPRINT,
                                       inputsSize := contract.INPUTS_SIZE,
                                       outputsFingerprint := contract.OUTPUTS_FINGERPRINT,
                                       outputsSize := contract.OUTPUTS_SIZE);
        END_IF;

        gw.Receive(now_ns := now);

        IF gw.NewInput THEN
            used := Fieldbus.plcdemo.DeserializeFromBytes(startOffset := UDINT#0, source := gw.InputPayload,
                                                      value := inputs);
            gw.CheckSerialized(used := used, expected := contract.INPUTS_SIZE);      // a layout bug is a counter (gw.SerdeErrors)
            // the round trip: the simulation's clock back, so that the gateway can time the cycle
            outputs.clock.ack_ns := inputs.clock.t_ns;
            outputs.clock.scan := inputs.clock.scan;
        END_IF;

        IF gw.HoldNew THEN
            used := Fieldbus.plcdemo.DeserializeFromBytes(startOffset := UDINT#0, source := gw.HoldPayload,
                                                      value := outputs);
        END_IF;

        IF gw.LinkOk THEN
            outputs.infeed.run := Enable AND NOT inputs.curtain.blocked;
            outputs.infeed.speed := BeltSpeed;
            outputs.parcels_in.onx := Enable;
        ELSE
            outputs.infeed.run := FALSE;                 // no link, or no input for a second: nothing runs
            outputs.parcels_in.onx := FALSE;
        END_IF;

        length := Fieldbus.plcdemo.SerializeToBytes(startOffset := UDINT#0, value := outputs, dest := gw.OutputPayload);
        gw.CheckSerialized(used := length, expected := contract.OUTPUTS_SIZE);
        gw.Send(payloadLength := length);
    END_PROGRAM

END_NAMESPACE
