USING AxUnit.Assert;
USING AxDev.Types;
USING AxDev.Logistics;

// Plan 2c.2: a side induction's client of the slot server (design 4.8.2,
// 4.8.3, the first version). It asks when its gate has measured a load, and
// holds its induction until the server grants its own request with a fresh
// answer; with no server it holds.
NAMESPACE AxDev.Logistics.Tests

    {TestFixture}
    CLASS InductionTest
        VAR
            askEx : SlotExchange;                       // it_asks_after_the_gate_and_holds_without_a_server only
            asker : InductionController;                // ... only
            grantEx : SlotExchange;                     // only_its_own_fresh_grant_lets_the_load_go only
            granted : InductionController;              // ... only
            lostEx : SlotExchange;                      // an_index_outside_the_exchange_holds only
            lost : InductionController;                 // ... only
        END_VAR

        // Nothing passed: idle, no request, no hold. A load passes: a request
        // (id 1, its load, State Requesting, IdCheck written), and it holds -
        // scan after scan, while no answer comes (no server).
        {Test}
        METHOD PUBLIC it_asks_after_the_gate_and_holds_without_a_server
            VAR_TEMP
                i : INT;
            END_VAR
            asker.Index := INT#1;
            asker.Update(exchange := askEx, loadPassed := FALSE, load := UDINT#0, length_um := LINT#0,
                          destination := UINT#0, now_ns := LINT#0);
            Equal(actual := asker.Hold, expected := FALSE);
            Equal(actual := askEx.Requests[1].Id, expected := UDINT#0);
            asker.Update(exchange := askEx, loadPassed := TRUE, load := UDINT#42, length_um := LINT#300000,
                          destination := UINT#2, now_ns := LINT#10000000);
            Equal(actual := asker.Hold, expected := TRUE);
            Equal(actual := asker.State = SlotRequestState#Requesting, expected := TRUE);
            Equal(actual := askEx.Requests[1].Id, expected := UDINT#1);
            Equal(actual := askEx.Requests[1].IdCheck, expected := UDINT#1);
            Equal(actual := askEx.Requests[1].Load, expected := UDINT#42);
            Equal(actual := askEx.Requests[1].Length_um, expected := DINT#300000);
            Equal(actual := askEx.Requests[1].Destination, expected := UINT#2);
            FOR i := INT#2 TO INT#100 DO
                asker.Update(exchange := askEx, loadPassed := FALSE, load := UDINT#0, length_um := LINT#0,
                              destination := UINT#0, now_ns := TO_LINT(i) * LINT#10000000);
            END_FOR;
            Equal(actual := asker.Hold, expected := TRUE);
            Equal(actual := asker.Waited_ns, expected := LINT#990000000);
            Equal(actual := asker.Requests, expected := UDINT#1);
            Equal(actual := asker.Fresh, expected := FALSE);
        END_METHOD

        // A grant counts only for its own id, with IdCheck, while the server's
        // Sample moves; then the load goes (Tracking, no hold). Closed: idle,
        // and the next load asks with a new id.
        {Test}
        METHOD PUBLIC only_its_own_fresh_grant_lets_the_load_go
            granted.Index := INT#0;
            granted.Update(exchange := grantEx, loadPassed := TRUE, load := UDINT#7, length_um := LINT#250000,
                          destination := UINT#1, now_ns := LINT#0);
            grantEx.Responses[0].Id := UDINT#99;                         // another request's answer
            grantEx.Responses[0].IdCheck := UDINT#99;
            grantEx.Responses[0].Result := SlotResult#Granted;
            grantEx.Responses[0].Sample := UDINT#1;
            granted.Update(exchange := grantEx, loadPassed := FALSE, load := UDINT#0, length_um := LINT#0,
                          destination := UINT#0, now_ns := LINT#10000000);
            Equal(actual := granted.Hold, expected := TRUE);
            grantEx.Responses[0].Id := UDINT#1;                          // ours, but torn (IdCheck old)
            grantEx.Responses[0].Sample := UDINT#2;
            granted.Update(exchange := grantEx, loadPassed := FALSE, load := UDINT#0, length_um := LINT#0,
                          destination := UINT#0, now_ns := LINT#20000000);
            Equal(actual := granted.Hold, expected := TRUE);
            grantEx.Responses[0].IdCheck := UDINT#1;                     // ours, whole - but the server
            granted.Update(exchange := grantEx, loadPassed := FALSE, load := UDINT#0, length_um := LINT#0,
                          destination := UINT#0, now_ns := LINT#900000000);  // stopped writing 0.88 s ago
            Equal(actual := granted.Fresh, expected := FALSE);
            Equal(actual := granted.Hold, expected := TRUE);
            grantEx.Responses[0].Sample := UDINT#3;                      // it writes again: fresh
            granted.Update(exchange := grantEx, loadPassed := FALSE, load := UDINT#0, length_um := LINT#0,
                          destination := UINT#0, now_ns := LINT#910000000);
            Equal(actual := granted.Hold, expected := FALSE);
            Equal(actual := granted.State = SlotRequestState#Tracking, expected := TRUE);
            Equal(actual := granted.Grants, expected := UDINT#1);
            grantEx.Responses[0].Result := SlotResult#Closed;
            grantEx.Responses[0].Sample := UDINT#4;
            granted.Update(exchange := grantEx, loadPassed := FALSE, load := UDINT#0, length_um := LINT#0,
                          destination := UINT#0, now_ns := LINT#920000000);
            Equal(actual := granted.State = SlotRequestState#Idle, expected := TRUE);
            Equal(actual := grantEx.Requests[0].Id, expected := UDINT#0);
            granted.Update(exchange := grantEx, loadPassed := TRUE, load := UDINT#8, length_um := LINT#250000,
                          destination := UINT#1, now_ns := LINT#930000000);
            Equal(actual := grantEx.Requests[0].Id, expected := UDINT#2);   // a new load, a new id
            Equal(actual := granted.Hold, expected := TRUE);
        END_METHOD

        // An entry the exchange does not have: nothing goes into the merge.
        {Test}
        METHOD PUBLIC an_index_outside_the_exchange_holds
            lost.Index := INT#8;
            lost.Update(exchange := lostEx, loadPassed := TRUE, load := UDINT#1, length_um := LINT#0,
                        destination := UINT#0, now_ns := LINT#0);
            Equal(actual := lost.Hold, expected := TRUE);
            Equal(actual := lost.Refused, expected := UDINT#1);
        END_METHOD
    END_CLASS

END_NAMESPACE
