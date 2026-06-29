USING AxUnit.Assert;
NAMESPACE Siemens.AX.Quickstart



    TYPE
        State : (
            IDLE,
            AUTO,
            ERROR,
            SUSPEND
        ); //enumeration definition
    END_TYPE

class ControlBox


    VAR CONSTANT
        const_state:State := State#IDLE;
        
    END_VAR
    VAR PUBLIC
        state:State := State#IDLE;
    END_VAR


END_CLASS



    {TestFixture}
    CLASS TypeTest
        VAR
            stamp: LINT;
            count :LINT := 0;
            box:ControlBox;
        END_VAR
        {test}
        METHOD PUBLIC arr1_test 
          
            Equal(box.state = State#IDLE, TRUE);
            ;
            
        END_METHOD
    END_CLASS
END_NAMESPACE
