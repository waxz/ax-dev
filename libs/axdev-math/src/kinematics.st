USING System.Math;

// Kinematics: the integration step and the motion profiles of the merge /
// sync control. (A drive's feedback to plant units: drive_feedback.st.)
//
// Time is passed in as nanoseconds (LINT), the unit of AxDev.Schedule.
NAMESPACE AxDev.Math

    /// pi, to LREAL precision.
    FUNCTION Pi : LREAL
        Pi := LREAL#3.141592653589793;
    END_FUNCTION

    /// Distance (m) moved at speed_mps during dt_ns.
    FUNCTION Travel : LREAL
        VAR_INPUT
            speed_mps : LREAL;
            dt_ns : LINT;
        END_VAR
        Travel := speed_mps * TO_LREAL(dt_ns) * LREAL#1.0E-9;
    END_FUNCTION

    /// The safety gap (m) needed before a synchronization move from v0_mps to
    /// vf_mps can start without exceeding the belt's max acceleration aMax_mps2:
    ///   0.75 * (vf - v0)^2 / aMax, or 0 if vf <= v0 (no acceleration needed).
    /// (Port of belt/controller.py's required_gap.)
    FUNCTION RequiredGap : LREAL
        VAR_INPUT
            v0_mps : LREAL;
            vf_mps : LREAL;
            aMax_mps2 : LREAL;
        END_VAR
        VAR_OUTPUT
            valid : BOOL;                   // FALSE: aMax_mps2 <= 0; the 0 returned does not mean "no gap needed"
        END_VAR
        VAR_TEMP
            dv : LREAL;
        END_VAR

        valid := aMax_mps2 > LREAL#0.0;
        dv := vf_mps - v0_mps;
        IF dv <= LREAL#0.0 OR NOT valid THEN
            RequiredGap := LREAL#0.0;
            RETURN;
        END_IF;
        RequiredGap := LREAL#0.75 * (dv * dv) / aMax_mps2;
    END_FUNCTION

    /// The time (s) at which the gap crosses threshold_m, linearly
    /// interpolated between the samples (t0_s, gap0_m) and (t1_s, gap1_m);
    /// clamped to [t0_s, t1_s].
    FUNCTION InterpolateCrossing : LREAL
        VAR_INPUT
            t0_s : LREAL;
            t1_s : LREAL;
            gap0_m : LREAL;
            gap1_m : LREAL;
            threshold_m : LREAL;
        END_VAR
        VAR_TEMP
            denom : LREAL;
            alpha : LREAL;
        END_VAR

        denom := gap0_m - gap1_m;
        IF ABS(denom) < LREAL#1.0E-9 THEN
            alpha := LREAL#0.0;
        ELSE
            alpha := (gap0_m - threshold_m) / denom;
        END_IF;
        alpha := MIN(MAX(alpha, LREAL#0.0), LREAL#1.0);
        InterpolateCrossing := t0_s + alpha * (t1_s - t0_s);
    END_FUNCTION

    /// A C1-smooth (smoothstep) velocity profile from v0_mps to vf_mps,
    /// bounded by aMax_mps2: the reference velocity (m/s) t_s seconds after
    /// the trigger; a_mps2 / x_m receive the reference acceleration and the
    /// displacement since the trigger.
    FUNCTION EvalSmoothstepProfile : LREAL
        VAR_INPUT
            v0_mps : LREAL;
            vf_mps : LREAL;
            aMax_mps2 : LREAL;
            t_s : LREAL;
        END_VAR
        VAR_OUTPUT
            a_mps2 : LREAL;
            x_m : LREAL;
            valid : BOOL;                   // FALSE: aMax_mps2 <= 0, so the result jumps to vf_mps with no ramp
        END_VAR
        VAR_TEMP
            dv : LREAL;
            rampTime_s : LREAL;
            s : LREAL;
            xRamp_m : LREAL;
        END_VAR

        valid := aMax_mps2 > LREAL#0.0;
        dv := vf_mps - v0_mps;
        IF dv <= LREAL#0.0 OR NOT valid THEN
            a_mps2 := LREAL#0.0;
            x_m := vf_mps * MAX(t_s, LREAL#0.0);
            EvalSmoothstepProfile := vf_mps;
            RETURN;
        END_IF;

        rampTime_s := LREAL#1.5 * dv / aMax_mps2;

        IF t_s <= LREAL#0.0 THEN
            a_mps2 := LREAL#0.0;
            x_m := LREAL#0.0;
            EvalSmoothstepProfile := v0_mps;
            RETURN;
        END_IF;

        IF t_s >= rampTime_s THEN
            xRamp_m := (v0_mps + vf_mps) / LREAL#2.0 * rampTime_s;
            a_mps2 := LREAL#0.0;
            x_m := xRamp_m + vf_mps * (t_s - rampTime_s);
            EvalSmoothstepProfile := vf_mps;
            RETURN;
        END_IF;

        s := t_s / rampTime_s;
        a_mps2 := (dv / rampTime_s) * (LREAL#6.0 * s - LREAL#6.0 * (s * s));
        x_m := v0_mps * t_s
            + dv * (t_s * t_s * t_s) / (rampTime_s * rampTime_s)
            - dv * (t_s * t_s * t_s * t_s) / (LREAL#2.0 * (rampTime_s * rampTime_s * rampTime_s));
        EvalSmoothstepProfile := v0_mps + dv * (LREAL#3.0 * (s * s) - LREAL#2.0 * (s * s * s));
    END_FUNCTION

END_NAMESPACE
