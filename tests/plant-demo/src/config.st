USING AxDev.Tests.PlantDemo;
USING AxDev.Types;              // Status
USING AxDev.Schedule;           // HighResClock
USING AxDev.FieldbusLink;       // FieldbusClient

// The merge demo as its own PLC program, in two tasks: the control program in the Main task, and ALL traffic with the
// gateway in the (shorter) Comm task. The CPU moves TCP data once per scan, so a short communication task cuts the
// latency of both directions to its own interval, whatever the control program's cycle (plant_demo_main.st).
//
// PRIORITY. Tasks of EQUAL priority never interrupt each other, so a long control scan (its EXECUTION, not its
// interval) delays the next communication scan by up to that long. With the communication task at the HIGHER priority
// it interrupts the control task instead, and the link keeps its pace whatever the control program takes. The tasks
// share no data directly then: the programs hand each other snapshots (ControlView, ControlResult) guarded by a
// sequence counter (plant_demo_main.st), which is correct with either setting. Run it as you like:
//     comm above control (default)    Comm Priority := 2, Main Priority := 1
//     equal priority (the old setup)  both 1
// (In SIMATIC AX, unlike IEC 61131-3, a HIGHER Priority value is the higher priority; the range is 1 to 20.)
// ControlLoad_us below makes the control program busy for that many microseconds a scan, to measure either (the
// card's ping-pong, its p95 and max, the PLC's longest cycle, and gw's scan period); the Main interval must stay above
// its load.
//
// The program's state is held here, as globals, so that a monitor names it
// plainly: `apax monplc` watches monitor/plant_demo.mon (gw.LinkOk,
// line.zone.Running, Tags.panel_start, ...). The programs reach them by
// VAR_EXTERNAL. gw, Tags, Configured and Out's image are written by PlantDemoComm; the control program writes only
// Out's control fields.
CONFIGURATION PlantDemoTest
    TASK Main(Interval := T#4ms, Priority := 1);
    PROGRAM P1 WITH Main : PlantDemoProgram;

    TASK Comm(Interval := T#1ms, Priority := 2);
    PROGRAM P2 WITH Comm : PlantDemoComm;

    VAR_GLOBAL
        clock : HighResClock;                       // the CPU's clock (ns): the communication task's (gw, the ping-pong)
        ctlClock : HighResClock;                    // the control task's own: a clock instance keeps state between calls, so
                                                    // two tasks that may interrupt each other cannot share one
        AckFromControl : BOOL := FALSE;             // whose acknowledgement (clock/ack_ns) the card's round trip uses: FALSE the
                                                    // communication task's (the TCP loop alone), TRUE the control program's
                                                    // (the whole reaction: the wait for its scan and its run time too)
        ControlLoad_us : UDINT := UDINT#2000;          // a test knob: the control program busy-waits this long each scan (0: off;
                                                    // at most 20000), standing for a longer real program
        gw : FieldbusClient;                        // the gateway session: TCP, frames, metrics (libs/axdev-fieldbus)
        Tags : Fieldbus.plc.Inputs;                          // the layout's tags (plant_io.st, generated)
        Out : Fieldbus.plc.Outputs;                         // the output image
        Configured : Status := Status#NotConfigured;    // line.Configure's result: Ok, or why it refused
        configureDone : BOOL := FALSE;              // Configure runs once, on the first scan
        now : LINT;                                 // this scan's time (ns)
        inputTiming : EventInterval;                // the time between input frames (line.ShowMetrics)
        belt : EyeBeltControl;                      // the demo control: the infeed stops at eye_1 (eye_belt_control.st)
        panel : PanelControl;                       // the operator panel: start / stop latch, fault lamp (panel_control.st)
        view : ControlView;                         // the inputs, published by PlantDemoComm for the control task
        viewSeq : UDINT;                            // its sequence counter (odd while being written)
        result : ControlResult;                     // the control's results, published for PlantDemoComm
        resultSeq : UDINT;
        viewRetries : UDINT;                        // control-task reads of the view repeated because a write interrupted them
        resultTorn : UDINT;                         // communication scans that found the result being written
    END_VAR
END_CONFIGURATION
