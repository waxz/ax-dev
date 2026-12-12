USING AxUnit.Assert;
USING AxDev.Tests.SimExchange;

// The demo's station logic (src/sim_exchange_demo.st): START / STOP, the
// link, and a fault holding the station until RESET. (The jam timer is an
// IEC.TON on the PLC's clock: not tested here.)
NAMESPACE AxDev.Tests.SimExchange.Tests
    {TestFixture}
    CLASS StationLogicTest
        VAR
            s : StationLogic;                       // start_stop_and_link only
            f : StationLogic;                       // an_error_waits_for_reset only
        END_VAR

        {Test}
        METHOD PUBLIC start_stop_and_link
            s.Run(start := TRUE, stop := FALSE, reset := FALSE, blocked := FALSE, linkOk := TRUE);
            Equal(actual := s.Running, expected := TRUE);
            s.Run(start := FALSE, stop := TRUE, reset := FALSE, blocked := FALSE, linkOk := TRUE);
            Equal(actual := s.Running, expected := FALSE);
            s.Run(start := TRUE, stop := FALSE, reset := FALSE, blocked := FALSE, linkOk := FALSE);
            Equal(actual := s.Running, expected := FALSE);                    // no link: no start
            s.Run(start := TRUE, stop := FALSE, reset := FALSE, blocked := FALSE, linkOk := TRUE);
            s.Run(start := FALSE, stop := FALSE, reset := FALSE, blocked := FALSE, linkOk := FALSE);
            Equal(actual := s.Running, expected := FALSE);                    // the link lost: stops
        END_METHOD

        {Test}
        METHOD PUBLIC an_error_waits_for_reset
            f.Error := TRUE;                        // as the jam timer sets it
            f.Run(start := TRUE, stop := FALSE, reset := FALSE, blocked := FALSE, linkOk := TRUE);
            Equal(actual := f.Running, expected := FALSE);
            f.Run(start := FALSE, stop := FALSE, reset := TRUE, blocked := FALSE, linkOk := TRUE);
            Equal(actual := f.Error, expected := FALSE);
            f.Run(start := TRUE, stop := FALSE, reset := FALSE, blocked := FALSE, linkOk := TRUE);
            Equal(actual := f.Running, expected := TRUE);
        END_METHOD
    END_CLASS
END_NAMESPACE
