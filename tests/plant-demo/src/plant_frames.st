USING AxDev.Types;              // Status
USING AxDev.Schedule;           // EventInterval

// The merge line on frames, whatever carries them: an input frame's payload
// in, the line scanned on the layout's tags, the output frame's payload out.
// tools/test_plant_demo.py drives it with the simulator's own frames in its
// physics (no TCP); PlantDemoProgram uses PlantLink's images instead.
NAMESPACE AxDev.Tests.PlantDemo

    CLASS PUBLIC FINAL PlantFrames
        VAR PUBLIC
            Line : MergeLine;
            Tags : Plant_Tags;
            Configured : Status := Status#NotConfigured;
            HaveInput : BOOL := FALSE;
            InputFrames : UDINT := UDINT#0;
            Heartbeat : SimHeartbeat;                   // the link's heartbeat both ways, as the program's
            FrameTiming : EventInterval;
            SizeErrors : UDINT := UDINT#0;
        END_VAR
        VAR PRIVATE
            _contract : SimIoContract;
            _in : Plant_Input;
            _out : Plant_Output;
        END_VAR

        METHOD PUBLIC Configure : Status
            Configured := Line.Configure();
            Configure := Configured;
        END_METHOD

        /// An input frame's payload: Ok, or Invalid (another size: another layout).
        METHOD PUBLIC TakeInput : Status
            VAR_IN_OUT
                payload : ARRAY[*] OF BYTE;
            END_VAR
            VAR_INPUT
                length : UDINT;
            END_VAR
            IF length <> _contract.PLANT_INPUT_SIZE
               OR DeserializeFromBytes(startOffset := UDINT#0, source := payload, value := _in) <> _contract.PLANT_INPUT_SIZE THEN
                SizeErrors := SizeErrors + UDINT#1;
                TakeInput := Status#Invalid;
                RETURN;
            END_IF;
            ReadTags(source := _in, tags := Tags);
            FrameTiming.Tick(now_ns := Tags.clock);
            InputFrames := InputFrames + UDINT#1;
            HaveInput := TRUE;
            TakeInput := Status#Ok;
        END_METHOD

        /// The program's scan (MergeLine.Cycle, as PlantDemoProgram), on the
        /// simulator's clock (Tags.clock).
        METHOD PUBLIC Scan
            VAR_INPUT
                linkOk : BOOL;
            END_VAR
            Line.Cycle(now_ns := Tags.clock, linkOk := linkOk AND HaveInput, inputFrames := InputFrames,
                       heartbeat := Heartbeat, frameTiming := FrameTiming, tags := Tags);
        END_METHOD

        /// The output frame's payload into buffer: its length.
        METHOD PUBLIC MakeOutput : UDINT
            VAR_IN_OUT
                buffer : ARRAY[*] OF BYTE;
            END_VAR
            WriteTags(tags := Tags, dest := _out);
            MakeOutput := SerializeToBytes(startOffset := UDINT#0, value := _out, dest := buffer);
        END_METHOD
    END_CLASS

END_NAMESPACE
