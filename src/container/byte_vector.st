NAMESPACE ax.container
    CLASS PUBLIC ByteVector EXTENDS VectorBase
 
        VAR 
        CONSTANT MAX_CAPACITY : DINT := 100;
        END_VAR
        VAR PRIVATE
            // Fixed length physical storage backend
            _storage : ARRAY[0..MAX_CAPACITY] OF BYTE;
        END_VAR

        // Constructor/Initializer method to establish base framework limits
        METHOD PUBLIC Init
            THIS.InitBase(MAX_CAPACITY);
        END_METHOD

        // Type-specific push back
        METHOD PUBLIC PushBack : DINT
            VAR_INPUT
                value : BYTE;
            END_VAR
            VAR_TEMP
            END_VAR
            PushBack := THIS.PushBackIndex();
            if PushBack >=0 THEN;
                THIS._storage[PushBack] := value;
            END_IF;
        END_METHOD

        // Type-specific pop back
        METHOD PUBLIC PopFront : BYTE
            VAR_TEMP
                idx : DINT;
            END_VAR
            idx := THIS.PopFrontIndex();
            if idx >=0 THEN
                PopFront := THIS._storage[idx];
            end_if;
        END_METHOD

        METHOD PUBLIC PopBack : BYTE
            VAR_TEMP
                idx : DINT;
            END_VAR
            idx := THIS.PopBackIndex();
            if idx >=0 THEN
                PopBack := THIS._storage[idx];
            end_if;
        END_METHOD
        

        // Safe index-based element read access (Replaces forbidden 'Get' keyword)
        METHOD PUBLIC GetAt : DINT
            VAR_INPUT
                idx : DINT;
            END_VAR
            VAR_IN_OUT
                value:BYTE; 
                END_VAR
            VAR_TEMP
            END_VAR

            GetAt := THIS.GetAtBase(idx);

            if GetAt >=0 THEN
                 value:= THIS._storage[GetAt];
            end_if;
           
        END_METHOD

        // Safe index-based element write access (Replaces forbidden 'Set' keyword)
        METHOD PUBLIC SetAt : DINT
            VAR_INPUT
                idx : DINT; 
                value:BYTE; 

            END_VAR

            VAR_IN_OUT
                // value:DINT; 
            END_VAR

            SetAt := THIS.GetAtBase(idx);
            if SetAt >=0 THEN 
                THIS._storage[SetAt] := value;
            end_if;
        END_METHOD

    END_CLASS

END_NAMESPACE
