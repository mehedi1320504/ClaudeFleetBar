import Foundation
import Observation

/// Owns the fleet's live state and the refresh loop.
@MainActor
@Observable
final class UsageStore {
    private(set) var usages: [AccountUsage] = []
    private(set) var lastRefresh: Date?
    private(set) var isRefreshing = false
    /// The account a "Check now" is reading, so only that account's button
    /// says "Checking…". The rest wait, since a read is already in flight.
    private(set) var checkingID: Account.ID?

    /// The exclusion policy by source, or nil when it cannot be read, in
    /// which case nothing is recommended. Re-read on every refresh, on every
    /// tick of the open board's clock, and straight after this app edits it.
    /// A hand edit shows within seconds, and a click on the board shows at once.
    private(set) var exclusions: AccountExclusions.Breakdown?

    /// False until the first pass finishes. Without it an in-flight first load
    /// is indistinguishable from "there are no accounts", and the empty state
    /// tells you to go sign in while it is busy reading the accounts you have.
    var hasLoaded: Bool { lastRefresh != nil }

    /// Seconds between automatic refreshes.
    var refreshInterval: TimeInterval {
        didSet {
            UserDefaults.standard.set(refreshInterval, forKey: Self.intervalKey)
            restartTimer()
        }
    }

    private static let intervalKey = "refreshInterval"
    private let api = UsageAPI()
    private let notifier: Notifier
    private var timerTask: Task<Void, Never>?
    private var activity: NSObjectProtocol?
    private var didStart = false

    /// The last reading the API actually returned, per account. When a
    /// refresh fails this is what the row keeps showing — labelled with its
    /// age — instead of blanking an account that read 86% headroom two
    /// minutes ago and sinking it to the bottom of the run order.
    /// Seeded from this app's own last export, so a relaunch keeps them too.
    private var lastLive: [Account.ID: SnapshotExporter.Reading]

    /// Per-account throttle state: consecutive 429s and when to ask again.
    /// The usage endpoint limits reads per account, so one throttled account
    /// backs off alone while the others keep refreshing on schedule. Three in
    /// a row pause it (see `Backoff`). Seeded from the last export, so a
    /// relaunch or an update cannot un-pause every account at once.
    private var throttle: [Account.ID: Throttle]

    init(notifier: Notifier = Notifier()) {
        self.notifier = notifier
        self.lastLive = SnapshotExporter.lastLiveReadings()
        self.throttle = SnapshotExporter.lastThrottles()
        self.exclusions = AccountExclusions.breakdown()
        let stored = UserDefaults.standard.double(forKey: Self.intervalKey)
        self.refreshInterval = stored > 0 ? stored : 120
    }

    /// Re-reads the exclusion policy. Assigns only on a change, so the
    /// board's clock tick does not redraw everything that reads it.
    func reloadExclusions() {
        let latest = AccountExclusions.breakdown()
        if latest != exclusions { exclusions = latest }
    }

    /// Excludes an account from dispatch, or activates it, by editing the
    /// policy file that claude-fleet reads on every dispatch. The board, the
    /// menu bar and the export all follow at once, not at the next refresh.
    func setExclusion(_ change: ExclusionEditor.Change, for account: Account) throws(ExclusionEditor.Failure) {
        defer { reloadExclusions() }
        guard try ExclusionEditor.apply(change, to: account.label), let lastRefresh else { return }
        // Re-export so `fleet-usage best` and `order` follow the new policy.
        // `generated_at` stays the last refresh's time, because claude-fleet's
        // rankers use it to decide whether the readings are fresh enough to
        // trust. Only `recommended` and `run_order`, which come from the
        // policy, change.
        SnapshotExporter.write(usages, now: lastRefresh, throttles: throttle,
                               excluding: AccountExclusions.current)
    }

    /// Idempotent: `.task` on the menu bar label can run more than once, and
    /// each call used to restart the timer from zero. A label that re-appeared
    /// often enough would push the next fire forever into the future and the
    /// board would silently stop updating.
    func start() {
        guard !didStart else { return }
        didStart = true
        // A background refresh must never put a Keychain dialog on screen.
        // Reads that would need one go through `security`, or surface a row
        // with a "Grant access" button that asks on purpose.
        KeychainCredentials.silenceDialogs()
        holdOffAppNap()
        restartTimer()
        Task { await refresh() }
    }

