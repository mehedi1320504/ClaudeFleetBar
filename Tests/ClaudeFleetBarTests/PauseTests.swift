import Testing
import Foundation
@testable import ClaudeFleetBar

/// After three 429s in a row this app stops asking the usage API about an
/// account on a schedule. Measured 2026-12-02: eight accounts had answered
/// nothing but 429 for up to eight days, and each was still asked about once
/// an hour, with no end in sight.

private func account(_ label: String) -> Account {
    Account(configDir: "/tmp/.claude-account-\(label)", label: label, email: nil, displayName: nil)
}

@Suite("Pausing a throttled account")
struct PauseTests {
    /// Whole seconds, so a trip through the export's ISO 8601 is exact.
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("two 429s back off briefly, and the third pauses the account for six hours")
    func thirdPauses() {
        let first = Throttle.after(nil, now: now, interval: 900, retryAfter: nil)
        let second = Throttle.after(first, now: now, interval: 900, retryAfter: nil)
        #expect(!first.isPaused && !second.isPaused)
        #expect(second.failure == .rateLimited(retryAt: second.until))

        let third = Throttle.after(second, now: now, interval: 900, retryAfter: nil)
        #expect(third.isPaused)
        #expect(third.until == now.addingTimeInterval(6 * 3600))
        #expect(third.failure == .paused(retryAt: third.until))
    }

    @Test("each 429 while paused doubles the wait, up to once a day")
    func pauseGrows() {
        #expect(Backoff.delay(failures: 3, interval: 900) == 6 * 3600)
        #expect(Backoff.delay(failures: 4, interval: 900) == 12 * 3600)
        #expect(Backoff.delay(failures: 5, interval: 900) == Backoff.longestPause)
        #expect(Backoff.delay(failures: 500, interval: 900) == Backoff.longestPause)
    }

    @Test("a server Retry-After longer than the pause is honoured")
    func retryAfterBeatsPause() {
        #expect(Backoff.delay(failures: 3, interval: 900, retryAfter: 10 * 3600) == 10 * 3600)
    }

    /// The 2026-12-02 case: the endpoint never relents and sends an hour-long
    /// Retry-After. Before the pause, that account was asked 192 times in
    /// eight days.
    @Test("an account that only ever answers 429 is asked about once a day, not once an hour")
    func dailyCost() {
        var state: Throttle?
        var at = now
        var asked: [Date] = []
        let end = now.addingTimeInterval(8 * 86_400)
        while at < end {
            asked.append(at)
            let next = Throttle.after(state, now: at, interval: 900, retryAfter: 3_600)
            state = next
            at = next.until
        }
        // 0h, 1h, 2h (paused), then +6h, +12h, then every 24h.
        #expect(asked.count == 12)
        #expect(asked.filter { $0 >= end.addingTimeInterval(-5 * 86_400) }.count == 5)
    }

    @Test("the refresh button overrides the short backoff but not a pause")
    func refreshButton() {
        let throttled = Throttle(failures: 1, until: now.addingTimeInterval(600), retryAfter: nil)
        let paused = Throttle(failures: 3, until: now.addingTimeInterval(6 * 3600), retryAfter: nil)
        #expect(throttled.allowsRequest(now: now, force: true))
        #expect(!throttled.allowsRequest(now: now, force: false))
        #expect(!paused.allowsRequest(now: now, force: true))
        #expect(!paused.allowsRequest(now: now, force: false))
    }

    @Test("a paused account is asked again once its wait is up, and not before")
    func waitEnds() {
        let paused = Throttle(failures: 3, until: now, retryAfter: nil)
        #expect(paused.allowsRequest(now: now, force: false))
        #expect(!paused.allowsRequest(now: now.addingTimeInterval(-1), force: false))
    }

    @Test("a paused row says paused, says when it checks next, and says it is not a spent quota")
    func copy() throws {
        let failure = UsageFailure.paused(retryAt: now)
        #expect(failure.summary == "paused")
        #expect(failure.isPaused)
        #expect(failure.retryAt == now)
        #expect(failure.remedy.contains("\(Backoff.pauseAfter) times in a row"))
        #expect(failure.remedy.contains("Not a spent quota"))
        #expect(!UsageFailure.rateLimited(retryAt: now).isPaused)

        let e = account("e")
        let stale = AccountUsage(account: e, fiveHour: UsageWindow(utilization: 4, resetsAt: nil),
                                 sevenDay: nil, origin: .stale(fetchedAt: now), failure: failure, plan: nil)
        #expect(try #require(stale.remedy).hasSuffix("Showing the last live reading."))
        let blank = AccountUsage.failed(e, failure)
        #expect(try #require(blank.remedy).contains("No reading"))
        #expect(try #require(blank.remedy).contains("stopped asking"))
    }

    @Test("a pause survives a relaunch, with its count and the server's Retry-After")
    func relaunch() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("fleet-pause-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }

        let (e, b, c) = (account("e"), account("b"), account("c"))
        let paused = Throttle(failures: 4, until: now.addingTimeInterval(12 * 3600), retryAfter: 3_600)
        let throttled = Throttle(failures: 1, until: now.addingTimeInterval(600), retryAfter: nil)
        let rows = [
            AccountUsage.failed(e, paused.failure),
            AccountUsage.failed(b, throttled.failure),
            AccountUsage(account: c, fiveHour: UsageWindow(utilization: 5, resetsAt: nil), sevenDay: nil,
                         origin: .live, failure: nil, plan: nil),
        ]
        SnapshotExporter.write(rows, now: now, to: url,
                               throttles: [e.id: paused, b.id: throttled], excluding: [])

        #expect(SnapshotExporter.lastThrottles(from: url) == [e.id: paused, b.id: throttled])

        // What a script reading the export sees.
        let root = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let exported = try #require(root["accounts"] as? [[String: Any]])
        let row = try #require(exported.first { $0["label"] as? String == "e" })
        #expect(row["error"] as? String == "paused")
        let state = try #require(row["throttle"] as? [String: Any])
        #expect(state["paused"] as? Bool == true)
        #expect(state["failures"] as? Int == 4)
        #expect(state["retry_after_seconds"] as? Double == 3_600)
        let live = try #require(exported.first { $0["label"] as? String == "c" })
        #expect(live["throttle"] is NSNull)
    }

    @Test("a missing export starts with nothing throttled")
    func missing() {
        #expect(SnapshotExporter.lastThrottles(from: URL(fileURLWithPath: "/nonexistent/usage.json")).isEmpty)
    }
}
