
// AxDev.Schedule - time, and spreading work over scans.
//
// Time is nanoseconds since an arbitrary start, as LINT ("now_ns"). One clock
// is read once per scan at the top of a program (IClock.NowNs) and the value
// passed down: the libraries never read a clock themselves, so a test sets
// the time and every result is repeatable (AxUnit, st_sim).
NAMESPACE AxDev.Schedule

    /// A source of time.
    INTERFACE IClock
        /// Nanoseconds since an arbitrary start; never decreases.
        METHOD NowNs : LINT
        END_METHOD
    END_INTERFACE

END_NAMESPACE
