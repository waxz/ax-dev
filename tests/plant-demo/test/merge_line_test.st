USING AxUnit.Assert;
USING AxDev.Types;              // Status
USING AxDev.Tests.PlantDemo;

// MergeLine on its tags, without a simulator: the topology checks out, the
// panel runs every belt and stops them, the safety circuit and the link hold
// the line, a jam faults it until RESET. tools/test_plant_demo.py runs the
// same in the simulator's physics, on its frames.
NAMESPACE AxDev.Tests.PlantDemo.Tests

    {TestFixture}
    CLASS MergeLineTest
        VAR
            line1, line2, line3, line4, line5 : MergeLine;  // each test its own line and tags
            tags2, tags3, tags4, tags5 : Plant_Tags;
            beat1 : SimHeartbeat;
            now : LINT := LINT#0;
            ix : Plant_TagIndex;                        // the belts' places in the tag arrays
        END_VAR

        METHOD PRIVATE Scan
            VAR_IN_OUT
                line : MergeLine;
                tags : Plant_Tags;
            END_VAR
            VAR_INPUT
                link : BOOL;
            END_VAR
            now := now + LINT#10000000;                 // 10 ms
            line.Run(now_ns := now, linkOk := link, tags := tags);
        END_METHOD

        METHOD PRIVATE Press
            VAR_IN_OUT
                line : MergeLine;
                tags : Plant_Tags;
            END_VAR
            VAR_INPUT
                start : BOOL;
                stop : BOOL;
                reset : BOOL;
            END_VAR
            tags.panel_start := start;
            tags.panel_stop := stop;
            tags.panel_reset := reset;
            THIS.Scan(line := line, tags := tags, link := TRUE);
            tags.panel_start := FALSE;
            tags.panel_stop := FALSE;
            tags.panel_reset := FALSE;
            THIS.Scan(line := line, tags := tags, link := TRUE);
        END_METHOD

        // How many belts run: the m/s ones (every entry of beltVfdCommands but belt_2's) and belt_2 (in Hz).
        METHOD PRIVATE Running : INT
            VAR_IN_OUT
                tags : Plant_Tags;
            END_VAR
            Running := THIS.RunningVfd(commands := tags.beltVfdCommands, skip := ix.belt_2);
            IF tags.beltFreqCommands[ix.belt_2].run THEN
                Running := Running + INT#1;
            END_IF;
        END_METHOD

        METHOD PRIVATE RunningVfd : INT
            VAR_IN_OUT
                commands : ARRAY[*] OF BeltVfd_Command;
            END_VAR
            VAR_INPUT
                skip : INT;                             // an entry of another drive type (unused)
            END_VAR
            VAR_TEMP
                i : DINT;
            END_VAR
            RunningVfd := INT#0;
            FOR i := LOWER_BOUND(commands, 1) TO UPPER_BOUND(commands, 1) DO
                IF i <> TO_DINT(skip) AND commands[i].run THEN
                    RunningVfd := RunningVfd + INT#1;
                END_IF;
            END_FOR;
        END_METHOD

        METHOD PRIVATE AllRun : BOOL
            VAR_IN_OUT
                tags : Plant_Tags;
            END_VAR
            AllRun := THIS.Running(tags := tags) = INT#25;      // every belt (the two chutes have no drive)
        END_METHOD

        METHOD PRIVATE NoneRun : BOOL
            VAR_IN_OUT
                tags : Plant_Tags;
            END_VAR
            NoneRun := THIS.Running(tags := tags) = INT#0;
        END_METHOD

        // 27 carriers and 26 links, every one placed and joined: Check is Ok.
        {Test}
        METHOD PUBLIC the_topology_checks_out
            Equal(actual := line1.Configure() = Status#Ok, expected := TRUE);
            Equal(actual := line1.network.CarrierCount, expected := INT#27);
            Equal(actual := line1.network.LinkCount, expected := INT#26);
        END_METHOD

        // START runs every belt at its design speed (belt_2 in Hz); STOP stops them.
        {Test}
        METHOD PUBLIC the_panel_runs_every_belt
            line2.Configure();
            tags2.safety_1_ok := TRUE;
            THIS.Scan(line := line2, tags := tags2, link := TRUE);
            Equal(actual := THIS.NoneRun(tags := tags2), expected := TRUE);
            THIS.Press(line := line2, tags := tags2, start := TRUE, stop := FALSE, reset := FALSE);
            Equal(actual := THIS.AllRun(tags := tags2), expected := TRUE);
            Equal(actual := tags2.panel_run, expected := TRUE);
            Equal(actual := tags2.beltVfdCommands[ix.infeed].speed, expected := REAL#2.0);
            Equal(actual := tags2.beltVfdCommands[ix.belt_2_b].speed, expected := REAL#2.3094);   // 30 degrees: 2 / cos 30
            Equal(actual := tags2.beltVfdCommands[ix.belt_2_a].speed, expected := REAL#2.3094);   // the metering belt too
            Equal(actual := tags2.beltFreqCommands[ix.belt_2].frequency > REAL#46.18
                            AND tags2.beltFreqCommands[ix.belt_2].frequency < REAL#46.20, expected := TRUE);   // 2.3094 m/s
            THIS.Press(line := line2, tags := tags2, start := FALSE, stop := TRUE, reset := FALSE);
            Equal(actual := THIS.NoneRun(tags := tags2), expected := TRUE);
            Equal(actual := tags2.beltVfdCommands[ix.infeed].speed, expected := REAL#0.0);
            Equal(actual := tags2.panel_run, expected := FALSE);
        END_METHOD

        // The safety relay open, the E-stop, or a lost link: nothing runs, and
        // only a new START runs the line again.
        {Test}
        METHOD PUBLIC safety_and_link_hold_the_line
            line3.Configure();
            tags3.safety_1_ok := TRUE;
            THIS.Press(line := line3, tags := tags3, start := TRUE, stop := FALSE, reset := FALSE);
            Equal(actual := THIS.AllRun(tags := tags3), expected := TRUE);
            tags3.safety_1_ok := FALSE;
            THIS.Scan(line := line3, tags := tags3, link := TRUE);
            Equal(actual := THIS.NoneRun(tags := tags3), expected := TRUE);
            tags3.safety_1_ok := TRUE;
            THIS.Scan(line := line3, tags := tags3, link := TRUE);
            Equal(actual := THIS.NoneRun(tags := tags3), expected := TRUE);          // no restart by itself
            THIS.Press(line := line3, tags := tags3, start := TRUE, stop := FALSE, reset := FALSE);
            Equal(actual := THIS.AllRun(tags := tags3), expected := TRUE);
            tags3.panel_estop := TRUE;
            THIS.Scan(line := line3, tags := tags3, link := TRUE);
            Equal(actual := THIS.NoneRun(tags := tags3), expected := TRUE);
            tags3.panel_estop := FALSE;
            THIS.Press(line := line3, tags := tags3, start := TRUE, stop := FALSE, reset := FALSE);
            Equal(actual := THIS.AllRun(tags := tags3), expected := TRUE);
            THIS.Scan(line := line3, tags := tags3, link := FALSE);
            Equal(actual := THIS.NoneRun(tags := tags3), expected := TRUE);
        END_METHOD

        // The infeed's jam eye blocked for more than 3 s while running: the line
        // stops, FAULT blinks and the buzzer sounds; RESET acknowledges, and
        // clears the fault once the eye is clear; then START runs again.
        {Test}
        METHOD PUBLIC a_jam_faults_the_line_until_reset
            VAR_TEMP
                k : INT;
            END_VAR
            line4.Configure();
            tags4.safety_1_ok := TRUE;
            THIS.Press(line := line4, tags := tags4, start := TRUE, stop := FALSE, reset := FALSE);
            tags4.infeed_jam := TRUE;
            FOR k := 1 TO 400 DO                         // 4 s
                THIS.Scan(line := line4, tags := tags4, link := TRUE);
            END_FOR;
            Equal(actual := line4.zone.Faulted, expected := TRUE);
            Equal(actual := THIS.NoneRun(tags := tags4), expected := TRUE);
            Equal(actual := tags4.panel_fault, expected := BYTE#2);
            Equal(actual := tags4.panel_buzzer, expected := TRUE);
            THIS.Press(line := line4, tags := tags4, start := FALSE, stop := FALSE, reset := TRUE);
            Equal(actual := tags4.panel_buzzer, expected := FALSE);
            tags4.infeed_jam := FALSE;
            THIS.Scan(line := line4, tags := tags4, link := TRUE);
            THIS.Scan(line := line4, tags := tags4, link := TRUE);
            THIS.Scan(line := line4, tags := tags4, link := TRUE);
            THIS.Press(line := line4, tags := tags4, start := FALSE, stop := FALSE, reset := TRUE);
            Equal(actual := line4.zone.Faulted, expected := FALSE);
            Equal(actual := tags4.panel_fault, expected := BYTE#0);
            Equal(actual := THIS.NoneRun(tags := tags4), expected := TRUE);          // RESET never restarts
            THIS.Press(line := line4, tags := tags4, start := TRUE, stop := FALSE, reset := FALSE);
            Equal(actual := THIS.AllRun(tags := tags4), expected := TRUE);
        END_METHOD

        // The heartbeat both ways: ours counts every scan; the simulator's
        // standing still for longer than Timeout_ns is a stall, until it moves.
        {Test}
        METHOD PUBLIC the_heartbeat_counts_and_watches_the_simulators
            VAR_TEMP
                t : LINT;
            END_VAR
            t := LINT#0;
            Equal(actual := beat1.Update(now_ns := t, peer := UINT#7), expected := TRUE);
            Equal(actual := beat1.Out, expected := UINT#1);
            t := t + LINT#400000000;                    // 0.4 s, the same value: within 0.5 s
            Equal(actual := beat1.Update(now_ns := t, peer := UINT#7), expected := TRUE);
            t := t + LINT#200000000;                    // 0.6 s standing still: a stall
            Equal(actual := beat1.Update(now_ns := t, peer := UINT#7), expected := FALSE);
            Equal(actual := beat1.Stalls, expected := UDINT#1);
            Equal(actual := beat1.Out, expected := UINT#3);
            t := t + LINT#10000000;                     // it moves: alive again (a wrap counts too)
            Equal(actual := beat1.Update(now_ns := t, peer := UINT#8), expected := TRUE);
            Equal(actual := beat1.Stalls, expected := UDINT#1);
        END_METHOD

        // The plant not moving (the simulator's heartbeat still): the line
        // holds - every belt off, RUN blinking, no fault, still Running - and
        // runs on by itself once it moves again.
        {Test}
        METHOD PUBLIC a_stalled_plant_holds_the_line
            VAR_TEMP
                k : INT;
                litSeen, darkSeen : BOOL;
            END_VAR
            line5.Configure();
            tags5.safety_1_ok := TRUE;
            THIS.Press(line := line5, tags := tags5, start := TRUE, stop := FALSE, reset := FALSE);
            Equal(actual := THIS.AllRun(tags := tags5), expected := TRUE);
            litSeen := FALSE;
            darkSeen := FALSE;
            FOR k := INT#1 TO INT#120 DO                // 1.2 s stalled
                now := now + LINT#10000000;
                line5.Run(now_ns := now, linkOk := TRUE, plantAlive := FALSE, tags := tags5);
                litSeen := litSeen OR tags5.panel_run;
                darkSeen := darkSeen OR NOT tags5.panel_run;
            END_FOR;
            Equal(actual := THIS.NoneRun(tags := tags5), expected := TRUE);
            Equal(actual := line5.PlantStalled, expected := TRUE);
            Equal(actual := line5.zone.Running, expected := TRUE);
            Equal(actual := line5.zone.Faulted, expected := FALSE);
            Equal(actual := litSeen AND darkSeen, expected := TRUE);    // RUN blinks
            THIS.Scan(line := line5, tags := tags5, link := TRUE);
            Equal(actual := THIS.AllRun(tags := tags5), expected := TRUE);
            Equal(actual := line5.PlantStalled, expected := FALSE);
        END_METHOD
    END_CLASS

END_NAMESPACE
