import SwiftUI

/// The detail treatment: who the account is, how much room it has, and both
/// windows as rings with their countdown and wall-clock reset.
///
/// Shared by the recommended card and by an expanded row, so the two cannot
/// drift apart — clicking a row shows exactly what the top card shows.
struct AccountDetail: View {
    let usage: AccountUsage
    let now: Date
    /// Present only where a row can act on a locked keychain item — the
    /// recommended card never shows one, since a locked row is never recommended.
    var onGrant: (() -> Void)? = nil
    /// A paused row's one deliberate request, drawn here under the reason it
    /// is paused. Rows only, like `onGrant`. Every other account offers the
    /// same action beside its launch command instead.
    var onCheckNow: (() -> Void)? = nil
    /// True while this account's own "Check now" read is in flight.
    var isChecking = false
    /// True while any read is in flight. The store runs one at a time, so a
    /// click then would be dropped. The button waits instead.
    var isBusy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 14) {
                Text(usage.account.label.uppercased())
                    .font(.system(size: 34, weight: .heavy, design: .rounded))
                    .frame(minWidth: 44, alignment: .leading)

                VStack(alignment: .leading, spacing: 2) {
                    Text(headroomLabel)
                        .font(.numeric(14, .semibold))
                    if let email = usage.account.email {
                        Text(email)
                            .font(.system(size: 10))
                            .foregroundStyle(Palette.subtle)
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
                Spacer()
            }

            HStack(spacing: 18) {
                WindowGauge(title: "5-hour", window: usage.fiveHour, now: now)
                Divider().frame(height: 44)
                WindowGauge(title: "Weekly", window: usage.sevenDay, now: now)
            }

            if let failure = usage.failure, let remedy = usage.remedy {
                VStack(alignment: .leading, spacing: 2) {
                    Text(remedy)
                        .font(.system(size: 10))
                        .foregroundStyle(Palette.tint(forUsed: 92))
                        .fixedSize(horizontal: false, vertical: true)
                    if let retryAt = failure.retryAt {
                        Text(retryLine(retryAt, paused: failure.isPaused))
                            .font(.numeric(10, .medium))
                            .foregroundStyle(Palette.subtle)
                    }
                    if failure.needsGrant, let onGrant {
                        GrantAccessButton(action: onGrant)
                            .padding(.top, 4)
                    }
                    if failure.isPaused, let onCheckNow {
                        CheckNowButton(isChecking: isChecking, isBusy: isBusy, action: onCheckNow)
                            .padding(.top, 4)
                    }
                }
            }
        }
    }

    /// When this app will ask again. A paused account is not "retrying":
    /// it gets one quiet check, hours apart.
    private func retryLine(_ retryAt: Date, paused: Bool) -> String {
        guard retryAt > now else {
            return paused ? "Checks again on the next refresh" : "Retrying on the next refresh"
        }
        let wait = Format.countdown(to: retryAt, now: now)
        return paused ? "Next check in \(wait)" : "Retrying in \(wait)"
    }

    /// "0% headroom" was what a failed read used to say — a lie with a
    /// number in it. No reading is no reading.
    private var headroomLabel: String {
        guard let headroom = Ranking.headroom(usage, now: now) else { return "no reading" }
        return "\(Int(headroom.rounded()))% headroom"
    }
}

