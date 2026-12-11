USING AxDev.Types;

// A demo control: a belt that stops at a photo eye and runs on again.
//
//   Off        not enabled: the belt is stopped
//   Running    the belt runs; a blocked eye (a parcel at the eye) stops it
//   Stopped    the belt stays stopped for StopHold_ns (the parcel is "being handled")
//   Releasing  the belt runs on; the eye may still be blocked by the same parcel, so it is not looked at again
//              until it has been clear once (then Running)
//
// One call a scan: Update(enableCmd, eyeIsBlocked, now_ns); read Run and Speed. The time is passed in (the CPU's
// clock in the program, a number in a test), so the control has no timer block and tests like any logic.
NAMESPACE AxDev.Tests.PlantDemo

    TYPE
        EyeBeltState : (
            Off,
            Running,
            Stopped,
            Releasing
        ) := Off;
    END_TYPE

    CLASS PUBLIC EyeBeltControl
        VAR PUBLIC
            Run : BOOL;                                  // the belt's run command
            Speed : REAL := REAL#0.5;                    // its speed while it runs (the layout's unit)
            StopHold_ns : LINT := LINT#2000000000;       // how long a parcel at the eye holds the belt
            State : EyeBeltState;
            StopCount : UDINT;                           // parcels stopped at the eye
        END_VAR
        VAR PRIVATE
            stoppedAt_ns : LINT;
        END_VAR

        METHOD PUBLIC Update
            VAR_INPUT
                enableCmd : BOOL;
                eyeIsBlocked : BOOL;
                now_ns : LINT;
            END_VAR
            IF NOT enableCmd THEN
                State := EyeBeltState#Off;
            ELSIF State = EyeBeltState#Off THEN
                State := EyeBeltState#Running;
            END_IF;

            CASE State OF
                EyeBeltState#Running:
                    IF eyeIsBlocked THEN
                        State := EyeBeltState#Stopped;
                        stoppedAt_ns := now_ns;
                        StopCount := StopCount + UDINT#1;
                    END_IF;
                EyeBeltState#Stopped:
                    IF now_ns - stoppedAt_ns >= StopHold_ns THEN
                        State := EyeBeltState#Releasing;
                    END_IF;
                EyeBeltState#Releasing:
                    IF NOT eyeIsBlocked THEN
                        State := EyeBeltState#Running;
                    END_IF;
            END_CASE;

            Run := State = EyeBeltState#Running OR State = EyeBeltState#Releasing;
        END_METHOD
    END_CLASS

END_NAMESPACE
