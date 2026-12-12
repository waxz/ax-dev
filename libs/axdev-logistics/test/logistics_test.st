USING AxUnit.Assert;
USING AxDev.Types;
USING AxDev.Math;
USING AxDev.Logistics;

NAMESPACE AxDev.Logistics.Tests

    // Decision 5: belt position from encoder / speed, integrated with the wheel radius.
    {TestFixture}
    CLASS BeltTrackerTest
        VAR
            enc : BeltTracker;
            spd : BeltTracker;
        END_VAR

        // 1024 counts/rev on a 0.05 m wheel; 512 counts per 10 ms = 15.708 m/s,
        // also across the counter's wrap at 2^32.
        {Test}
        METHOD PUBLIC from_the_encoder
            Equal(actual := enc.Configure(cpr := DINT#0, radius := LREAL#0.05) = Status#Invalid, expected := TRUE);
            Equal(actual := enc.Configure(cpr := DINT#1024, radius := LREAL#-0.05) = Status#Invalid, expected := TRUE);
            Equal(actual := enc.Configure(cpr := DINT#1024, radius := LREAL#0.05) = Status#Ok, expected := TRUE);
            enc.UpdateFromEncoder(counts := UDINT#4294966784, now_ns := LINT#0);
            enc.UpdateFromEncoder(counts := UDINT#0, now_ns := LINT#10000000);
            Equal(actual := ApproxEqual(enc.Speed_mps, LREAL#15.707963267948966, LREAL#1.0E-9), expected := TRUE);
            enc.UpdateFromEncoder(counts := UDINT#512, now_ns := LINT#20000000);
            Equal(actual := ApproxEqual(enc.Travel_m, LREAL#0.3141592653589793, LREAL#1.0E-12), expected := TRUE);
            enc.UpdateFromEncoder(counts := UDINT#600, now_ns := LINT#20000000);      // no time passed
            Equal(actual := enc.BadSteps, expected := UDINT#1);
        END_METHOD

        // 2 m/s for 1 s in 10 ms steps: 2 m.
        {Test}
        METHOD PUBLIC from_the_speed
            VAR_TEMP
                k : INT;
            END_VAR
            FOR k := 0 TO 100 DO
                spd.UpdateFromSpeed(speed := LREAL#2.0, now_ns := TO_LINT(k) * LINT#10000000);
            END_FOR;
            Equal(actual := ApproxEqual(spd.Travel_m, LREAL#2.0, LREAL#1.0E-9), expected := TRUE);
            // 60 rpm on 0.05 m: 0.314 m/s
            spd.UpdateFromRpm(rpm := LREAL#60.0, now_ns := LINT#1010000000);
            Equal(actual := ApproxEqual(spd.Speed_mps, LREAL#0.3141592653589793, LREAL#1.0E-12), expected := TRUE);
        END_METHOD
    END_CLASS

    {TestFixture}
    CLASS ParcelTrackerTest
        VAR
            t : ParcelTracker;
            size : Dimensions;
            id1, id2 : UDINT;
            h1, h2, found : Handle;
            st : Status;
            pos : LREAL;
        END_VAR

        // Two parcels inducted 0.5 m of belt travel apart; positions follow the belt.
        {Test}
        METHOD PUBLIC positions_follow_the_belt
            st := t.Induct(size := size, origin_m := LREAL#0.0, beltTravel_m := LREAL#10.0, now_ns := LINT#0,
                           id => id1, handle => h1);
            st := t.Induct(size := size, origin_m := LREAL#0.0, beltTravel_m := LREAL#10.5, now_ns := LINT#1,
                           id => id2, handle => h2);
            Equal(actual := id1, expected := UDINT#1);
            Equal(actual := id2, expected := UDINT#2);
            st := t.PositionOf(handle := h1, beltTravel_m := LREAL#12.0, position_m => pos);
            Equal(actual := pos, expected := LREAL#2.0);
            st := t.PositionOf(handle := h2, beltTravel_m := LREAL#12.0, position_m => pos);
            Equal(actual := pos, expected := LREAL#1.5);
            // a photo-eye at 2.1 m sees parcel 1 (it slipped 0.1 m): resync
            found := t.FindAt(position_m := LREAL#2.1, tolerance_m := LREAL#0.2, beltTravel_m := LREAL#12.0);
            Equal(actual := found.Index, expected := h1.Index);
            st := t.Resync(handle := found, actual_m := LREAL#2.1, beltTravel_m := LREAL#12.0);
            st := t.PositionOf(handle := h1, beltTravel_m := LREAL#13.0, position_m => pos);
            Equal(actual := pos, expected := LREAL#3.1);
            // nothing near 9 m: unexpected
            found := t.FindAt(position_m := LREAL#9.0, tolerance_m := LREAL#0.2, beltTravel_m := LREAL#13.0);
            Equal(actual := found.Index, expected := DINT#-1);
            Equal(actual := t.Unexpected, expected := UDINT#0);         // FindAt is a query
            t.ReportUnexpected();
            Equal(actual := t.Unexpected, expected := UDINT#1);
            // parcel 1 leaves; its handle is stale
            Equal(actual := t.Leave(h1) = Status#Ok, expected := TRUE);
            Equal(actual := t.PositionOf(handle := h1, beltTravel_m := LREAL#13.0, position_m => pos) = Status#Invalid, expected := TRUE);
            Equal(actual := t.Count(), expected := DINT#1);
        END_METHOD
    END_CLASS

    // Decision 6: alarms with code and text.
    {TestFixture}
    CLASS AlarmListTest
        VAR
            a : AlarmList;                          // raise_clear_acknowledge only
            full : AlarmList;                       // overflow_is_counted only
            st : Status;
        END_VAR

        {Test}
        METHOD PUBLIC raise_clear_acknowledge
            st := a.Raise(code := UINT#1001, level := Severity#Fault, source := UINT#11,
                          text := 'Belt 1 jam at the induct', now_ns := LINT#5);
            st := a.Raise(code := UINT#2001, level := Severity#Warning, text := 'Scanner no-read rate high',
                          now_ns := LINT#6);
            Equal(actual := a.Count, expected := INT#2);
            Equal(actual := a.ActiveCount, expected := INT#2);
            Equal(actual := a.Highest = Severity#Fault, expected := TRUE);
            Equal(actual := a.Items[0].Text, expected := 'Belt 1 jam at the induct');
            // raised again while active: still one entry
            st := a.Raise(code := UINT#1001, level := Severity#Fault, source := UINT#11,
                          text := 'Belt 1 jam at the induct', now_ns := LINT#9);
            Equal(actual := a.Count, expected := INT#2);
            Equal(actual := a.Items[0].RaisedAt_ns, expected := LINT#5);
            // cleared but not acknowledged: listed, inactive
            st := a.Clear(code := UINT#1001, source := UINT#11);
            Equal(actual := a.IsActive(code := UINT#1001, source := UINT#11), expected := FALSE);
            Equal(actual := a.Count, expected := INT#2);
            Equal(actual := a.Highest = Severity#Warning, expected := TRUE);
            // acknowledged: the cleared one goes, the active one stays
            a.AcknowledgeAll();
            Equal(actual := a.Count, expected := INT#1);
            Equal(actual := a.Items[0].Code, expected := UINT#2001);
            Equal(actual := a.UnacknowledgedCount, expected := INT#0);
            Equal(actual := a.Clear(code := UINT#2001) = Status#Ok, expected := TRUE);
            Equal(actual := a.Count, expected := INT#0);
            Equal(actual := a.Clear(code := UINT#7) = Status#NotFound, expected := TRUE);
        END_METHOD

        {Test}
        METHOD PUBLIC overflow_is_counted
            VAR_TEMP
                k : INT;
            END_VAR
            FOR k := 1 TO 33 DO
                st := full.Raise(code := TO_UINT(k), level := Severity#Info, text := 'x', now_ns := LINT#0);
            END_FOR;
            Equal(actual := full.Count, expected := full.CAPACITY);
            Equal(actual := full.Overflows, expected := UDINT#1);
        END_METHOD
    END_CLASS

    {TestFixture}
    CLASS ControlBoxTest
        VAR
            box : ControlBox;                       // start_fault_stop only
            held : ControlBox;                      // start_held_through_stop only
            latched : ControlBox;                   // e_stop_waits_for_reset only
            ledStart, ledStop, ledError, buzzer : BOOL;
            pressed : ControlBox;                   // a_fault_shows_while_reset_is_pressed only
        END_VAR

        // START held 500 ms: AUTO; a fault: ERROR; STOP: STOP; E-stop wins.
        {Test}
        METHOD PUBLIC start_fault_stop
            box.Update(start := TRUE, stop := FALSE, emergency_stop := FALSE, reset := FALSE, now_ns := LINT#0,
                       led_start := ledStart, led_stop := ledStop, led_error := ledError, buzz_error := buzzer);
            Equal(actual := box.State = MachineState#STOP, expected := TRUE);
            box.Update(start := TRUE, stop := FALSE, emergency_stop := FALSE, reset := FALSE, now_ns := LINT#500000000,
                       led_start := ledStart, led_stop := ledStop, led_error := ledError, buzz_error := buzzer);
            Equal(actual := box.State = MachineState#AUTO, expected := TRUE);
            Equal(actual := ledStart, expected := TRUE);
            box.StatusWords.PushBack(WORD#16#0101);
            box.Update(start := FALSE, stop := FALSE, emergency_stop := FALSE, reset := FALSE, now_ns := LINT#600000000,
                       led_start := ledStart, led_stop := ledStop, led_error := ledError, buzz_error := buzzer);
            Equal(actual := box.State = MachineState#ERROR, expected := TRUE);
            Equal(actual := buzzer, expected := TRUE);
            box.Update(start := FALSE, stop := FALSE, emergency_stop := TRUE, reset := FALSE, now_ns := LINT#700000000,
                       led_start := ledStart, led_stop := ledStop, led_error := ledError, buzz_error := buzzer);
            Equal(actual := box.State = MachineState#EMERGENCY_STOP, expected := TRUE);
            box.Update(start := FALSE, stop := TRUE, emergency_stop := FALSE, reset := FALSE, now_ns := LINT#800000000,
                       led_start := ledStart, led_stop := ledStop, led_error := ledError, buzz_error := buzzer);
            Equal(actual := box.State = MachineState#STOP, expected := TRUE);
            Equal(actual := ledStop, expected := TRUE);
        END_METHOD

        // START held through a STOP: no AUTO when STOP is released, only
        // after a further 500 ms hold.
        {Test}
        METHOD PUBLIC start_held_through_stop
            held.Update(start := TRUE, stop := FALSE, emergency_stop := FALSE, reset := FALSE, now_ns := LINT#0,
                        led_start := ledStart, led_stop := ledStop, led_error := ledError, buzz_error := buzzer);
            held.Update(start := TRUE, stop := TRUE, emergency_stop := FALSE, reset := FALSE, now_ns := LINT#600000000,
                        led_start := ledStart, led_stop := ledStop, led_error := ledError, buzz_error := buzzer);
            Equal(actual := held.State = MachineState#STOP, expected := TRUE);
            held.Update(start := TRUE, stop := FALSE, emergency_stop := FALSE, reset := FALSE, now_ns := LINT#700000000,
                        led_start := ledStart, led_stop := ledStop, led_error := ledError, buzz_error := buzzer);
            Equal(actual := held.State = MachineState#STOP, expected := TRUE);
            held.Update(start := TRUE, stop := FALSE, emergency_stop := FALSE, reset := FALSE, now_ns := LINT#1100000000,
                        led_start := ledStart, led_stop := ledStop, led_error := ledError, buzz_error := buzzer);
            Equal(actual := held.State = MachineState#STOP, expected := TRUE);
            held.Update(start := TRUE, stop := FALSE, emergency_stop := FALSE, reset := FALSE, now_ns := LINT#1200000000,
                        led_start := ledStart, led_stop := ledStop, led_error := ledError, buzz_error := buzzer);
            Equal(actual := held.State = MachineState#AUTO, expected := TRUE);
        END_METHOD

        // E-stop released: still EMERGENCY_STOP, the error lamp still
        // flashing, START ignored; RESET held 500 ms, then released: STOP.
        {Test}
        METHOD PUBLIC e_stop_waits_for_reset
            latched.Update(start := FALSE, stop := FALSE, emergency_stop := TRUE, reset := FALSE, now_ns := LINT#0,
                           led_start := ledStart, led_stop := ledStop, led_error := ledError, buzz_error := buzzer);
            Equal(actual := ledError, expected := TRUE);                      // Flash: on for the first 0.5 s
            latched.Update(start := TRUE, stop := FALSE, emergency_stop := FALSE, reset := FALSE, now_ns := LINT#100000000,
                           led_start := ledStart, led_stop := ledStop, led_error := ledError, buzz_error := buzzer);
            latched.Update(start := TRUE, stop := FALSE, emergency_stop := FALSE, reset := FALSE, now_ns := LINT#700000000,
                           led_start := ledStart, led_stop := ledStop, led_error := ledError, buzz_error := buzzer);
            Equal(actual := latched.State = MachineState#EMERGENCY_STOP, expected := TRUE);
            Equal(actual := ledError, expected := FALSE);                     // ... off for the next 0.5 s
            Equal(actual := buzzer, expected := TRUE);
            Equal(actual := latched.StateSince_ns, expected := LINT#0);
            latched.Update(start := FALSE, stop := FALSE, emergency_stop := FALSE, reset := TRUE, now_ns := LINT#800000000,
                           led_start := ledStart, led_stop := ledStop, led_error := ledError, buzz_error := buzzer);
            latched.Update(start := FALSE, stop := FALSE, emergency_stop := FALSE, reset := TRUE, now_ns := LINT#1300000000,
                           led_start := ledStart, led_stop := ledStop, led_error := ledError, buzz_error := buzzer);
            Equal(actual := latched.State = MachineState#RESET, expected := TRUE);
            latched.Update(start := FALSE, stop := FALSE, emergency_stop := FALSE, reset := FALSE, now_ns := LINT#1400000000,
                           led_start := ledStart, led_stop := ledStop, led_error := ledError, buzz_error := buzzer);
            Equal(actual := latched.State = MachineState#STOP, expected := TRUE);
            Equal(actual := ledStop, expected := TRUE);
        END_METHOD

        // A fault shows while RESET is pressed but not yet held; a hold time
        // <= 0 is refused.
        {Test}
        METHOD PUBLIC a_fault_shows_while_reset_is_pressed
            Equal(actual := pressed.Configure(holdFor_ns := LINT#0) = Status#Invalid, expected := TRUE);
            pressed.StatusWords.PushBack(WORD#16#0102);
            pressed.Update(start := FALSE, stop := FALSE, emergency_stop := FALSE, reset := TRUE, now_ns := LINT#0,
                           led_start := ledStart, led_stop := ledStop, led_error := ledError, buzz_error := buzzer);
            Equal(actual := pressed.State = MachineState#ERROR, expected := TRUE);
            pressed.Update(start := FALSE, stop := FALSE, emergency_stop := FALSE, reset := TRUE, now_ns := LINT#600000000,
                           led_start := ledStart, led_stop := ledStop, led_error := ledError, buzz_error := buzzer);
            Equal(actual := pressed.State = MachineState#RESET, expected := TRUE);
            Equal(actual := pressed.StatusWords.Size(), expected := DINT#0);
            pressed.StatusWords.PushBack(WORD#16#0103);                     // raised while RESET is still held
            pressed.Update(start := FALSE, stop := FALSE, emergency_stop := FALSE, reset := TRUE, now_ns := LINT#700000000,
                           led_start := ledStart, led_stop := ledStop, led_error := ledError, buzz_error := buzzer);
            Equal(actual := pressed.StatusWords.Size(), expected := DINT#1);           // kept, not cleared again
        END_METHOD
    END_CLASS

    {TestFixture}
    CLASS ParcelDispatcherTest
        VAR
            d : ParcelDispatcher;                   // admit_move_retire only
            queue : ParcelDispatcher;               // a_full_queue_is_counted only
            slots : ParcelDispatcher;               // full_tracking_is_counted only
        END_VAR

        // Requests are admitted on the next Update; positions move with the
        // belt; a parcel past TRACK_LENGTH (5 m) is retired.
        {Test}
        METHOD PUBLIC admit_move_retire
            VAR_TEMP
                active : BOOL;
                id : UDINT;
                x, y : REAL;
            END_VAR
            Equal(actual := d.SubmitRequest(posX := REAL#0.0, posY := REAL#0.2, width := REAL#0.3, length := REAL#0.4),
                  expected := UDINT#1);
            Equal(actual := d.SubmitRequest(posX := REAL#4.5, posY := REAL#0.2, width := REAL#0.3, length := REAL#0.4),
                  expected := UDINT#2);
            d.Update(beltVel := REAL#1.0, now_ns := LINT#0);                  // admits; the clock starts
            Equal(actual := d.ActiveCount, expected := INT#2);
            d.GetTracked(slot := INT#0, active => active, parcelId => id, posX => x, posY => y);
            Equal(actual := id, expected := UDINT#1);
            Equal(actual := x, expected := REAL#0.0);
            d.Update(beltVel := REAL#1.0, now_ns := LINT#1000000000);         // 1 m
            Equal(actual := d.ActiveCount, expected := INT#1);                // parcel 2 at 5.5 m: retired
            d.GetTracked(slot := INT#0, active => active, parcelId => id, posX => x, posY => y);
            Equal(actual := x, expected := REAL#1.0);
            d.GetTracked(slot := INT#1, active => active, parcelId => id, posX => x, posY => y);
            Equal(actual := active, expected := FALSE);
        END_METHOD

        // 32 requests fit in the queue; the 33rd is refused (id 0) and counted.
        {Test}
        METHOD PUBLIC a_full_queue_is_counted
            VAR_TEMP
                k : INT;
            END_VAR
            FOR k := 1 TO 32 DO
                queue.SubmitRequest(posX := REAL#0.0, posY := REAL#0.0, width := REAL#0.1, length := REAL#0.1);
            END_FOR;
            Equal(actual := queue.SubmitRequest(posX := REAL#0.0, posY := REAL#0.0, width := REAL#0.1, length := REAL#0.1),
                  expected := UDINT#0);
            Equal(actual := queue.DroppedRequestCount, expected := UDINT#1);
        END_METHOD

        // 9 requests, 8 tracking slots: one is dropped (counted).
        {Test}
        METHOD PUBLIC full_tracking_is_counted
            VAR_TEMP
                k : INT;
            END_VAR
            FOR k := 1 TO 9 DO
                slots.SubmitRequest(posX := REAL#0.0, posY := REAL#0.0, width := REAL#0.1, length := REAL#0.1);
            END_FOR;
            slots.Update(beltVel := REAL#0.0, now_ns := LINT#0);
            Equal(actual := slots.ActiveCount, expected := INT#8);
            Equal(actual := slots.DroppedTrackingCount, expected := UDINT#1);
        END_METHOD
    END_CLASS

    {TestFixture}
    CLASS ConveyorSyncControllerTest
        VAR
            c : ConveyorSyncController;
            unlimited : ConveyorSyncController;     // no_limit_no_move only
        END_VAR

        // A parcel at 0.5 m/s closing on a 1.5 m/s target slot (2 m/s^2): the
        // required gap is 0.375 m. The gap goes 1.0 -> 0.25 m in 1 s: the
        // move triggers at 0.833 s from 0.375 m; 0.75 s of ramp later the
        // reference is the target speed.
        {Test}
        METHOD PUBLIC triggers_at_the_required_gap
            VAR_TEMP
                v, x, vr, ar : LREAL;
            END_VAR
            c.Update(now_ns := LINT#0, targetPos := LREAL#0.0, targetVel := LREAL#1.5, parcelPos := LREAL#1.0,
                     parcelVel := LREAL#0.5, beltVel := LREAL#0.5, maxAccel := LREAL#2.0,
                     vCmd => v, xRef => x, vRef => vr, aRef => ar);
            Equal(actual := c.Active, expected := FALSE);
            Equal(actual := v, expected := LREAL#0.5);                        // follows the parcel until then
            c.Update(now_ns := LINT#1000000000, targetPos := LREAL#0.0, targetVel := LREAL#1.5, parcelPos := LREAL#0.25,
                     parcelVel := LREAL#0.5, beltVel := LREAL#0.5, maxAccel := LREAL#2.0,
                     vCmd => v, xRef => x, vRef => vr, aRef => ar);
            Equal(actual := c.Active, expected := TRUE);
            Equal(actual := vr > LREAL#0.5 AND vr < LREAL#1.5, expected := TRUE);   // in the ramp
            c.Update(now_ns := LINT#2000000000, targetPos := LREAL#0.0, targetVel := LREAL#1.5, parcelPos := LREAL#1.0,
                     parcelVel := LREAL#1.5, beltVel := LREAL#1.5, maxAccel := LREAL#2.0,
                     vCmd => v, xRef => x, vRef => vr, aRef => ar);
            Equal(actual := ApproxEqual(vr, LREAL#1.5, LREAL#1.0E-9), expected := TRUE);
            Equal(actual := ar, expected := LREAL#0.0);
            // xRef: from 0.375 m, 0.75 s of ramp (0.75 m) + 0.4167 s at 1.5 m/s
            Equal(actual := ApproxEqual(x, LREAL#1.75, LREAL#1.0E-6), expected := TRUE);
            c.Reset();
            Equal(actual := c.Active, expected := FALSE);
        END_METHOD

        // No acceleration limit (0): no sync move ever starts; counted.
        {Test}
        METHOD PUBLIC no_limit_no_move
            VAR_TEMP
                v, x, vr, ar : LREAL;
            END_VAR
            unlimited.Update(now_ns := LINT#0, targetPos := LREAL#0.0, targetVel := LREAL#1.5, parcelPos := LREAL#1.0,
                             parcelVel := LREAL#0.5, beltVel := LREAL#0.5, maxAccel := LREAL#0.0,
                             vCmd => v, xRef => x, vRef => vr, aRef => ar);
            unlimited.Update(now_ns := LINT#1000000000, targetPos := LREAL#0.0, targetVel := LREAL#1.5, parcelPos := LREAL#-0.5,
                             parcelVel := LREAL#0.5, beltVel := LREAL#0.5, maxAccel := LREAL#0.0,
                             vCmd => v, xRef => x, vRef => vr, aRef => ar);
            Equal(actual := unlimited.Active, expected := FALSE);
            Equal(actual := unlimited.InvalidInputs > UDINT#0, expected := TRUE);
            Equal(actual := v, expected := LREAL#0.5);                          // it keeps following the parcel
        END_METHOD
    END_CLASS

END_NAMESPACE
