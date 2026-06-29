USING AxUnit.Assert;
NAMESPACE Siemens.AX.Quickstart
    {TestFixture}
    CLASS BeltJointTest
        VAR
            stamp: LINT;
            count :LINT := 0;
            arr1: ARRAY[0..3] of DINT;
        END_VAR
        {test}
        METHOD PUBLIC arr1_test 
            VAR_INPUT
            END_VAR
            ;
            arr1[0] := 1;
            arr1[1] := 2;
            arr1[2] := 2;
            Equal(actual := arr1[0], expected := 1);
            Equal(actual := arr1[1], expected := 2);
            Equal(actual := arr1[2], expected := 3);
        END_METHOD
    END_CLASS
END_NAMESPACE
