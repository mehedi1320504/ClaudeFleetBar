import SwiftUI

/// Interval and alert preferences, wired to the app's services.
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

    var body: some View {
        SettingsForm(
            refreshInterval: $store.refreshInterval,
            alertsOn: $alertsOn,
            autoUpdate: $autoUpdate,
            version: updates.currentVersion,
            onCheckForUpdates: { updates.checkForUpdates() }
        )
        .onChange(of: alertsOn) { _, on in
            notifier.isEnabled = on
            if on { notifier.requestAuthorization() }
        }
        .onChange(of: autoUpdate) { _, on in updates.automaticallyChecks = on }
    }
}

/// The settings popover's layout, with nothing behind it but bindings. It is
/// separate so it can be drawn offscreen and looked at: building the real
/// `UpdateController` starts Sparkle, which a test process must not do.
struct SettingsForm: View {
    @Binding var refreshInterval: TimeInterval
    @Binding var alertsOn: Bool
    @Binding var autoUpdate: Bool
    let version: String
    let onCheckForUpdates: () -> Void

    static let width: CGFloat = 290
    static let padding: CGFloat = 14

    static let intervals: [(String, TimeInterval)] = [
        ("30s", 30), ("1 min", 60), ("2 min", 120), ("5 min", 300), ("15 min", 900),
    ]

    var body: some View {
        rows
            .padding(Self.padding)
            .frame(width: Self.width)
    }

    /// Everything inside the padding. A test lays this out at the popover's
    /// inner width to check that nothing in it is wider.
    ///
    /// Every row puts its label on the leading edge and its control on the
    /// trailing edge, so the controls line up in one column. The refresh
    /// interval is a menu, not a five-segment control. On macOS 27 that
    /// control was wider than the popover, so the popover centred the
    /// overflow and cut off both sides of everything (2026-12-02). A menu
    /// stays narrow at any control size.
    var rows: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Settings").font(.system(size: 13, weight: .bold, design: .rounded))

            row("Refresh every") {
                Picker("Refresh every", selection: $refreshInterval) {
                    ForEach(Self.intervals, id: \.1) { Text($0.0).tag($0.1) }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
            }

            row("Alert when an account frees up") {
                Toggle("Alert when an account frees up", isOn: $alertsOn)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }

            Divider().overlay(Palette.hairline)

            row("Check for updates automatically") {
                Toggle("Check for updates automatically", isOn: $autoUpdate)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }

            HStack(spacing: 8) {
                Text("Version \(version)")
                    .font(.numeric(10, .medium))
                    .foregroundStyle(Palette.subtle)
                Spacer(minLength: 8)
                Button("Check now", action: onCheckForUpdates)
                    .font(.system(size: 11))
                    .buttonStyle(.plain)
                    .foregroundStyle(Palette.tint(forUsed: 0))
            }

            Text("Board is exported to ~/.cache/claude-fleet-bar/usage.json for scripting.")
                .font(.system(size: 9))
                .foregroundStyle(Palette.subtle)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// One setting: its label on the leading edge, its control on the
    /// trailing edge. A label too long for the row wraps rather than pushing
    /// the control out of the popover.
    private func row<Control: View>(_ label: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 11))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            control()
        }
    }
}
