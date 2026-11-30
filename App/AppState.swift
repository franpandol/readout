import Foundation
import os
import Observation
import UserNotifications
import CloudflareKit

/// Observable view state. Reads the local SQLite database only; it never touches the network or the API token.
@MainActor
@Observable
final class AppState {
    private(set) var snapshot: Snapshot?
    private(set) var loadError: String?
    private(set) var now = Date()
    private(set) var settings: AppSettings
    private(set) var notificationStatus: UNAuthorizationStatus = .notDetermined
    private(set) var loginItemState: LoginItemService.State = .disabled
    private(set) var loginItemError: String?

    let notifications = NotificationService()
    let loginItem = LoginItemService()

    var maxAge: TimeInterval { TimeInterval(settings.staleAfterMinutes * 60) }
    var summary: StatusSummary {
        StatusSummary.make(snapshot: snapshot, now: now, maxAge: maxAge, titleFormat: settings.titleFormat, prices: settings.prices)
    }
    var updatedText: String { Staleness.ageDescription(since: snapshot?.lastSuccess?.startedAt, now: now) }
    var databasePath: String { DatabasePaths.databaseURL().path }

    @ObservationIgnored private let persistence = SettingsPersistence()
    @ObservationIgnored private let coordinator: AlertCoordinator
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var lastSignature: [Date?] = []

    init() {
        PreferencesMigration.migrateIntoStandardDefaults()
        settings = persistence.load()
        coordinator = AlertCoordinator(notifier: notifications)
    }

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            await self?.refreshSystemStatus()
            if self?.settings.alerts.enabled == true { await self?.notifications.requestAuthorization() }
            while !Task.isCancelled {
                await self?.tick()
                let seconds = self?.settings.refreshSeconds ?? 5
                try? await Task.sleep(for: .seconds(seconds))
            }
        }
    }

    func stop() { task?.cancel(); task = nil }

    /// Applies a settings change, validates it, saves it and re-evaluates alerts.
    func update(_ change: (inout AppSettings) -> Void) {
        var next = settings
        change(&next)
        settings = next.normalized()
        persistence.save(settings)
        if settings.alerts.enabled { Task { await notifications.requestAuthorization(); await refreshSystemStatus() } }
        Task { await coordinator.process(snapshot: snapshot, settings: settings, now: Date()) }
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            try loginItem.setEnabled(on)
            loginItemError = nil
        } catch {
            loginItemError = error.localizedDescription
            Log.app.error("launch at login \(on ? "enable" : "disable", privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
        }
        loginItemState = loginItem.state
    }

    func refreshSystemStatus() async {
        notificationStatus = await notifications.authorizationStatus()
        loginItemState = loginItem.state
    }

    func sendTestNotification() async {
        await notifications.requestAuthorization()
        await notifications.post(Alert(key: "test", title: "Readout", body: "Notifications are working.",
                                       severity: .info, resolvedTitle: ""))
        await refreshSystemStatus()
    }

    /// One poll: reload if the database changed, then always evaluate alerts (staleness is time-based).
    private func tick() async {
        await reload(force: false)
        await coordinator.process(snapshot: snapshot, settings: settings, now: now)
    }

    /// Re-reads the database. Cheap change detection (file mtimes) avoids needless work every tick.
    func reload(force: Bool) async {
        now = Date()
        let url = DatabasePaths.databaseURL()
        let signature = Self.signature(of: url)
        guard force || signature != lastSignature else { return }
        lastSignature = signature
        let result = await Task.detached(priority: .utility) { () -> Result<Snapshot, Error> in
            Result {
                do {
                    return try SnapshotReader(db: SQLiteDatabase(path: url.path, readOnly: true)).read()
                } catch SnapshotError.schemaOutdated {
                    // Database written by an older build (e.g. a stale cfsync): upgrade it, then retry once.
                    Log.app.notice("database schema outdated; migrating from the app")
                    try Migrator.migrate(SQLiteDatabase(path: url.path))
                    return try SnapshotReader(db: SQLiteDatabase(path: url.path, readOnly: true)).read()
                }
            }
        }.value
        let previousError = loadError
        switch result {
        case .success(let s):
            snapshot = s; loadError = nil
            if previousError != nil { Log.app.notice("database readable again") }
        case .failure(let error):
            snapshot = nil
            loadError = FileManager.default.fileExists(atPath: url.path)
                ? "Couldn't read the database: \(error)"
                : "No database yet. Run `make install-agent` (see README)."
            // Log on change only: reload runs every few seconds.
            if loadError != previousError { Log.app.error("\(self.loadError ?? "", privacy: .public)") }
        }
    }

    private nonisolated static func signature(of url: URL) -> [Date?] {
        [url.path, url.path + "-wal"].map {
            (try? FileManager.default.attributesOfItem(atPath: $0))?[.modificationDate] as? Date
        }
    }
}