/// The headline card: the account to reach for right now.
struct RecommendedCard: View {
    let usage: AccountUsage
    let now: Date
    let isCopied: Bool
    let exclusion: AccountExclusions.Toggle
    let isChecking: Bool
    let isBusy: Bool
    let onCopy: () -> Void
    let onCheckNow: () -> Void
    let onExclusion: (ExclusionEditor.Change) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("RUN NEXT")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .tracking(0.9)
                    .foregroundStyle(Palette.tint(forUsed: 100 - (Ranking.headroom(usage) ?? 0)))
                Spacer()
                OriginBadge(usage: usage, now: now)
            }

            AccountDetail(usage: usage, now: now)

            HStack(spacing: 6) {
                CopyCommandButton(account: usage.account, isCopied: isCopied, action: onCopy)
                CheckNowButton(style: .compact, isChecking: isChecking, isBusy: isBusy, action: onCheckNow)
                if exclusion == .exclude {
                    ExclusionButton(change: .exclude) { onExclusion(.exclude) }
                }
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Palette.hairline, lineWidth: 1)
        )
        .accountContextMenu(usage.account, exclusion: exclusion, onExclusion: onExclusion)
    }
}

/// One window: ring, label, and when it rolls over.
struct WindowGauge: View {
    let title: String
    let window: UsageWindow?
    let now: Date

    var body: some View {
        HStack(spacing: 9) {
            UsageRing(used: window?.utilization ?? 0, size: 44, lineWidth: 5)
                .opacity(window == nil || window?.hasRolledOver(now: now) == true ? 0.35 : 1)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Palette.subtle)
                if let resets = window?.resetsAt {
                    Text(Format.resetCountdown(to: resets, now: now))
                        .font(.numeric(12, .semibold))
                    Text(Format.clock(resets))
                        .font(.system(size: 9))
                        .foregroundStyle(Palette.subtle)
                } else {
                    Text("—").font(.numeric(12, .semibold)).foregroundStyle(Palette.subtle)
                }
            }
        }
    }
}

/// A row in the ranked list. Collapsed it is a compact meter; clicking it
/// expands into the same detail the top card shows.
struct AccountRow: View {
    let usage: AccountUsage
    let rank: Int?
    let allowsLaunchCommand: Bool
    let now: Date
    let isExpanded: Bool
    let isCopied: Bool
    let exclusion: AccountExclusions.Toggle
    /// This account's own "Check now" read is in flight.
    let isChecking: Bool
    /// Some read is in flight, so a click would be dropped.
    let isBusy: Bool
    let onToggle: () -> Void
    let onCopy: () -> Void
    let onGrant: () -> Void
    let onCheckNow: () -> Void
    let onExclusion: (ExclusionEditor.Change) -> Void

    @State private var isHovering = false

    private var headroom: Double? { Ranking.headroom(usage, now: now) }
    private var used: Double { 100 - (headroom ?? 100) }

