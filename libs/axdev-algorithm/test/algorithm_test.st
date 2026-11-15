USING AxUnit.Assert;
USING AxDev.Algorithm;
USING AxDev.Types;

NAMESPACE AxDev.Algorithm.Tests

    {TestFixture}
    CLASS TextAndBitsTest
        VAR
            s : WSTRING;
            beams : ARRAY[0..3] OF BYTE;
            none : ARRAY[0..1] OF BYTE;
            fox : ARRAY[0..42] OF BYTE := [BYTE#16#54, BYTE#16#68, BYTE#16#65, BYTE#16#20, BYTE#16#71, BYTE#16#75,
                BYTE#16#69, BYTE#16#63, BYTE#16#6B, BYTE#16#20, BYTE#16#62, BYTE#16#72, BYTE#16#6F, BYTE#16#77,
                BYTE#16#6E, BYTE#16#20, BYTE#16#66, BYTE#16#6F, BYTE#16#78, BYTE#16#20, BYTE#16#6A, BYTE#16#75,
                BYTE#16#6D, BYTE#16#70, BYTE#16#73, BYTE#16#20, BYTE#16#6F, BYTE#16#76, BYTE#16#65, BYTE#16#72,
                BYTE#16#20, BYTE#16#74, BYTE#16#68, BYTE#16#65, BYTE#16#20, BYTE#16#6C, BYTE#16#61, BYTE#16#7A,
                BYTE#16#79, BYTE#16#20, BYTE#16#64, BYTE#16#6F, BYTE#16#67];
        END_VAR

        {Test}
        METHOD PUBLIC append_udint
            s := "n=";
            AppendUdint(s := s, value := UDINT#4294967295);
            Equal(actual := s, expected := "n=4294967295");
            s := "";
            AppendUdint(s := s, value := UDINT#0);
            Equal(actual := s, expected := "0");
        END_METHOD

        // Beams 9..14 blocked (bytes 1 and 2), like a banner frame.
        {Test}
        METHOD PUBLIC bit_sets
            beams[1] := BYTE#16#FE;
            beams[2] := BYTE#16#01;
            Equal(actual := CountBits(bytes := beams), expected := DINT#8);
            Equal(actual := CountBits(bytes := beams, count := DINT#2), expected := DINT#7);
            Equal(actual := LowestSetBit(bytes := beams), expected := DINT#9);
            Equal(actual := HighestSetBit(bytes := beams), expected := DINT#16);
            Equal(actual := LowestSetBit(bytes := none), expected := DINT#-1);
            Equal(actual := HighestSetBit(bytes := none), expected := DINT#-1);
        END_METHOD

        // The standard check values of the two hashes.
        {Test}
        METHOD PUBLIC hashes
            Equal(actual := Crc32(bytes := fox, length := DINT#43), expected := DWORD#16#414FA339);
            Equal(actual := Fnv1a32(bytes := fox, length := DINT#0), expected := UDINT#2166136261);
            Equal(actual := Fnv1a32(bytes := fox, length := DINT#43), expected := UDINT#76545936);
        END_METHOD

        // A length outside the array is reported, not read past.
        {Test}
        METHOD PUBLIC lengths_past_the_array_are_reported
            VAR_TEMP
                data : ARRAY[0..3] OF BYTE := [BYTE#1, BYTE#2, BYTE#3, BYTE#16#FF];
                clipped : BOOL;
                c : DWORD;
                f : UDINT;
                n : DINT;
            END_VAR
            c := Crc32(bytes := data, length := DINT#4, clipped => clipped);
            Equal(actual := clipped, expected := FALSE);
            c := Crc32(bytes := data, length := DINT#99, clipped => clipped);
            Equal(actual := clipped, expected := TRUE);
            f := Fnv1a32(bytes := data, length := DINT#-1, clipped => clipped);
            Equal(actual := clipped, expected := TRUE);
            Equal(actual := f, expected := UDINT#2166136261);                   // nothing hashed
            n := CountBits(bytes := data, count := DINT#9, clipped => clipped);
            Equal(actual := clipped, expected := TRUE);
            Equal(actual := n, expected := DINT#12);
        END_METHOD
    END_CLASS

    {TestFixture}
    CLASS SearchTest
        VAR
            keys : ARRAY[0..7] OF UDINT := [UDINT#3, UDINT#7, UDINT#20, UDINT#21, UDINT#90, 3(UDINT#0)];
        END_VAR

        // Found: the position; absent: -(insertion position) - 1.
        {Test}
        METHOD PUBLIC binary_search
            Equal(actual := BinarySearchUdint(keys := keys, count := DINT#5, key := UDINT#20), expected := DINT#2);
            Equal(actual := BinarySearchUdint(keys := keys, count := DINT#5, key := UDINT#3), expected := DINT#0);
            Equal(actual := BinarySearchUdint(keys := keys, count := DINT#5, key := UDINT#90), expected := DINT#4);
            Equal(actual := BinarySearchUdint(keys := keys, count := DINT#5, key := UDINT#1), expected := DINT#-1);
            Equal(actual := BinarySearchUdint(keys := keys, count := DINT#5, key := UDINT#22), expected := DINT#-5);
            Equal(actual := BinarySearchUdint(keys := keys, count := DINT#5, key := UDINT#100), expected := DINT#-6);
            Equal(actual := BinarySearchUdint(keys := keys, count := DINT#0, key := UDINT#3), expected := DINT#-1);
            // a count larger than the array: clamped to its 8 elements, no read past the end
            Equal(actual := BinarySearchUdint(keys := keys, count := DINT#99, key := UDINT#200), expected := DINT#-9);
            Equal(actual := BinarySearchUdint(keys := keys, count := DINT#-5, key := UDINT#3), expected := DINT#-1);
        END_METHOD
    END_CLASS

    {TestFixture}
    CLASS FiltersTest
        VAR
            d : Debounce;
            h : Hysteresis;
            m : MovingAverage;
            r : RateLimiter;                         // rate_limiter_configure only
            r1 : RateLimiter;                        // rate_limiter only
            out : BOOL;
            r2 : RateLimiter;                        // rate_limiter_never_jumps only
            r3 : RateLimiter;                        // rate_limiter_bad_rate_holds only
        END_VAR

        // On only after 20 ms stable; a 10 ms blip does nothing.
        {Test}
        METHOD PUBLIC debounce
            out := d.Update(input := TRUE, now_ns := LINT#0);
            out := d.Update(input := TRUE, now_ns := LINT#10000000);
            Equal(actual := out, expected := FALSE);
            out := d.Update(input := TRUE, now_ns := LINT#20000000);
            Equal(actual := out, expected := TRUE);
            out := d.Update(input := FALSE, now_ns := LINT#25000000);
            out := d.Update(input := TRUE, now_ns := LINT#35000000);
            Equal(actual := out, expected := TRUE);
        END_METHOD

        {Test}
        METHOD PUBLIC hysteresis
            Equal(actual := h.Configure(lowLimit := LREAL#5.0, highLimit := LREAL#2.0) = Status#Invalid, expected := TRUE);
            Equal(actual := h.Configure(lowLimit := LREAL#2.0, highLimit := LREAL#5.0) = Status#Ok, expected := TRUE);
            Equal(actual := h.Update(LREAL#4.0), expected := FALSE);
            Equal(actual := h.Update(LREAL#5.0), expected := TRUE);
            Equal(actual := h.Update(LREAL#3.0), expected := TRUE);
            Equal(actual := h.Update(LREAL#2.0), expected := FALSE);
        END_METHOD

        // A negative rate is refused; 2 units/s: 1 s moves 2 units towards
        // the target, 0.5 s moves 1.
        {Test}
        METHOD PUBLIC rate_limiter_configure
            Equal(actual := r.Configure(rate_per_s := LREAL#-1.0) = Status#Invalid, expected := TRUE);
            Equal(actual := r.Configure(rate_per_s := LREAL#2.0) = Status#Ok, expected := TRUE);
            Equal(actual := r.Update(target := LREAL#0.0, now_ns := LINT#0), expected := LREAL#0.0);
            Equal(actual := r.Update(target := LREAL#10.0, now_ns := LINT#1000000000), expected := LREAL#2.0);
            Equal(actual := r.Update(target := LREAL#1.0, now_ns := LINT#1500000000), expected := LREAL#1.0);
        END_METHOD

        // The mean of the last 16 values.
        {Test}
        METHOD PUBLIC moving_average
            VAR_TEMP
                i : INT;
            END_VAR
            Equal(actual := m.Update(LREAL#4.0), expected := LREAL#4.0);
            Equal(actual := m.Update(LREAL#2.0), expected := LREAL#3.0);
            FOR i := 1 TO 20 DO
                m.Update(LREAL#10.0);
            END_FOR;
            Equal(actual := m.Value, expected := LREAL#10.0);
            Equal(actual := m.Count, expected := INT#16);
        END_METHOD

        // 1 unit/s: 0.1 per 100 ms towards the target.
        {Test}
        METHOD PUBLIC rate_limiter
            r1.Update(target := LREAL#0.0, now_ns := LINT#0);
            Equal(actual := r1.Update(target := LREAL#1.0, now_ns := LINT#100000000), expected := LREAL#0.1);
            Equal(actual := r1.Update(target := LREAL#0.05, now_ns := LINT#200000000), expected := LREAL#0.05);
        END_METHOD

        // A negative rate written into the field (Configure refuses it)
        // holds the value: it never moves away from the target.
        {Test}
        METHOD PUBLIC rate_limiter_bad_rate_holds
            r3.MaxRate_per_s := LREAL#-2.0;
            Equal(actual := r3.Update(target := LREAL#10.0, now_ns := LINT#0), expected := LREAL#0.0);
            Equal(actual := r3.Update(target := LREAL#10.0, now_ns := LINT#1000000000), expected := LREAL#0.0);
        END_METHOD

        // The first Update doesn't jump to the target; time going back moves
        // nothing; Reset gives a known start.
        {Test}
        METHOD PUBLIC rate_limiter_never_jumps
            r2.Configure(rate_per_s := LREAL#2.0);
            Equal(actual := r2.Update(target := LREAL#10.0, now_ns := LINT#0), expected := LREAL#0.0);
            Equal(actual := r2.Update(target := LREAL#10.0, now_ns := LINT#1000000000), expected := LREAL#2.0);
            Equal(actual := r2.Update(target := LREAL#10.0, now_ns := LINT#500000000), expected := LREAL#2.0);
            r2.Reset(startValue := LREAL#5.0, now_ns := LINT#2000000000);
            Equal(actual := r2.Update(target := LREAL#10.0, now_ns := LINT#3000000000), expected := LREAL#7.0);
        END_METHOD
    END_CLASS

END_NAMESPACE
