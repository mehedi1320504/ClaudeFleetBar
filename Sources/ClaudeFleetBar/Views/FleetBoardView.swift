import SwiftUI

/// The panel that drops out of the menu bar.
struct FleetBoardView: View {
    @Bindable var store: UsageStore
    let notifier: Notifier
    let updates: UpdateController

    @State private var now = Date()
    @State private var showSettings = false
    @State private var copiedID: String?
    @State private var copyResetTask: Task<Void, Never>?
    @State private var expandedID: String?
    @State private var contentHeight: CGFloat = 0
    @State private var notice: PolicyNotice?
    @State private var noticeTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            if let version = updates.availableVersion {
                updateBanner(version)
            }

            if let notice {
                PolicyNoticeBanner(notice: notice) {
                    if let undo = notice.undo {
                        setExclusion(undo.change, for: undo.account, offerUndo: false)
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            ScrollView(.vertical) {
                boardContent
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollIndicators(.automatic)
            .frame(height: min(contentHeight, maxScrollHeight))

            Divider().overlay(Palette.hairline)
            footer
        }
        .padding(14)
        .frame(width: 380)
        .background(.ultraThinMaterial)
        .task { await runClock() }
        .onAppear { Task { await store.refreshIfStale(olderThan: 20) } }
    }

    /// Everything between the header and the footer. Twenty accounts plus the
    /// Codex seats ran past the bottom of a laptop screen, and a menu bar
    /// window cannot be moved to reveal what it cut off, so this part scrolls
    /// while the header and footer stay pinned.
    @ViewBuilder
    private var boardContent: some View {
        let exclusions = store.exclusions?.all
        VStack(alignment: .leading, spacing: 12) {
            if store.usages.isEmpty && !store.hasLoaded {
                loadingState
            } else if store.usages.isEmpty {
                emptyState
            } else if exclusions == nil {
                policyUnreadable
                rest(excluding: nil, policy: nil)
            } else {
                if let best = Ranking.recommended(store.usages, now: now, excluding: exclusions) {
                    RecommendedCard(usage: best, now: now,
                                    isCopied: copiedID == best.id,
                                    exclusion: exclusionToggle(for: best.account),
                                    onCopy: { copy(best) },
                                    onExclusion: { setExclusion($0, for: best.account) })
                    rest(excluding: best, policy: exclusions)
                } else {
                    if store.usages.allSatisfy({ $0.failure != nil }) {
                        unreadable
                    } else {
                        allSpent
                    }
                    rest(excluding: nil, policy: exclusions)
                }
            }

            if !codexRows.isEmpty {
                Divider().overlay(Palette.hairline)
                CodexSection(rows: codexRows, now: now)
            }
        }
    }

    /// The tallest the scrolling middle may grow: 70% of the screen's usable
    /// height, so the panel never reaches the Dock and short fleets still fit
    /// without a scroll bar.
    private var maxScrollHeight: CGFloat {
        let screen = NSScreen.main?.visibleFrame.height ?? 800
        return max(240, screen * 0.7)
    }

    /// Codex seats, recomputed from local state on each clock tick.
    ///
    /// Deliberately NOT part of `UsageStore`: that store's refresh spends a
    /// Claude API call per account, and nothing about a Codex seat should ever
    /// be a reason to burn one. Everything here is read from disk — the fleet's
    /// own state dir, its probe cache, and Codex's session files.
    private var codexRows: [CodexUsage] { CodexDiscovery.rows(now: now) }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Fleet")
                .font(.system(size: 16, weight: .bold, design: .rounded))
            Spacer()
            if store.isRefreshing {
                ProgressView().controlSize(.small).scaleEffect(0.7)
            } else if let last = store.lastRefresh {
                Text(Format.since(last, now: now))
                    .font(.system(size: 10))
                    .foregroundStyle(Palette.subtle)
            }
            Button { Task { await store.refresh(force: true) } } label: {
                Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.plain)
            .help("Refresh now. A paused account is left alone. Open its row to check it.")
        }
    }

