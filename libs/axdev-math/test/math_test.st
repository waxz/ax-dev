USING AxUnit.Assert;
USING System.Math;
USING AxDev.Math;

NAMESPACE AxDev.Math.Tests

    {TestFixture}
    CLASS ScalarTest
        {Test}
        METHOD PUBLIC interpolation
            Equal(actual := Lerp(LREAL#2.0, LREAL#4.0, LREAL#0.25), expected := LREAL#2.5);
            Equal(actual := InverseLerp(LREAL#2.0, LREAL#4.0, LREAL#3.0), expected := LREAL#0.5);
            Equal(actual := InverseLerp(LREAL#2.0, LREAL#2.0, LREAL#3.0), expected := LREAL#0.0);
            Equal(actual := Smoothstep(LREAL#-1.0), expected := LREAL#0.0);
            Equal(actual := Smoothstep(LREAL#0.5), expected := LREAL#0.5);
            Equal(actual := Smoothstep(LREAL#2.0), expected := LREAL#1.0);
        END_METHOD

        {Test}
        METHOD PUBLIC guards
            Equal(actual := SafeDiv(LREAL#1.0, LREAL#0.0, LREAL#-1.0), expected := LREAL#-1.0);
            Equal(actual := SafeDiv(LREAL#1.0, LREAL#4.0, LREAL#-1.0), expected := LREAL#0.25);
            Equal(actual := ApproxEqual(LREAL#1.0, LREAL#1.0005, LREAL#0.001), expected := TRUE);
            Equal(actual := ApproxEqual(LREAL#1.0, LREAL#1.01, LREAL#0.001), expected := FALSE);
            Equal(actual := WrapAngleDeg(LREAL#270.0), expected := LREAL#-90.0);
            Equal(actual := WrapAngleDeg(LREAL#-180.0), expected := LREAL#180.0);
            Equal(actual := WrapAngleDeg(LREAL#45.0), expected := LREAL#45.0);
        END_METHOD
    END_CLASS

    // Encoder -> belt speed -> travel (decision 5: position integrated from speed).
    {TestFixture}
    CLASS KinematicsTest
        {Test}
        METHOD PUBLIC travel_step
            Equal(actual := ApproxEqual(Travel(LREAL#2.0, LINT#10000000), LREAL#0.02, LREAL#1.0E-12), expected := TRUE);
        END_METHOD

        // The counter wraps at 2^32; the delta is still right, and signed.
        {Test}
        METHOD PUBLIC encoder_wraps
            Equal(actual := EncoderDelta(UDINT#4294967290, UDINT#5), expected := DINT#11);
            Equal(actual := EncoderDelta(UDINT#5, UDINT#4294967290), expected := DINT#-11);
            Equal(actual := EncoderDelta(UDINT#100, UDINT#164), expected := DINT#64);
        END_METHOD

        {Test}
        METHOD PUBLIC sync_profile
            Equal(actual := RequiredGap(LREAL#0.5, LREAL#1.5, LREAL#2.0), expected := LREAL#0.375);
            Equal(actual := RequiredGap(LREAL#1.5, LREAL#0.5, LREAL#2.0), expected := LREAL#0.0);
            Equal(actual := InterpolateCrossing(LREAL#0.0, LREAL#1.0, LREAL#2.0, LREAL#0.0, LREAL#1.0),
                  expected := LREAL#0.5);
        END_METHOD

        // The simulator's default drive (1450 rpm at 50 Hz, a 100 mm drum,
        // the gear for 1 m/s at 50 Hz): 0.02 m/s per Hz.
        {Test}
        METHOD PUBLIC linear_scale_per_hz
            Equal(actual := ApproxEqual(LinearScalePerHz_mps(motorRatedRpm := LREAL#1450.0, motorRatedHz := LREAL#50.0,
                                                             gearRatio := LREAL#7.592182246175333,
                                                             wheelRadius_m := LREAL#0.05), LREAL#0.02, LREAL#1.0E-12),
                  expected := TRUE);
            Equal(actual := LinearScalePerHz_mps(motorRatedRpm := LREAL#1450.0, motorRatedHz := LREAL#50.0,
                                                 gearRatio := LREAL#0.0, wheelRadius_m := LREAL#0.05), expected := LREAL#0.0);
        END_METHOD

        // 0 -> 1 m/s at 2 m/s^2: a 0.75 s ramp, the peak acceleration (2) at
        // its middle (0.5 m/s), then 1 m/s: 0.375 m in the ramp + 0.25 m.
        {Test}
        METHOD PUBLIC smoothstep_profile
            VAR_TEMP
                v, a, x : LREAL;
            END_VAR
            v := EvalSmoothstepProfile(v0_mps := LREAL#0.0, vf_mps := LREAL#1.0, aMax_mps2 := LREAL#2.0, t_s := LREAL#0.0,
                                       a_mps2 => a, x_m => x);
            Equal(actual := v, expected := LREAL#0.0);
            v := EvalSmoothstepProfile(v0_mps := LREAL#0.0, vf_mps := LREAL#1.0, aMax_mps2 := LREAL#2.0, t_s := LREAL#0.375,
                                       a_mps2 => a, x_m => x);
            Equal(actual := ApproxEqual(v, LREAL#0.5, LREAL#1.0E-12), expected := TRUE);
            Equal(actual := ApproxEqual(a, LREAL#2.0, LREAL#1.0E-12), expected := TRUE);
            v := EvalSmoothstepProfile(v0_mps := LREAL#0.0, vf_mps := LREAL#1.0, aMax_mps2 := LREAL#2.0, t_s := LREAL#1.0,
                                       a_mps2 => a, x_m => x);
            Equal(actual := v, expected := LREAL#1.0);
            Equal(actual := a, expected := LREAL#0.0);
            Equal(actual := ApproxEqual(x, LREAL#0.625, LREAL#1.0E-12), expected := TRUE);
            // slowing down is not ramped: vf at once
            v := EvalSmoothstepProfile(v0_mps := LREAL#1.0, vf_mps := LREAL#0.5, aMax_mps2 := LREAL#2.0, t_s := LREAL#2.0,
                                       a_mps2 => a, x_m => x);
            Equal(actual := v, expected := LREAL#0.5);
            Equal(actual := x, expected := LREAL#1.0);
        END_METHOD

        // Fallbacks say they are not results.
        {Test}
        METHOD PUBLIC invalid_inputs_are_flagged
            VAR_TEMP
                ok : BOOL;
                g, v, a, x : LREAL;
            END_VAR
            g := RequiredGap(v0_mps := LREAL#0.5, vf_mps := LREAL#1.5, aMax_mps2 := LREAL#0.0, valid => ok);
            Equal(actual := ok, expected := FALSE);
            g := RequiredGap(v0_mps := LREAL#0.5, vf_mps := LREAL#1.5, aMax_mps2 := LREAL#2.0, valid => ok);
            Equal(actual := ok, expected := TRUE);
            v := EvalSmoothstepProfile(v0_mps := LREAL#0.0, vf_mps := LREAL#1.0, aMax_mps2 := LREAL#-1.0, t_s := LREAL#0.5,
                                       a_mps2 => a, x_m => x, valid => ok);
            Equal(actual := ok, expected := FALSE);
        END_METHOD
    END_CLASS

    {TestFixture}
    CLASS StatisticsTest
        VAR
            s : RunningStats;
        END_VAR

        {Test}
        METHOD PUBLIC mean_variance_min_max
            s.Add(LREAL#2.0);
            s.Add(LREAL#4.0);
            s.Add(LREAL#4.0);
            s.Add(LREAL#4.0);
            s.Add(LREAL#5.0);
            s.Add(LREAL#5.0);
            s.Add(LREAL#7.0);
            s.Add(LREAL#9.0);
            Equal(actual := s.Count, expected := UDINT#8);
            Equal(actual := s.Mean, expected := LREAL#5.0);
            Equal(actual := ApproxEqual(s.Variance(), LREAL#4.571428571428571, LREAL#1.0E-12), expected := TRUE);
            Equal(actual := s.Min, expected := LREAL#2.0);
            Equal(actual := s.Max, expected := LREAL#9.0);
            s.Reset();
            Equal(actual := s.Variance(), expected := LREAL#0.0);
        END_METHOD
    END_CLASS

    // A drive's feedback per mode, each with the program's scale (plan
    // 2c.0), and the scales' first estimates from the drive train.
    {TestFixture}
    CLASS DriveFeedbackTest
        // Velocity mode: 1450 rpm, a 20:1 gearbox, a 0.05 m drum: 2 pi 0.05 / (60 x 20)
        // = 0.000261799 m/s per rpm, 0.3796 m/s. An arm behind 100:1: 0.00104720 rad/s per rpm.
        {Test}
        METHOD PUBLIC velocity_mode_rpm_to_speed
            VAR_TEMP
                ok : BOOL;
            END_VAR
            Equal(actual := ApproxEqual(LinearScalePerRpm_mps(gearRatio := LREAL#20.0, wheelRadius_m := LREAL#0.05),
                                        LREAL#2.6179938779914941E-4, LREAL#1.0E-15), expected := TRUE);
            Equal(actual := ApproxEqual(SpeedFromRpm(rpm := LREAL#1450.0,
                                            scale := LinearScalePerRpm_mps(gearRatio := LREAL#20.0, wheelRadius_m := LREAL#0.05)),
                                        LREAL#0.37960911230876665, LREAL#1.0E-12), expected := TRUE);
            Equal(actual := ApproxEqual(RotaryScalePerRpm_radps(gearRatio := LREAL#100.0),
                                        LREAL#1.0471975511965976E-3, LREAL#1.0E-15), expected := TRUE);
            Equal(actual := LinearScalePerRpm_mps(gearRatio := LREAL#0.0, wheelRadius_m := LREAL#0.05, valid => ok),
                  expected := LREAL#0.0);
            Equal(actual := ok, expected := FALSE);
        END_METHOD

        // Frequency feedback: 50 Hz on a 1450 rpm motor behind 20:1, a 0.05 m
        // drum: as 1450 rpm, 0.3796 m/s. A turntable behind 100:1 x 5:1 at
        // 50 Hz: 1450 / 500 rpm = 0.30369 rad/s (the simulator's
        // Train.turn_speed: 17.4 deg/s).
        {Test}
        METHOD PUBLIC frequency_to_speed
            Equal(actual := ApproxEqual(SpeedFromHz(hz := LREAL#50.0,
                                            scale := LinearScalePerHz_mps(motorRatedRpm := LREAL#1450.0, motorRatedHz := LREAL#50.0,
                                                                          gearRatio := LREAL#20.0, wheelRadius_m := LREAL#0.05)),
                                        LREAL#0.37960911230876665, LREAL#1.0E-12), expected := TRUE);
            Equal(actual := ApproxEqual(SpeedFromHz(hz := LREAL#50.0,
                                            scale := RotaryScalePerHz_radps(motorRatedRpm := LREAL#1450.0, motorRatedHz := LREAL#50.0,
                                                                            gearRatio := LREAL#100.0, transmissionRatio := LREAL#5.0)),
                                        LREAL#0.30368728984701333, LREAL#1.0E-12), expected := TRUE);
        END_METHOD

        // Position mode, a belt: a motor encoder of 1024 counts behind a 20:1
        // gearbox and a 2:1 chain, a 0.05 m drum: 7.6699 um a count; a
        // measuring wheel (gear 1) of 0.1 m, 2000 counts: 314.159 um. The
        // travel across the counter's wrap, backwards negative.
        {Test}
        METHOD PUBLIC position_mode_belt_travel
            VAR_TEMP
                ok : BOOL;
            END_VAR
            Equal(actual := ApproxEqual(LinearScalePerCount_um(countsPerRev := LREAL#1024.0, gearRatio := LREAL#20.0,
                                                               transmissionRatio := LREAL#2.0, wheelRadius_m := LREAL#0.05),
                                        LREAL#7.669903939428206, LREAL#1.0E-12), expected := TRUE);
            Equal(actual := ApproxEqual(LinearScalePerCount_um(countsPerRev := LREAL#2000.0, gearRatio := LREAL#1.0,
                                                               wheelRadius_m := LREAL#0.1),
                                        LREAL#314.1592653589793, LREAL#1.0E-12), expected := TRUE);
            Equal(actual := TravelFromCounts(previous := UDINT#4294967000, current := UDINT#704, scale := LREAL#100.0),
                  expected := LREAL#100000.0);
            Equal(actual := TravelFromCounts(previous := UDINT#704, current := UDINT#4294967000, scale := LREAL#100.0),
                  expected := LREAL#-100000.0);
            Equal(actual := LinearScalePerCount_um(countsPerRev := LREAL#0.0, gearRatio := LREAL#1.0,
                                                   wheelRadius_m := LREAL#0.1, valid => ok), expected := LREAL#0.0);
            Equal(actual := ok, expected := FALSE);
        END_METHOD

        // Position mode, an arm: 4096 counts a turn behind 50:1 is 2 pi / 204800
        // rad a count; 51200 counts past the zero is a quarter turn.
        {Test}
        METHOD PUBLIC position_mode_arm_angle
            Equal(actual := ApproxEqual(PositionFromCounts(counts := DINT#51300, zero := DINT#100,
                                            scale := RotaryScalePerCount_rad(countsPerRev := LREAL#4096.0,
                                                                             gearRatio := LREAL#50.0)),
                                        Pi() / LREAL#2.0, LREAL#1.0E-12), expected := TRUE);
            Equal(actual := ApproxEqual(PositionFromCounts(counts := DINT#-51100, zero := DINT#100,
                                            scale := RotaryScalePerCount_rad(countsPerRev := LREAL#4096.0,
                                                                             gearRatio := LREAL#50.0)),
                                        -Pi() / LREAL#2.0, LREAL#1.0E-12), expected := TRUE);
        END_METHOD
    END_CLASS

END_NAMESPACE
