USING System.Math;          // Sqrt, Atan2, Abs, Cos, Sin, FMod
USING AxDev.Types;          // Status
USING AxDev.Logistics;      // Point3, PathSegment, SegmentKind

// A carrier's path as data (design section 15, review 31): one straight
// line or one arc, PathSegment, made by LinePath / ArcPath and read by
// PathPoseAt / PathLocate. The same formulas as ConveyorPath (the first
// generation) and tools/plant_geometry.py.
NAMESPACE AxDev.Logistics.Line

    /// A straight path from startPoint to endPoint (where loads enter, where
    /// they leave). Length_um 0: no horizontal length (refused: a vertical
    /// path is an elevator's).
    FUNCTION LinePath : PathSegment
        VAR_INPUT
            startPoint : Point3;
            endPoint : Point3;
        END_VAR
        VAR_TEMP
            dx, dy, dz, horizontal : LREAL;
        END_VAR
        dx := endPoint.X_m - startPoint.X_m;
        dy := endPoint.Y_m - startPoint.Y_m;
        dz := endPoint.Z_m - startPoint.Z_m;
        horizontal := Sqrt(dx * dx + dy * dy);
        IF horizontal < LREAL#1.0E-4 THEN
            RETURN;                                     // Length_um stays 0
        END_IF;
        LinePath.Kind := SegmentKind#Line;
        LinePath.StartPoint := startPoint;
        LinePath.EndPoint := endPoint;
        LinePath.Yaw_rad := Atan2(dy, dx);
        LinePath.Length_um := TO_LINT(Sqrt(horizontal * horizontal + dz * dz) * LREAL#1.0E6);
    END_FUNCTION

    /// A circular arc around center (ccw: it turns left), start and end at the
    /// same radius. Length_um 0: refused (a zero radius, unequal radii).
    FUNCTION ArcPath : PathSegment
        VAR_INPUT
            startPoint : Point3;
            endPoint : Point3;
            center : Point3;
            ccw : BOOL;
        END_VAR
        VAR_TEMP
            r0, r1, sweep, planar, dz : LREAL;
        END_VAR
        r0 := Sqrt((startPoint.X_m - center.X_m) * (startPoint.X_m - center.X_m)
                   + (startPoint.Y_m - center.Y_m) * (startPoint.Y_m - center.Y_m));
        r1 := Sqrt((endPoint.X_m - center.X_m) * (endPoint.X_m - center.X_m)
                   + (endPoint.Y_m - center.Y_m) * (endPoint.Y_m - center.Y_m));
        IF r0 < LREAL#1.0E-4 OR Abs(r1 - r0) > LREAL#1.0E-4 THEN
            RETURN;
        END_IF;
        ArcPath.Kind := SegmentKind#Arc;
        ArcPath.StartPoint := startPoint;
        ArcPath.EndPoint := endPoint;
        ArcPath.Center := center;
        ArcPath.Ccw := ccw;
        ArcPath.Radius_m := r0;
        ArcPath.StartAngle_rad := Atan2(startPoint.Y_m - center.Y_m, startPoint.X_m - center.X_m);
        sweep := Atan2(endPoint.Y_m - center.Y_m, endPoint.X_m - center.X_m) - ArcPath.StartAngle_rad;
        IF ccw AND sweep <= LREAL#0.0 THEN
            sweep := sweep + LREAL#6.283185307179586;
        ELSIF NOT ccw AND sweep >= LREAL#0.0 THEN
            sweep := sweep - LREAL#6.283185307179586;
        END_IF;
        ArcPath.Sweep_rad := sweep;
        planar := r0 * Abs(sweep);
        dz := endPoint.Z_m - startPoint.Z_m;
        ArcPath.Length_um := TO_LINT(Sqrt(planar * planar + dz * dz) * LREAL#1.0E6);
    END_FUNCTION

    /// An angle into [-pi, pi).
    FUNCTION WrapAngle : LREAL
        VAR_INPUT
            angle_rad : LREAL;
        END_VAR
        VAR_TEMP
            w : LREAL;
        END_VAR
        w := FMod(x := angle_rad + LREAL#3.141592653589793, y := LREAL#6.283185307179586);
        IF w < LREAL#0.0 THEN
            w := w + LREAL#6.283185307179586;
        END_IF;
        WrapAngle := w - LREAL#3.141592653589793;
    END_FUNCTION

    /// Where s_um along the path is in the plant: x, y (m) and the travel's
    /// heading there (rad). Ok; NotConfigured (no path); OutOfRange (s_um
    /// outside 0..Length_um).
    FUNCTION PathPoseAt : Status
        VAR_INPUT
            path : PathSegment;
            s_um : LINT;
        END_VAR
        VAR_OUTPUT
            x_m : LREAL;
            y_m : LREAL;
            yaw_rad : LREAL;
        END_VAR
        VAR_TEMP
            f, a : LREAL;
        END_VAR
        x_m := LREAL#0.0;
        y_m := LREAL#0.0;
        yaw_rad := LREAL#0.0;
        IF path.Length_um <= LINT#0 THEN
            PathPoseAt := Status#NotConfigured;
            RETURN;
        END_IF;
        IF s_um < LINT#0 OR s_um > path.Length_um THEN
            PathPoseAt := Status#OutOfRange;
            RETURN;
        END_IF;
        f := TO_LREAL(s_um) / TO_LREAL(path.Length_um);
        IF path.Kind = SegmentKind#Arc THEN
            a := path.StartAngle_rad + f * path.Sweep_rad;
            x_m := path.Center.X_m + path.Radius_m * Cos(a);
            y_m := path.Center.Y_m + path.Radius_m * Sin(a);
            IF path.Ccw THEN
                yaw_rad := WrapAngle(a + LREAL#1.5707963267948966);
            ELSE
                yaw_rad := WrapAngle(a - LREAL#1.5707963267948966);
            END_IF;
        ELSE
            x_m := path.StartPoint.X_m + f * (path.EndPoint.X_m - path.StartPoint.X_m);
            y_m := path.StartPoint.Y_m + f * (path.EndPoint.Y_m - path.StartPoint.Y_m);
            yaw_rad := path.Yaw_rad;
        END_IF;
        PathPoseAt := Status#Ok;
    END_FUNCTION

    /// Where the plant point (x_m, y_m) is along the path (s_um, not clamped)
    /// and across it (lateral_um, + = left of the travel). Ok; NotConfigured;
    /// Invalid (the point at an arc's centre).
    FUNCTION PathLocate : Status
        VAR_INPUT
            path : PathSegment;
            x_m : LREAL;
            y_m : LREAL;
        END_VAR
        VAR_OUTPUT
            s_um : LINT;
            lateral_um : LINT;
        END_VAR
        VAR_TEMP
            dx, dy, len2, t, r, delta : LREAL;
        END_VAR
        s_um := LINT#0;
        lateral_um := LINT#0;
        IF path.Length_um <= LINT#0 THEN
            PathLocate := Status#NotConfigured;
            RETURN;
        END_IF;
        IF path.Kind = SegmentKind#Arc THEN
            dx := x_m - path.Center.X_m;
            dy := y_m - path.Center.Y_m;
            r := Sqrt(dx * dx + dy * dy);
            IF r < LREAL#1.0E-4 THEN
                PathLocate := Status#Invalid;
                RETURN;
            END_IF;
            delta := WrapAngle(Atan2(dy, dx) - path.StartAngle_rad);
            IF NOT path.Ccw THEN
                delta := -delta;
            END_IF;
            IF delta < Abs(path.Sweep_rad) / LREAL#2.0 - LREAL#3.141592653589793 THEN
                delta := delta + LREAL#6.283185307179586;
            END_IF;
            s_um := TO_LINT(delta / Abs(path.Sweep_rad) * TO_LREAL(path.Length_um));
            IF path.Ccw THEN
                lateral_um := TO_LINT((path.Radius_m - r) * LREAL#1.0E6);
            ELSE
                lateral_um := TO_LINT((r - path.Radius_m) * LREAL#1.0E6);
            END_IF;
        ELSE
            dx := path.EndPoint.X_m - path.StartPoint.X_m;
            dy := path.EndPoint.Y_m - path.StartPoint.Y_m;
            len2 := dx * dx + dy * dy;
            t := ((x_m - path.StartPoint.X_m) * dx + (y_m - path.StartPoint.Y_m) * dy) / len2;
            s_um := TO_LINT(t * TO_LREAL(path.Length_um));
            lateral_um := TO_LINT((dx * (y_m - path.StartPoint.Y_m) - dy * (x_m - path.StartPoint.X_m))
                                  / Sqrt(len2) * LREAL#1.0E6);
        END_IF;
        PathLocate := Status#Ok;
    END_FUNCTION

END_NAMESPACE
