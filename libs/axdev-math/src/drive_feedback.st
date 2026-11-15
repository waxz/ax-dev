// A drive's feedback in plant units.
//
// A drive reports in its own units, by its mode; the program converts each
// value with one function and a SCALE, the program's own parameter (one
// constant per drive). Every conversion is   plant value = raw x scale:
//
//   the drive reports          function                                plant value
//   motor speed, rpm           SpeedFromRpm(rpm, scale)                m/s (linear) | rad/s (rotary)
//   output frequency, Hz       SpeedFromHz(hz, scale)                  m/s          | rad/s
//   a counter (endless axis)   TravelFromCounts(previous, current, s)  um moved     | rad turned
//   a position (bounded axis)  PositionFromCounts(counts, zero, s)     um from zero | rad from zero
//
// The scale's first estimate comes from the drive train (the functions
// below, all from one formula: the angle the driven wheel turns per motor
// turn), then the program keeps the value calibrated on the plant (slip,
// lagging, belt thickness):
//
//   rad per motor turn  = 2 pi / (gearRatio x transmissionRatio)
//   per count           = that / countsPerRev        (an encoder on the motor)
//   per rpm             = that / 60                  (rad/s per motor rpm)
//   per Hz              = per rpm x ratedRpm / ratedHz
//   linear              = rotary x wheelRadius_m     (x 1E6 for um)
//
// A measuring wheel on the belt, or an encoder on the drum: gearRatio 1. A
// scale estimate returns 0 and valid FALSE when a value is not positive.
// To add a mode: one more "<Value>From<Raw>" (raw x scale) and its
// "<Linear|Rotary>ScalePer<Raw>_<unit>" estimate, here, with a test in
// test/math_test.st (DriveFeedbackTest). Design conveyor-network.md 3.4.
NAMESPACE AxDev.Math

    // ---- the conversions: raw x scale --------------------------------------------------------

    /// Motor speed (rpm) -> speed: m/s or rad/s, by the scale.
    FUNCTION SpeedFromRpm : LREAL
        VAR_INPUT
            rpm : LREAL;
            scale : LREAL;                  // LinearScalePerRpm_mps | RotaryScalePerRpm_radps
        END_VAR
        SpeedFromRpm := rpm * scale;
    END_FUNCTION

    /// Inverter output frequency (Hz) -> speed: m/s or rad/s, by the scale.
    FUNCTION SpeedFromHz : LREAL
        VAR_INPUT
            hz : LREAL;
            scale : LREAL;                  // LinearScalePerHz_mps | RotaryScalePerHz_radps
        END_VAR
        SpeedFromHz := hz * scale;
    END_FUNCTION

    /// Counts between two readings of a free-running 32-bit counter, across
    /// its wrap (UDINT#4294967295 -> 0 is +1), signed: negative backwards.
    /// Correct while the axis moves less than 2^31 counts between readings.
    FUNCTION EncoderDelta : DINT
        VAR_INPUT
            previous : UDINT;
            current : UDINT;
        END_VAR
        EncoderDelta := TO_DINT(current - previous);
    END_FUNCTION

    /// An endless axis (a belt): what it moved between two readings of its
    /// counter -> um or rad, by the scale; negative backwards.
    FUNCTION TravelFromCounts : LREAL
        VAR_INPUT
            previous : UDINT;               // the counter last scan
            current : UDINT;                // the counter now
            scale : LREAL;                  // LinearScalePerCount_um | RotaryScalePerCount_rad
        END_VAR
        TravelFromCounts := TO_LREAL(EncoderDelta(previous := previous, current := current)) * scale;
    END_FUNCTION

    /// A bounded axis (an arm, a lift, a turntable): its position from its
    /// zero (homing, reference) -> um or rad, by the scale.
    FUNCTION PositionFromCounts : LREAL
        VAR_INPUT
            counts : DINT;                  // the drive's actual position
            zero : DINT;                    // the position at the axis' zero
            scale : LREAL;                  // LinearScalePerCount_um | RotaryScalePerCount_rad
        END_VAR
        PositionFromCounts := (TO_LREAL(counts) - TO_LREAL(zero)) * scale;
    END_FUNCTION

    // ---- the scales' first estimates, from the drive train -----------------------------------

    /// rad per count of an encoder on the motor: 2 pi / (countsPerRev x
    /// gearRatio x transmissionRatio).
    FUNCTION RotaryScalePerCount_rad : LREAL
        VAR_INPUT
            countsPerRev : LREAL;                   // the encoder's counts per turn
            gearRatio : LREAL;                      // gearbox i = motor turns / output shaft turns (1: none)
            transmissionRatio : LREAL := LREAL#1.0; // chain / belt after the gearbox (1: none)
        END_VAR
        VAR_OUTPUT
            valid : BOOL;
        END_VAR
        valid := countsPerRev > LREAL#0.0 AND gearRatio > LREAL#0.0 AND transmissionRatio > LREAL#0.0;
        RotaryScalePerCount_rad := LREAL#0.0;
        IF valid THEN
            RotaryScalePerCount_rad := LREAL#2.0 * Pi() / (countsPerRev * gearRatio * transmissionRatio);
        END_IF;
    END_FUNCTION

    /// um per count at the surface: RotaryScalePerCount_rad x wheelRadius_m x 1E6.
    FUNCTION LinearScalePerCount_um : LREAL
        VAR_INPUT
            countsPerRev : LREAL;
            gearRatio : LREAL;
            transmissionRatio : LREAL := LREAL#1.0;
            wheelRadius_m : LREAL;                  // the drum's / roller's / measuring wheel's radius
        END_VAR
        VAR_OUTPUT
            valid : BOOL;
        END_VAR
        LinearScalePerCount_um := RotaryScalePerCount_rad(countsPerRev := countsPerRev, gearRatio := gearRatio,
                                                          transmissionRatio := transmissionRatio, valid => valid)
                                  * wheelRadius_m * LREAL#1.0E6;
        valid := valid AND wheelRadius_m > LREAL#0.0;
        IF NOT valid THEN
            LinearScalePerCount_um := LREAL#0.0;
        END_IF;
    END_FUNCTION

    /// rad/s of the driven wheel per motor rpm: 2 pi / (60 x gearRatio x
    /// transmissionRatio).
    FUNCTION RotaryScalePerRpm_radps : LREAL
        VAR_INPUT
            gearRatio : LREAL;
            transmissionRatio : LREAL := LREAL#1.0;
        END_VAR
        VAR_OUTPUT
            valid : BOOL;
        END_VAR
        RotaryScalePerRpm_radps := RotaryScalePerCount_rad(countsPerRev := LREAL#60.0, gearRatio := gearRatio,
                                                           transmissionRatio := transmissionRatio, valid => valid);
    END_FUNCTION

    /// m/s at the surface per motor rpm: RotaryScalePerRpm_radps x wheelRadius_m.
    FUNCTION LinearScalePerRpm_mps : LREAL
        VAR_INPUT
            gearRatio : LREAL;
            transmissionRatio : LREAL := LREAL#1.0;
            wheelRadius_m : LREAL;
        END_VAR
        VAR_OUTPUT
            valid : BOOL;
        END_VAR
        LinearScalePerRpm_mps := RotaryScalePerRpm_radps(gearRatio := gearRatio, transmissionRatio := transmissionRatio,
                                                         valid => valid) * wheelRadius_m;
        valid := valid AND wheelRadius_m > LREAL#0.0;
        IF NOT valid THEN
            LinearScalePerRpm_mps := LREAL#0.0;
        END_IF;
    END_FUNCTION

    /// rad/s of the driven wheel per Hz of inverter output: the motor runs
    /// motorRatedRpm at motorRatedHz (its nameplate, rated slip), so
    /// RotaryScalePerRpm_radps x motorRatedRpm / motorRatedHz.
    FUNCTION RotaryScalePerHz_radps : LREAL
        VAR_INPUT
            motorRatedRpm : LREAL;                  // e.g. 1450 (a 4-pole motor)
            motorRatedHz : LREAL;                   // e.g. 50
            gearRatio : LREAL;
            transmissionRatio : LREAL := LREAL#1.0;
        END_VAR
        VAR_OUTPUT
            valid : BOOL;
        END_VAR
        RotaryScalePerHz_radps := RotaryScalePerRpm_radps(gearRatio := gearRatio, transmissionRatio := transmissionRatio,
                                                          valid => valid);
        valid := valid AND motorRatedRpm > LREAL#0.0 AND motorRatedHz > LREAL#0.0;
        IF valid THEN
            RotaryScalePerHz_radps := RotaryScalePerHz_radps * motorRatedRpm / motorRatedHz;
        ELSE
            RotaryScalePerHz_radps := LREAL#0.0;
        END_IF;
    END_FUNCTION

    /// m/s at the surface per Hz of inverter output: RotaryScalePerHz_radps x
    /// wheelRadius_m (the conveyor simulator's drivetrain.Train.speed_per_hz).
    FUNCTION LinearScalePerHz_mps : LREAL
        VAR_INPUT
            motorRatedRpm : LREAL;
            motorRatedHz : LREAL;
            gearRatio : LREAL;
            transmissionRatio : LREAL := LREAL#1.0;
            wheelRadius_m : LREAL;
        END_VAR
        VAR_OUTPUT
            valid : BOOL;
        END_VAR
        LinearScalePerHz_mps := RotaryScalePerHz_radps(motorRatedRpm := motorRatedRpm, motorRatedHz := motorRatedHz,
                                                       gearRatio := gearRatio, transmissionRatio := transmissionRatio,
                                                       valid => valid) * wheelRadius_m;
        valid := valid AND wheelRadius_m > LREAL#0.0;
        IF NOT valid THEN
            LinearScalePerHz_mps := LREAL#0.0;
        END_IF;
    END_FUNCTION

END_NAMESPACE
