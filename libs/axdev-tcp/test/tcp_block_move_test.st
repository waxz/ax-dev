USING AxUnit.Assert;
USING AxDev.Communication;

NAMESPACE AxDev.Communication.Tests
    {TestFixture}
    CLASS TcpBlockMoveTest
        // Offsets count from each array's lower bound, whatever it is.
        {Test}
        METHOD PUBLIC offsets_from_the_lower_bounds
            VAR_TEMP
                source : ARRAY[5..9] OF BYTE := [BYTE#1, BYTE#2, BYTE#3, BYTE#4, BYTE#5];
                dest : ARRAY[0..4] OF BYTE;
                expected : ARRAY[0..4] OF BYTE := [BYTE#0, BYTE#0, BYTE#2, BYTE#3, BYTE#0];
            END_VAR

            TcpBlockMove(source := source, dest := dest, srcOffset := UDINT#1, dstOffset := UDINT#2, count := UDINT#2);
            Equal(actual := FirstByteDifference(dest, expected, DINT#5), expected := DINT#-1);
        END_METHOD

        {Test}
        METHOD PUBLIC zero_count_copies_nothing
            VAR_TEMP
                source : ARRAY[0..2] OF BYTE := [BYTE#7, BYTE#8, BYTE#9];
                dest : ARRAY[0..2] OF BYTE;
                expected : ARRAY[0..2] OF BYTE;
            END_VAR

            TcpBlockMove(source := source, dest := dest, srcOffset := UDINT#0, dstOffset := UDINT#0, count := UDINT#0);
            Equal(actual := FirstByteDifference(dest, expected, DINT#3), expected := DINT#-1);
        END_METHOD
    END_CLASS
END_NAMESPACE
