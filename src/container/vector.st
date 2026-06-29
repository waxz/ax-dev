using System;

NAMESPACE ax.container

    CLASS PUBLIC VectorBase
        VAR PROTECTED
            _size : DINT := 0;       // Current dynamic head boundary element count
            _capacity : DINT := 0;   // Hard limit capacity defined by child class configuration
            _head :DINT :=0;
            _tail :DINT :=0;
            _cross_boundry :  BOOL := FALSE;
            _initialised :  BOOL := FALSE;

        END_VAR

        METHOD InitBase : INT
            VAR_INPUT
                capacity:DINT;
            END_VAR
            ;
            THIS._capacity := capacity; // Aligns with the physical array size
            THIS._size := 0;
            THIS._initialised := capacity>10;
        END_METHOD

        METHOD GetAtBase : DINT
            VAR_INPUT
                idx : DINT;
            END_VAR
            IF THIS._initialised and THIS._size > 0 and idx >=0 and idx <THIS._size THEN
                GetAtBase:=THIS._tail + idx;
            ELSE
                GetAtBase:=-1;
                ;
            END_IF;
        END_METHOD

        // Pure helper method to evaluate and update the dynamic head pointer during a push
        METHOD PROTECTED PushBackIndex : DINT
            if THIS._initialised THEN
            THIS._size :=  MATH.MIN(THIS._size + 1,THIS._capacity);
            PushBackIndex := THIS._head;
            THIS._head := (THIS._head +1 )MOD THIS._capacity;
            ELSE;
                PushBackIndex := -1;
            END_IF;
        END_METHOD

        // Helper method to update boundaries during a pop
        METHOD PROTECTED PopFrontIndex : DINT
            IF THIS._initialised and THIS._size > 0 THEN
                THIS._size := MATH.MAX(THIS._size - 1,1);
                PopFrontIndex:=THIS._tail;

                THIS._tail := (THIS._tail +1) MOD THIS._capacity;
            ELSE
                PopFrontIndex:=-1;
                ;
            END_IF;
        END_METHOD
        METHOD PROTECTED PopBackIndex : DINT
            IF THIS._initialised and THIS._size > 0 THEN
                THIS._size := MATH.MAX(THIS._size - 1,1);

                THIS._head := (THIS._head -1) MOD THIS._capacity;
                PopBackIndex:=THIS._head;
            
            ELSE
                PopBackIndex:=-1;
                ;
            END_IF;
        END_METHOD
        

        // Public method to reset vector size tracking without purging elements
        METHOD PUBLIC Clear
            THIS._size := 0;
            THIS._head := 0;
            THIS._tail := 0;
        END_METHOD

        // Public getter for size query
        METHOD PUBLIC Size : DINT
            Size := THIS._size;
        END_METHOD

        // Public getter for max capacity query
        METHOD PUBLIC Capacity : DINT
            Capacity := THIS._capacity;
        END_METHOD
        METHOD PUBLIC Resize : DINT
            VAR_INPUT
                size :DINT;
            END_VAR
            if size >=0 and size <= THIS._capacity THEN;
                THIS._size := size;
                THIS._head := 0;
                THIS._tail := 0;
                Resize:=size;
            END_IF;
            Resize := -1;
        END_METHOD
        
    END_CLASS

END_NAMESPACE