    /// Surfaces an update without taking over the panel. Clicking hands off to
    /// Sparkle's own dialog, which is where the install is confirmed.
    private func updateBanner(_ version: String) -> some View {
        Button { updates.checkForUpdates() } label: {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.tint(forUsed: 0))
                Text("Version \(version) is available")
                    .font(.system(size: 11, weight: .medium))
                Spacer()
                Text("Update\u{2026}")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.tint(forUsed: 0))
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 10)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Palette.tint(forUsed: 0).opacity(0.12))
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func rest(excluding best: AccountUsage?, policy: Set<String>?) -> some View {
        let sections = Ranking.boardSections(store.usages, now: now, best: best, excluding: policy)
        accountSection(title: best == nil ? "ACCOUNTS" : "THEN", rows: sections.dispatchable)
        accountSection(title: policy == nil ? "NOT DISPATCHABLE" : "EXCLUDED", rows: sections.excluded)
    }

    @ViewBuilder
    private func accountSection(title: String, rows: [Ranking.BoardRow]) -> some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .tracking(0.8)
                    .foregroundStyle(Palette.subtle)

                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.usage.id) { index, row in
                        AccountRow(
                            usage: row.usage,
                            rank: row.rank,
                            allowsLaunchCommand: row.allowsLaunchCommand,
                            now: now,
                            isExpanded: expandedID == row.usage.id,
                            isCopied: copiedID == row.usage.id,
                            exclusion: exclusionToggle(for: row.usage.account),
                            isChecking: store.isRefreshing,
                            onToggle: { toggle(row.usage) },
                            onCopy: { copy(row.usage) },
                            onGrant: { grant(row.usage) },
                            onCheckNow: { checkNow(row.usage) },
                            onExclusion: { setExclusion($0, for: row.usage.account) }
                        )
                        if index < rows.count - 1 {
                            Divider().overlay(Palette.hairline)
                        }
                    }
                }
            }
        }
    }

    /// Drives the countdowns.
    ///
    /// A `Timer.publish` here kept firing while the panel was closed — profiling
    /// an idle app showed `TimerPublisher.fire` invalidating AttributeGraph and
    /// relaying out the whole window once a second, for a board nobody was
    /// looking at. `.task` is cancelled when the view goes away, so the clock
    /// cannot outlive what it is animating.
    ///
    /// The cadence follows the content: every countdown reads in whole minutes
    /// except under a minute, so a second-by-second tick is only worth paying
    /// for when something is actually counting seconds.
    private func runClock() async {
        while !Task.isCancelled {
            now = Date()
            // A hand edit of the policy file shows within one tick.
            store.reloadExclusions()
            try? await Task.sleep(for: .seconds(needsSecondTicks ? 1 : 10))
        }
    }

    /// True when any visible countdown is inside its final minute.
    private var needsSecondTicks: Bool {
        if let last = store.lastRefresh, now.timeIntervalSince(last) < 60 { return true }
        return store.usages.contains { usage in
            [usage.fiveHour, usage.sevenDay].contains { window in
                guard let seconds = window?.secondsUntilReset(now: now) else { return false }
                return seconds < 60
            }
        }
    }

    /// One row open at a time, so the panel cannot grow past the screen and
    /// the comparison stays between the open row and the card above it.
    private func toggle(_ usage: AccountUsage) {
        withAnimation(.smooth(duration: 0.22)) {
            expandedID = expandedID == usage.id ? nil : usage.id
        }
    }

    /// Copies the account's launch command and flags the row for a moment.
    /// The previous confirmation is cancelled so rapid clicks cannot leave a
    /// stale "Copied" on a row you have since moved away from.
    private func copy(_ usage: AccountUsage) {
        AccountActions.copy(AccountActions.launchCommand(for: usage.account))
        copyResetTask?.cancel()
        withAnimation(.smooth(duration: 0.15)) { copiedID = usage.id }
        copyResetTask = Task {
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            withAnimation(.smooth(duration: 0.25)) { copiedID = nil }
        }
    }

    /// Raises the Keychain dialog for one account, because the operator asked.
    private func grant(_ usage: AccountUsage) {
        Task { await store.grantKeychainAccess(usage.account) }
    }

    /// One request for one paused account, because the operator asked.
    private func checkNow(_ usage: AccountUsage) {
        Task { await store.checkNow(usage.account) }
    }

    private func exclusionToggle(for account: Account) -> AccountExclusions.Toggle {
        store.exclusions?.toggle(for: account.label) ?? .unavailable
    }

    /// Excludes or activates an account, then says so above the list. A
    /// refused edit says why, in the same place.
    private func setExclusion(_ change: ExclusionEditor.Change, for account: Account, offerUndo: Bool = true) {
        let name = account.label.uppercased()
        do throws(ExclusionEditor.Failure) {
            try store.setExclusion(change, for: account)
            // The row is about to move to the other section. Closing it first
            // keeps the list from jumping by a whole open row.
            if expandedID == account.id {
                withAnimation(.smooth(duration: 0.22)) { expandedID = nil }
            }
            show(PolicyNotice(
                title: change == .exclude ? "\(name) excluded from dispatch" : "\(name) is active for dispatch",
                detail: nil,
                isError: false,
                undo: offerUndo ? (change.reversed, account) : nil
            ))
        } catch {
            show(PolicyNotice(
                title: "Couldn't \(change == .exclude ? "exclude" : "activate") \(name)",
                detail: error.explanation,
                isError: true,
                undo: nil
            ))
        }
    }

    /// Puts up a notice in place of any earlier one, for long enough to read.
    private func show(_ next: PolicyNotice) {
        noticeTask?.cancel()
        withAnimation(.smooth(duration: 0.2)) { notice = next }
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(next.isError ? 10 : 6))
            guard !Task.isCancelled else { return }
            withAnimation(.smooth(duration: 0.25)) { notice = nil }
        }
    }

    private var allSpent: some View {
        HStack(spacing: 10) {
            Image(systemName: "moon.zzz.fill")
                .font(.system(size: 18))
                .foregroundStyle(Palette.tint(forUsed: 100))
            VStack(alignment: .leading, spacing: 2) {
                Text("Every account is spent").font(.system(size: 13, weight: .semibold))
                if let soonest = soonestReset {
                    Text("First reset in \(Format.countdown(to: soonest, now: now))")
                        .font(.numeric(11, .medium))
                        .foregroundStyle(Palette.subtle)
                }
            }
            Spacer()
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.cardFill))
    }

    private var policyUnreadable: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.shield.fill")
                .font(.system(size: 18))
                .foregroundStyle(Palette.tint(forUsed: 100))
            VStack(alignment: .leading, spacing: 2) {
                Text("Exclusion policy is invalid").font(.system(size: 13, weight: .semibold))
                Text("Dispatch recommendations, launch commands and exclusion edits are disabled until the policy can be read.")
                    .font(.system(size: 10))
                    .foregroundStyle(Palette.subtle)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.cardFill))
    }

    private var soonestReset: Date? {
        store.usages
            .compactMap { Ranking.bindingWindow($0, now: now)?.window.resetsAt }
            .filter { $0 > now }
            .min()
    }

    /// Every read failed. That is not "every account is spent" — the moon
    /// card — and saying so sent people to bed with quota left. When the
    /// usage endpoint throttles all five, the accounts themselves are fine.
    private var unreadable: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 18))
                .foregroundStyle(Palette.tint(forUsed: 92))
            VStack(alignment: .leading, spacing: 2) {
                Text("Couldn't read usage").font(.system(size: 13, weight: .semibold))
                Text(store.usages.allSatisfy({ $0.failure?.retryAt != nil })
                     ? "The usage API is throttling every account. Last readings below, with their age."
                     : "No account answered. Last readings below, with their age.")
                    .font(.system(size: 10))
                    .foregroundStyle(Palette.subtle)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.cardFill))
    }

    private var loadingState: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small).scaleEffect(0.8)
            VStack(alignment: .leading, spacing: 2) {
                Text("Reading accounts\u{2026}").font(.system(size: 12, weight: .medium))
                Text("Checking each config dir's usage.")
                    .font(.system(size: 10))
                    .foregroundStyle(Palette.subtle)
            }
            Spacer()
        }
        .padding(.vertical, 14)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("No accounts found").font(.system(size: 13, weight: .semibold))
            Text("Looking for ~/.claude-account-* and ~/.claude. Sign in with CLAUDE_CONFIG_DIR set, then refresh.")
                .font(.system(size: 11))
                .foregroundStyle(Palette.subtle)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 8)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button { showSettings.toggle() } label: {
                Label("Settings", systemImage: "gearshape")
                    .font(.system(size: 11))
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showSettings, arrowEdge: .bottom) {
                SettingsView(store: store, notifier: notifier, updates: updates)
            }

            Spacer()

            Button("Quit") { NSApplication.shared.terminate(nil) }
                .buttonStyle(.plain)
                .font(.system(size: 11))
                .foregroundStyle(Palette.subtle)
        }
    }
}