    /// The one deliberate Keychain dialog: the operator clicked "Grant
    /// access" on a row, so asking is what they want. "Always Allow" puts this
    /// app on the item for good; the refresh right after shows the result.
    func grantKeychainAccess(_ account: Account) async {
        _ = try? KeychainCredentials.grant(for: account)
        await refresh(force: true)
    }

    /// A menu bar app with no windows is exactly what App Nap targets: macOS
    /// throttles its timers, so the first refresh lands and every scheduled one
    /// after it is deferred indefinitely. The board then sits there looking
    /// current while going quietly stale — the failure this app exists to avoid.
    ///
    /// `userInitiatedAllowingIdleSystemSleep` opts out of the throttling while
    /// still letting the Mac sleep normally.
    private func holdOffAppNap() {
        guard activity == nil else { return }
        activity = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep,
            reason: "Polling Claude account usage"
        )
    }

    private func restartTimer() {
        timerTask?.cancel()
        let interval = refreshInterval
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                if Task.isCancelled { return }
                await self?.refresh()
            }
        }
    }

    /// Refreshes only when the current numbers are older than `age`.
    /// Opening the panel should show something current without hammering the
    /// API each time it is opened and closed.
    func refreshIfStale(olderThan age: TimeInterval) async {
        if let lastRefresh, Date().timeIntervalSince(lastRefresh) < age { return }
        await refresh()
    }

    /// The scheduled refresh: every account not currently in backoff.
    func refresh() async { await refresh(force: false) }

    /// What one account's fetch came back as.
    private enum Fetch: Sendable {
        case live(AccountUsage)
        case throttled(retryAfter: TimeInterval?)
        case failed(UsageFailure)
    }

    /// Refreshes the due accounts in parallel. One slow or broken account
    /// never holds up the rest of the board.
    ///
    /// `force` ignores the short per-account backoff. It is the manual refresh
    /// button, where the operator has decided one more request is worth it.
    /// It does not wake a paused account. That takes the account's own
    /// "Check now", so one click does not also spend a request on every
    /// account the endpoint has been refusing.
    func refresh(force: Bool) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        let accounts = AccountDiscovery.discover()
        let now = Date()
        let due = accounts.filter { account in
            throttle[account.id]?.allowsRequest(now: now, force: force) ?? true
        }

        let fetched = await Self.fetch(due, api: api)
        let rows = accounts.map { settle($0, fetched[$0.id], now: now) }
        let stamp = Date()
        lastRefresh = stamp
        publish(rows, at: stamp)
    }

    /// Exactly one request, for one account, now. This is every account's
    /// "Check now", and the only way to ask a paused account before its next
    /// scheduled check. A 429 counts like any other: it backs the account
    /// off, or keeps a paused one paused and pushes its next check out.
    func checkNow(_ account: Account) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        checkingID = account.id
        defer {
            isRefreshing = false
            checkingID = nil
        }

        let now = Date()
        let row = settle(account, await Self.resolve(account, api: api), now: now)
        // The other rows were not read again, so the export keeps the last
        // refresh's time. claude-fleet judges every row's freshness by it.
        publish(usages.filter { $0.id != account.id } + [row], at: lastRefresh ?? now)
    }

    /// Reads the given accounts in parallel.
    private nonisolated static func fetch(_ accounts: [Account], api: UsageAPI) async -> [Account.ID: Fetch] {
        await withTaskGroup(of: (Account.ID, Fetch).self) { group in
            for (index, account) in accounts.enumerated() {
                group.addTask {
                    // Stagger, so identical requests do not land at the
                    // edge in the same instant.
                    try? await Task.sleep(for: .milliseconds(200 * index))
                    return (account.id, await resolve(account, api: api))
                }
            }
            var out: [Account.ID: Fetch] = [:]
            for await (id, fetch) in group { out[id] = fetch }
            return out
        }
    }

    /// Turns what one account's fetch came back as into its row, and
    /// updates the last-live and throttle state the next refresh reads.
    /// `nil` means nothing was asked.
    private func settle(_ account: Account, _ fetch: Fetch?, now: Date) -> AccountUsage {
        switch fetch {
        case .live(let usage)?:
            lastLive[account.id] = .init(fiveHour: usage.fiveHour, sevenDay: usage.sevenDay,
                                         plan: usage.plan, at: now)
            throttle[account.id] = nil
            return usage
        case .throttled(let retryAfter)?:
            let next = Throttle.after(throttle[account.id], now: now,
                                      interval: refreshInterval, retryAfter: retryAfter)
            throttle[account.id] = next
            return degraded(account, failure: next.failure)
        case .failed(let failure)?:
            // A plain network or credential failure retries on the next tick.
            // It says nothing about the throttle, so the count stands.
            return degraded(account, failure: failure)
        case nil:
            // Inside this account's backoff or pause.
            return degraded(account, failure: throttle[account.id]?.failure ?? .rateLimited(retryAt: nil))
        }
    }

    /// Shows a new set of rows and exports them, stamped `at`.
    private func publish(_ rows: [AccountUsage], at stamp: Date) {
        let ordered = rows.sorted { $0.account.label < $1.account.label }
        let previous = usages
        usages = ordered
        // One read of the policy for the board, the export and the alerts,
        // so the three cannot disagree about the same refresh.
        reloadExclusions()
        SnapshotExporter.write(ordered, now: stamp, throttles: throttle, excluding: exclusions?.all)
        notifier.reportTransitions(from: previous, to: ordered, excluding: exclusions?.all)
    }

    /// Live API only. Fallbacks are decided on the main actor, where the
    /// last-live table lives.
    private nonisolated static func resolve(_ account: Account, api: UsageAPI) async -> Fetch {
        let credentials: KeychainCredentials.Credentials
        do {
            credentials = try await KeychainCredentials.load(for: account)
        } catch KeychainCredentials.Failure.notFound, KeychainCredentials.Failure.signedOut {
            return .failed(.noCredentials)
        } catch KeychainCredentials.Failure.needsGrant {
            return .failed(.keychainDenied)
        } catch {
            return .failed(.credentialsUnreadable)
        }

        guard !credentials.isExpired else { return .failed(.credentialsExpired) }

        do {
            let response = try await api.fetch(token: credentials.accessToken)
            return .live(AccountUsage(
                account: account,
                fiveHour: response.fiveHour,
                sevenDay: response.sevenDay,
                origin: .live,
                failure: nil,
                plan: credentials.subscriptionType
            ))
        } catch UsageAPI.Failure.rateLimited(let retryAfter) {
            return .throttled(retryAfter: retryAfter)
        } catch {
            return .failed(.network(Self.describe(error)))
        }
    }

    /// What a row shows when the live read failed: this app's own last live
    /// reading if it has one, then the CLI's file cache, then nothing — each
    /// labelled with its origin and age, so a stale number is never mistaken
    /// for the current truth.
    private func degraded(_ account: Account, failure: UsageFailure) -> AccountUsage {
        if let last = lastLive[account.id] {
            return AccountUsage(
                account: account,
                fiveHour: last.fiveHour,
                sevenDay: last.sevenDay,
                origin: .stale(fetchedAt: last.at),
                failure: failure,
                plan: last.plan
            )
        }
        return Self.fromCliCache(account, failure: failure)
    }

    /// The CLI's own `cachedUsageUtilization`, written the last time that
    /// account ran a session. Days old is normal; the badge says so.
    private nonisolated static func fromCliCache(_ account: Account, failure: UsageFailure) -> AccountUsage {
        guard let cached = ConfigFile.cachedUsage(configDir: account.configDir) else {
            return .failed(account, failure)
        }
        return AccountUsage(
            account: account,
            fiveHour: cached.five,
            sevenDay: cached.seven,
            origin: .cache(fetchedAt: cached.fetchedAt),
            failure: failure,
            plan: nil
        )
    }

    private nonisolated static func describe(_ error: Error) -> String {
        if case UsageAPI.Failure.http(let code) = error { return "HTTP \(code)" }
        if error is UsageAPI.Failure { return "bad response" }
        return (error as NSError).localizedDescription
    }
}
