USING System.Math;          // MIN, MAX, Abs
USING AxDev.Types;          // Status

NAMESPACE AxDev.Logistics

    /// A laser banner over a carrier (design 5.6): lasers shining straight
    /// down, one every Pitch_um across the carrier, beam i at
    /// (i - (BeamCount - 1) / 2) x Pitch_um across, + = left of the travel (the
    /// simulator's banner; Beam0Left flips it). Per pass of a load it
    /// measures its footprint on the carrier's travel - no clock:
    ///   Length_um   the travel from the first beam blocked to the last cleared
    ///   Width_um    the widest single-scan cross-section, (last - first + 1)
    ///               beams x Pitch_um: within a pitch of the true width
    ///   Lateral_um  the centre of the blocked beams over the pass, + = left
    /// Done is TRUE for the one scan the pass ends; the results stay until
    /// the next pass ends. A pass's ends are taken in the middle between the
    /// scan that saw them and the one before (as CarrierEye's edges). An IR eye measures only the length (CarrierEye):
    /// the load's width is then LoadManager.DEFAULT_WIDTH_UM.
    ///
    ///   gauge.Update(beams := tags.belt_2_gate, travel_um := belt_2_a.Travel_um);
    ///   IF gauge.Done THEN ... loads.SetWidth(...) ...
    CLASS PUBLIC FINAL BannerGauge
        VAR CONSTANT PUBLIC
            MAX_BEAMS : INT := INT#64;
        END_VAR
        VAR PUBLIC
            BeamCount : INT := INT#16;                  // setting: the banner's lasers (1..MAX_BEAMS)
            Pitch_um : LINT := LINT#40000;              // setting: between two lasers
            Beam0Left : BOOL := FALSE;                  // setting: beam 0 on the left of the travel (else the right)
            Active : BOOL := FALSE;                     // output: a load is under it
            Done : BOOL := FALSE;                       // output: a pass ended this scan
            Length_um : LINT := LINT#0;                 // output: the last pass's
            Width_um : LINT := LINT#0;
            Lateral_um : LINT := LINT#0;
            RiseTravel_um : LINT := LINT#0;             // the carrier's travel when the pass began / ended
            FallTravel_um : LINT := LINT#0;
            Passes : UDINT := UDINT#0;
        END_VAR
        VAR PRIVATE
            _low : INT := INT#0;                        // the pass so far: the lowest and highest blocked beam,
            _high : INT := INT#0;                       // and its widest single-scan span (beams)
            _span : INT := INT#0;
            _lastTravel_um : LINT := LINT#0;            // the previous scan's travel
            _updated : BOOL := FALSE;
        END_VAR

        /// Every scan, after the carrier's Sense: this scan's beams as the
        /// frames hold them (beam i = bit i MOD 8 of byte i DIV 8), and the
        /// carrier's travel.
        METHOD PUBLIC Update
            VAR_IN_OUT
                beams : ARRAY[*] OF BYTE;
            END_VAR
            VAR_INPUT
                travel_um : LINT;
            END_VAR
            VAR_TEMP
                i, n, first, last : INT;
                b : DINT;
                centre_halfpitch : DINT;
            END_VAR
            Done := FALSE;
            first := INT#-1;
            last := INT#-1;
            n := MIN(MAX(BeamCount, INT#1), MAX_BEAMS);
            FOR i := INT#0 TO n - INT#1 DO
                b := LOWER_BOUND(beams, 1) + TO_DINT(i / INT#8);
                IF b <= UPPER_BOUND(beams, 1) THEN
                    IF (SHR(beams[b], TO_USINT(i MOD INT#8)) AND BYTE#16#01) <> BYTE#16#00 THEN
                        IF first < INT#0 THEN
                            first := i;
                        END_IF;
                        last := i;
                    END_IF;
                END_IF;
            END_FOR;
            IF first >= INT#0 THEN
                IF NOT Active THEN                      // the pass begins
                    Active := TRUE;
                    RiseTravel_um := THIS.Between(travel_um);
                    _low := first;
                    _high := last;
                    _span := INT#0;
                END_IF;
                _low := MIN(_low, first);
                _high := MAX(_high, last);
                _span := MAX(_span, last - first + INT#1);
            ELSIF Active THEN                           // the pass ends
                Active := FALSE;
                Done := TRUE;
                Passes := Passes + UDINT#1;
                FallTravel_um := THIS.Between(travel_um);
                Length_um := FallTravel_um - RiseTravel_um;
                Width_um := TO_LINT(_span) * Pitch_um;
                // the envelope's centre from the middle beam, in half pitches: (low + high) - (n - 1)
                centre_halfpitch := TO_DINT(_low) + TO_DINT(_high) - TO_DINT(n - INT#1);
                Lateral_um := TO_LINT(centre_halfpitch) * Pitch_um / LINT#2;
                IF Beam0Left THEN
                    Lateral_um := -Lateral_um;
                END_IF;
            END_IF;
            _lastTravel_um := travel_um;
            _updated := TRUE;
        END_METHOD

        /// An end seen this scan happened since the last one: the middle.
        METHOD PRIVATE Between : LINT
            VAR_INPUT
                travel_um : LINT;
            END_VAR
            Between := travel_um;
            IF _updated THEN
                Between := (_lastTravel_um + travel_um) / LINT#2;
            END_IF;
        END_METHOD
    END_CLASS

    /// A laser banner at a gate: over a carrier's eye (`eye`, its S), at the
    /// carrier's joint with the next one (design 5.6, plan 2c.2a). Per pass:
    /// when it begins, the load whose centre is nearest the banner on the
    /// carrier (within MatchWithin_um) is the one it measures; it measures
    /// on that load's own travel - the carrier's, then the next one's once
    /// the load is handed over there (the next may run faster: on the first
    /// carrier's travel alone the length comes out short); when it ends, the
    /// load's length, width and lateral (Gauge), and its place: its centre
    /// half its length past the banner, plus what it moved since (on this
    /// carrier, or on the next one past the joint).
    ///
    ///   gate.Update(network := network, loads := loads, beams := tags.belt_2_gate,
    ///               carrier := belt_2_a, next := belt_2_b, eye := EYE_GATE, now_ns := now);
    ///   IF gate.Passed >= 0 THEN ... the load (its slot) was just measured ...
    CLASS PUBLIC FINAL BannerGate
        VAR PUBLIC
            Gauge : BannerGauge;                        // its settings: Gauge.BeamCount, Gauge.Pitch_um
            MatchWithin_um : LINT := LINT#400000;       // setting: a pass belongs to a load this near the banner
            Passed : DINT := DINT#-1;                   // output: the load measured this scan (its slot), else -1
            Gauged : UDINT := UDINT#0;                  // passes applied to a load (shape and place)
            Misses : UDINT := UDINT#0;                  // passes with no load near the banner when they began
        END_VAR
        VAR PRIVATE
            _held : DINT := DINT#-1;                    // the load being measured (its slot): -1 none, -2 none found
            _heldId : UDINT := UDINT#0;                 // ... its Id: the slot is checked with it (IsLoad) every scan
            _travel_um : LINT := LINT#0;                // the measuring travel: the load's carrier's
        END_VAR

        /// Every scan, after the carriers' Sense.
        METHOD PUBLIC Update
            VAR_IN_OUT
                network : Network;
                loads : LoadManager;
                beams : ARRAY[*] OF BYTE;
                carrier : ContinuousCarrier;
                next : ContinuousCarrier;
            END_VAR
            VAR_INPUT
                eye : INT;                              // the carrier's eye the banner is at
                now_ns : LINT;
            END_VAR
            VAR_TEMP
                d : LINT;
                found : DINT;
                load : TrackedLoad;
                centre_um : LINT;
            END_VAR
            Passed := DINT#-1;
            IF _held >= DINT#0 AND NOT loads.IsLoad(index := _held, id := _heldId) THEN
                _held := DINT#-2;                       // it finished (its slot reused): the pass measures no load
            END_IF;
            _travel_um := _travel_um + carrier.ScanTravel_um;
            IF _held >= DINT#0 THEN                     // past the joint: the next carrier's travel
                IF loads.Get(index := _held, load => load) = Status#Ok THEN
                    IF load.Carrier = next.CarrierId() THEN
                        _travel_um := _travel_um - carrier.ScanTravel_um + next.ScanTravel_um;
                    END_IF;
                END_IF;
            END_IF;
            Gauge.Update(beams := beams, travel_um := _travel_um);
            IF Gauge.Active AND _held = DINT#-1 THEN    // a pass begins: whose
                _held := DINT#-2;
                IF loads.Nearest(network := network, carrierId := carrier.CarrierId(),
                                 s_um := carrier.Eyes[eye].S_um, index => found, distance_um => d) THEN
                    IF Abs(d) <= MatchWithin_um THEN
                        _held := found;
                        _heldId := loads.IdOf(index := found);
                    END_IF;
                END_IF;
            END_IF;
            IF NOT Gauge.Done THEN
                RETURN;
            END_IF;
            IF _held >= DINT#0 THEN
                loads.SetLength(index := _held, length_um := Gauge.Length_um, now_ns := now_ns);
                loads.SetWidth(index := _held, width_um := Gauge.Width_um, lateral_um := Gauge.Lateral_um,
                               now_ns := now_ns);
                centre_um := carrier.Eyes[eye].S_um + Gauge.Length_um / LINT#2 + (_travel_um - Gauge.FallTravel_um);
                IF loads.Get(index := _held, load => load) = Status#Ok THEN
                    IF load.Carrier = carrier.CarrierId() THEN
                        loads.Place(index := _held, center_um := centre_um, atTravel_um := carrier.Travel_um,
                                    now_ns := now_ns);
                    ELSIF load.Carrier = next.CarrierId() THEN
                        loads.Place(index := _held, center_um := centre_um - carrier.Path.Length_um,
                                    atTravel_um := next.Travel_um, now_ns := now_ns);
                    END_IF;
                END_IF;
                Passed := _held;
                Gauged := Gauged + UDINT#1;
            ELSE
                Misses := Misses + UDINT#1;
            END_IF;
            _held := DINT#-1;
        END_METHOD
    END_CLASS

END_NAMESPACE
