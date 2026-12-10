USING AxDev.Tests.FieldbusDemo;
USING AxDev.Types;              // Status
USING AxDev.Schedule;           // HighResClock
USING AxDev.FieldbusLink;       // FieldbusClient

// The demo as its own PLC program: one 10 ms task. The state is global so that a monitor names it plainly
// (`apax run monplc` watches monitor/fieldbus_demo.mon); only FieldbusDemoProgram writes it.
CONFIGURATION FieldbusDemoTest
    TASK Main(Interval := T#10ms, Priority := 1);
    PROGRAM P1 WITH Main : FieldbusDemoProgram;
    VAR_GLOBAL
        clock : HighResClock;                        // the CPU's clock (ns)
        gw : FieldbusClient;                         // the session with the gateway (state, counters, payloads)
        inputs : Fieldbus.plcdemo.Inputs;                // the simulation's image (src/plc.st, generated)
        outputs : Fieldbus.plcdemo.Outputs;              // ours: sent every scan once the session is cyclic
        configured : Status := Status#NotConfigured; // gw.Configure's result
        Enable : BOOL := FALSE;                      // operator: the line runs (set it in the monitor)
        BeltSpeed : REAL := REAL#1.0;                     // m/s asked of the infeed
        now : LINT;                                  // this scan's time (ns)
    END_VAR
END_CONFIGURATION
