USING AxDev.Tests.SimExchange;

// The simulator exchange integration test as its own PLC program: one 10 ms task.
CONFIGURATION SimExchangeTest
    TASK Main(Interval := T#10ms, Priority := 1);
    PROGRAM P2 WITH Main : SimExchangeDemo;          // P2: the name monitor/sim_exchange_demo.mon and testing.md use
END_CONFIGURATION
