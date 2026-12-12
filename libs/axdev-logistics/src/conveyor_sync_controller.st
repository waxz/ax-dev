USING System.Math;  // ABS, MIN, MAX
USING AxDev.Math;    // RequiredGap, InterpolateCrossing, EvalSmoothstepProfile

NAMESPACE AxDev.Logistics

/// LEGACY - before the network design (docs/design/conveyor-network.md); kept
/// for its own tests. A new line uses the induction's sync control of design 4.8 (plan 3a.4, not built yet).
///
/// Closed-loop controller that synchronizes a conveyor belt to a moving target
/// slot: waits until the parcel-to-target gap crosses the required braking/
/// accel distance, then drives the belt through a smoothstep velocity ramp
/// with proportional position-tracking feedback.
///
/// The Python reference (belt/controller.py) uses NaN sentinels to mark
/// "no previous sample yet" / "no reference yet while inactive". ST has no
/// portable NaN handling, so this port uses explicit BOOL flags instead:
/// `_previousInitialized` gates the first-sample bootstrap, and the public
/// `Active` flag tells the caller whether XRef/VRef/ARef are meaningful.
CLASS FINAL ConveyorSyncController
    VAR CONSTANT PUBLIC
        KP : LREAL := LREAL#8.0; // proportional gain on position tracking error
    END_VAR

    VAR PUBLIC
        Active : BOOL := FALSE; // TRUE once the sync move has been triggered
        InvalidInputs : UDINT := UDINT#0; // scans with maxAccel <= 0 (no sync move can start)
    END_VAR

    VAR PRIVATE
        _targetVelocity : LREAL := LREAL#0.0;
        _maxAcceleration : LREAL := LREAL#0.0;

        _trigger_ns : LINT := LINT#0;
        _triggerPosition : LREAL := LREAL#0.0;
        _triggerVelocity : LREAL := LREAL#0.0;

        _previousInitialized : BOOL := FALSE;
        _previous_ns : LINT := LINT#0;
        _previousGap : LREAL := LREAL#0.0;
        _previousParcelPos : LREAL := LREAL#0.0;
        _previousParcelVel : LREAL := LREAL#0.0;
    END_VAR

    METHOD PUBLIC Reset
        THIS.Active := FALSE;
        THIS._trigger_ns := LINT#0;
        THIS._triggerPosition := LREAL#0.0;
        THIS._triggerVelocity := LREAL#0.0;
        THIS._previousInitialized := FALSE;
        THIS._previous_ns := LINT#0;
        THIS._previousGap := LREAL#0.0;
        THIS._previousParcelPos := LREAL#0.0;
        THIS._previousParcelVel := LREAL#0.0;
    END_METHOD

    /// Runs one control cycle. Call once per task cycle with the current
    /// time and the latest target/parcel/belt measurements. Times are kept
    /// in ns and only their differences become seconds, so precision does
    /// not fall as now_ns grows.
    METHOD PUBLIC Update
        VAR_INPUT
            now_ns : LINT;
            targetPos : LREAL;
            targetVel : LREAL;
            parcelPos : LREAL;
            parcelVel : LREAL;
            beltVel : LREAL; // unused by the control law; kept for interface parity with the Python reference
            maxAccel : LREAL;
        END_VAR
        VAR_OUTPUT
            vCmd : LREAL; // commanded belt velocity (m/s)
            xRef : LREAL; // planner reference position (m), meaningful only while Active
            vRef : LREAL; // planner reference velocity (m/s), meaningful only while Active
            aRef : LREAL; // planner reference acceleration (m/s^2), meaningful only while Active
        END_VAR
        VAR_TEMP
            gapNow : LREAL;
            reqGap : LREAL;
            gapValid : BOOL;
            crossed : BOOL;
            tCross : LREAL;
            denom : LREAL;
            alpha : LREAL;
            elapsed : LREAL;
            xRel : LREAL;
            step : LREAL;                   // s since the previous sample
        END_VAR

        THIS._targetVelocity := targetVel;
        THIS._maxAcceleration := maxAccel;

        gapNow := parcelPos - targetPos;

        IF NOT THIS._previousInitialized THEN
            THIS._previousGap := gapNow;
            THIS._previous_ns := now_ns;
            THIS._previousParcelPos := parcelPos;
            THIS._previousParcelVel := parcelVel;
            THIS._previousInitialized := TRUE;
        END_IF;
        step := TO_LREAL(now_ns - THIS._previous_ns) * LREAL#1.0E-9;

        // Trigger logic: fire once the gap crosses the required stopping/accel distance.
        IF NOT THIS.Active THEN
            reqGap := RequiredGap(
                v0_mps := parcelVel,
                vf_mps := THIS._targetVelocity,
                aMax_mps2 := THIS._maxAcceleration,
                valid => gapValid
            );
            // No usable acceleration limit: never trigger a sync move on a
            // meaningless gap of 0 (counted); the belt keeps following.
            IF NOT gapValid THEN
                InvalidInputs := InvalidInputs + UDINT#1;
            END_IF;
            crossed := gapValid AND (THIS._previousGap > reqGap) AND (gapNow <= reqGap);

            IF crossed THEN
                // In s from the previous sample.
                tCross := InterpolateCrossing(
                    t0_s := LREAL#0.0,
                    t1_s := step,
                    gap0_m := THIS._previousGap,
                    gap1_m := gapNow,
                    threshold_m := reqGap
                );
                THIS.Active := TRUE;
                THIS._trigger_ns := THIS._previous_ns + TO_LINT(tCross * LREAL#1.0E9);

                denom := step;
                IF ABS(denom) < LREAL#1.0E-9 THEN
                    alpha := LREAL#0.0;
                ELSE
                    alpha := tCross / denom;
                END_IF;
                alpha := MIN(MAX(alpha, LREAL#0.0), LREAL#1.0);

                THIS._triggerPosition := THIS._previousParcelPos + alpha * (parcelPos - THIS._previousParcelPos);
                THIS._triggerVelocity := THIS._previousParcelVel + alpha * (parcelVel - THIS._previousParcelVel);
            END_IF;
        END_IF;

        // Planner + closed-loop control.
        IF THIS.Active THEN
            elapsed := MAX(TO_LREAL(now_ns - THIS._trigger_ns) * LREAL#1.0E-9, LREAL#0.0);
            vRef := EvalSmoothstepProfile(
                v0_mps := THIS._triggerVelocity,
                vf_mps := THIS._targetVelocity,
                aMax_mps2 := THIS._maxAcceleration,
                t_s := elapsed,
                a_mps2 => aRef,
                x_m => xRel
            );
            xRef := THIS._triggerPosition + xRel;
            vCmd := vRef + KP * (xRef - parcelPos);
        ELSE
            vCmd := parcelVel;
            xRef := LREAL#0.0;
            vRef := LREAL#0.0;
            aRef := LREAL#0.0;
        END_IF;

        THIS._previousGap := gapNow;
        THIS._previous_ns := now_ns;
        THIS._previousParcelPos := parcelPos;
        THIS._previousParcelVel := parcelVel;
    END_METHOD
END_CLASS

END_NAMESPACE
