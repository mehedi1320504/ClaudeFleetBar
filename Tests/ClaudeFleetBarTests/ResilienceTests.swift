import Testing
import Foundation
@testable import ClaudeFleetBar

/// What the board does when the usage API will not answer for an account —
/// the case the 2026-09-05 screenshot showed: `HTTP 429`, `0% headroom`,
/// two blank rings, and the account sunk to the bottom of the run order,
/// two minutes after it had read 86% headroom.

private func account(_ label: String) -> Account {
    Account(configDir: "/tmp/.claude-account-\(label)", label: label, email: nil, displayName: nil)
}

private func reading(
    _ label: String, five: Double?, seven: Double?,
    origin: UsageOrigin?, failure: UsageFailure? = nil,
    fiveResets: Date? = nil, sevenResets: Date? = nil
) -> AccountUsage {
    AccountUsage(
        account: account(label),
        fiveHour: five.map { UsageWindow(utilization: $0, resetsAt: fiveResets) },
        sevenDay: seven.map { UsageWindow(utilization: $0, resetsAt: sevenResets) },
        origin: origin,
        failure: failure,
        plan: nil
    )
}

@Suite("Backoff")
struct BackoffTests {
    @Test("the first throttle waits one regular cycle, the second twice that")
    func doubles() {
        #expect(Backoff.delay(failures: 1, interval: 120) == 120)
        #expect(Backoff.delay(failures: 2, interval: 120) == 240)
    }

    @Test("the wait before the pause is capped")
    func capped() {
        #expect(Backoff.delay(failures: 2, interval: 900) == Backoff.ceiling)
    }

    /// A Retry-After of two hours used to be cut to one, so the app came back
    /// an hour before the server had said to.
    @Test("a server Retry-After longer than ours wins in full, up to a day")
    func retryAfter() {
        #expect(Backoff.delay(failures: 1, interval: 120, retryAfter: 900) == 900)
        #expect(Backoff.delay(failures: 1, interval: 900, retryAfter: 7_200) == 7_200)
        #expect(Backoff.delay(failures: 1, interval: 120, retryAfter: 864_000) == Backoff.longestRetryAfter)
    }

    /// The endpoint literally answers `Retry-After: 0`.
    @Test("a Retry-After of zero is no guidance")
    func zeroIsIgnored() {
        #expect(Backoff.delay(failures: 1, interval: 120, retryAfter: 0) == 120)
    }

    @Test("a very short interval still waits at least the floor")
    func floor() {
        #expect(Backoff.delay(failures: 1, interval: 5) == Backoff.floor)
    }
}

@Suite("Degraded readings")
struct DegradedReadingTests {
    let now = Date(timeIntervalSince1970: 1_000_000)

    @Test("a recent last-live reading is still recommended through a 429")
    func recentStaleIsActionable() {
        let e = reading("e", five: 9, seven: 14,
                        origin: .stale(fetchedAt: now.addingTimeInterval(-120)),
                        failure: .rateLimited(retryAt: now.addingTimeInterval(240)))
        let b = reading("b", five: 49, seven: 17, origin: .live)
        #expect(Ranking.recommended([b, e], now: now, excluding: [])?.account.label == "e")
        #expect(Ranking.headroom(e, now: now) == 86)
    }

    @Test("a last-live reading older than the trust window is ranked but not recommended")
    func oldStaleIsNotActionable() {
        let e = reading("e", five: 9, seven: 14,
                        origin: .stale(fetchedAt: now.addingTimeInterval(-(Ranking.trustWindow + 1))),
                        failure: .rateLimited(retryAt: nil))
        let b = reading("b", five: 49, seven: 17, origin: .live)
        #expect(Ranking.recommended([b, e], now: now, excluding: [])?.account.label == "b")
        #expect(Ranking.runOrder([b, e], now: now).map(\.account.label) == ["e", "b"])
    }

    @Test("the CLI's file cache is never recommended, however fresh")
    func cliCacheIsNeverActionable() {
        let a = reading("a", five: 10, seven: 10, origin: .cache(fetchedAt: now), failure: .network("HTTP 429"))
        #expect(Ranking.isActionable(a, now: now) == false)
        #expect(Ranking.recommended([a], now: now, excluding: []) == nil)
    }

    @Test("a row with no reading at all is neither ranked nor recommended")
    func failedRow() {
        let c = AccountUsage.failed(account("c"), .rateLimited(retryAt: nil))
        #expect(Ranking.headroom(c, now: now) == nil)
        #expect(Ranking.recommended([c], now: now, excluding: []) == nil)
    }

    /// Account E hit its session limit at 00:32 and the app kept "5h: 100%".
    /// By 08:00 the window had reset but the endpoint was throttling, so the
    /// stale figure would have shown E as spent for as long as the 429 lasted.
    @Test("a window that has rolled over since the reading no longer counts against the account")
    func rolledOverWindowIsIgnored() {
        let e = reading("e", five: 100, seven: 20,
                        origin: .cache(fetchedAt: now.addingTimeInterval(-7200)),
                        failure: .network("HTTP 429"),
                        fiveResets: now.addingTimeInterval(-3600))
        #expect(Ranking.headroom(e, now: now) == 80)
        #expect(Ranking.bindingWindow(e, now: now)?.name == "weekly")
    }

    @Test("a reset a few seconds ago is a live rollover, not a stale window")
    func recentRolloverStillCounts() {
        let e = reading("e", five: 100, seven: 20, origin: .live, fiveResets: now.addingTimeInterval(-5))
        #expect(Ranking.headroom(e, now: now) == 0)
    }