    /// The collapsed row used to render a 16-hour-old cached figure exactly
    /// like a live one; the badge that said otherwise only appeared once the
    /// row was expanded. Now the caption under the percentage carries it.
    private var caption: String {
        guard let origin = usage.origin, let fetchedAt = origin.fetchedAt else { return "free" }
        return "\(Format.countdown(to: now, now: fetchedAt)) old"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // contentShape must be applied to the LABEL, not to the Button.
            // Outside it, the button's hit area is still just its drawn glyphs,
            // so every Spacer and inter-element gap stays dead and only the
            // chevron responds.
            Button(action: onToggle) {
                collapsedRow
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isHovering = $0 }

            if isExpanded {
                VStack(alignment: .leading, spacing: 12) {
                    AccountDetail(usage: usage, now: now, onGrant: onGrant,
                                  onCheckNow: onCheckNow, isChecking: isChecking, isBusy: isBusy)
                    actions
                }
                .padding(.top, 10)
                .padding(.bottom, 4)
                .padding(.leading, 4)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 4)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(isExpanded ? 0.05 : (isHovering ? 0.06 : 0)))
        )
        .accountContextMenu(usage.account, allowsLaunchCommand: allowsLaunchCommand,
                            exclusion: exclusion, onExclusion: onExclusion)
        .help(tooltip)
    }

    /// What the open row offers. An excluded row has no launch command, so
    /// its Activate button takes what width Check now leaves.
    @ViewBuilder
    private var actions: some View {
        switch exclusion {
        case .exclude:
            HStack(spacing: 6) {
                if allowsLaunchCommand {
                    CopyCommandButton(account: usage.account, isCopied: isCopied, action: onCopy)
                }
                checkNow
                ExclusionButton(change: .exclude) { onExclusion(.exclude) }
            }
        case .activate:
            HStack(spacing: 6) {
                ExclusionButton(change: .activate) { onExclusion(.activate) }
                checkNow
            }
        case .locked(let lock):
            VStack(alignment: .leading, spacing: 8) {
                ExclusionLockNote(lock: lock)
                checkNow
            }
        case .unavailable:
            HStack(spacing: 6) {
                if allowsLaunchCommand {
                    CopyCommandButton(account: usage.account, isCopied: isCopied, action: onCopy)
                }
                checkNow
            }
        }
    }

    /// Every account can be read on demand. A paused one already shows the
    /// full-width button under the reason it is paused, so it gets no second.
    @ViewBuilder
    private var checkNow: some View {
        if usage.failure?.isPaused != true {
            CheckNowButton(style: .compact, isChecking: isChecking, isBusy: isBusy, action: onCheckNow)
        }
    }

    private var collapsedRow: some View {
        HStack(spacing: 10) {
            Text(rank.map(String.init) ?? "—")
                .font(.numeric(10, .medium))
                .foregroundStyle(Palette.subtle)
                .lineLimit(1)
                .fixedSize()
                .frame(width: 14, alignment: .trailing)

            Text(usage.account.label.uppercased())
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .frame(width: 26, alignment: .leading)

            // The meters would only repeat what the detail says, so they give
            // way to it rather than stacking two readings of the same number.
            if !isExpanded {
                VStack(alignment: .leading, spacing: 4) {
                    meter(label: "5h", window: usage.fiveHour)
                    meter(label: "7d", window: usage.sevenDay)
                }
            } else {
                OriginBadge(usage: usage, now: now)
            }

            Spacer(minLength: 6)

            trailing
        }
        .padding(.vertical, 7)
    }

    @ViewBuilder
    private var trailing: some View {
        HStack(spacing: 6) {
            VStack(alignment: .trailing, spacing: 2) {
                if let headroom {
                    Text("\(Int(headroom.rounded()))%")
                        .font(.numeric(13, .bold))
                        .foregroundStyle(Palette.tint(forUsed: used))
                    Text(caption)
                        .font(.system(size: 9))
                        .foregroundStyle(usage.origin?.isLive == true ? Palette.subtle : Palette.tint(forUsed: 92))
                } else if let failure = usage.failure {
                    Text(failure.summary)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Palette.tint(forUsed: 100))
                        .multilineTextAlignment(.trailing)
                } else {
                    Text("no reading")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Palette.subtle)
                }
            }
            .frame(width: 62, alignment: .trailing)

            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(Palette.subtle)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .opacity(isHovering || isExpanded ? 1 : 0.35)
                .frame(width: 10)
        }
    }

    @ViewBuilder
    private func meter(label: String, window: UsageWindow?) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(Palette.subtle)
                .frame(width: 15, alignment: .leading)
            UsageBar(used: window?.utilization ?? 0)
                .opacity(window == nil ? 0.3 : 1)
            Text(window?.resetsAt.map { Format.resetCountdown(to: $0, now: now) } ?? "—")
                .font(.numeric(9, .medium))
                .foregroundStyle(Palette.subtle)
                .frame(width: 42, alignment: .trailing)
        }
    }

    private var tooltip: String {
        var lines = [usage.account.email ?? usage.account.configDir]
        if let f = usage.fiveHour { lines.append("5-hour: \(Format.percent(f.utilization)) used") }
        if let s = usage.sevenDay { lines.append("Weekly: \(Format.percent(s.utilization)) used") }
        switch usage.origin {
        case .stale(let at): lines.append("Last live reading \(Format.countdown(to: now, now: at)) ago")
        case .cache(let at): lines.append("From the CLI's cache, \(Format.countdown(to: now, now: at)) old")
        case .live, nil: break
        }
        if let remedy = usage.remedy { lines.append(remedy) }
        lines.append(isExpanded ? "Click to collapse" : "Click for detail")
        return lines.joined(separator: "\n")
    }
}

