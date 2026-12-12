USING System.Math;    // ABS, MIN, MAX
USING AxDev.Types;         // Status

NAMESPACE AxDev.Logistics

    /// LEGACY - before the network design (docs/design/conveyor-network.md); kept
    /// for its own tests. A new line uses BannerGauge / BannerGate (network/banner.st: on the load's own travel).
    ///
    /// A laser banner dimensioner: a head above the belt shining its lasers
    /// straight down, one every _BEAM_BUFFER_DIST (m) across the belt. While a
    /// parcel passes under it, the PLC measures it: its width from the
    /// blocked beams, its length from how far the belt moves while any beam
    /// is blocked, and its centre.
    ///
    ///  y (across the belt, beam 0 at y = 0 when _BEAM_BUFFER_DIRECTION)
    ///  ^
    ///  |   beams 0 .. _BEAM_BUFFER_NUM-1
    ///  |-->x (belt travel)
    ///
    /// Inputs, once per scan:
    ///   UpdateBeams(beltVel, dt_ns, beams)  the beams as the generated frames
    ///       hold them: ARRAY OF BYTE, beam i = bit (i MOD 8) of byte (i DIV 8),
    ///       any number of beams up to MAX_BEAM_NUM
    ///   Update(beltVel, input, dt_ns)       the beams as a DWORD (bit i = beam
    ///       i), at most 32
    /// Set() the beam count, pitch and limits once; Mask(TRUE) ignores the beams
    /// blocked right now (a bracket, a guard), Mask(FALSE) clears that.
    ///
    /// Results of the last completed pass (valid while _SHAPE_READY = TRUE):
    ///   _SHAPE_WIDTH   the widest SINGLE-scan cross-section seen during the
    ///                  pass: exact for a parcel square to the travel, a
    ///                  tighter estimate than the whole-pass envelope for a
    ///                  rotated one (tools/laser_banner_scanner_sim.py has the
    ///                  derivation and the check against rotated parcels)
    ///   _SHAPE_LENGTH  the belt travel from the leading to the trailing edge:
    ///                  the footprint projected on the travel axis
    ///   _CENTER_X      the centre's offset from the leading-edge trigger, along
    ///                  the travel (a caller wanting an absolute position adds
    ///                  its own encoder reading latched when _SCANNER_ACTIVE rises)
    ///   _CENTER_Y      the centre across the belt, from beam 0's side
    /// _CENTER_X / _CENTER_Y are exact whatever the rotation (a rectangle is
    /// symmetric about its centre). A parcel wider than _MAX_WIDTH or longer
    /// than _MAX_LENGTH sets _SHAPE_ERROR instead of _SHAPE_READY (until the
    /// next pass starts).
    CLASS FINAL LaserBannerScanner

        VAR CONSTANT PUBLIC
            MAX_BEAM_NUM : INT := INT#64;
            MAX_BEAM_BYTES : INT := INT#8;     // MAX_BEAM_NUM / 8
        END_VAR

        VAR PUBLIC
            _BEAM_BUFFER : ARRAY[0..MAX_BEAM_BYTES-1] OF BYTE;       // this scan's beams, bit i MOD 8 of byte i DIV 8
            _BEAM_BUFFER_MASK : ARRAY[0..MAX_BEAM_BYTES-1] OF BYTE;  // beams to ignore (Mask), the same layout

            _BEAM_BUFFER_NUM : INT := INT#32;                 // setting (Set): 1..MAX_BEAM_NUM
            InvalidSettings : UDINT := UDINT#0;          // scans with _BEAM_BUFFER_NUM outside 1..MAX_BEAM_NUM (clamped)
            _BEAM_BUFFER_DIST : REAL := REAL#0.03;       // setting (Set): between two beams (m)
            _BEAM_BUFFER_DIRECTION : BOOL := TRUE;       // setting (Set): beam 0 at y = 0 (else the last beam)

            _SCANNER_ACTIVE : BOOL := FALSE;             // a parcel is under the banner

            _SHAPE_READY : BOOL := FALSE;      // one-scan pulse: the scan a parcel has fully cleared the banner
            _SHAPE_WIDTH : REAL := REAL#0.0;   // widest single-scan cross-section (m)
            _SHAPE_LENGTH : REAL := REAL#0.0;  // belt travel while under the banner (m)
            _CENTER_X : REAL := REAL#0.0;      // centre offset from the leading-edge trigger, along the travel (m)
            _CENTER_Y : REAL := REAL#0.0;      // centre across the beams, from beam 0's side (m)
            _MAX_WIDTH : REAL := REAL#0.8;                // setting (Set): widest parcel accepted (m)
            _MAX_LENGTH : REAL := REAL#1.4;               // setting (Set): longest parcel accepted (m)
            _SHAPE_ERROR : BOOL := FALSE;      // the last pass was wider / longer than the limits
            _SENSOR_ERROR : BOOL := FALSE;     // a pass longer than twice _MAX_LENGTH: a beam stuck or blocked
        END_VAR

        VAR PRIVATE
            // Belt travel since the current pass began (m): held at 0 while
            // idle, so it never grows between parcels.
            _beltPos : REAL := REAL#0.0;
            _entryPos : REAL := REAL#0.0;   // _beltPos at the leading edge
            // The union of blocked beams over the whole pass (for _CENTER_Y).
            _minBeamIdx : INT := INT#0;
            _maxBeamIdx : INT := INT#0;
            // The widest single scan of the pass (for _SHAPE_WIDTH) - kept
            // apart from the union: a rotated parcel's cross-section is
            // narrower than the union of all of them.
            _peakWidth : REAL := REAL#0.0;
            _last_ns : LINT := LINT#0;      // now_ns of the previous scan
            _timed : BOOL := FALSE;         // a scan has been seen (the first one only starts the clock)
        END_VAR

        /// The banner: number of beams (1..MAX_BEAM_NUM), their pitch (m),
        /// which side beam 0 is on, and the largest parcel accepted.
        /// Ok, or Invalid with nothing changed: a beam count outside
        /// 1..MAX_BEAM_NUM, or a pitch or limit that is not positive.
        METHOD PUBLIC Set : Status
            VAR_INPUT
                beam_buffer_num : INT;
                beam_buffer_dist : REAL;
                buffer_direction : BOOL;
                max_width : REAL;
                max_length : REAL;
            END_VAR

            IF beam_buffer_num < INT#1 OR beam_buffer_num > MAX_BEAM_NUM OR NOT (beam_buffer_dist > REAL#0.0)
               OR NOT (max_width > REAL#0.0) OR NOT (max_length > REAL#0.0) THEN
                Set := Status#Invalid;
                RETURN;
            END_IF;
            Set := Status#Ok;
            _BEAM_BUFFER_NUM := beam_buffer_num;
            _BEAM_BUFFER_DIST := beam_buffer_dist;
            _BEAM_BUFFER_DIRECTION := buffer_direction;
            _MAX_LENGTH := max_length;
            _MAX_WIDTH := max_width;
        END_METHOD

        /// enable: ignore the beams blocked right now (teach the mask);
        /// FALSE: use every beam again.
        METHOD PUBLIC Mask
            VAR_INPUT
                enable : BOOL;
            END_VAR
            VAR_TEMP
                i : INT;
            END_VAR

            FOR i := 0 TO MAX_BEAM_BYTES - 1 DO
                IF enable THEN
                    _BEAM_BUFFER_MASK[i] := _BEAM_BUFFER[i];
                ELSE
                    _BEAM_BUFFER_MASK[i] := BYTE#16#00;
                END_IF;
            END_FOR;
        END_METHOD

        /// One scan with the beams as an ARRAY OF BYTE (the generated frames'
        /// laser banner: beam i = bit (i MOD 8) of byte (i DIV 8)).
        METHOD PUBLIC UpdateBeams
            VAR_INPUT
                beltVel : REAL;    // belt speed (m/s)
                now_ns : LINT;     // the scan's time (the belt moves for the time since the last call)
            END_VAR
            VAR_IN_OUT
                beams : ARRAY[*] OF BYTE;
            END_VAR
            VAR_TEMP
                i : INT;
                src : DINT;
            END_VAR

            src := LOWER_BOUND(beams, 1);
            FOR i := 0 TO MAX_BEAM_BYTES - 1 DO
                IF src + TO_DINT(i) <= UPPER_BOUND(beams, 1) THEN
                    _BEAM_BUFFER[i] := beams[src + TO_DINT(i)];
                ELSE
                    _BEAM_BUFFER[i] := BYTE#16#00;
                END_IF;
            END_FOR;
            THIS.Scan(beltVel := beltVel, now_ns := now_ns);
        END_METHOD

        /// One scan with the beams as a DWORD (bit i = beam i): at most 32 beams.
        METHOD PUBLIC Update
            VAR_INPUT
                beltVel : REAL;    // belt speed (m/s)
                input : DWORD;
                now_ns : LINT;     // the scan's time
            END_VAR
            VAR_TEMP
                i : INT;
            END_VAR

            _BEAM_BUFFER[0] := TO_BYTE(input AND DWORD#16#FF);
            _BEAM_BUFFER[1] := TO_BYTE(SHR(input, USINT#8) AND DWORD#16#FF);
            _BEAM_BUFFER[2] := TO_BYTE(SHR(input, USINT#16) AND DWORD#16#FF);
            _BEAM_BUFFER[3] := TO_BYTE(SHR(input, USINT#24) AND DWORD#16#FF);
            FOR i := 4 TO MAX_BEAM_BYTES - 1 DO
                _BEAM_BUFFER[i] := BYTE#16#00;
            END_FOR;
            THIS.Scan(beltVel := beltVel, now_ns := now_ns);
        END_METHOD

        /// The lowest set bit of a non-zero byte (0..7).
        METHOD PRIVATE LowestBit : INT
            VAR_INPUT
                value : BYTE;
            END_VAR
            VAR_TEMP
                k : INT;
            END_VAR

            LowestBit := INT#0;
            FOR k := 0 TO 7 DO
                IF (SHR(value, TO_USINT(k)) AND BYTE#16#01) <> BYTE#16#00 THEN
                    LowestBit := k;
                    RETURN;
                END_IF;
            END_FOR;
        END_METHOD

        /// The highest set bit of a non-zero byte (0..7).
        METHOD PRIVATE HighestBit : INT
            VAR_INPUT
                value : BYTE;
            END_VAR
            VAR_TEMP
                k : INT;
            END_VAR

            HighestBit := INT#0;
            FOR k := 7 TO 0 BY -1 DO
                IF (SHR(value, TO_USINT(k)) AND BYTE#16#01) <> BYTE#16#00 THEN
                    HighestBit := k;
                    RETURN;
                END_IF;
            END_FOR;
        END_METHOD

        /// This scan's beams (in _BEAM_BUFFER): the lowest and highest
        /// blocked, unmasked beam, a whole byte at a time - a clear byte
        /// costs one compare, only the two edge bytes are looked into.
        METHOD PRIVATE Scan
            VAR_INPUT
                beltVel : REAL;
                now_ns : LINT;
            END_VAR
            VAR_TEMP
                dt_ns : LINT;         // since the previous scan; 0 on the first, or if time went back
                usedBytes : INT;
                tail : BYTE;          // the beams of the last byte that exist
                b : INT;
                v : BYTE;
                localMin : INT;
                localMax : INT;
                thisWidth : REAL;
                beams : INT;          // the beam count, within 1..MAX_BEAM_NUM whatever the field holds
            END_VAR

            // _BEAM_BUFFER_NUM is a public field: a value written past Set's
            // check must never index past _BEAM_BUFFER (counted).
            beams := MAX(INT#1, MIN(_BEAM_BUFFER_NUM, MAX_BEAM_NUM));
            IF beams <> _BEAM_BUFFER_NUM THEN
                InvalidSettings := InvalidSettings + UDINT#1;
            END_IF;
            usedBytes := (beams + INT#7) / INT#8;
            tail := BYTE#16#FF;
            IF beams MOD INT#8 <> INT#0 THEN
                // the low (count MOD 8) bits: no arithmetic on bit strings in AX
                tail := SHR(BYTE#16#FF, TO_USINT(INT#8 - beams MOD INT#8));
            END_IF;

            localMin := INT#-1;
            FOR b := 0 TO usedBytes - 1 DO
                v := _BEAM_BUFFER[b] AND NOT _BEAM_BUFFER_MASK[b];
                IF b = usedBytes - INT#1 THEN
                    v := v AND tail;
                END_IF;
                IF v <> BYTE#16#00 THEN
                    localMin := b * INT#8 + THIS.LowestBit(value := v);
                    EXIT;
                END_IF;
            END_FOR;
            localMax := localMin;
            IF localMin >= INT#0 THEN
                FOR b := usedBytes - 1 TO localMin / INT#8 BY -1 DO
                    v := _BEAM_BUFFER[b] AND NOT _BEAM_BUFFER_MASK[b];
                    IF b = usedBytes - INT#1 THEN
                        v := v AND tail;
                    END_IF;
                    IF v <> BYTE#16#00 THEN
                        localMax := b * INT#8 + THIS.HighestBit(value := v);
                        EXIT;
                    END_IF;
                END_FOR;
            END_IF;

            dt_ns := LINT#0;
            IF _timed AND now_ns > _last_ns THEN
                dt_ns := now_ns - _last_ns;
            END_IF;
            _last_ns := now_ns;
            _timed := TRUE;

            // Belt travel since the pass began; 0 while idle.
            IF NOT _SCANNER_ACTIVE THEN
                _beltPos := REAL#0.0;
            END_IF;
            _beltPos := _beltPos + beltVel * TO_REAL(dt_ns) * REAL#1.0E-9;

            IF localMin >= INT#0 THEN
                thisWidth := TO_REAL(localMax - localMin + INT#1) * _BEAM_BUFFER_DIST;
                IF NOT _SCANNER_ACTIVE THEN
                    // Leading edge: a new pass, from this scan.
                    _SCANNER_ACTIVE := TRUE;
                    _SHAPE_ERROR := FALSE;
                    _SENSOR_ERROR := FALSE;
                    _entryPos := _beltPos;
                    _minBeamIdx := localMin;
                    _maxBeamIdx := localMax;
                    _peakWidth := thisWidth;
                ELSE
                    _minBeamIdx := MIN(_minBeamIdx, localMin);
                    _maxBeamIdx := MAX(_maxBeamIdx, localMax);
                    _peakWidth := MAX(_peakWidth, thisWidth);
                END_IF;
                _SHAPE_READY := FALSE;
                _SHAPE_LENGTH := ABS(_beltPos - _entryPos);
                _SHAPE_WIDTH := _peakWidth;
                IF _SHAPE_LENGTH > REAL#2.0 * _MAX_LENGTH THEN
                    _SENSOR_ERROR := TRUE;      // far longer than any parcel: a beam stuck or blocked
                END_IF;
            ELSIF _SCANNER_ACTIVE THEN
                // Trailing edge: the parcel has cleared the banner.
                _SCANNER_ACTIVE := FALSE;
                _SHAPE_LENGTH := ABS(_beltPos - _entryPos);
                _SHAPE_WIDTH := _peakWidth;
                _CENTER_X := (_beltPos - _entryPos) / REAL#2.0;
                IF _BEAM_BUFFER_DIRECTION THEN
                    _CENTER_Y := TO_REAL(_minBeamIdx + _maxBeamIdx) / REAL#2.0 * _BEAM_BUFFER_DIST;
                ELSE
                    _CENTER_Y := TO_REAL(beams - INT#1) * _BEAM_BUFFER_DIST
                                 - TO_REAL(_minBeamIdx + _maxBeamIdx) / REAL#2.0 * _BEAM_BUFFER_DIST;
                END_IF;
                IF _SHAPE_WIDTH > _MAX_WIDTH OR _SHAPE_LENGTH > _MAX_LENGTH THEN
                    _SHAPE_ERROR := TRUE;
                    _SHAPE_READY := FALSE;
                ELSE
                    _SHAPE_READY := TRUE;
                END_IF;
            ELSE
                _SHAPE_READY := FALSE;
            END_IF;
        END_METHOD

    END_CLASS

END_NAMESPACE
