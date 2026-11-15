USING AxUnit.Assert;
USING AxDev.Types;

NAMESPACE AxDev.Types.Tests

    {TestFixture}
    CLASS TypesTest
        VAR
            h : Handle;
            a : Alarm;
            e : EquipmentState;
            code : Barcode;                         // barcode_length_is_bounded only
            unset : Status;                         // an_unset_status_is_a_failure only
        END_VAR

        // A new handle refers to no record.
        {Test}
        METHOD PUBLIC handle_starts_empty
            Equal(actual := h.Index, expected := DINT#-1);
            Equal(actual := h.Generation, expected := UINT#0);
        END_METHOD

        // Failures are 16#8xxx; Ok and Pending are not failures.
        {Test}
        METHOD PUBLIC status_classes
            Equal(actual := IsError(Status#Full), expected := TRUE);
            Equal(actual := IsError(Status#NotConfigured), expected := TRUE);
            Equal(actual := IsError(Status#Ok), expected := FALSE);
            Equal(actual := IsError(Status#Pending), expected := FALSE);
            Equal(actual := IsOk(Status#Ok), expected := TRUE);
            Equal(actual := IsOk(Status#Pending), expected := FALSE);
        END_METHOD

        // Defaults: a stopped equipment, an inactive info alarm.
        {Test}
        METHOD PUBLIC defaults
            Equal(actual := e = EquipmentState#Stopped, expected := TRUE);
            Equal(actual := a.Active, expected := FALSE);
            Equal(actual := a.Level = Severity#Info, expected := TRUE);
        END_METHOD

        // A barcode length beyond its 48 bytes is bounded.
        {Test}
        METHOD PUBLIC barcode_length_is_bounded
            code.Length := USINT#200;
            Equal(actual := BarcodeLength(code), expected := INT#48);
            code.Length := USINT#12;
            Equal(actual := BarcodeLength(code), expected := INT#12);
        END_METHOD

        // A Status nobody set is a failure, so a forgotten result fails safe.
        {Test}
        METHOD PUBLIC an_unset_status_is_a_failure
            Equal(actual := unset = Status#Fault, expected := TRUE);
            Equal(actual := IsError(unset), expected := TRUE);
        END_METHOD
    END_CLASS

END_NAMESPACE
