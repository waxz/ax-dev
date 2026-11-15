USING AxDev.Types;         // Status
USING AxDev.Schedule;      // OnDelay, Pwm
USING AxDev.Database;      // WordVector

NAMESPACE AxDev.Logistics

    TYPE
        /// The control box's state.
        MachineState : (
            AUTO,
            ERROR,
            RESET,
            STOP,
            EMERGENCY_STOP
        ) := STOP;
    END_TYPE

    /// An operator station: START / STOP / RESET buttons and the E-stop in;
    /// START / STOP / ERROR lamps and a buzzer out. START and RESET must be
    /// held for HoldTime_ns; faults are status words in StatusWords (empty:
    /// no fault); the error lamp and buzzer flash with Flash.
    ///
    /// One state, MachineState, by priority: E-stop, STOP, RESET held
    /// (clears the faults), a fault (ERROR), then START held from STOP.
    /// EMERGENCY_STOP and ERROR stay until RESET is held; RESET lasts while
    /// it is held, then STOP. The lamps follow the state every scan.
    ///
    ///   box.Update(start := ..., stop := ..., emergency_stop := ..., reset := ...,
    ///              now_ns := clock.NowNs(), led_start := ..., ...);
    CLASS FINAL ControlBox
        VAR PUBLIC
            State : MachineState := MachineState#STOP;
            StateSince_ns : LINT := LINT#0;            // when State was entered
            StatusWords : WordVector;                  // active faults (status words)
            HoldTime_ns : LINT := LINT#500000000;      // setting (Configure): START / RESET held 500 ms
            Flash : Pwm;                               // 1 s, 50 %
        END_VAR
        VAR PRIVATE
            _startHeld : OnDelay;
            _resetHeld : OnDelay;
        END_VAR

        /// How long START / RESET must be held: Ok, or Invalid (unchanged)
        /// for a time <= 0 (a press would act at once).
        METHOD PUBLIC Configure : Status
            VAR_INPUT
                holdFor_ns : LINT;
            END_VAR
            IF holdFor_ns <= LINT#0 THEN
                Configure := Status#Invalid;
                RETURN;
            END_IF;
            HoldTime_ns := holdFor_ns;
            Configure := Status#Ok;
        END_METHOD

        METHOD PUBLIC Update
            VAR_INPUT
                start : BOOL;
                stop : BOOL;
                emergency_stop : BOOL;
                reset : BOOL;
                now_ns : LINT;
            END_VAR
            VAR_IN_OUT
                led_start : BOOL;
                led_stop : BOOL;
                led_error : BOOL;
                buzz_error : BOOL;
            END_VAR
            VAR_TEMP
                blink : BOOL;
                next : MachineState;
            END_VAR

            _startHeld.Delay_ns := HoldTime_ns;
            _resetHeld.Delay_ns := HoldTime_ns;
            blink := Flash.Update(now_ns);
            // The hold timers run every scan, before any branch returns: a
            // START held through a STOP or E-stop restarts its hold only once
            // those are released (and RESET waits out an E-stop the same way).
            _startHeld.Update(input := start AND NOT stop AND NOT emergency_stop, now_ns := now_ns);
            _resetHeld.Update(input := reset AND NOT emergency_stop, now_ns := now_ns);

            // 1. The next state, by priority.
            next := State;
            IF emergency_stop THEN
                next := MachineState#EMERGENCY_STOP;
            ELSIF stop THEN
                next := MachineState#STOP;
            ELSIF reset AND _resetHeld.Output THEN
                // Held long enough: the faults are cleared once, on entering
                // RESET (a fault raised while it is still held stays).
                IF State <> MachineState#RESET THEN
                    StatusWords.Clear();
                END_IF;
                next := MachineState#RESET;
            ELSIF StatusWords.Size() > 0 THEN           // also while RESET is pressed but not held yet
                next := MachineState#ERROR;
            ELSE
                CASE State OF
                    MachineState#STOP, MachineState#RESET:
                        IF _startHeld.Output THEN
                            next := MachineState#AUTO;
                        ELSE
                            next := MachineState#STOP;
                        END_IF;
                    // AUTO runs on; ERROR and EMERGENCY_STOP wait for RESET.
                END_CASE;
            END_IF;
            IF next <> State THEN
                State := next;
                StateSince_ns := now_ns;
            END_IF;

            // 2. The lamps and buzzer of the state.
            CASE State OF
                MachineState#EMERGENCY_STOP:
                    buzz_error := TRUE;
                    led_start := FALSE;
                    led_stop := FALSE;
                    led_error := blink;
                MachineState#STOP:
                    buzz_error := FALSE;
                    led_start := FALSE;
                    led_stop := TRUE;
                    led_error := FALSE;
                MachineState#RESET:
                    buzz_error := blink;
                    led_start := FALSE;
                    led_stop := blink;
                    led_error := FALSE;
                MachineState#ERROR:
                    buzz_error := TRUE;
                    led_start := FALSE;
                    led_stop := FALSE;
                    led_error := blink;
                MachineState#AUTO:
                    buzz_error := FALSE;
                    led_start := TRUE;
                    led_stop := FALSE;
                    led_error := FALSE;
            END_CASE;
        END_METHOD
    END_CLASS

END_NAMESPACE
