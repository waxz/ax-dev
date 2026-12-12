// The operator's panel logic: start / stop latch and a latched fault lamp.
//
//   start    the line is enabled (it stays enabled after the button is released)
//   stop     the line is disabled; stop wins over start when both are pressed
//   fault    the lamp lights when faultNow is TRUE and stays lit after the cause is gone, until reset is pressed
//            while the cause is gone
//
// One call a scan: Update(...); read Enabled and FaultLamp. A fault also disables the line: it does not start
// again by itself, the operator presses start after reset.
NAMESPACE AxDev.Tests.PlantDemo

    CLASS PUBLIC PanelControl
        VAR PUBLIC
            Enabled : BOOL;                 // the line may run (the latched start)
            FaultLamp : BOOL;               // a fault, latched until reset
        END_VAR

        METHOD PUBLIC Update
            VAR_INPUT
                startPressed : BOOL;
                stopPressed : BOOL;
                resetPressed : BOOL;
                faultNow : BOOL;
            END_VAR
            IF faultNow THEN
                FaultLamp := TRUE;
            ELSIF resetPressed THEN
                FaultLamp := FALSE;
            END_IF;

            IF stopPressed OR FaultLamp THEN
                Enabled := FALSE;
            ELSIF startPressed THEN
                Enabled := TRUE;
            END_IF;
        END_METHOD
    END_CLASS

END_NAMESPACE
