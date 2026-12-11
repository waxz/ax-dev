USING AxDev.Tests.PlantDemo;
USING AxDev.Types;              // Status
USING AxDev.Schedule;           // HighResClock
USING AxDev.FieldbusLink;       // FieldbusClient

// The merge demo as its own PLC program, in two tasks of the same priority (they never preempt each other, so Tags and
// Out are never seen half written): the control program in the Main task, and ALL traffic with the gateway in the
// (shorter) Comm task. The CPU moves TCP data once per scan, so a short communication task cuts the latency of both
// directions to its own interval, whatever the control program's cycle (plant_demo_main.st).
// The tasks never interrupt each other, so a long control scan (its EXECUTION, not its interval) delays the next
// communication scan by up to that long: ControlLoad_us below makes the control program busy for that many
// microseconds a scan, to measure it (the card's ping-pong, its p95 and max, and the PLC's longest cycle)
//
// The program's state is held here, as globals, so that a monitor names it
// plainly: `apax monplc` watches monitor/plant_demo.mon (gw.LinkOk,
// line.zone.Running, Tags.panel_start, ...). The programs reach them by
// VAR_EXTERNAL. gw, Tags, Configured and Out's image are written by PlantDemoComm; the control program writes only
// Out's control fields.
CONFIGURATION PlantDemoTest
    TASK Main(Interval := T#2ms, Priority := 1);
    PROGRAM P1 WITH Main : PlantDemoProgram;

    TASK Comm(Interval := T#1ms, Priority := 1);
    PROGRAM P2 WITH Comm : PlantDemoComm;

    VAR_GLOBAL
        clock : HighResClock;                       // the CPU's clock (ns)
        ControlLoad_us : UDINT := UDINT#0;          // a test knob: the control program busy-waits this long each scan (0: off;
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
    END_VAR
END_CONFIGURATION
