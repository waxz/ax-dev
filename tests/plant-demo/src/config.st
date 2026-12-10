USING AxDev.Tests.PlantDemo;
USING AxDev.Types;              // Status
USING AxDev.Schedule;           // HighResClock
USING AxDev.FieldbusLink;       // FieldbusClient

// The merge demo as its own PLC program: one 10 ms task.
//
// The program's state is held here, as globals, so that a monitor names it
// plainly: `apax monplc` watches monitor/plant_demo.mon (gw.LinkOk,
// line.zone.Running, Tags.panel_start, ...). The program reaches them by
// VAR_EXTERNAL. Only PlantDemoProgram writes them.
CONFIGURATION PlantDemoTest
    TASK Main(Interval := T#10ms, Priority := 1);
    PROGRAM P1 WITH Main : PlantDemoProgram;
    VAR_GLOBAL
        clock : HighResClock;                       // the CPU's clock (ns)
        gw : FieldbusClient;                        // the gateway session: TCP, frames, metrics (libs/axdev-fieldbus)
        Tags : Fieldbus.plc.Inputs;                          // the layout's tags (plant_io.st, generated)
        Out : Fieldbus.plc.Outputs;                         // the output image
        Configured : Status := Status#NotConfigured;    // line.Configure's result: Ok, or why it refused
        configureDone : BOOL := FALSE;              // Configure runs once, on the first scan
        now : LINT;                                 // this scan's time (ns)
        inputTiming : EventInterval;                // the time between input frames (line.ShowMetrics)
    END_VAR
END_CONFIGURATION
