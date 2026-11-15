USING AxDev.Schedule;      // HighResClock
USING AxDev.Profile;       // ScanMonitor
USING AxDev.Logistics;     // ControlBox
USING AxDev.WarehouseLine.Io;

NAMESPACE AxDev.WarehouseLine

    /// The line's main program (10 ms): the three operator stations of
    /// station 1 on its I/O image, and the task's own timing. One clock read
    /// per scan, passed down as now_ns. The plant logic (tracking, routing,
    /// diverters) grows here - docs/architecture-plan.md, phase 5.
    PROGRAM Machine
        VAR_EXTERNAL
            MI_staion_1 : Station_1_Input;
            MO_staion_1 : Station_1_Output;
            EStopOk : BOOL;                         // E-stop circuit healthy (FALSE: all stations in E-stop)
        END_VAR
        VAR
            clock : HighResClock;
            scan : ScanMonitor;                     // period, jitter, overruns of this task
            station_1_1 : ControlBox;
            station_1_2 : ControlBox;
            station_1_3 : ControlBox;
            buzzer_1_1 : BOOL;
            buzzer_1_2 : BOOL;
            buzzer_1_3 : BOOL;
        END_VAR
        VAR_TEMP
            now : LINT;
        END_VAR

        now := clock.NowNs();
        scan.Update(now);

        station_1_1.Update(start := MI_staion_1.button_1_1_1, stop := MI_staion_1.button_1_1_2,
                           emergency_stop := NOT EStopOk, reset := MI_staion_1.button_1_1_3, now_ns := now,
                           led_start := MO_staion_1.led_1_1_1, led_stop := MO_staion_1.led_1_1_2,
                           led_error := MO_staion_1.led_1_1_3, buzz_error := buzzer_1_1);
        station_1_2.Update(start := MI_staion_1.button_1_2_1, stop := MI_staion_1.button_1_2_2,
                           emergency_stop := NOT EStopOk, reset := MI_staion_1.button_1_2_3, now_ns := now,
                           led_start := MO_staion_1.led_1_2_1, led_stop := MO_staion_1.led_1_2_2,
                           led_error := MO_staion_1.led_1_2_3, buzz_error := buzzer_1_2);
        station_1_3.Update(start := MI_staion_1.button_1_3_1, stop := MI_staion_1.button_1_3_2,
                           emergency_stop := NOT EStopOk, reset := MI_staion_1.button_1_3_3, now_ns := now,
                           led_start := MO_staion_1.led_1_3_1, led_stop := MO_staion_1.led_1_3_2,
                           led_error := MO_staion_1.led_1_3_3, buzz_error := buzzer_1_3);
    END_PROGRAM

END_NAMESPACE
