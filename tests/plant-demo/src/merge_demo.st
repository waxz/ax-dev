USING AxDev.Types;              // Status
USING AxDev.Logistics.Line;     // HandOver

// The merge demo (python_sim/merge_demo.json) on the data-and-functions
// library (design section 15, plan step 2p.2), beside the first generation's
// MergeLine until it passes the same tests. Two parts:
//
//   the tracker   track : MergeTrack - generated from the layout (merge_track.st:
//                 every belt, chute and sensor by its layout name, their paths and
//                 places); the flow below, written by hand in flow order
//   control       every belt by name, its policy, the merges, the zone and panel
//                 (next in step 2p.2)
//
//   belt_5_a (2.5 m) --------------------------------------> infeed at its start
//   belt_2_a (1.5) > _b > _c > _d > _e (0.3 each) > belt_2 (cut) --side--> infeed at 2 m
//   belt_4_a ...                                   > belt_4 --side--> infeed at 3 m
//   belt_3_a ...                                   > belt_3 --side--> infeed at 4 m
//   infeed (8 m) > wheels (1 m) > belt_out > curve > belt_6 > chute_2
//                          route 1, at 0.5 m, its right side > belt_7 > chute_1
NAMESPACE AxDev.Tests.PlantDemo

    CLASS PUBLIC FINAL MergeDemo
        VAR CONSTANT PUBLIC
            WHEELS_OUTLET_UM : LINT := LINT#500000;     // the wheels' side outlet onto belt_7 (route 1)
            ROUTE_BRANCH : INT := INT#1;                 // a load routed to chute 1 (by belt_7)
        END_VAR
        VAR PUBLIC
            track : MergeTrack;                          // the tracker's view of the layout (generated)
            Configured : Status := Status#NotConfigured;
        END_VAR

        /// The tracker's geometry, as the layout has it (merge_track.st).
        METHOD PUBLIC Configure : Status
            ConfigureMergeTrack(track := track);
            Configured := Status#Ok;
            Configure := Configured;
        END_METHOD

        /// The flow: every load handed on, every scan, after the belts' travel,
        /// in flow order (downstream first, so a load moves one belt a scan).
        METHOD PUBLIC Flow
            VAR_INPUT
                now_ns : LINT;
            END_VAR
            // the way out
            HandOver(fromBelt := track.belt_6, toBelt := track.chute_2, now_ns := now_ns);
            HandOver(fromBelt := track.curve, toBelt := track.belt_6, now_ns := now_ns);
            HandOver(fromBelt := track.belt_out, toBelt := track.curve, now_ns := now_ns);
            HandOver(fromBelt := track.belt_7, toBelt := track.chute_1, now_ns := now_ns);
            HandOver(fromBelt := track.wheels, toBelt := track.belt_7, route := ROUTE_BRANCH,
                     atS_um := WHEELS_OUTLET_UM, side := TRUE, now_ns := now_ns);
            HandOver(fromBelt := track.wheels, toBelt := track.belt_out, now_ns := now_ns);
            HandOver(fromBelt := track.infeed, toBelt := track.wheels, now_ns := now_ns);
            // the inductions onto the infeed
            HandOver(fromBelt := track.belt_5_a, toBelt := track.infeed, now_ns := now_ns);
            HandOver(fromBelt := track.belt_2, toBelt := track.infeed, side := TRUE, now_ns := now_ns);
            HandOver(fromBelt := track.belt_2_e, toBelt := track.belt_2, now_ns := now_ns);
            HandOver(fromBelt := track.belt_2_d, toBelt := track.belt_2_e, now_ns := now_ns);
            HandOver(fromBelt := track.belt_2_c, toBelt := track.belt_2_d, now_ns := now_ns);
            HandOver(fromBelt := track.belt_2_b, toBelt := track.belt_2_c, now_ns := now_ns);
            HandOver(fromBelt := track.belt_2_a, toBelt := track.belt_2_b, now_ns := now_ns);
            HandOver(fromBelt := track.belt_4, toBelt := track.infeed, side := TRUE, now_ns := now_ns);
            HandOver(fromBelt := track.belt_4_e, toBelt := track.belt_4, now_ns := now_ns);
            HandOver(fromBelt := track.belt_4_d, toBelt := track.belt_4_e, now_ns := now_ns);
            HandOver(fromBelt := track.belt_4_c, toBelt := track.belt_4_d, now_ns := now_ns);
            HandOver(fromBelt := track.belt_4_b, toBelt := track.belt_4_c, now_ns := now_ns);
            HandOver(fromBelt := track.belt_4_a, toBelt := track.belt_4_b, now_ns := now_ns);
            HandOver(fromBelt := track.belt_3, toBelt := track.infeed, side := TRUE, now_ns := now_ns);
            HandOver(fromBelt := track.belt_3_e, toBelt := track.belt_3, now_ns := now_ns);
            HandOver(fromBelt := track.belt_3_d, toBelt := track.belt_3_e, now_ns := now_ns);
            HandOver(fromBelt := track.belt_3_c, toBelt := track.belt_3_d, now_ns := now_ns);
            HandOver(fromBelt := track.belt_3_b, toBelt := track.belt_3_c, now_ns := now_ns);
            HandOver(fromBelt := track.belt_3_a, toBelt := track.belt_3_b, now_ns := now_ns);
        END_METHOD
    END_CLASS

END_NAMESPACE