/// Copies the command that runs Claude Code under this account.
struct CopyCommandButton: View {
    let account: Account
    let isCopied: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 10, weight: .semibold))
                // The top card's padding leaves less room than a row, and with
                // Check now beside it the full label wrapped onto two lines.
                Group {
                    if isCopied {
                        Text("Copied")
                    } else {
                        ViewThatFits(in: .horizontal) {
                            Text("Copy launch command")
                            Text("Copy command")
                        }
                    }
                }
                .font(.system(size: 10, weight: .medium))
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(isCopied ? Palette.tint(forUsed: 0) : Palette.subtle)
            .padding(.vertical, 6)
            .padding(.horizontal, 9)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(isHovering ? 0.09 : 0.05))
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(AccountActions.launchCommand(for: account))
    }
}

/// Takes the account out of dispatch or puts it back, by editing the policy
/// file that claude-fleet reads on every dispatch. The notice it raises
/// offers Undo.
struct ExclusionButton: View {
    let change: ExclusionEditor.Change
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: change == .exclude ? "minus.circle" : "plus.circle")
                    .font(.system(size: 10, weight: .semibold))
                Text(change == .exclude ? "Exclude" : "Activate for dispatch")
                    .font(.system(size: 10, weight: .medium))
                if change == .activate { Spacer(minLength: 0) }
            }
            .foregroundStyle(change == .activate ? Palette.tint(forUsed: 0) : Palette.subtle)
            .padding(.vertical, 6)
            .padding(.horizontal, 9)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous).fill(fill)
            )
        }
        .buttonStyle(.plain)
        // Beside the launch command, Exclude keeps its own width. Activate
        // stands alone and fills the row.
        .fixedSize(horizontal: change == .exclude, vertical: false)
        .onHover { isHovering = $0 }
        .help(change == .exclude
              ? "Stop recommending this account and stop claude-fleet dispatching to it. Adds it to ~/.config/claude-fleet/exclude-accounts."
              : "Recommend this account again and let claude-fleet dispatch to it. Removes it from ~/.config/claude-fleet/exclude-accounts.")
    }

    private var fill: Color {
        change == .activate
            ? Palette.tint(forUsed: 0).opacity(isHovering ? 0.18 : 0.12)
            : Color.primary.opacity(isHovering ? 0.09 : 0.05)
    }
}

/// Why an excluded row has no Activate button.
struct ExclusionLockNote: View {
    let lock: AccountExclusions.Lock

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "lock.fill")
                .font(.system(size: 9, weight: .semibold))
            Text(lock.explanation)
                .font(.system(size: 10))
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Palette.subtle)
    }
}

/// The one Keychain dialog this app ever raises, and only when clicked.
/// "Always Allow" in that dialog puts the app on the item for good.
struct GrantAccessButton: View {
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "lock.open")
                    .font(.system(size: 10, weight: .semibold))
                Text("Grant Keychain access\u{2026}")
                    .font(.system(size: 10, weight: .medium))
                Spacer(minLength: 0)
            }
            .foregroundStyle(Palette.tint(forUsed: 0))
            .padding(.vertical, 6)
            .padding(.horizontal, 9)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Palette.tint(forUsed: 0).opacity(isHovering ? 0.18 : 0.12))
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help("Opens the macOS Keychain prompt once. Enter your login password and choose Always Allow.")
    }
}

/// Reads one account's usage now, because the operator asked.
///
/// On a paused account it is the row's main action, full width and tinted:
/// everything else leaves a paused account alone, the refresh button
/// included. On every other account it is a plain secondary action beside
/// the launch command.
struct CheckNowButton: View {
    enum Style { case prominent, compact }

