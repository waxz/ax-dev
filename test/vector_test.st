USING AxUnit.Assert;

USING ax.container;

NAMESPACE Siemens.AX.Quickstart
    {TestFixture}
    CLASS VectorTest
        VAR
            stamp: LINT;
            count :LINT := 0;
            arr1: IntVector;

        END_VAR
        {test}
        METHOD PUBLIC arr1_test 
            VAR_INPUT
            END_VAR
            VAR_TEMP
                i : DINT;
                v : DINT;
                rt: DINT;

            END_VAR
            ;

            v:=DINT#9;
            rt := DINT#-9;

            Equal(arr1.Capacity(), 0);
            arr1.Init();
            Equal(arr1.Capacity(), 100);

            rt := arr1.PushBack(0);
            Equal(rt, 0);
            rt := arr1.PushBack(1);
            Equal(rt, 1);
            rt := arr1.PushBack(2);
            Equal(rt, 2);
            Equal(arr1.Size(), 3);


            arr1.GetAt(2,v);
            Equal(v,2);

            arr1.SetAt(2,102);
            arr1.GetAt(2,v);
            Equal(v,102);


            arr1.SetAt(0,100);
            arr1.GetAt(0,v);
            Equal(v,100);


            v:=arr1.PopBack();
            Equal(arr1.Size(), 2);
            Equal(v, 102);

            v := arr1.PopFront();
            Equal(arr1.Size(), 1);
            Equal(v, 100);


            arr1.Clear();
            Equal(arr1.Size(), 0);

            FOR i:=0 TO 99 DO
                arr1.PushBack(i+1000);
                arr1.GetAt(i,v);
                Equal(v,1000 + i);
            END_FOR;
            Equal(arr1.Size(), 100);
            
            FOR i:=100 TO 199 DO
                arr1.PushBack(i+2000);
            END_FOR;
            Equal(arr1.Size(), 100);
            arr1.GetAt(0,v);
            Equal(v,2100);
            ;

            arr1.Resize(10);
            Equal(arr1.Size(), 10);



        END_METHOD
    END_CLASS
END_NAMESPACE
