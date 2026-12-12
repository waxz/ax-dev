USING AxUnit.Assert;
USING AxDev.SimExchange;

// BeamBlocked / AnyBeamBlocked (docs/testing.md, U-BANNER-1..2): a 48-beam
// banner as the simulator sends it with beams 0, 9 and 47 blocked.
NAMESPACE AxDev.SimExchange.Tests
    {TestFixture}
    CLASS LaserBannerTest
        // U-BANNER-1
        {Test}
        METHOD PUBLIC beams_from_the_bytes
            VAR_TEMP
                beams : ARRAY[0..5] OF BYTE := [BYTE#16#01, BYTE#16#02, BYTE#16#00, BYTE#16#00, BYTE#16#00,
                                                BYTE#16#80];
            END_VAR

            Equal(actual := BeamBlocked(index := INT#0, beams := beams), expected := TRUE);
            Equal(actual := BeamBlocked(index := INT#1, beams := beams), expected := FALSE);
            Equal(actual := BeamBlocked(index := INT#9, beams := beams), expected := TRUE);
            Equal(actual := BeamBlocked(index := INT#47, beams := beams), expected := TRUE);
            Equal(actual := BeamBlocked(index := INT#46, beams := beams), expected := FALSE);
            Equal(actual := BeamBlocked(index := INT#48, beams := beams), expected := FALSE);     // not there
            Equal(actual := BeamBlocked(index := INT#-1, beams := beams), expected := FALSE);
        END_METHOD

        // U-BANNER-2
        {Test}
        METHOD PUBLIC any_beam_blocked
            VAR_TEMP
                clear : ARRAY[0..2] OF BYTE;
                one : ARRAY[0..2] OF BYTE := [BYTE#16#00, BYTE#16#00, BYTE#16#08];
            END_VAR

            Equal(actual := AnyBeamBlocked(beams := clear), expected := FALSE);
            Equal(actual := AnyBeamBlocked(beams := one), expected := TRUE);
        END_METHOD
    END_CLASS
END_NAMESPACE
