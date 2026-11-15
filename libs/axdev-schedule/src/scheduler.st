USING AxDev.Types;

NAMESPACE AxDev.Schedule

    /// A piece of periodic work for the JobScheduler (a report, housekeeping,
    /// a slow communication task).
    INTERFACE IJob
        METHOD Run : Status
            VAR_INPUT
                now_ns : LINT;
            END_VAR
        END_METHOD
    END_INTERFACE

    /// Runs registered jobs at their periods, spreading them over scans: at
    /// most MaxPerScan jobs run in one call to Run, the rest wait (and count as
    /// Deferred) for the next scan; jobs take turns, so none starves.
    CLASS FINAL JobScheduler
        VAR CONSTANT PUBLIC
            CAPACITY : INT := INT#16;                 // jobs; change here to resize
        END_VAR
        VAR PUBLIC
            MaxPerScan : INT := INT#2;                  // setting (Configure): jobs started per scan, at most
            Rejected : UDINT := UDINT#0;              // Add refused: full, a NULL job, or a period <= 0
            Overruns : ARRAY[0..CAPACITY - 1] OF UDINT;   // a job came due again while it still waited (that firing merged)
            Runs : ARRAY[0..CAPACITY - 1] OF UDINT;
            Deferred : ARRAY[0..CAPACITY - 1] OF UDINT;
            Errors : ARRAY[0..CAPACITY - 1] OF UDINT;
            LastStatus : ARRAY[0..CAPACITY - 1] OF Status;   // Fault (Status's default) until the job has run
        END_VAR
        VAR PRIVATE
            _jobs : ARRAY[0..CAPACITY - 1] OF IJob;
            _triggers : ARRAY[0..CAPACITY - 1] OF PeriodicTrigger;
            _pending : ARRAY[0..CAPACITY - 1] OF BOOL;
            _next : INT := INT#0;                     // where the next scan starts looking
            _count : INT := INT#0;                    // jobs registered
        END_VAR

        /// Registers a job: Ok with its slot (0..CAPACITY-1); Full; or
        /// Invalid when job is NULL (Run would call nothing, which may stop
        /// the PLC), period_ns is not positive or phase_ns negative. Refusals are counted in
        /// Rejected, with slot -1.
        METHOD PUBLIC Add : Status
            VAR_INPUT
                job : IJob;
                period_ns : LINT;
                phase_ns : LINT := LINT#0;
            END_VAR
            VAR_OUTPUT
                slot : INT;
            END_VAR
            slot := INT#-1;
            IF job = NULL OR period_ns <= LINT#0 OR phase_ns < LINT#0 THEN
                Add := Status#Invalid;
            ELSIF _count >= CAPACITY THEN
                Add := Status#Full;
            ELSE
                Add := Status#Ok;
            END_IF;
            IF Add <> Status#Ok THEN
                Rejected := Rejected + UDINT#1;
                RETURN;
            END_IF;
            _jobs[_count] := job;
            _triggers[_count].Configure(period := period_ns, phase := phase_ns);
            slot := _count;
            _count := _count + INT#1;
        END_METHOD

        /// At most perScan jobs a scan: Ok, or Invalid (unchanged) below 1
        /// (0 would defer every job forever).
        METHOD PUBLIC Configure : Status
            VAR_INPUT
                perScan : INT;
            END_VAR
            IF perScan < INT#1 THEN
                Configure := Status#Invalid;
                RETURN;
            END_IF;
            MaxPerScan := perScan;
            Configure := Status#Ok;
        END_METHOD

        /// The jobs registered.
        METHOD PUBLIC JobCount : INT
            JobCount := _count;
        END_METHOD

        /// Once per scan: marks the due jobs, then runs at most MaxPerScan of
        /// the waiting ones. O(CAPACITY).
        METHOD PUBLIC Run
            VAR_INPUT
                now_ns : LINT;
            END_VAR
            VAR_TEMP
                i, k, ran : INT;
                result : Status;
            END_VAR
            FOR i := INT#0 TO _count - INT#1 DO
                IF _triggers[i].Due(now_ns) THEN
                    IF _pending[i] THEN
                        Overruns[i] := Overruns[i] + UDINT#1;
                    END_IF;
                    _pending[i] := TRUE;
                END_IF;
            END_FOR;
            ran := INT#0;
            FOR k := INT#0 TO _count - INT#1 DO
                i := (_next + k) MOD _count;
                IF _pending[i] THEN
                    IF ran < MaxPerScan THEN
                        result := _jobs[i].Run(now_ns);
                        LastStatus[i] := result;
                        Runs[i] := Runs[i] + UDINT#1;
                        IF IsError(result) THEN
                            Errors[i] := Errors[i] + UDINT#1;
                        END_IF;
                        _pending[i] := FALSE;
                        ran := ran + INT#1;
                        _next := (i + INT#1) MOD _count;
                    ELSE
                        Deferred[i] := Deferred[i] + UDINT#1;
                    END_IF;
                END_IF;
            END_FOR;
        END_METHOD
    END_CLASS

END_NAMESPACE
