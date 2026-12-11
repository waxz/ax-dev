USING AxUnit.Assert;
USING AxDev.Tests.PlantDemo;

NAMESPACE AxDev.Tests.PlantDemo.Tests

    /// One test's own control (a field shared between tests would make them depend on order).
    CLASS PUBLIC EyeBeltRig
        VAR PUBLIC
            belt : EyeBeltControl;
        END_VAR
    END_CLASS

    {TestFixture}
    CLASS EyeBeltControlTest
        VAR
            r1 : EyeBeltRig;
            r2 : EyeBeltRig;
            r3 : EyeBeltRig;
            r4 : EyeBeltRig;
            r5 : EyeBeltRig;
        END_VAR

        {Test}
        METHOD PUBLIC not_enabled_the_belt_is_stopped
            r1.belt.Update(enableCmd := FALSE, eyeIsBlocked := FALSE, now_ns := LINT#0);
            Equal(actual := r1.belt.Run, expected := FALSE);
            Equal(actual := r1.belt.State = EyeBeltState#Off, expected := TRUE);
        END_METHOD

        {Test}
        METHOD PUBLIC enabled_with_a_clear_eye_the_belt_runs
            r2.belt.Update(enableCmd := TRUE, eyeIsBlocked := FALSE, now_ns := LINT#0);
            Equal(actual := r2.belt.Run, expected := TRUE);
            Equal(actual := r2.belt.State = EyeBeltState#Running, expected := TRUE);
            Equal(actual := r2.belt.StopCount, expected := UDINT#0);
        END_METHOD

        {Test}
        METHOD PUBLIC a_blocked_eye_stops_the_belt_for_the_hold_time_then_it_runs_on
            r3.belt.Update(enableCmd := TRUE, eyeIsBlocked := FALSE, now_ns := LINT#0);
            r3.belt.Update(enableCmd := TRUE, eyeIsBlocked := TRUE, now_ns := LINT#1000000000);      // a parcel at 1 s
            Equal(actual := r3.belt.Run, expected := FALSE);
            Equal(actual := r3.belt.StopCount, expected := UDINT#1);
            r3.belt.Update(enableCmd := TRUE, eyeIsBlocked := TRUE, now_ns := LINT#2900000000);      // 1.9 s later: held
            Equal(actual := r3.belt.Run, expected := FALSE);
            r3.belt.Update(enableCmd := TRUE, eyeIsBlocked := TRUE, now_ns := LINT#3000000000);      // 2 s: released
            Equal(actual := r3.belt.Run, expected := TRUE);
            Equal(actual := r3.belt.State = EyeBeltState#Releasing, expected := TRUE);
        END_METHOD

        {Test}
        METHOD PUBLIC the_same_parcel_is_not_stopped_twice_and_the_next_one_is
            r4.belt.Update(enableCmd := TRUE, eyeIsBlocked := TRUE, now_ns := LINT#0);               // stops at once
            r4.belt.Update(enableCmd := TRUE, eyeIsBlocked := TRUE, now_ns := LINT#2000000000);      // released
            r4.belt.Update(enableCmd := TRUE, eyeIsBlocked := TRUE, now_ns := LINT#2100000000);      // still at the eye
            Equal(actual := r4.belt.Run, expected := TRUE);
            Equal(actual := r4.belt.StopCount, expected := UDINT#1);
            r4.belt.Update(enableCmd := TRUE, eyeIsBlocked := FALSE, now_ns := LINT#2200000000);     // clear: watching again
            Equal(actual := r4.belt.State = EyeBeltState#Running, expected := TRUE);
            r4.belt.Update(enableCmd := TRUE, eyeIsBlocked := TRUE, now_ns := LINT#3000000000);      // the next parcel
            Equal(actual := r4.belt.Run, expected := FALSE);
            Equal(actual := r4.belt.StopCount, expected := UDINT#2);
        END_METHOD

        {Test}
        METHOD PUBLIC disabling_stops_the_belt_at_any_time_and_enabling_starts_it_again
            r5.belt.Update(enableCmd := TRUE, eyeIsBlocked := FALSE, now_ns := LINT#0);
            r5.belt.Update(enableCmd := FALSE, eyeIsBlocked := FALSE, now_ns := LINT#1000000000);
            Equal(actual := r5.belt.Run, expected := FALSE);
            r5.belt.Update(enableCmd := TRUE, eyeIsBlocked := FALSE, now_ns := LINT#2000000000);
            Equal(actual := r5.belt.Run, expected := TRUE);
        END_METHOD
    END_CLASS

END_NAMESPACE
