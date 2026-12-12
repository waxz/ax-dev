USING System.Math;

// AxDev.Math - numeric helpers on top of System.Math (which has Abs, Min,
// Max, Clamp, Sqrt, the trigonometry): interpolation, tolerant comparison,
// safe division, angles.
NAMESPACE AxDev.Math

    /// a + (b - a) * t (t = 0: a, t = 1: b; not clamped).
    FUNCTION Lerp : LREAL
        VAR_INPUT
            a : LREAL;
            b : LREAL;
            t : LREAL;
        END_VAR
        Lerp := a + (b - a) * t;
    END_FUNCTION

    /// Where x lies between a and b, as 0..1 (not clamped); 0 when a = b.
    FUNCTION InverseLerp : LREAL
        VAR_INPUT
            a : LREAL;
            b : LREAL;
            x : LREAL;
        END_VAR
        IF ABS(b - a) < LREAL#1.0E-12 THEN
            InverseLerp := LREAL#0.0;
        ELSE
            InverseLerp := (x - a) / (b - a);
        END_IF;
    END_FUNCTION

    /// The smoothstep curve 3t^2 - 2t^3 of t clamped to 0..1: 0 at 0, 1 at 1,
    /// flat at both ends.
    FUNCTION Smoothstep : LREAL
        VAR_INPUT
            t : LREAL;
        END_VAR
        VAR_TEMP
            s : LREAL;
        END_VAR
        s := Clamp(value := t, min := LREAL#0.0, max := LREAL#1.0);
        Smoothstep := s * s * (LREAL#3.0 - LREAL#2.0 * s);
    END_FUNCTION

    /// |a - b| <= tolerance.
    FUNCTION ApproxEqual : BOOL
        VAR_INPUT
            a : LREAL;
            b : LREAL;
            tolerance : LREAL;
        END_VAR
        ApproxEqual := ABS(a - b) <= tolerance;
    END_FUNCTION

    /// a / b, or fallback when |b| is (almost) zero - never a division by zero.
    FUNCTION SafeDiv : LREAL
        VAR_INPUT
            a : LREAL;
            b : LREAL;
            fallback : LREAL;
        END_VAR
        IF ABS(b) < LREAL#1.0E-12 THEN
            SafeDiv := fallback;
        ELSE
            SafeDiv := a / b;
        END_IF;
    END_FUNCTION

    /// An angle in degrees brought into (-180, 180].
    FUNCTION WrapAngleDeg : LREAL
        VAR_INPUT
            angle_deg : LREAL;
        END_VAR
        VAR_TEMP
            a : LREAL;
        END_VAR
        a := FMod(x := angle_deg, y := LREAL#360.0);
        IF a > LREAL#180.0 THEN
            a := a - LREAL#360.0;
        ELSIF a <= LREAL#-180.0 THEN
            a := a + LREAL#360.0;
        END_IF;
        WrapAngleDeg := a;
    END_FUNCTION

END_NAMESPACE