/// What the last exclusion edit did. The row itself moves to the other
/// section, often out of view, so the result is said above the list.
struct PolicyNotice {
    let title: String
    let detail: String?
    let isError: Bool
    /// The edit that reverses this one, offered as Undo.
    let undo: (change: ExclusionEditor.Change, account: Account)?
}

struct PolicyNoticeBanner: View {
    let notice: PolicyNotice
    let onUndo: () -> Void

    var body: some View {
        let tint = Palette.tint(forUsed: notice.isError ? 92 : 0)
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: notice.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(notice.title)
                    .font(.system(size: 11, weight: .semibold))
                if let detail = notice.detail {
                    Text(detail)
                        .font(.system(size: 10))
                        .foregroundStyle(Palette.subtle)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            if notice.undo != nil {
                Button("Undo", action: onUndo)
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tint)
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous).fill(tint.opacity(0.12))
        )
    }
}

/// Interval and alert preferences.
struct SettingsView: View {
    @Bindable var store: UsageStore
    let notifier: Notifier
    let updates: UpdateController
    @State private var alertsOn: Bool
    @State private var autoUpdate: Bool

    init(store: UsageStore, notifier: Notifier, updates: UpdateController) {
        self.store = store
        self.notifier = notifier
        self.updates = updates
        _alertsOn = State(initialValue: notifier.isEnabled)
        _autoUpdate = State(initialValue: updates.automaticallyChecks)
    }

