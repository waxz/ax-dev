USING AxUnit.Assert;
USING AxDev.Logistics;
USING AxDev.Types;
USING System.Math;    // ABS

// LaserBannerScanner (docs/testing.md, U-SCAN-1..4) on the real compiler
// (apax test) - and, until then, in Python: tools/st_sim.py runs these AxUnit
// tests too (python tools/st_sim.py --test test/laser_banner_scanner_test.st
// src/laser_banner_scanner.st). tools/test_laser_banner_scanner.py
// adds the physical and lockstep cases against the Python model.
// Each test has its own scanner and arrays: independent of the order.
NAMESPACE AxDev.Logistics.Tests
    {TestFixture}
    CLASS LaserBannerScannerTest
        VAR
            s1 : LaserBannerScanner;
            s2 : LaserBannerScanner;
            s3 : LaserBannerScanner;
            s4 : LaserBannerScanner;
            s5 : LaserBannerScanner;
            beams1 : ARRAY[0..5] OF BYTE;
            beams3 : ARRAY[0..5] OF BYTE;
            beams4 : ARRAY[0..5] OF BYTE;
            beams5 : ARRAY[0..5] OF BYTE;
            clear : ARRAY[0..5] OF BYTE;
        END_VAR

        // U-SCAN-1: a 48-beam banner as the generated frames hold it, beams 40..47 blocked
        {Test}
        METHOD PUBLIC measures_from_bytes
            VAR_TEMP
                i : INT;                  // a FOR variable: a local, not a member
            END_VAR
            s1.Set(beam_buffer_num := INT#48, beam_buffer_dist := REAL#0.02, buffer_direction := TRUE,
                   max_width := REAL#0.8, max_length := REAL#1.4);
            s1.UpdateBeams(beltVel := REAL#1.0, now_ns := LINT#0, beams := clear);   // starts the clock
            beams1[5] := BYTE#16#FF;
            FOR i := 1 TO 3 DO
                s1.UpdateBeams(beltVel := REAL#1.0, now_ns := TO_LINT(i) * LINT#10000000, beams := beams1);
            END_FOR;
            Equal(actual := s1._SCANNER_ACTIVE, expected := TRUE);
            s1.UpdateBeams(beltVel := REAL#1.0, now_ns := LINT#40000000, beams := clear);
            Equal(actual := s1._SHAPE_READY, expected := TRUE);
            Equal(actual := ABS(s1._SHAPE_WIDTH - REAL#0.16) < REAL#0.0001, expected := TRUE);
            Equal(actual := ABS(s1._CENTER_Y - REAL#0.87) < REAL#0.0001, expected := TRUE);
            Equal(actual := ABS(s1._SHAPE_LENGTH - REAL#0.03) < REAL#0.0001, expected := TRUE);
        END_METHOD

        // U-SCAN-2: Set takes the beam count given; outside 1..MAX_BEAM_NUM it
        // refuses and changes nothing
        {Test}
        METHOD PUBLIC set_takes_the_beam_count
            s2.Set(beam_buffer_num := INT#20, beam_buffer_dist := REAL#0.03, buffer_direction := TRUE,
                   max_width := REAL#0.8, max_length := REAL#1.4);
            Equal(actual := s2._BEAM_BUFFER_NUM, expected := INT#20);
            Equal(actual := s2.Set(beam_buffer_num := INT#200, beam_buffer_dist := REAL#0.03, buffer_direction := TRUE,
                                   max_width := REAL#0.8, max_length := REAL#1.4) = Status#Invalid, expected := TRUE);
            Equal(actual := s2._BEAM_BUFFER_NUM, expected := INT#20);
            Equal(actual := s2.Set(beam_buffer_num := INT#20, beam_buffer_dist := REAL#0.0, buffer_direction := TRUE,
                                   max_width := REAL#0.8, max_length := REAL#1.4) = Status#Invalid, expected := TRUE);
            Equal(actual := s2._BEAM_BUFFER_DIST, expected := REAL#0.03);
        END_METHOD

        // U-SCAN-3: Mask(TRUE) ignores the beams blocked now, Mask(FALSE) clears that
        {Test}
        METHOD PUBLIC mask_and_unmask
            beams3[0] := BYTE#16#03;
            s3.UpdateBeams(beltVel := REAL#0.0, now_ns := LINT#0, beams := beams3);
            s3.Mask(enable := TRUE);
            Equal(actual := s3._BEAM_BUFFER_MASK[0] = BYTE#16#03, expected := TRUE);
            s3.Mask(enable := FALSE);
            Equal(actual := s3._BEAM_BUFFER_MASK[0] = BYTE#16#00, expected := TRUE);
        END_METHOD

        // U-SCAN-4: the width is checked against max_width; the error clears with the next pass
        {Test}
        METHOD PUBLIC width_limit
            s4.Set(beam_buffer_num := INT#32, beam_buffer_dist := REAL#0.03, buffer_direction := TRUE,
                   max_width := REAL#0.2, max_length := REAL#1.4);
            beams4[0] := BYTE#16#FF;
            beams4[1] := BYTE#16#03;                      // 10 beams: 0.30 m
            s4.UpdateBeams(beltVel := REAL#1.0, now_ns := LINT#0, beams := clear);
            s4.UpdateBeams(beltVel := REAL#1.0, now_ns := LINT#10000000, beams := beams4);
            s4.UpdateBeams(beltVel := REAL#1.0, now_ns := LINT#20000000, beams := clear);
            Equal(actual := s4._SHAPE_ERROR, expected := TRUE);
            Equal(actual := s4._SHAPE_READY, expected := FALSE);
            beams4[0] := BYTE#16#0F;
            beams4[1] := BYTE#16#00;                      // 4 beams: 0.12 m
            s4.UpdateBeams(beltVel := REAL#1.0, now_ns := LINT#30000000, beams := beams4);
            s4.UpdateBeams(beltVel := REAL#1.0, now_ns := LINT#40000000, beams := clear);
            Equal(actual := s4._SHAPE_ERROR, expected := FALSE);
            Equal(actual := s4._SHAPE_READY, expected := TRUE);
        END_METHOD

        // A beam count written straight into the public field past Set's
        // check (200 > MAX_BEAM_NUM) is clamped in the scan, never read past
        // the beam buffer, and counted.
        {Test}
        METHOD PUBLIC a_bad_beam_count_is_clamped
            s5._BEAM_BUFFER_NUM := INT#200;
            beams5[0] := BYTE#16#FF;
            s5.UpdateBeams(beltVel := REAL#1.0, now_ns := LINT#0, beams := beams5);
            Equal(actual := s5.InvalidSettings, expected := UDINT#1);
            Equal(actual := s5._SCANNER_ACTIVE, expected := TRUE);
        END_METHOD
    END_CLASS
END_NAMESPACE
