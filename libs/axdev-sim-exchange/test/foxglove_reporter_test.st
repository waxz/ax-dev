USING AxUnit.Assert;
USING AxDev.Types;
USING AxDev.Communication;
USING AxDev.SimExchange;

// FoxgloveReporter on a ManualTransport (axdev-communication's test
// transport): the field list goes alone, once per connection; then values;
// another field count lists the fields again.
NAMESPACE AxDev.SimExchange.Tests
    {TestFixture}
    CLASS FoxgloveReporterTest
        VAR
            link : ManualTransport;
            reporter : FoxgloveReporter;            // field_list_then_values only
            spare : FoxgloveReporter;               // configure_once only
            other : ManualTransport;
            third : ManualTransport;                // configure_once only
            none : ITransport;                      // never assigned: NULL
            // A RecordWriter's output, as far as the reporter reads it: the
            // field count (UINT, little-endian) at offset 1.
            list2 : ARRAY[0..7] OF BYTE := [BYTE#1, BYTE#2, BYTE#0, BYTE#0, BYTE#0, BYTE#0, BYTE#0, BYTE#0];
            values2 : ARRAY[0..7] OF BYTE := [BYTE#2, BYTE#2, BYTE#0, BYTE#9, BYTE#9, BYTE#0, BYTE#0, BYTE#0];
            values3 : ARRAY[0..7] OF BYTE := [BYTE#2, BYTE#3, BYTE#0, BYTE#9, BYTE#9, BYTE#9, BYTE#0, BYTE#0];
        END_VAR

        {Test}
        METHOD PUBLIC field_list_then_values
            Equal(actual := reporter.Configure(transport := link) = Status#Ok, expected := TRUE);
            reporter.Run();
            Equal(actual := reporter.IsConnected, expected := FALSE);
            link.IsUp := TRUE;
            reporter.Run();
            Equal(actual := reporter.FieldListDue, expected := TRUE);

            // the field list, alone: frame type RECORD_SCHEMA (16#0A) at byte 5
            reporter.Send(fieldList := list2, values := values2, fieldListLength := UDINT#8, valuesLength := UDINT#8);
            Equal(actual := link.Queued, expected := UDINT#1);
            Equal(actual := link.LastFrame[5], expected := BYTE#16#0A);
            reporter.Run();
            Equal(actual := reporter.FieldListDue, expected := FALSE);         // sending
            reporter.Send(fieldList := list2, values := values2, fieldListLength := UDINT#8, valuesLength := UDINT#8);
            Equal(actual := link.Queued, expected := UDINT#1);                 // nothing else meanwhile

            // sent: values from now on (RECORD_VALUES, 16#0B)
            link.CompleteSend();
            reporter.Run();
            reporter.Send(fieldList := list2, values := values2, fieldListLength := UDINT#8, valuesLength := UDINT#8);
            Equal(actual := link.Queued, expected := UDINT#2);
            Equal(actual := link.LastFrame[5], expected := BYTE#16#0B);

            // three fields where two were listed: the list again
            reporter.Send(fieldList := list2, values := values3, fieldListLength := UDINT#8, valuesLength := UDINT#8);
            Equal(actual := link.Queued, expected := UDINT#2);
            reporter.Run();
            Equal(actual := reporter.FieldListDue, expected := TRUE);

            // a new connection: the list first
            link.IsUp := FALSE;
            reporter.Run();
            link.IsUp := TRUE;
            reporter.Run();
            Equal(actual := reporter.FieldListDue, expected := TRUE);
        END_METHOD

        {Test}
        METHOD PUBLIC configure_once
            Equal(actual := spare.Configure(transport := none) = Status#Invalid, expected := TRUE);
            Equal(actual := spare.Configure(transport := other) = Status#Ok, expected := TRUE);
            Equal(actual := spare.Configure(transport := third) = Status#Busy, expected := TRUE);
        END_METHOD
    END_CLASS
END_NAMESPACE
