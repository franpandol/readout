import Foundation
import Observation
import CloudflareKit

/// Observable view state. Reads the local SQLite database only; it never touches the network or the token.
@MainActor
@Observable
final class AppState {
    private(set) var snapshot: Snapshot?
    private(set) var loadError: String?
    private(set) var now = Date()

    /// Data older than this is flagged stale (3x a 5-minute cron interval).
    let maxAge: TimeInterval = 15 * 60

    var summary: StatusSummary { StatusSummary.make(snapshot: snapshot, now: now, maxAge: maxAge) }
    var updatedText: String { Staleness.ageDescription(since: snapshot?.lastSuccess?.startedAt, now: now) }

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var lastSignature: [Date?] = []

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.reload(force: false)
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    func stop() { task?.cancel(); task = nil }

    /// Re-reads the database. Cheap change detection (file mtimes) avoids needless work every tick.
    func reload(force: Bool) async {
        now = Date()
        let url = DatabasePaths.databaseURL()
        let signature = Self.signature(of: url)
        guard force || signature != lastSignature else { return }
        lastSignature = signature
        let result = await Task.detached(priority: .utility) { () -> Result<Snapshot, Error> in
            Result {
                let db = try SQLiteDatabase(path: url.path, readOnly: true)
                return try SnapshotReader(db: db).read()
            }
        }.value
        switch result {
        case .success(let s): snapshot = s; loadError = nil
        case .failure:
            snapshot = nil
            loadError = "No database yet. Run `cfsync sync` (see README)."
        }
    }

    private nonisolated static func signature(of url: URL) -> [Date?] {
        [url.path, url.path + "-wal"].map {
            (try? FileManager.default.attributesOfItem(atPath: $0))?[.modificationDate] as? Date
        }
    }
}
