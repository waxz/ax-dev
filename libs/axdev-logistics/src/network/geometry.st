USING System.Math;          // Sqrt, Atan2, Abs, Cos, Sin, FMod
USING AxDev.Types;          // Status

NAMESPACE AxDev.Logistics

    TYPE
        /// A point in the plant (m).
        Point3 : STRUCT
            X_m : LREAL;
            Y_m : LREAL;
            Z_m : LREAL;
        END_STRUCT;

        /// The shape of a carrier's path.
        SegmentKind : INT (
            Line := 0,          // straight: level, incline, decline
            Arc := 1            // around a centre: a curve (z may change: a helix)
        ) := Line;

        /// A carrier's path: its ends in the plant, and what is computed from
        /// them when it is set (ConveyorPath.AddLine / AddArc).
        PathSegment : STRUCT
            Kind : SegmentKind;
            StartPoint : Point3;        // where loads enter
            EndPoint : Point3;          // where they leave
            Center : Point3;            // Arc: the centre (its z is not used)
            Ccw : BOOL;                 // Arc: turning counter-clockwise (left)
            Radius_m : LREAL;           // Arc
            StartAngle_rad : LREAL;     // Arc: the start's angle around the centre
            Sweep_rad : LREAL;          // Arc: signed, + counter-clockwise
            Yaw_rad : LREAL;            // Line: its heading
            Length_um : LINT;           // along the path
        END_STRUCT;
    END_TYPE

    /// A point from its coordinates (m), for writing paths in Configure:
    ///   belt.Path.AddLine(startPoint := Point3Of(0.0, 0.0, 0.75), endPoint := Point3Of(4.0, 0.0, 0.75));
    FUNCTION Point3Of : Point3
        VAR_INPUT
            x_m : LREAL;
            y_m : LREAL;
            z_m : LREAL;
        END_VAR
        Point3Of.X_m := x_m;
        Point3Of.Y_m := y_m;
        Point3Of.Z_m := z_m;
    END_FUNCTION

    /// A carrier's path: ONE straight line or ONE arc (reviews 16, 17), set
    /// once in Configure. Its Length_um is what eyes and ports are placed
    /// along (0 = where loads enter). A second AddLine / AddArc is refused
    /// (Full): a turn followed by a straight run is two carriers.
    CLASS PUBLIC FINAL ConveyorPath
        VAR CONSTANT PUBLIC
            TOLERANCE_M : LREAL := LREAL#1.0E-4;        // 0.1 mm: a shorter line, or an arc's radii further apart, is refused
            PI : LREAL := LREAL#3.141592653589793;
        END_VAR
        VAR PUBLIC
            Defined : BOOL := FALSE;                    // output: set by AddLine / AddArc
            Segment : PathSegment;                      // output
            Length_um : LINT := LINT#0;                 // output
            Refused : UDINT := UDINT#0;                 // output: calls refused (the path unchanged)
        END_VAR

        /// A straight path (level or sloped). Ok; Invalid (no horizontal
        /// length: a vertical one is an elevator's); Full (already set).
        METHOD PUBLIC AddLine : Status
            VAR_INPUT
                startPoint : Point3;
                endPoint : Point3;
            END_VAR
            VAR_TEMP
                seg : PathSegment;
                dx, dy, dz, horizontal : LREAL;
            END_VAR
            dx := endPoint.X_m - startPoint.X_m;
            dy := endPoint.Y_m - startPoint.Y_m;
            dz := endPoint.Z_m - startPoint.Z_m;
            horizontal := Sqrt(dx * dx + dy * dy);
            IF horizontal < TOLERANCE_M THEN
                Refused := Refused + UDINT#1;
                AddLine := Status#Invalid;
                RETURN;
            END_IF;
            seg.Kind := SegmentKind#Line;
            seg.StartPoint := startPoint;
            seg.EndPoint := endPoint;
            seg.Yaw_rad := Atan2(dy, dx);
            AddLine := THIS.Take(seg := seg, length_m := Sqrt(horizontal * horizontal + dz * dz));
        END_METHOD

        /// A circular arc around center (in the xy plane; z changes linearly:
        /// a helix). ccw: it turns left. Start and end at the same radius.
        /// Ok; Invalid (a zero radius, unequal radii); Full (already set).
        METHOD PUBLIC AddArc : Status
            VAR_INPUT
                startPoint : Point3;
                endPoint : Point3;
                center : Point3;
                ccw : BOOL;
            END_VAR
            VAR_TEMP
                seg : PathSegment;
                r0, r1, sweep, planar, dz : LREAL;
            END_VAR
            r0 := Sqrt((startPoint.X_m - center.X_m) * (startPoint.X_m - center.X_m)
                       + (startPoint.Y_m - center.Y_m) * (startPoint.Y_m - center.Y_m));
            r1 := Sqrt((endPoint.X_m - center.X_m) * (endPoint.X_m - center.X_m)
                       + (endPoint.Y_m - center.Y_m) * (endPoint.Y_m - center.Y_m));
            IF r0 < TOLERANCE_M OR Abs(r1 - r0) > TOLERANCE_M THEN
                Refused := Refused + UDINT#1;
                AddArc := Status#Invalid;
                RETURN;
            END_IF;
            seg.Kind := SegmentKind#Arc;
            seg.StartPoint := startPoint;
            seg.EndPoint := endPoint;
            seg.Center := center;
            seg.Ccw := ccw;
            seg.Radius_m := r0;
            seg.StartAngle_rad := Atan2(startPoint.Y_m - center.Y_m, startPoint.X_m - center.X_m);
            sweep := Atan2(endPoint.Y_m - center.Y_m, endPoint.X_m - center.X_m) - seg.StartAngle_rad;
            IF ccw AND sweep <= LREAL#0.0 THEN
                sweep := sweep + LREAL#2.0 * PI;
            ELSIF NOT ccw AND sweep >= LREAL#0.0 THEN
                sweep := sweep - LREAL#2.0 * PI;
            END_IF;
            seg.Sweep_rad := sweep;
            planar := r0 * Abs(sweep);
            dz := endPoint.Z_m - startPoint.Z_m;
            AddArc := THIS.Take(seg := seg, length_m := Sqrt(planar * planar + dz * dz));
        END_METHOD

        /// Where s_um along the path is in the plant: x, y (m) and the heading
        /// of the travel there (rad, counter-clockwise from +x, in [-pi, pi)).
        /// Ok; NotConfigured (no path); OutOfRange (s_um outside 0..Length_um).
        /// The same formulas as tools/plant_geometry.py pose_at (lockstep).
        METHOD PUBLIC PoseAt : Status
            VAR_INPUT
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
            IF NOT Defined THEN
                PoseAt := Status#NotConfigured;
                RETURN;
            END_IF;
            IF s_um < LINT#0 OR s_um > Length_um THEN
                PoseAt := Status#OutOfRange;
                RETURN;
            END_IF;
            f := TO_LREAL(s_um) / TO_LREAL(Segment.Length_um);
            IF Segment.Kind = SegmentKind#Arc THEN
                a := Segment.StartAngle_rad + f * Segment.Sweep_rad;
                x_m := Segment.Center.X_m + Segment.Radius_m * Cos(a);
                y_m := Segment.Center.Y_m + Segment.Radius_m * Sin(a);
                IF Segment.Ccw THEN
                    yaw_rad := THIS.Wrap(a + PI / LREAL#2.0);
                ELSE
                    yaw_rad := THIS.Wrap(a - PI / LREAL#2.0);
                END_IF;
            ELSE
                x_m := Segment.StartPoint.X_m + f * (Segment.EndPoint.X_m - Segment.StartPoint.X_m);
                y_m := Segment.StartPoint.Y_m + f * (Segment.EndPoint.Y_m - Segment.StartPoint.Y_m);
                yaw_rad := Segment.Yaw_rad;
            END_IF;
            PoseAt := Status#Ok;
        END_METHOD

        /// The inverse of PoseAt: where the plant point (x_m, y_m) is along the
        /// path (s_um, the nearest point of the line or arc, not clamped: < 0
        /// before its start, > Length_um past its end) and across it
        /// (lateral_um, + = left of the travel). For a load handed over at a
        /// side port: it stays where it is in the plant. Ok; NotConfigured;
        /// Invalid (the point at an arc's centre). As tools/plant_geometry.py
        /// locate (lockstep).
        METHOD PUBLIC Locate : Status
            VAR_INPUT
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
            IF NOT Defined THEN
                Locate := Status#NotConfigured;
                RETURN;
            END_IF;
            IF Segment.Kind = SegmentKind#Arc THEN
                dx := x_m - Segment.Center.X_m;
                dy := y_m - Segment.Center.Y_m;
                r := Sqrt(dx * dx + dy * dy);
                IF r < TOLERANCE_M THEN
                    Locate := Status#Invalid;
                    RETURN;
                END_IF;
                // the angle turned from the start, the way the arc turns, in (-pi, pi] past it
                delta := THIS.Wrap(Atan2(dy, dx) - Segment.StartAngle_rad);
                IF NOT Segment.Ccw THEN
                    delta := -delta;
                END_IF;
                IF delta < Abs(Segment.Sweep_rad) / LREAL#2.0 - PI THEN
                    delta := delta + LREAL#2.0 * PI;     // on the arc past pi, or nearer its end than its start
                END_IF;                                  // (the gap's middle is |sweep| / 2 - pi, wrapped)
                s_um := TO_LINT(delta / Abs(Segment.Sweep_rad) * TO_LREAL(Segment.Length_um));
                IF Segment.Ccw THEN                      // the centre on the left
                    lateral_um := TO_LINT((Segment.Radius_m - r) * LREAL#1.0E6);
                ELSE
                    lateral_um := TO_LINT((r - Segment.Radius_m) * LREAL#1.0E6);
                END_IF;
            ELSE
                dx := Segment.EndPoint.X_m - Segment.StartPoint.X_m;
                dy := Segment.EndPoint.Y_m - Segment.StartPoint.Y_m;
                len2 := dx * dx + dy * dy;
                t := ((x_m - Segment.StartPoint.X_m) * dx + (y_m - Segment.StartPoint.Y_m) * dy) / len2;
                s_um := TO_LINT(t * TO_LREAL(Segment.Length_um));
                lateral_um := TO_LINT((dx * (y_m - Segment.StartPoint.Y_m) - dy * (x_m - Segment.StartPoint.X_m))
                                      / Sqrt(len2) * LREAL#1.0E6);
            END_IF;
            Locate := Status#Ok;
        END_METHOD

        /// An angle into [-pi, pi) (FMod keeps the dividend's sign).
        METHOD PRIVATE Wrap : LREAL
            VAR_INPUT
                angle_rad : LREAL;
            END_VAR
            VAR_TEMP
                w : LREAL;
            END_VAR
            w := FMod(x := angle_rad + PI, y := LREAL#2.0 * PI);
            IF w < LREAL#0.0 THEN
                w := w + LREAL#2.0 * PI;
            END_IF;
            Wrap := w - PI;
        END_METHOD

        METHOD PRIVATE Take : Status
            VAR_INPUT
                seg : PathSegment;
                length_m : LREAL;
            END_VAR
            IF Defined THEN
                Refused := Refused + UDINT#1;
                Take := Status#Full;
                RETURN;
            END_IF;
            Segment := seg;
            Segment.Length_um := TO_LINT(length_m * LREAL#1.0E6);     // rounds to the nearest micrometre
            Length_um := Segment.Length_um;
            Defined := TRUE;
            Take := Status#Ok;
        END_METHOD
    END_CLASS

END_NAMESPACE
