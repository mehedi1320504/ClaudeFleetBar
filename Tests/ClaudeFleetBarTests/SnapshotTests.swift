import AppKit
import SwiftUI
import Testing
@testable import ClaudeFleetBar

/// Draws the panel's views offscreen, so a layout can be looked at, and
/// checked, before it ships. A menu bar popover cannot be screenshotted from
/// a script. On macOS 27 the settings popover was clipped on both sides
/// (2026-12-02) while every logic test passed.
///
/// Opt-in, because it needs a window server:
///   FLEETBAR_SNAPSHOTS=<dir> swift test --filter SnapshotTests
/// PNGs land in <dir>.
private let snapshotDir = ProcessInfo.processInfo.environment["FLEETBAR_SNAPSHOTS"]

@MainActor
@Suite("Snapshots", .enabled(if: snapshotDir != nil))
struct SnapshotTests {
    private var dir: URL { URL(fileURLWithPath: snapshotDir ?? NSTemporaryDirectory()) }

    private func settings() -> SettingsForm {
        SettingsForm(refreshInterval: .constant(900), alertsOn: .constant(true),
                     autoUpdate: .constant(true), version: "1.1.6", onCheckForUpdates: {})
    }

    /// The bug itself: a control wider than the popover pushed the whole form
    /// out of its fixed frame, which the popover then clipped on both sides.
    @Test("nothing in the settings popover is wider than the popover")
    func settingsFit() {
        let inner = SettingsForm.width - 2 * SettingsForm.padding
        let measured = Measured()
        let probe = settings().rows
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { measured.width = $0 }
            .frame(width: inner)
        settle(NSHostingView(rootView: probe), width: inner)
        #expect(measured.width > 0)
        #expect(measured.width <= inner)
    }

    @Test("settings popover, dark and light")
    func settingsPictures() throws {
        // A wider canvas than the popover, with the popover's edge outlined,
        // so anything that spills out of it shows instead of being cut off.
        let framed = settings()
            .overlay(Rectangle().stroke(Color.red.opacity(0.6), lineWidth: 1))
            .frame(width: SettingsForm.width + 120)
        try write(framed, width: SettingsForm.width + 120, scheme: .dark, as: "settings-dark.png")
        try write(framed, width: SettingsForm.width + 120, scheme: .light, as: "settings-light.png")
    }

    /// The row v1.1.6 added: an account paused after three 429s.
    @Test("a paused account's row, open and closed")
    func pausedRow() throws {
        let now = Date()
        let account = Account(configDir: "/tmp/.claude-account-e", label: "e",
                              email: "e@example.com", displayName: nil)
        let usage = AccountUsage(
            account: account,
            fiveHour: UsageWindow(utilization: 4, resetsAt: now.addingTimeInterval(-86_400)),
            sevenDay: UsageWindow(utilization: 78, resetsAt: now.addingTimeInterval(-43_200)),
            origin: .stale(fetchedAt: now.addingTimeInterval(-8 * 86_400)),
            failure: .paused(retryAt: now.addingTimeInterval(5 * 3600 + 12 * 60)),
            plan: "team"
        )
        for open in [true, false] {
            let row = AccountRow(usage: usage, rank: nil, allowsLaunchCommand: true, now: now,
                                 isExpanded: open, isCopied: false, exclusion: .activate,
                                 isChecking: false, isBusy: false, onToggle: {}, onCopy: {},
                                 onGrant: {}, onCheckNow: {}, onExclusion: { _ in })
                .padding(14)
            try write(row, width: 380, scheme: .dark, as: "paused-row-\(open ? "open" : "closed").png")
        }
    }

    /// Every account offers "Check now", not just a paused one: the top card,
    /// an open live row, an open excluded row, and one mid-check.
    @Test("check now on a live account, the top card and an excluded row")
    func checkNowEverywhere() throws {
        let now = Date()
        let account = Account(configDir: "/tmp/.claude-account-f", label: "f",
                              email: "mehran.siddique@example-foundation.com", displayName: nil)
        let usage = AccountUsage(
            account: account,
            fiveHour: UsageWindow(utilization: 22, resetsAt: now.addingTimeInterval(6300)),
            sevenDay: UsageWindow(utilization: 36, resetsAt: now.addingTimeInterval(5 * 86_400)),
            origin: .live, failure: nil, plan: "team"
        )
        let card = RecommendedCard(usage: usage, now: now, isCopied: false, exclusion: .exclude,
                                   isChecking: false, isBusy: false, onCopy: {}, onCheckNow: {},
                                   onExclusion: { _ in })
            .padding(14)
        try write(card, width: 380, scheme: .dark, as: "check-now-card.png")
        try write(card, width: 380, scheme: .light, as: "check-now-card-light.png")

        let cases: [(String, AccountExclusions.Toggle, Bool, Bool)] = [
            ("live", .exclude, false, false),
            ("excluded", .activate, false, false),
            ("checking", .exclude, true, true),
            ("busy", .exclude, false, true),
        ]
        for (name, exclusion, checking, busy) in cases {
            let row = AccountRow(usage: usage, rank: 2, allowsLaunchCommand: exclusion == .exclude,
                                 now: now, isExpanded: true, isCopied: false, exclusion: exclusion,
                                 isChecking: checking, isBusy: busy, onToggle: {}, onCopy: {},
                                 onGrant: {}, onCheckNow: {}, onExclusion: { _ in })
                .padding(14)
            try write(row, width: 380, scheme: .dark, as: "check-now-row-\(name).png")
        }
    }

    // MARK: - Drawing

    @MainActor private final class Measured { var width: CGFloat = 0 }

    /// Puts a hosting view in an offscreen window and lets SwiftUI lay it out.
    @discardableResult
    private func settle<V: View>(_ host: NSHostingView<V>, width: CGFloat, height: CGFloat? = nil) -> NSWindow {
        _ = NSApplication.shared
        let size = NSSize(width: width, height: height ?? max(host.fittingSize.height, 1))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        host.layoutSubtreeIfNeeded()
        return window
    }

    private func write<V: View>(_ view: V, width: CGFloat, scheme: ColorScheme, as name: String) throws {
        let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let root = view
            .frame(width: width, alignment: .center)
            .fixedSize(horizontal: false, vertical: true)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, scheme)
        let host = NSHostingView(rootView: root)
        host.appearance = appearance
        let window = settle(host, width: width)
        window.appearance = appearance
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try png.write(to: dir.appendingPathComponent(name))
    }
}
