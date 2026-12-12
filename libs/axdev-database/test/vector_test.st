USING AxUnit.Assert;
USING AxDev.Types;
USING AxDev.Database;

NAMESPACE AxDev.Database.Tests

    // The generated vectors (tools/generate_st_table.py --kind vector), on
    // DintVector (CAPACITY 100). One vector per test: no state shared (each
    // field below is used by one test only).
    {TestFixture}
    CLASS VectorTest
        VAR
            basic : DintVector;                      // push_get_set_pop only
            ranged : DintVector;                     // out_of_range_is_refused only
            full : DintVector;
            drained : DintVector;
            wrapped : DintVector;
            backWrapped : DintVector;
            resized : DintVector;
        END_VAR

        // Push, read, write, pop at both ends.
        {Test}
        METHOD PUBLIC push_get_set_pop
            VAR_TEMP
                v : DINT;
            END_VAR
            Equal(actual := basic.MaxSize(), expected := DINT#100);       // no Init needed
            Equal(actual := basic.IsEmpty(), expected := TRUE);
            Equal(actual := basic.PushBack(DINT#0) = Status#Ok, expected := TRUE);
            Equal(actual := basic.PushBack(DINT#1) = Status#Ok, expected := TRUE);
            Equal(actual := basic.PushBack(DINT#2) = Status#Ok, expected := TRUE);
            Equal(actual := basic.Size(), expected := DINT#3);
            Equal(actual := basic.GetAt(idx := DINT#2, value => v) = Status#Ok, expected := TRUE);
            Equal(actual := v, expected := DINT#2);
            Equal(actual := basic.SetAt(idx := DINT#2, value := DINT#102) = Status#Ok, expected := TRUE);
            Equal(actual := basic.SetAt(idx := DINT#0, value := DINT#100) = Status#Ok, expected := TRUE);
            Equal(actual := basic.PopBack(value => v) = Status#Ok, expected := TRUE);
            Equal(actual := v, expected := DINT#102);
            Equal(actual := basic.PopFront(value => v) = Status#Ok, expected := TRUE);
            Equal(actual := v, expected := DINT#100);
            Equal(actual := basic.Size(), expected := DINT#1);
            basic.Clear();
            Equal(actual := basic.Size(), expected := DINT#0);
        END_METHOD

        // Indexes outside 0..Size()-1 are refused, not read.
        {Test}
        METHOD PUBLIC out_of_range_is_refused
            VAR_TEMP
                v : DINT;
            END_VAR
            Equal(actual := ranged.GetAt(idx := DINT#0, value => v) = Status#OutOfRange, expected := TRUE);
            ranged.PushBack(DINT#7);
            Equal(actual := ranged.GetAt(idx := DINT#-1, value => v) = Status#OutOfRange, expected := TRUE);
            Equal(actual := ranged.GetAt(idx := DINT#1, value => v) = Status#OutOfRange, expected := TRUE);
            Equal(actual := ranged.SetAt(idx := DINT#1, value := DINT#9) = Status#OutOfRange, expected := TRUE);
        END_METHOD

        // Full: PushBack refuses (counted) and the oldest element survives.
        {Test}
        METHOD PUBLIC full_refuses_and_counts
            VAR_TEMP
                i : DINT;
                v : DINT;
            END_VAR
            FOR i := 0 TO 99 DO
                full.PushBack(i + DINT#1000);
            END_FOR;
            Equal(actual := full.IsFull(), expected := TRUE);
            Equal(actual := full.PushBack(DINT#9999) = Status#Full, expected := TRUE);
            Equal(actual := full.DroppedInserts, expected := UDINT#1);
            Equal(actual := full.Size(), expected := DINT#100);
            Equal(actual := full.HighWater, expected := DINT#100);
            full.GetAt(idx := DINT#0, value => v);
            Equal(actual := v, expected := DINT#1000);
            full.GetAt(idx := DINT#99, value => v);
            Equal(actual := v, expected := DINT#1099);
        END_METHOD

        // Popping everything reaches exactly 0; popping more is Empty.
        {Test}
        METHOD PUBLIC pop_to_empty
            VAR_TEMP
                i : DINT;
                v : DINT;
            END_VAR
            FOR i := 0 TO 3 DO
                drained.PushBack(i);
            END_FOR;
            FOR i := 0 TO 3 DO
                drained.PopFront(value => v);
            END_FOR;
            Equal(actual := drained.Size(), expected := DINT#0);
            Equal(actual := drained.PopFront(value => v) = Status#Empty, expected := TRUE);
            Equal(actual := drained.PopBack(value => v) = Status#Empty, expected := TRUE);
            Equal(actual := drained.Size(), expected := DINT#0);
        END_METHOD

        // Elements stored across the end of the array read back in order.
        {Test}
        METHOD PUBLIC wraps_around_the_array_end
            VAR_TEMP
                i : DINT;
                v : DINT;
            END_VAR
            FOR i := 0 TO 96 DO                  // element 0 lands on slot 97
                wrapped.PushBack(DINT#-1);
                wrapped.PopFront(value => v);
            END_FOR;
            wrapped.PushBack(DINT#10);           // slot 97
            wrapped.PushBack(DINT#20);
            wrapped.PushBack(DINT#30);           // slot 99
            wrapped.PushBack(DINT#40);           // slot 0: wrapped
            wrapped.PushBack(DINT#50);
            wrapped.GetAt(idx := DINT#0, value => v);
            Equal(actual := v, expected := DINT#10);
            wrapped.GetAt(idx := DINT#3, value => v);
            Equal(actual := v, expected := DINT#40);
            wrapped.PopFront(value => v);
            Equal(actual := v, expected := DINT#10);
            wrapped.PopBack(value => v);
            Equal(actual := v, expected := DINT#50);
            wrapped.GetAt(idx := DINT#0, value => v);
            Equal(actual := v, expected := DINT#20);
        END_METHOD

        // PopBack from a full vector whose end slot is the last array slot.
        {Test}
        METHOD PUBLIC pop_back_at_the_array_end
            VAR_TEMP
                i : DINT;
                v : DINT;
            END_VAR
            FOR i := 0 TO 99 DO
                backWrapped.PushBack(i);
            END_FOR;
            backWrapped.PopBack(value => v);
            Equal(actual := v, expected := DINT#99);
            backWrapped.PopBack(value => v);
            Equal(actual := v, expected := DINT#98);
            Equal(actual := backWrapped.Size(), expected := DINT#98);
        END_METHOD

        // Resize keeps the oldest elements, and refuses a size outside 0..CAPACITY.
        // (It used to move the start to slot 0, so the next PushBack
        // overwrote an element.)
        {Test}
        METHOD PUBLIC resize_keeps_the_order
            VAR_TEMP
                i : DINT;
                v : DINT;
            END_VAR
            FOR i := 0 TO 4 DO
                resized.PushBack(i);
            END_FOR;
            resized.PopFront(value => v);                    // element 0 is now 1
            Equal(actual := resized.Resize(DINT#2) = Status#Ok, expected := TRUE);
            resized.PushBack(DINT#77);
            resized.GetAt(idx := DINT#0, value => v);
            Equal(actual := v, expected := DINT#1);
            resized.GetAt(idx := DINT#2, value => v);
            Equal(actual := v, expected := DINT#77);
            Equal(actual := resized.Resize(resized.MaxSize() + DINT#1) = Status#OutOfRange, expected := TRUE);
            Equal(actual := resized.Resize(DINT#-1) = Status#OutOfRange, expected := TRUE);
            Equal(actual := resized.Size(), expected := DINT#3);
        END_METHOD
    END_CLASS

    // The other generated vectors: same template, other element types.
    {TestFixture}
    CLASS TypedVectorTest
        VAR
            b : ByteVector;
            w : WordVector;
        END_VAR

        {Test}
        METHOD PUBLIC byte_and_word_vectors
            VAR_TEMP
                i : DINT;
                vb : BYTE;
                vw : WORD;
            END_VAR
            Equal(actual := b.PushBack(BYTE#16#AA) = Status#Ok, expected := TRUE);
            b.PushBack(BYTE#16#BB);
            b.PopBack(value => vb);
            Equal(actual := vb, expected := BYTE#16#BB);
            FOR i := 1 TO 99 DO
                b.PushBack(TO_BYTE(i));
            END_FOR;
            Equal(actual := b.PushBack(BYTE#16#FF) = Status#Full, expected := TRUE);

            w.PushBack(WORD#16#1234);
            w.PushBack(WORD#16#5678);
            w.PopFront(value => vw);
            Equal(actual := vw, expected := WORD#16#1234);
            Equal(actual := w.Size(), expected := DINT#1);
        END_METHOD
    END_CLASS

END_NAMESPACE
