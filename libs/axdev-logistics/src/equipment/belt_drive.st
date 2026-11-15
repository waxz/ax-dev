USING AxDev.Types;          // EquipmentState, Status

NAMESPACE AxDev.Logistics

    /// A belt's drive: while Running at its design speed (signed: < 0 runs it
    /// backwards), else stopped, with an optional ramp. The outputs cover
    /// the usual drive interfaces: a signed speed, or run + reverse + speed
    /// magnitude (a VFD), or run + reverse + frequency (an inverter commanded
    /// in Hz: ConfigureFrequency). (The conveyor simulator's PLC program:
    /// plc_logic._write_outputs.) A drive fault is
    /// the line's business (ConveyorLine.Sense stops it); the drive reports
    /// it in FaultInput.
    ///
    ///   belt.Configure(designSpeed := REAL#0.5);
    ///   IF line.Moving() THEN belt.Start(); ELSE belt.Stop(); END_IF;
    ///   belt.Update(driveFault := io.belt_fault, now_ns := now);
    ///   io.belt_speed := belt.Speed_mps;
    CLASS PUBLIC FINAL BeltDrive EXTENDS EquipmentModule
        VAR PUBLIC
            Design_mps : REAL := REAL#1.0;              // setting (Configure)
            Accel_mps2 : REAL := REAL#0.0;              // setting (Configure): 0 = no ramp
            Speed_mps : REAL := REAL#0.0;               // output: signed speed (0 stopped)
            Run : BOOL := FALSE;                        // output (VFD)
            Reverse : BOOL := FALSE;                    // output (VFD): design speed < 0
            Magnitude_mps : REAL := REAL#1.0;           // output (VFD): |design speed|
            FaultInput : BOOL := FALSE;                 // the drive's fault input, as last seen
            SpeedPerHz : REAL := REAL#0.0;              // setting (ConfigureFrequency): m/s per Hz; 0 = not in Hz
            Frequency_Hz : REAL := REAL#0.0;            // output (inverter): |design speed| in Hz, with Run / Reverse
        END_VAR

        /// designSpeed (m/s) 0 means 1 m/s (as the simulator's layouts do);
        /// accel (m/s^2) 0: no ramp. Ok, or Invalid (unchanged) for a negative accel.
        METHOD PUBLIC Configure : Status
            VAR_INPUT
                designSpeed : REAL;
                accel : REAL := REAL#0.0;
            END_VAR
            IF accel < REAL#0.0 THEN
                Configure := Status#Invalid;
                RETURN;
            END_IF;
            IF designSpeed = REAL#0.0 THEN
                Design_mps := REAL#1.0;
            ELSE
                Design_mps := designSpeed;
            END_IF;
            Accel_mps2 := accel;
            Reverse := Design_mps < REAL#0.0;
            IF Reverse THEN
                Magnitude_mps := -Design_mps;
            ELSE
                Magnitude_mps := Design_mps;
            END_IF;
            Configure := Status#Ok;
            THIS.SetFrequency();
        END_METHOD

        /// An inverter commanded in Hz: its surface speed per Hz (AxDev.Math.
        /// SpeedPerHz from the drive's nameplate). Ok, or Invalid for <= 0.
        METHOD PUBLIC ConfigureFrequency : Status
            VAR_INPUT
                mpsPerHz : REAL;
            END_VAR
            IF mpsPerHz <= REAL#0.0 THEN
                ConfigureFrequency := Status#Invalid;
                RETURN;
            END_IF;
            SpeedPerHz := mpsPerHz;
            THIS.SetFrequency();
            ConfigureFrequency := Status#Ok;
        END_METHOD

        /// The simulator's program writes the frequency of the design speed
        /// every scan, running or not (Run starts the inverter).
        METHOD PRIVATE SetFrequency
            Frequency_Hz := REAL#0.0;
            IF SpeedPerHz > REAL#0.0 THEN
                Frequency_Hz := Magnitude_mps / SpeedPerHz;
            END_IF;
        END_METHOD

        METHOD PUBLIC Update
            VAR_INPUT
                driveFault : BOOL;
                now_ns : LINT;
            END_VAR
            VAR_TEMP
                target : REAL;
                stepMax : REAL;
            END_VAR
            THIS.Tick(now_ns);
            FaultInput := driveFault;
            Run := _state = EquipmentState#Running;
            target := REAL#0.0;
            IF Run THEN
                target := Design_mps;
            END_IF;
            IF Accel_mps2 <= REAL#0.0 THEN
                Speed_mps := target;
            ELSE
                stepMax := Accel_mps2 * TO_REAL(_dt_ns) * REAL#1.0E-9;
                IF target > Speed_mps + stepMax THEN
                    Speed_mps := Speed_mps + stepMax;
                ELSIF target < Speed_mps - stepMax THEN
                    Speed_mps := Speed_mps - stepMax;
                ELSE
                    Speed_mps := target;
                END_IF;
            END_IF;
        END_METHOD
    END_CLASS

END_NAMESPACE