    private let intervals: [(String, TimeInterval)] = [
        ("30s", 30), ("1 min", 60), ("2 min", 120), ("5 min", 300), ("15 min", 900),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Settings").font(.system(size: 13, weight: .bold, design: .rounded))

            VStack(alignment: .leading, spacing: 5) {
                Text("Refresh every").font(.system(size: 11, weight: .medium))
                Picker("", selection: $store.refreshInterval) {
                    ForEach(intervals, id: \.1) { Text($0.0).tag($0.1) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            Toggle("Alert when an account frees up", isOn: $alertsOn)
                .font(.system(size: 11))
                .toggleStyle(.switch)
                .controlSize(.small)
                .onChange(of: alertsOn) { _, on in
                    notifier.isEnabled = on
                    if on { notifier.requestAuthorization() }
                }

            Divider().overlay(Palette.hairline)

            Toggle("Check for updates automatically", isOn: $autoUpdate)
                .font(.system(size: 11))
                .toggleStyle(.switch)
                .controlSize(.small)
                .onChange(of: autoUpdate) { _, on in updates.automaticallyChecks = on }

            HStack(spacing: 8) {
                Text("Version \(updates.currentVersion)")
                    .font(.numeric(10, .medium))
                    .foregroundStyle(Palette.subtle)
                Spacer()
                Button("Check now") { updates.checkForUpdates() }
                    .font(.system(size: 11))
                    .buttonStyle(.plain)
                    .foregroundStyle(Palette.tint(forUsed: 0))
            }

            Text("Board is exported to ~/.cache/claude-fleet-bar/usage.json for scripting.")
                .font(.system(size: 9))
                .foregroundStyle(Palette.subtle)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 290)
    }
}