    var style: Style = .prominent
    /// This account's own read is in flight.
    let isChecking: Bool
    /// Some read is in flight. The store runs one at a time and would drop
    /// the click, so the button waits instead.
    let isBusy: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 10, weight: .semibold))
                Text(isChecking ? "Checking\u{2026}" : "Check now")
                    .font(.system(size: 10, weight: .medium))
                if style == .prominent { Spacer(minLength: 0) }
            }
            .foregroundStyle(style == .prominent ? Palette.tint(forUsed: 0) : Palette.subtle)
            .padding(.vertical, 6)
            .padding(.horizontal, 9)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous).fill(fill)
            )
        }
        .buttonStyle(.plain)
        // Beside the launch command it keeps its own width, like Exclude.
        .fixedSize(horizontal: style == .compact, vertical: false)
        .disabled(isBusy)
        .onHover { isHovering = $0 }
        .help(style == .prominent
              ? "Asks the usage API once, for this account only. If it is still throttled, the account stays paused."
              : "Reads this account's usage now, with one request to the usage API for this account only. A throttled answer counts toward its backoff, like a scheduled read.")
    }

    private var fill: Color {
        let lit = isHovering && !isBusy
        return style == .prominent
            ? Palette.tint(forUsed: 0).opacity(lit ? 0.18 : 0.12)
            : Color.primary.opacity(lit ? 0.09 : 0.05)
    }
}

/// Says plainly whether a row is live or a stale cached read.
struct OriginBadge: View {
    let usage: AccountUsage
    let now: Date

    var body: some View {
        switch usage.origin {
        case .live:
            Label("live", systemImage: "dot.radiowaves.left.and.right")
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(Palette.subtle)
        case .stale(let fetchedAt):
            Label("last live read \(Format.countdown(to: now, now: fetchedAt)) ago",
                  systemImage: "clock.arrow.circlepath")
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(Palette.tint(forUsed: 92))
        case .cache(let fetchedAt):
            Label("CLI cache, \(Format.countdown(to: now, now: fetchedAt)) old",
                  systemImage: "clock.badge.exclamationmark")
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(Palette.tint(forUsed: 92))
        case nil:
            EmptyView()
        }
    }
}

/// Right-click actions shared by the card and the rows.
private struct AccountContextMenu: ViewModifier {
    let account: Account
    let allowsLaunchCommand: Bool
    let exclusion: AccountExclusions.Toggle
    let onExclusion: (ExclusionEditor.Change) -> Void

    func body(content: Content) -> some View {
        content.contextMenu {
            if allowsLaunchCommand {
                Button("Copy launch command") {
                    AccountActions.copy(AccountActions.launchCommand(for: account))
                }
            }
            Button("Copy config dir path") {
                AccountActions.copy(account.configDir)
            }
            Divider()
            Button("Reveal config dir in Finder") {
                AccountActions.revealConfigDir(account)
            }
            switch exclusion {
            case .exclude:
                Divider()
                Button("Exclude from dispatch") { onExclusion(.exclude) }
            case .activate:
                Divider()
                Button("Activate for dispatch") { onExclusion(.activate) }
            case .locked(let lock):
                Divider()
                Button("Activate for dispatch") {}.disabled(true)
                Text(lock.summary)
            case .unavailable:
                EmptyView()
            }
        }
    }
}

extension View {
    func accountContextMenu(
        _ account: Account,
        allowsLaunchCommand: Bool = true,
        exclusion: AccountExclusions.Toggle,
        onExclusion: @escaping (ExclusionEditor.Change) -> Void
    ) -> some View {
        modifier(AccountContextMenu(account: account, allowsLaunchCommand: allowsLaunchCommand,
                                    exclusion: exclusion, onExclusion: onExclusion))
    }
}
