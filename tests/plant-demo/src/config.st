USING AxDev.Tests.PlantDemo;
USING AxDev.Types;              // Status
USING AxDev.Schedule;           // HighResClock

// The merge demo as its own PLC program: one 10 ms task.
//
// The program's state is held here, as globals, so that a monitor names it
// plainly: `apax monplc` watches monitor/plant_demo.mon (link.LinkOk,
// line.zone.Running, Tags.panel_start, ...). The program reaches them by
// VAR_EXTERNAL. Only PlantDemoProgram writes them.
CONFIGURATION PlantDemoTest
    TASK Main(Interval := T#10ms, Priority := 1);
    PROGRAM P1 WITH Main : PlantDemoProgram;
    VAR_GLOBAL
        clock : HighResClock;                       // the CPU's clock (ns)
        link : PlantLink;                           // the TCP link to the simulator and its counters
        heartbeat : SimHeartbeat;                   // the link's heartbeat both ways (the layout's watchdog)
        line : MergeLine;                           // the carriers, the zone, the panel
        Tags : Plant_Tags;                          // the layout's tags (plant_io.st, generated)
        Configured : Status := Status#NotConfigured;    // line.Configure's result: Ok, or why it refused
        configureDone : BOOL := FALSE;              // Configure runs once, on the first scan
        now : LINT;                                 // this scan's time (ns)
        inputTiming : EventInterval;                // the time between input frames (line.ShowMetrics)
    END_VAR
END_CONFIGURATION
