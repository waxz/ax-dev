USING AxDev.Types;                  // Status
USING AxDev.WarehouseLine.Plant.Io; // Sim_Input, Sim_Output, Sim_Tags, SimIoContract (generated)

NAMESPACE AxDev.WarehouseLine

    /// The plant driven by the simulator's frames: an input frame's payload
    /// (IO_MAPPING, Sim_Input) into the tag image, a scan of PlantControl,
    /// and the output frame's payload (Sim_Output) from the tags. The link
    /// (TCP, framing) is the caller's: PlantLine, or a test that hands the
    /// payloads over directly.
    ///
    ///   IF frames.TakeInput(payload := p, length := n) = Status#Ok THEN ... END_IF;
    ///   frames.Scan(now_ns := frames.Tags.clock);        // the simulator's time
    ///   n := frames.MakeOutput(buffer := out);
    CLASS PUBLIC FINAL PlantFrames
        VAR PUBLIC
            Plant : PlantControl;
            Tags : Sim_Tags;                // the tag image (inputs from the last frame, outputs from the last scan)
            InputFrames : UDINT := UDINT#0;
            SizeErrors : UDINT := UDINT#0;  // input frames of another size (another layout): refused
            HaveInput : BOOL := FALSE;      // an input frame has been taken
        END_VAR
        VAR PRIVATE
            _contract : SimIoContract;
            _in : Sim_Input;
            _out : Sim_Output;
        END_VAR

        /// An input frame's payload: Ok (the tags hold it), or Invalid for
        /// another size than this layout's (counted, the tags unchanged).
        METHOD PUBLIC TakeInput : Status
            VAR_IN_OUT
                payload : ARRAY[*] OF BYTE;
            END_VAR
            VAR_INPUT
                length : UDINT;
            END_VAR
            IF length <> _contract.SIM_INPUT_SIZE THEN
                SizeErrors := SizeErrors + UDINT#1;
                TakeInput := Status#Invalid;
                RETURN;
            END_IF;
            IF DeserializeFromBytes(startOffset := UDINT#0, source := payload, value := _in) <> _contract.SIM_INPUT_SIZE THEN
                SizeErrors := SizeErrors + UDINT#1;                 // the array is shorter than its length said
                TakeInput := Status#Invalid;
                RETURN;
            END_IF;
            ReadTags(source := _in, tags := Tags);
            InputFrames := InputFrames + UDINT#1;
            HaveInput := TRUE;
            TakeInput := Status#Ok;
        END_METHOD

        /// One scan of the plant on the tags.
        METHOD PUBLIC Scan
            VAR_INPUT
                now_ns : LINT;
            END_VAR
            Plant.Update(tags := Tags, now_ns := now_ns);
        END_METHOD

        /// The output frame's payload into buffer: its length, or 0 when the
        /// buffer is too short.
        METHOD PUBLIC MakeOutput : UDINT
            VAR_IN_OUT
                buffer : ARRAY[*] OF BYTE;
            END_VAR
            WriteTags(tags := Tags, dest := _out);
            MakeOutput := SerializeToBytes(startOffset := UDINT#0, value := _out, dest := buffer);
        END_METHOD
    END_CLASS

END_NAMESPACE
