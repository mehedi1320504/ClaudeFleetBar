import Foundation

/// How long to leave an account alone after the usage API throttles it, and
/// when to stop asking on a schedule at all.
///
/// The first two 429s in a row back off briefly. Most throttles are short, and
/// a board that stops asking for an hour is as useless as one that hammers.
///
/// The third 429 in a row PAUSES the account: this app stops asking on its own.
/// On 2026-12-02 eight accounts had answered nothing but 429 for up to eight
/// days, and each was still asked about once an hour. That is some two hundred
/// requests a day that could only fail, against a limiter they may well have
/// been keeping shut.
///
/// A paused account is asked once more after six hours, then after twelve,
/// then once a day, and at any time the operator clicks "Check now". Any
/// success clears the count.
enum Backoff {
    /// The longest wait between the first few tries.
    static let ceiling: TimeInterval = 10 * 60
    static let floor: TimeInterval = 30

    /// 429s in a row after which this app stops asking on a schedule.
    static let pauseAfter = 3
    /// The first wait once paused. Each further 429 doubles it.
    static let pause: TimeInterval = 6 * 60 * 60
    /// The longest a paused account waits for its next check.
    static let longestPause: TimeInterval = 24 * 60 * 60

    /// The longest server `Retry-After` we will honour. The server knows when
    /// its throttle lifts, and asking sooner only spends a request on a 429.
    /// The cap guards against a garbage value, which must not hold an account
    /// longer than a paused one waits.
    static let longestRetryAfter: TimeInterval = longestPause

    static func isPaused(failures: Int) -> Bool { failures >= pauseAfter }

    /// - Parameters:
    ///   - failures: consecutive throttles so far, this one included (≥ 1).
    ///   - interval: the regular refresh interval.
    ///   - retryAfter: the server's `Retry-After`, honoured when it is longer.
    static func delay(failures: Int, interval: TimeInterval, retryAfter: TimeInterval? = nil) -> TimeInterval {
        let ours: TimeInterval
        if isPaused(failures: failures) {
            let exponent = min(failures - pauseAfter, 8)
            ours = min(pause * pow(2, Double(exponent)), longestPause)
        } else {
            let exponent = max(0, failures - 1)
            ours = min(max(interval, floor) * pow(2, Double(exponent)), ceiling)
        }
        let theirs = min(retryAfter ?? 0, longestRetryAfter)
        return max(ours, theirs)
    }
}

/// One account's throttle state: how many 429s in a row, and when this app
/// may ask again on its own.
struct Throttle: Sendable, Equatable {
    /// Consecutive 429s, counting both scheduled reads and "Check now".
    let failures: Int
    /// The earliest moment a scheduled refresh asks this account again.
    let until: Date
    /// The server's last `Retry-After` when it sent a real one. It is kept in
    /// the export, so what the endpoint asked for is on record.
    let retryAfter: TimeInterval?

    /// True once this app has stopped asking on a schedule.
    var isPaused: Bool { Backoff.isPaused(failures: failures) }

    /// The state after one more 429.
    static func after(
        _ previous: Throttle?, now: Date, interval: TimeInterval, retryAfter: TimeInterval?
    ) -> Throttle {
        let failures = (previous?.failures ?? 0) + 1
        let wait = Backoff.delay(failures: failures, interval: interval, retryAfter: retryAfter)
        return Throttle(failures: failures, until: now.addingTimeInterval(wait), retryAfter: retryAfter)
    }

    /// Whether a refresh may spend a request on this account now.
    ///
    /// The refresh button (`force`) overrides the short backoff, but not a
    /// pause. A paused account waits for its next check or for its own
    /// "Check now", so a click that was meant to update the board does not
    /// also fire one request into every throttled account.
    func allowsRequest(now: Date, force: Bool) -> Bool {
        now >= until || (force && !isPaused)
    }

    /// What the row says while this throttle stands.
    var failure: UsageFailure {
        isPaused ? .paused(retryAt: until) : .rateLimited(retryAt: until)
    }
}
