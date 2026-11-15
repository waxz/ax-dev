USING AxUnit.Assert;
USING AxDev.Types;
USING AxDev.Logistics;

// What a program refers to by number, made safe (design review 29): an eye
// by the number it is given (not by the order of the AddEye calls), a load
// by its slot together with its Id (a slot is reused once its load finishes).
NAMESPACE AxDev.Logistics.Tests

    {TestFixture}
    CLASS HandlesTest
        VAR
            eyes : ContinuousCarrier;                   // an_eye_is_the_number_it_is_given only
            gap : ContinuousCarrier;                    // an_eye_is_the_number_it_is_given only
            net : Network;                              // a_reused_slot_is_not_the_load_kept only
            feed, sink : ContinuousCarrier;             // a_reused_slot_is_not_the_load_kept only
            loads : LoadManager;                        // a_reused_slot_is_not_the_load_kept only
        END_VAR

        // Placed gate first, induction second: each is the number it was given.
        // A number given twice is refused; a number skipped fails the check.
        {Test}
        METHOD PUBLIC an_eye_is_the_number_it_is_given
            eyes.Path.AddLine(startPoint := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.0),
                              endPoint := Point3Of(LREAL#2.0, LREAL#0.0, LREAL#0.0));
            Equal(actual := eyes.AddEye(s_um := LINT#1500000, use := EyeUse#Presence, eye := INT#1) = Status#Ok,
                  expected := TRUE);
            Equal(actual := eyes.AddEye(s_um := LINT#400000, use := EyeUse#Occupied, eye := INT#0) = Status#Ok,
                  expected := TRUE);
            Equal(actual := eyes.Eyes[0].S_um, expected := LINT#400000);
            Equal(actual := eyes.Eyes[1].S_um, expected := LINT#1500000);
            Equal(actual := eyes.EyeCount, expected := INT#2);
            Equal(actual := eyes.AddEye(s_um := LINT#100000, use := EyeUse#Jam, eye := INT#1) = Status#Duplicate,
                  expected := TRUE);
            Equal(actual := eyes.Eyes[1].S_um, expected := LINT#1500000);              // unchanged
            Equal(actual := eyes.ConfigurationCheck() = Status#Ok, expected := TRUE);
            gap.Path.AddLine(startPoint := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.0),
                             endPoint := Point3Of(LREAL#2.0, LREAL#0.0, LREAL#0.0));
            gap.AddEye(s_um := LINT#1500000, use := EyeUse#Presence, eye := INT#1);  // eye 0 never placed
            Equal(actual := gap.ConfigurationCheck() = Status#Invalid, expected := TRUE);
        END_METHOD

        // A load finishes (it starts past its carrier's end: the first Advance
        // ends it in the chute); the next one takes its slot. The slot alone
        // would now name the new load: with the first load's Id it is not it.
        {Test}
        METHOD PUBLIC a_reused_slot_is_not_the_load_kept
            VAR_TEMP
                first, second : DINT;
                firstId : UDINT;
            END_VAR
            feed.Path.AddLine(startPoint := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.0),
                              endPoint := Point3Of(LREAL#2.0, LREAL#0.0, LREAL#0.0));
            sink.Kind := CarrierKind#Chute;
            sink.Outlets := INT#0;
            sink.Path.AddLine(startPoint := Point3Of(LREAL#2.0, LREAL#0.0, LREAL#0.0),
                              endPoint := Point3Of(LREAL#3.0, LREAL#0.0, LREAL#-0.5));
            net.Add(feed);
            net.Add(sink);
            net.Connect(fromCarrier := feed, outlet := INT#0, toCarrier := sink, inlet := INT#0);
            first := loads.Create(network := net, carrierId := UINT#1, center_um := LINT#2100000,
                                  atTravel_um := LINT#0, now_ns := LINT#0);
            firstId := loads.IdOf(index := first);
            Equal(actual := loads.IsLoad(index := first, id := firstId), expected := TRUE);
            loads.Advance(network := net, now_ns := LINT#10000000);
            Equal(actual := loads.Finished, expected := UDINT#1);
            second := loads.Create(network := net, carrierId := UINT#1, center_um := LINT#100000,
                                   atTravel_um := LINT#0, now_ns := LINT#20000000);
            Equal(actual := second, expected := first);                                // the same slot
            Equal(actual := loads.IsLoad(index := first, id := firstId), expected := FALSE);
            Equal(actual := loads.IsLoad(index := second, id := loads.IdOf(index := second)), expected := TRUE);
            Equal(actual := loads.IsLoad(index := DINT#-1, id := firstId), expected := FALSE);
        END_METHOD
    END_CLASS

END_NAMESPACE
