USING AxDev.Types;              // Status
USING AxDev.Schedule;           // HighResClock

// The merge demo's program (plan step 2b): the exchange, the tags, the line.
//
//   link.Receive          the simulator's input image (plant_link.st)
//   ReadTags              the image -> the layout's tags (plant_io.st, generated)
//   line.Run              the panel runs every belt (merge_line.st)
//   line.ShowMetrics      the scan's timing -> the layout's exchange table (its values)
//   WriteTags             the tags -> the output image
//   link.Send             the layout check, then the output image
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
            link : PlantLink;
            heartbeat : SimHeartbeat;
            line : MergeLine;
            Tags : Plant_Tags;
            Configured : Status;
            configureDone : BOOL;
            now : LINT;
            inputTiming : EventInterval;
        END_VAR
        VAR CONSTANT
            OVERRUN_NS : LINT := LINT#15000000;         // the task runs every 10 ms: a cycle over 15 ms is late
        END_VAR
        IF NOT configureDone THEN
            Configured := line.Configure();
            line.Clock := clock;
            line.Timing.Overrun_ns := OVERRUN_NS;
            configureDone := TRUE;
        END_IF;
        now := clock.NowNs();
        line.Timing.Begin(now_ns := now);
        link.Receive(now_ns := now);
        IF link.NewInput THEN
            inputTiming.Tick(now_ns := now);
        END_IF;
        ReadTags(source := link.In, tags := Tags);
        line.Cycle(now_ns := now, linkOk := link.LinkOk, inputFrames := link.InputFrames,
                   heartbeat := heartbeat, frameTiming := inputTiming, tags := Tags);   // as PlantFrames
        WriteTags(tags := Tags, dest := link.Out);
        link.Send();
        line.Timing.Mark(stage := line.STAGE_LINK_OUT, now_ns := clock.NowNs());
        line.Timing.Finish(now_ns := clock.NowNs());
    END_PROGRAM

END_NAMESPACE
