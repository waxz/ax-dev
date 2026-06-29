using System;
USING AxUnit.Assert;
USING Siemens.Simatic.S71500.Clocks;


NAMESPACE Siemens.AX.Quickstart
    {TestFixture}
    CLASS ClockTest
        VAR
            stamp: LINT;
            count :LINT := 0;
            clock1:Siemens.CustomClock.SystemClockV1;
              op_time: LINT;
            elapse_time_ms: LINT;
            elapse_time_ns: LINT;
            elapse_time_s: LREAL;
            loop_count : LINT := 0;

            
        sysytem_runtime_measure: RuntimeMeasurement;

        END_VAR
        {test}
        METHOD PUBLIC test 
            VAR_TEMP
            END_VAR
            ;

            clock1.GET(stmap:=stamp);

            Equal(sysytem_runtime_measure.GetIsRunning(), FALSE);
            sysytem_runtime_measure.Start();
            Equal(sysytem_runtime_measure.GetIsRunning(), TRUE);

               elapse_time_s := sysytem_runtime_measure.GetElapsedSeconds();

               elapse_time_ns := sysytem_runtime_measure.GetElapsedNanoseconds();

            //    sysytem_runtime_measure.Stop();
             GreaterOrEqual(elapse_time_ns, 10);
               sysytem_runtime_measure.Start();

               WHILE elapse_time_ns < 1  and loop_count < 10000 DO
                   elapse_time_s := sysytem_runtime_measure.GetElapsedSeconds();
                   elapse_time_ns := sysytem_runtime_measure.GetElapsedNanoseconds();

                loop_count := loop_count +1;
               END_WHILE;
             GreaterOrEqual(elapse_time_ns, 5);
               

            elapse_time_ms := TO_DINT(elapse_time_s * 1000.0);

        END_METHOD
    END_CLASS
END_NAMESPACE
