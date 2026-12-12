USING AxUnit.Assert;
USING AxDev.Types;
USING AxDev.Database;

NAMESPACE AxDev.Database.Tests

    // The keyed table template (tools/generate_st_table.py), on SmallTable
    // (CAPACITY 4, generated into this folder) and UdintTable (the library's).
    {TestFixture}
    CLASS TableTest
        VAR
            t : SmallTable;                         // insert_find_get_update only
            full : SmallTable;                      // duplicate_and_full only
            reused : SmallTable;                    // stale_handles_are_refused only
            big : UdintTable;
            r : UdintRecord;                        // insert_find_get_update only
            rStale : UdintRecord;                   // stale_handles_are_refused only
            plain : UdintRecord;                    // never written: duplicate_and_full, iteration_in_key_order
            out : UdintRecord;
            h, h7, h20, stale : Handle;             // stale: stale_handles_are_refused only
            never : Handle;                         // insert_find_get_update only: never assigned
            st : Status;
            k : UDINT;
        END_VAR

        {Test}
        METHOD PUBLIC insert_find_get_update
            r.Value := UDINT#700;
            Equal(actual := t.Insert(key := UDINT#7, record := r, handle => h7) = Status#Ok, expected := TRUE);
            r.Value := UDINT#2000;
            Equal(actual := t.Insert(key := UDINT#20, record := r, handle => h20) = Status#Ok, expected := TRUE);
            Equal(actual := t.Count, expected := DINT#2);
            h := t.Find(UDINT#20);
            Equal(actual := h.Index, expected := h20.Index);
            Equal(actual := t.Get(handle := h, record => out) = Status#Ok, expected := TRUE);
            Equal(actual := out.Value, expected := UDINT#2000);
            r.Value := UDINT#2001;
            Equal(actual := t.Update(handle := h, record := r) = Status#Ok, expected := TRUE);
            st := t.Get(handle := h20, record => out);
            Equal(actual := out.Value, expected := UDINT#2001);
            Equal(actual := t.Find(UDINT#8).Index, expected := DINT#-1);
            Equal(actual := t.KeyOf(handle := h7, key => k) = Status#Ok, expected := TRUE);
            Equal(actual := k, expected := UDINT#7);
            Equal(actual := t.KeyOf(handle := h, key => k) = Status#Ok, expected := TRUE);
            Equal(actual := t.KeyOf(handle := never, key => k) = Status#Invalid, expected := TRUE);
        END_METHOD

        // A key once only; CAPACITY records, then Full (counted).
        {Test}
        METHOD PUBLIC duplicate_and_full
            Equal(actual := full.Insert(key := UDINT#1, record := plain, handle => h) = Status#Ok, expected := TRUE);
            Equal(actual := full.Insert(key := UDINT#1, record := plain, handle => h) = Status#Duplicate, expected := TRUE);
            Equal(actual := h.Index, expected := DINT#-1);
            st := full.Insert(key := UDINT#2, record := plain, handle => h);
            st := full.Insert(key := UDINT#3, record := plain, handle => h);
            st := full.Insert(key := UDINT#4, record := plain, handle => h);
            Equal(actual := full.Count, expected := full.CAPACITY);
            Equal(actual := full.Insert(key := UDINT#5, record := plain, handle => h) = Status#Full, expected := TRUE);
            Equal(actual := full.DroppedInserts, expected := UDINT#1);
            Equal(actual := full.Duplicates, expected := UDINT#1);
        END_METHOD

        // After Remove, the old handle is refused even when its slot holds a
        // new record.
        {Test}
        METHOD PUBLIC stale_handles_are_refused
            st := reused.Insert(key := UDINT#10, record := rStale, handle => stale);
            Equal(actual := reused.Remove(stale) = Status#Ok, expected := TRUE);
            rStale.Value := UDINT#99;
            st := reused.Insert(key := UDINT#11, record := rStale, handle => h);
            Equal(actual := h.Index, expected := stale.Index);           // the slot was reused
            Equal(actual := reused.IsValid(stale), expected := FALSE);
            Equal(actual := reused.Get(handle := stale, record => out) = Status#Invalid, expected := TRUE);
            Equal(actual := reused.Remove(stale) = Status#Invalid, expected := TRUE);
            Equal(actual := reused.StaleAccesses, expected := UDINT#2);
            Equal(actual := reused.IsValid(h), expected := TRUE);
            Equal(actual := reused.RemoveKey(UDINT#12) = Status#NotFound, expected := TRUE);
            Equal(actual := reused.RemoveKey(UDINT#11) = Status#Ok, expected := TRUE);
            Equal(actual := reused.Count, expected := DINT#0);
        END_METHOD

        // HandleAt(i) walks the records in key order, whatever the insert order.
        {Test}
        METHOD PUBLIC iteration_in_key_order
            st := big.Insert(key := UDINT#30, record := plain, handle => h);
            st := big.Insert(key := UDINT#10, record := plain, handle => h);
            st := big.Insert(key := UDINT#20, record := plain, handle => h);
            st := big.Insert(key := UDINT#5, record := plain, handle => h);
            st := big.KeyOf(handle := big.HandleAt(DINT#0), key => k);
            Equal(actual := k, expected := UDINT#5);
            st := big.KeyOf(handle := big.HandleAt(DINT#1), key => k);
            Equal(actual := k, expected := UDINT#10);
            st := big.KeyOf(handle := big.HandleAt(DINT#2), key => k);
            Equal(actual := k, expected := UDINT#20);
            st := big.KeyOf(handle := big.HandleAt(DINT#3), key => k);
            Equal(actual := k, expected := UDINT#30);
            Equal(actual := big.HandleAt(DINT#4).Index, expected := DINT#-1);
            st := big.RemoveKey(UDINT#10);
            st := big.KeyOf(handle := big.HandleAt(DINT#1), key => k);
            Equal(actual := k, expected := UDINT#20);
            Equal(actual := big.HighWater, expected := DINT#4);
        END_METHOD
    END_CLASS

END_NAMESPACE
