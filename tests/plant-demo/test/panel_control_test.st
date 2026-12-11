USING AxUnit.Assert;
USING AxDev.Tests.PlantDemo;

NAMESPACE AxDev.Tests.PlantDemo.Tests

    /// One test's own panel (a field shared between tests would make them depend on order).
    CLASS PUBLIC PanelRig
        VAR PUBLIC
            panel : PanelControl;
        END_VAR
    END_CLASS

    {TestFixture}
    CLASS PanelControlTest
        VAR
            r1 : PanelRig;
            r2 : PanelRig;
            r3 : PanelRig;
            r4 : PanelRig;
        END_VAR

        {Test}
        METHOD PUBLIC start_latches_and_stop_clears_it
            r1.panel.Update(startPressed := TRUE, stopPressed := FALSE, resetPressed := FALSE, faultNow := FALSE);
            r1.panel.Update(startPressed := FALSE, stopPressed := FALSE, resetPressed := FALSE, faultNow := FALSE);
            Equal(actual := r1.panel.Enabled, expected := TRUE);                      // stays on after the button is released
            r1.panel.Update(startPressed := FALSE, stopPressed := TRUE, resetPressed := FALSE, faultNow := FALSE);
            r1.panel.Update(startPressed := FALSE, stopPressed := FALSE, resetPressed := FALSE, faultNow := FALSE);
            Equal(actual := r1.panel.Enabled, expected := FALSE);
        END_METHOD

        {Test}
        METHOD PUBLIC stop_wins_over_start
            r2.panel.Update(startPressed := TRUE, stopPressed := TRUE, resetPressed := FALSE, faultNow := FALSE);
            Equal(actual := r2.panel.Enabled, expected := FALSE);
        END_METHOD

        {Test}
        METHOD PUBLIC a_fault_stops_the_line_and_lights_the_lamp_until_reset
            r3.panel.Update(startPressed := TRUE, stopPressed := FALSE, resetPressed := FALSE, faultNow := FALSE);
            r3.panel.Update(startPressed := FALSE, stopPressed := FALSE, resetPressed := FALSE, faultNow := TRUE);
            Equal(actual := r3.panel.FaultLamp, expected := TRUE);
            Equal(actual := r3.panel.Enabled, expected := FALSE);
            r3.panel.Update(startPressed := FALSE, stopPressed := FALSE, resetPressed := FALSE, faultNow := FALSE);
            Equal(actual := r3.panel.FaultLamp, expected := TRUE);                    // the cause is gone, the lamp stays
            r3.panel.Update(startPressed := TRUE, stopPressed := FALSE, resetPressed := FALSE, faultNow := FALSE);
            Equal(actual := r3.panel.Enabled, expected := FALSE);                     // start does nothing while the fault is latched
        END_METHOD

        {Test}
        METHOD PUBLIC reset_clears_the_lamp_only_when_the_cause_is_gone_and_start_runs_again
            r4.panel.Update(startPressed := FALSE, stopPressed := FALSE, resetPressed := FALSE, faultNow := TRUE);
            r4.panel.Update(startPressed := FALSE, stopPressed := FALSE, resetPressed := TRUE, faultNow := TRUE);
            Equal(actual := r4.panel.FaultLamp, expected := TRUE);                    // still faulted: reset has no effect
            r4.panel.Update(startPressed := FALSE, stopPressed := FALSE, resetPressed := TRUE, faultNow := FALSE);
            Equal(actual := r4.panel.FaultLamp, expected := FALSE);
            r4.panel.Update(startPressed := TRUE, stopPressed := FALSE, resetPressed := FALSE, faultNow := FALSE);
            Equal(actual := r4.panel.Enabled, expected := TRUE);
        END_METHOD
    END_CLASS

END_NAMESPACE
