USING AxDev.Math;
USING AxDev.Types;         // Status

NAMESPACE AxDev.Logistics

    /// LEGACY - before the network design (docs/design/conveyor-network.md); kept
    /// for its own tests. A new line uses ContinuousCarrier (its travel from TravelStep_um: AxDev.Math drive_feedback.st).
    ///
    /// A belt's speed and travel, from its drive's encoder (or speed): the
    /// position every parcel on the belt is tracked against.
    ///
    ///   speed    = encoder counts per second / CountsPerRev * 2 pi WheelRadius_m
    ///   Travel_m = the integral of speed over time, updated every scan
    ///
    /// Travel_m only grows while the belt runs forward (and shrinks backwards);
    /// a parcel's position is Travel_m now minus Travel_m when it was seen at a
    /// known point, so no per-parcel work is needed each scan (ParcelTracker).
    CLASS FINAL BeltTracker
        VAR PUBLIC
            CountsPerRev : DINT := DINT#1024;          // setting (Configure): encoder counts per drive-wheel revolution
            WheelRadius_m : LREAL := LREAL#0.05;       // setting (Configure): drive wheel (drum) radius
            Speed_mps : LREAL := LREAL#0.0;            // the belt surface speed, last scan
            Travel_m : LREAL := LREAL#0.0;             // total belt travel since the first update
            Updates : UDINT := UDINT#0;
            BadSteps : UDINT := UDINT#0;               // a scan with time going backwards: ignored
        END_VAR
        VAR PRIVATE
            _lastCounts : UDINT := UDINT#0;
            _last_ns : LINT := LINT#0;
            _started : BOOL := FALSE;
        END_VAR

        /// Ok, or Invalid (settings unchanged) unless both are positive: a
        /// zero would divide by zero or freeze the travel.
        METHOD PUBLIC Configure : Status
            VAR_INPUT
                cpr : DINT;                            // counts per revolution
                radius : LREAL;                        // the drive wheel's radius, m
            END_VAR
            IF cpr <= DINT#0 OR NOT (radius > LREAL#0.0) THEN
                Configure := Status#Invalid;
                RETURN;
            END_IF;
            CountsPerRev := cpr;
            WheelRadius_m := radius;
            Configure := Status#Ok;
        END_METHOD

        /// From the encoder's free-running counter (wraps at 2^32): the distance
        /// is taken from the counts, the speed from distance / time.
        METHOD PUBLIC UpdateFromEncoder
            VAR_INPUT
                counts : UDINT;
                now_ns : LINT;
            END_VAR
            VAR_TEMP
                dt : LINT;
                dist : LREAL;
            END_VAR
            IF NOT _started THEN
                THIS.Start(now_ns);
                _lastCounts := counts;
                RETURN;
            END_IF;
            dt := now_ns - _last_ns;
            IF dt <= LINT#0 THEN
                BadSteps := BadSteps + UDINT#1;
                RETURN;
            END_IF;
            dist := TravelFromCounts(previous := _lastCounts, current := counts,
                                     scale := LinearScalePerCount_um(countsPerRev := TO_LREAL(CountsPerRev), gearRatio := LREAL#1.0,
                                                                     wheelRadius_m := WheelRadius_m))
                    * LREAL#1.0E-6;
            Speed_mps := dist / (TO_LREAL(dt) * LREAL#1.0E-9);
            Travel_m := Travel_m + dist;
            _lastCounts := counts;
            _last_ns := now_ns;
            Updates := Updates + UDINT#1;
        END_METHOD

        /// From the drive's wheel speed (rev/min), e.g. a drive telegram.
        METHOD PUBLIC UpdateFromRpm
            VAR_INPUT
                rpm : LREAL;
                now_ns : LINT;
            END_VAR
            THIS.UpdateFromSpeed(speed := SpeedFromRpm(rpm := rpm,
                                                       scale := LinearScalePerRpm_mps(gearRatio := LREAL#1.0,
                                                                                      wheelRadius_m := WheelRadius_m)),
                                 now_ns := now_ns);
        END_METHOD

        /// From the belt surface speed (m/s), e.g. the simulator's feedback:
        /// integrated (trapezoid rule) into Travel_m.
        METHOD PUBLIC UpdateFromSpeed
            VAR_INPUT
                speed : LREAL;                         // m/s
                now_ns : LINT;
            END_VAR
            VAR_TEMP
                dt : LINT;
            END_VAR
            IF NOT _started THEN
                THIS.Start(now_ns);
                Speed_mps := speed;
                RETURN;
            END_IF;
            dt := now_ns - _last_ns;
            IF dt <= LINT#0 THEN
                BadSteps := BadSteps + UDINT#1;
                RETURN;
            END_IF;
            Travel_m := Travel_m + Travel(speed_mps := (Speed_mps + speed) / LREAL#2.0, dt_ns := dt);
            Speed_mps := speed;
            _last_ns := now_ns;
            Updates := Updates + UDINT#1;
        END_METHOD

        METHOD PRIVATE Start
            VAR_INPUT
                now_ns : LINT;
            END_VAR
            _last_ns := now_ns;
            _started := TRUE;
            Speed_mps := LREAL#0.0;
        END_METHOD
    END_CLASS

END_NAMESPACE
