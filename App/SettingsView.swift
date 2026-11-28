import SwiftUI
import UserNotifications
import CloudflareKit

struct SettingsView: View {
    let state: AppState

    var body: some View {
        TabView {
            GeneralTab(state: state).tabItem { Label("General", systemImage: "gearshape") }
            ResourcesTab(state: state).tabItem { Label("Resources", systemImage: "square.grid.2x2") }
            AlertsTab(state: state).tabItem { Label("Alerts", systemImage: "bell") }
            PricingTab(state: state).tabItem { Label("Pricing", systemImage: "dollarsign.circle") }
            DataTab(state: state).tabItem { Label("Data", systemImage: "externaldrive") }
        }
        .frame(width: 520, height: 430)
        .padding(12)
    }
}

/// Binding into AppState.settings that routes every write through validation and persistence.
@MainActor
private func bind<T>(_ state: AppState, _ keyPath: WritableKeyPath<AppSettings, T>) -> Binding<T> {
    Binding(get: { state.settings[keyPath: keyPath] }, set: { value in state.update { $0[keyPath: keyPath] = value } })
}

private struct GeneralTab: View {
    let state: AppState
    var body: some View {
        Form {
            Picker("Menu bar text", selection: bind(state, \.titleFormat)) {
                ForEach(TitleFormat.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            Stepper(value: bind(state, \.refreshSeconds), in: 2...300, step: 1) {
                Text("Check for new data every \(state.settings.refreshSeconds) s")
            }
            Stepper(value: bind(state, \.staleAfterMinutes), in: 5...1440, step: 5) {
                Text("Mark data stale after \(state.settings.staleAfterMinutes) min")
            }
            Toggle("Launch at login", isOn: Binding(
                get: { state.loginItemState == .enabled || state.loginItemState == .needsApproval },
                set: { state.setLaunchAtLogin($0) }))
            switch state.loginItemState {
            case .needsApproval:
                Text("Approve “Cloudflare Status Bar” in System Settings → General → Login Items.")
                    .font(.caption).foregroundStyle(.orange)
            case .unavailable:
                Text("Launch at login isn't available for this build. Install the app in /Applications.")
                    .font(.caption).foregroundStyle(.secondary)
            default: EmptyView()
            }
            if let error = state.loginItemError { Text(error).font(.caption).foregroundStyle(.red) }
            Text("Data is collected by the cfsync launchd agent; these settings only control how this app reads it.")
                .font(.caption).foregroundStyle(.secondary)
            LabeledContent("Version") {
                Text(AppVersion.display(
                    short: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                    build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String))
                    .textSelection(.enabled)
            }
        }
        .formStyle(.grouped)
    }
}

private struct ResourcesTab: View {
    let state: AppState
    var body: some View {
        Form {
            Section("Show in the popover") {
                ForEach(DashboardSection.allCases, id: \.self) { section in
                    Toggle(section.title, isOn: Binding(
                        get: { state.settings.shows(section) },
                        set: { on in state.update { if on { $0.visibleSections.insert(section) } else { $0.visibleSections.remove(section) } } }))
                }
            }
            Text("Hiding a section only affects the popover. Alerts still watch it.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }
}

private struct AlertsTab: View {
    let state: AppState
    var body: some View {
        Form {
            Toggle("Enable alerts", isOn: bind(state, \.alerts.enabled))
            Group {
                Toggle("Tunnel down or degraded", isOn: bind(state, \.alerts.tunnelDown))
                Toggle("Pages deployment failed", isOn: bind(state, \.alerts.pagesFailure))
                Toggle("Data stale (cron or token problem)", isOn: bind(state, \.alerts.staleData))
                Toggle("Notify when a problem is resolved", isOn: bind(state, \.alerts.notifyOnRecovery))
                Toggle("Error-rate spike", isOn: bind(state, \.alerts.errorRate))
                if state.settings.alerts.errorRate {
                    HStack {
                        Text("  5xx rate above")
                        TextField("", value: bind(state, \.alerts.errorRatePercent), format: .number).frame(width: 60)
                        Text("% when at least")
                        TextField("", value: bind(state, \.alerts.errorRateMinRequests), format: .number).frame(width: 70)
                        Text("requests / 24h")
                    }.font(.callout)
                }
                OptionalNumber(
                    title: "Requests per 24h above",
                    value: Binding(get: { state.settings.alerts.requestsPer24hLimit.map(Double.init) },
                                   set: { v in state.update { $0.alerts.requestsPer24hLimit = v.map { Int($0) } } }),
                    fallback: 1_000_000)
                Toggle("Workers AI free allowance (neurons / day)", isOn: bind(state, \.alerts.workersAI))
                if state.settings.alerts.workersAI {
                    HStack {
                        Text("  Daily allowance")
                        TextField("", value: bind(state, \.alerts.workersAIDailyLimit), format: .number)
                            .frame(width: 80).multilineTextAlignment(.trailing)
                        Text("neurons (resets 00:00 UTC)")
                    }.font(.callout)
                    OptionalNumber(title: "  Warn at (% of allowance)", value: bind(state, \.alerts.workersAIWarnPercent), fallback: 80)
                    Toggle("  Warn early when the pace will hit the limit", isOn: bind(state, \.alerts.workersAIPaceAlert))
                }
                OptionalNumber(title: "Estimated month spend above ($)", value: bind(state, \.alerts.monthlySpendLimit), fallback: 10)
            }
            .disabled(!state.settings.alerts.enabled)

            Section("Notifications") {
                HStack {
                    Text(permissionText).font(.callout).foregroundStyle(state.notificationStatus == .denied ? .red : .secondary)
                    Spacer()
                    Button("Send test notification") { Task { await state.sendTestNotification() } }
                }
                if state.notificationStatus == .denied {
                    Text("Allow notifications for this app in System Settings → Notifications.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var permissionText: String {
        switch state.notificationStatus {
        case .authorized, .provisional, .ephemeral: "Notifications allowed"
        case .denied: "Notifications denied"
        default: "Permission not requested yet"
        }
    }
}

/// A "limit" that can be switched off (nil): a toggle plus a number field.
private struct OptionalNumber: View {
    let title: String
    @Binding var value: Double?
    let fallback: Double

    var body: some View {
        HStack {
            Toggle(title, isOn: Binding(get: { value != nil }, set: { value = $0 ? fallback : nil }))
            if let current = value {
                TextField("", value: Binding(get: { current }, set: { value = $0 }), format: .number)
                    .frame(width: 100).multilineTextAlignment(.trailing)
            }
        }
    }
}

private struct PricingTab: View {
    let state: AppState
    var body: some View {
        Form {
            Section("R2 list prices used for the cost estimate") {
                price("Free storage (GB)", \.prices.r2FreeStorageGB)
                price("Storage ($ / GB-month)", \.prices.r2PerGBMonth)
                price("Class A free (million ops)", \.prices.r2ClassAFreeMillions)
                price("Class A ($ / million)", \.prices.r2ClassAPerMillion)
                price("Class B free (million ops)", \.prices.r2ClassBFreeMillions)
                price("Class B ($ / million)", \.prices.r2ClassBPerMillion)
            }
            Button("Reset to defaults") { state.update { $0.prices = .default } }
            Text("These feed an estimate only. Cloudflare doesn't expose the next invoice amount.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }

    private func price(_ title: String, _ keyPath: WritableKeyPath<AppSettings, Double>) -> some View {
        HStack { Text(title); Spacer(); TextField("", value: bind(state, keyPath), format: .number).frame(width: 90).multilineTextAlignment(.trailing) }
    }
}

private struct DataTab: View {
    let state: AppState
    private let envPath = Config.defaultPath
    var body: some View {
        Form {
            Section("Database") {
                LabeledContent("Path") { Text(state.databasePath).font(.caption).textSelection(.enabled) }
                LabeledContent("Last successful sync") { Text(state.updatedText) }
                if let run = state.snapshot?.lastRun, !run.success, let error = run.error {
                    Text("Last run failed: \(error)").font(.caption).foregroundStyle(.orange)
                }
                Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: state.databasePath)]) }
            }
            Section("API token") {
                Text("The token is used only by the cfsync cron job and is read from:").font(.callout)
                Text(envPath).font(.caption).textSelection(.enabled)
                Text("Permissions needed (all Read): Workers Scripts, Pages, Cloudflare Tunnel, Workers R2 Storage, D1, Workers KV Storage, Account Analytics, Account Settings, Billing, Zone, Analytics.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Reveal token file") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: envPath)])
                }
            }
        }
        .formStyle(.grouped)
    }
}
