using System;
USING AxUnit.Assert;
NAMESPACE Siemens.AX.Quickstart
    {TestFixture}
    CLASS MathTest
        VAR
            stamp: LINT;
            count :LINT := 0;

        END_VAR
        {test}
        METHOD PUBLIC test 
            VAR_INPUT
            END_VAR
            ;
            
            Equal(System.Math.Max(1,3), 3);
            Equal(System.Math.Min(1,3), 1);
            Equal(System.Math.FMod(10,3),1);
            Equal(System.Math.FMod(10,2),0);
            Equal(System.Math.Abs(-1),1);
            Equal(System.Math.Abs(-1.2),1.2);
            Equal(System.FastMath.Max(1,5),5);

        END_METHOD
    END_CLASS
END_NAMESPACE
