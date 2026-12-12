USING AxDev.Logistics;          // Point3Of
USING AxDev.Logistics.Line;

// A small line on the data-and-functions library, for tools/line_topology.py
// (its tests break copies of it): a feeder, the main belt with a side
// induction merging onto its left edge at 2 m, an outfeed and a chute.
//
//   feed (2 m) --> main (4 m) --> outfeed (1 m) --> chute
//   side (1 m, 30 deg) --side--^ at 2 m
NAMESPACE AxDev.Fixtures

    CLASS PUBLIC LineDemo
        VAR PUBLIC
            track_feed, track_main, track_side, track_outfeed, track_chute : TrackedBelt;
            track_feed_eye, track_side_eye : Eye;
        END_VAR

        METHOD PUBLIC Configure : INT
            track_feed.Path := LinePath(startPoint := Point3Of(LREAL#-2.0, LREAL#0.0, LREAL#0.75),
                                        endPoint := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.75));
            track_main.Path := LinePath(startPoint := Point3Of(LREAL#0.0, LREAL#0.0, LREAL#0.75),
                                        endPoint := Point3Of(LREAL#4.0, LREAL#0.0, LREAL#0.75));
            track_side.Path := LinePath(startPoint := Point3Of(LREAL#1.133975, LREAL#0.75, LREAL#0.75),
                                        endPoint := Point3Of(LREAL#2.0, LREAL#0.25, LREAL#0.75));
            track_outfeed.Path := LinePath(startPoint := Point3Of(LREAL#4.0, LREAL#0.0, LREAL#0.75),
                                           endPoint := Point3Of(LREAL#5.0, LREAL#0.0, LREAL#0.75));
            track_chute.Path := LinePath(startPoint := Point3Of(LREAL#5.0, LREAL#0.0, LREAL#0.75),
                                         endPoint := Point3Of(LREAL#5.3, LREAL#0.0, LREAL#0.5));
            track_chute.Sink := TRUE;
            track_feed_eye.S_um := LINT#500000;
            track_side_eye.S_um := LINT#300000;
            Configure := INT#0;
        END_METHOD

        METHOD PUBLIC Scan
            VAR_INPUT
                now : LINT;
            END_VAR
            EyeUpdate(eye := track_feed_eye, belt := track_feed, now_ns := now);
            EyeUpdate(eye := track_side_eye, belt := track_side, now_ns := now);
            HandOver(fromBelt := track_feed, toBelt := track_main);
            HandOver(fromBelt := track_side, toBelt := track_main, side := TRUE);
            HandOver(fromBelt := track_main, toBelt := track_outfeed);
            HandOver(fromBelt := track_outfeed, toBelt := track_chute);
        END_METHOD
    END_CLASS

END_NAMESPACE
