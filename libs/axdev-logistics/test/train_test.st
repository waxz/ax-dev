USING AxUnit.Assert;
USING AxDev.Logistics.Line;

// The slot train of a merge line (reviews 35-36): slots a pitch apart ride
// the line by its travel; clients ask, are granted the nearest free slot
// they can reach, first come first served, and land in it or miss it.
NAMESPACE AxDev.Logistics.Tests

    {TestFixture}
    CLASS TrainTest
        VAR
            t1 : SlotTrain;                                 // the_train_rides_the_line only
            t2 : SlotTrain;                                 // grants_landings_and_misses only
            c2 : ARRAY[1..3] OF SlotClient;                 // ... only: 1 and 2 at 2 m, 3 at 4 m
        END_VAR

        // 20 m of line travel at 10 mm a scan: the cars always exactly a pitch
        // apart, the line's start always covered, none past its end, no overrun.
        {Test}
        METHOD PUBLIC the_train_rides_the_line
            VAR_TEMP
                i, s : DINT;
                cars, maxCars : INT;
                apart, covered, inside : BOOL;
                lowest : LINT;
            END_VAR
            apart := TRUE;
            covered := TRUE;
            inside := TRUE;
            maxCars := INT#0;
            FOR i := DINT#1 TO DINT#2000 DO
                TrainAdvance(train := t1, step_um := LINT#10000, speed_mps := REAL#1.0);
                cars := INT#0;
                lowest := LINT#100000000;
                FOR s := DINT#0 TO DINT#15 DO
                    IF t1.Slots[s].InTrain THEN
                        cars := cars + INT#1;
                        apart := apart AND (t1.Slots[t1.Newest].S_um - t1.Slots[s].S_um) MOD t1.Pitch_um = LINT#0;
                        inside := inside AND t1.Slots[s].S_um <= t1.Length_um + t1.Pitch_um / LINT#2;
                        IF t1.Slots[s].S_um < lowest THEN
                            lowest := t1.Slots[s].S_um;
                        END_IF;
                    END_IF;
                END_FOR;
                covered := covered AND lowest - t1.Pitch_um / LINT#2 <= LINT#0;    // the start is in a car
                IF cars > maxCars THEN
                    maxCars := cars;
                END_IF;
            END_FOR;
            Equal(actual := apart, expected := TRUE);
            Equal(actual := covered, expected := TRUE);
            Equal(actual := inside, expected := TRUE);
            Equal(actual := maxCars, expected := INT#8);       // car centres in (-pitch/2, length + pitch/2]: 9.2 m
            Equal(actual := t1.Overruns, expected := UDINT#0);
        END_METHOD

        METHOD PRIVATE Scan
            TrainAdvance(train := t2, step_um := LINT#10000, speed_mps := REAL#1.0);
            TrainServe(train := t2, clients := c2);
        END_METHOD

        // Two clients at the same port ask in one scan: the first the nearest
        // slot it can reach, the second waits for the car behind it to couple
        // on at the line's start; a third further on, by
        // its own window. The first lands; the second never does: its slot
        // passes and it is missed, the slot free again. A landed slot is
        // occupied: never granted again.
        {Test}
        METHOD PUBLIC grants_landings_and_misses
            VAR_TEMP
                i : INT;
                landed, occupied : DINT;
            END_VAR
            c2[1].Port_um := LINT#2000000;
            c2[2].Port_um := LINT#2000000;
            c2[3].Port_um := LINT#4000000;
            c2[1].MinLead_um := LINT#1000000;
            c2[2].MinLead_um := LINT#1000000;
            c2[3].MinLead_um := LINT#1500000;
            c2[3].MaxLead_um := LINT#3000000;
            FOR i := INT#1 TO INT#1000 DO                       // a train along the whole line
                THIS.Scan();
            END_FOR;
            c2[1].Ask := TRUE;
            c2[1].Load := UDINT#11;
            c2[2].Ask := TRUE;
            c2[2].Load := UDINT#12;
            c2[3].Ask := TRUE;
            c2[3].Load := UDINT#13;
            THIS.Scan();                                        // cars at 0.4, 1.6, 2.8 m ...
            Equal(actual := c2[1].State, expected := SlotClientState#Tracking);
            Equal(actual := c2[1].D_um, expected := LINT#1600000);                // the nearest it can reach
            Equal(actual := c2[2].State, expected := SlotClientState#Requesting); // none other 1 m before its port yet
            Equal(actual := c2[3].State, expected := SlotClientState#Tracking);
            FOR i := INT#1 TO INT#30 DO                         // the next car couples on at the start
                THIS.Scan();
            END_FOR;
            Equal(actual := c2[2].State, expected := SlotClientState#Tracking);
            Equal(actual := c2[2].D_um - c2[1].D_um, expected := t2.Pitch_um);     // the car behind
            Equal(actual := c2[3].D_um >= LINT#1500000 AND c2[3].D_um <= LINT#3000000, expected := TRUE);
            Equal(actual := t2.Grants, expected := UDINT#3);
            // the slots come: the first lands when its slot is at its port
            FOR i := INT#1 TO INT#500 DO
                IF c2[1].State = SlotClientState#Tracking AND c2[1].D_um <= LINT#0 THEN
                    c2[1].ReportLanded := TRUE;
                END_IF;
                THIS.Scan();
            END_FOR;
            Equal(actual := c2[1].State, expected := SlotClientState#Landed);
            Equal(actual := c2[2].State, expected := SlotClientState#Missed);     // its slot passed its port
            Equal(actual := t2.Landings, expected := UDINT#1);
            Equal(actual := t2.Misses, expected := UDINT#2);                      // and the third's passed too
            landed := c2[1].Slot;
            Equal(actual := t2.Slots[landed].State, expected := TrainSlotState#Occupied);
            Equal(actual := t2.Slots[landed].Load, expected := UDINT#11);
            Equal(actual := t2.Slots[c2[2].Slot].State, expected := TrainSlotState#Free);
            // seen: the clients stop asking, then the first asks again
            c2[1].Ask := FALSE;
            c2[1].ReportLanded := FALSE;
            c2[2].Ask := FALSE;
            c2[3].Ask := FALSE;
            THIS.Scan();
            Equal(actual := c2[1].State, expected := SlotClientState#Idle);
            occupied := landed;
            c2[1].Ask := TRUE;
            c2[1].Port_um := LINT#7000000;                      // its slot is now before this port
            c2[1].MinLead_um := LINT#0;
            THIS.Scan();
            Equal(actual := c2[1].State, expected := SlotClientState#Tracking);
            Equal(actual := c2[1].Slot <> occupied, expected := TRUE);             // never the occupied one
        END_METHOD
    END_CLASS

END_NAMESPACE