    @Test("a 429 reads as throttling, not as a spent account")
    func rateLimitedCopy() {
        let failure = UsageFailure.rateLimited(retryAt: now)
        #expect(failure.summary == "rate limited")
        #expect(failure.remedy.contains("not a spent quota"))
        #expect(failure.retryAt == now)
        #expect(UsageFailure.network("HTTP 503").retryAt == nil)
    }
}

@Suite("Reset labels")
struct ResetLabelTests {
    @Test("a reset well in the past reads as passed, the minute around it as now")
    func passed() {
        let now = Date(timeIntervalSince1970: 10_000)
        #expect(Format.resetCountdown(to: Date(timeIntervalSince1970: 0), now: now) == "passed")
        #expect(Format.resetCountdown(to: Date(timeIntervalSince1970: 9_990), now: now) == "now")
        #expect(Format.resetCountdown(to: Date(timeIntervalSince1970: 13_600), now: now) == "1h 0m")
    }
}

@Suite("Notifier and failed reads")
struct NotifierTests {
    /// A throttled read used to post "Account E is out — resets in unknown",
    /// then "Account E freed up" on the next good read, for an account that
    /// never moved.
    @Test("a failed read is not a transition")
    func failedReadDoesNotNotify() {
        final class Box: @unchecked Sendable { var posted: [String] = [] }
        let box = Box()
        let notifier = Notifier(sink: { title, _ in box.posted.append(title) })
        notifier.isEnabled = true

        let good = reading("e", five: 30, seven: 20, origin: .live)
        let throttled = AccountUsage.failed(account("e"), .rateLimited(retryAt: nil))
        let stale = reading("e", five: 30, seven: 20,
                            origin: .stale(fetchedAt: .now), failure: .rateLimited(retryAt: nil))

        notifier.reportTransitions(from: [], to: [good], excluding: [])          // baseline
        notifier.reportTransitions(from: [good], to: [throttled], excluding: [])  // 429, no numbers
        notifier.reportTransitions(from: [throttled], to: [stale], excluding: []) // 429, kept numbers
        notifier.reportTransitions(from: [stale], to: [good], excluding: [])      // back

        #expect(box.posted.isEmpty)
    }

    @Test("a real change still notifies")
    func realTransitionNotifies() {
        final class Box: @unchecked Sendable { var posted: [String] = [] }
        let box = Box()
        let notifier = Notifier(sink: { title, _ in box.posted.append(title) })
        notifier.isEnabled = true

        let free = reading("d", five: 30, seven: 20, origin: .live)
        let spent = reading("d", five: 95, seven: 20, origin: .live)
        notifier.reportTransitions(from: [], to: [free], excluding: [])
        notifier.reportTransitions(from: [free], to: [spent], excluding: [])

        #expect(box.posted == ["Account D nearly spent"])
    }
}

@Suite("Throttled row copy")
struct ThrottledRemedyTests {
    private let account = Account(configDir: "/tmp/.claude-account-g", label: "g", email: nil, displayName: nil)
    private let window = UsageWindow(utilization: 40, resetsAt: nil)

    @Test("a throttled row with nothing to show does not claim to show a reading")
    func noReading() throws {
        let row = AccountUsage.failed(account, .rateLimited(retryAt: nil))
        let remedy = try #require(row.remedy)
        #expect(!remedy.contains("Showing"))
        #expect(remedy.contains("No reading"))
    }

    @Test("stale and cached readings are named for what they are")
    func origins() {
        let stale = AccountUsage(account: account, fiveHour: window, sevenDay: nil,
                                 origin: .stale(fetchedAt: .now), failure: .rateLimited(retryAt: nil), plan: nil)
        let cached = AccountUsage(account: account, fiveHour: window, sevenDay: nil,
                                  origin: .cache(fetchedAt: .now), failure: .rateLimited(retryAt: nil), plan: nil)
        #expect(stale.remedy?.contains("last live reading") == true)
        #expect(cached.remedy?.contains("CLI's cached reading") == true)
    }
}

@Suite("Readings survive a relaunch")
struct RelaunchTests {
    private func account(_ label: String) -> Account {
        Account(configDir: "/tmp/.claude-account-\(label)", label: label, email: nil, displayName: nil)
    }

    @Test("live and stale readings come back with their original fetch time; CLI-cache rows do not")
    func roundTrip() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("fleet-relaunch-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }

        let now = Date(timeIntervalSince1970: 1_791_000_000)
        let earlier = now.addingTimeInterval(-3_000)
        let five = UsageWindow(utilization: 12, resetsAt: now.addingTimeInterval(3_600))
        let seven = UsageWindow(utilization: 40, resetsAt: now.addingTimeInterval(86_400))
        let rows = [
            AccountUsage(account: account("a"), fiveHour: five, sevenDay: seven,
                         origin: .live, failure: nil, plan: "team"),
            AccountUsage(account: account("f"), fiveHour: five, sevenDay: nil,
                         origin: .stale(fetchedAt: earlier), failure: .credentialsExpired, plan: nil),
            AccountUsage(account: account("e"), fiveHour: five, sevenDay: seven,
                         origin: .cache(fetchedAt: earlier), failure: .credentialsExpired, plan: nil),
            .failed(account("b"), .noCredentials),
        ]
        SnapshotExporter.write(rows, now: now, to: url, excluding: [])
        let back = SnapshotExporter.lastLiveReadings(from: url)

        #expect(Set(back.keys) == [account("a").id, account("f").id])
        let a = try #require(back[account("a").id])
        #expect(a.at == now && a.plan == "team" && a.fiveHour == five && a.sevenDay == seven)
        let f = try #require(back[account("f").id])
        #expect(f.at == earlier && f.sevenDay == nil)
    }

    @Test("a missing or unreadable export starts empty")
    func missing() {
        let url = URL(fileURLWithPath: "/nonexistent/usage.json")
        #expect(SnapshotExporter.lastLiveReadings(from: url).isEmpty)
    }
}
