import SwiftUI
import CloudflareKit

struct PopoverView: View {
    let state: AppState
    let onQuit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let error = state.loadError {
                Text(error).font(.callout).foregroundStyle(.secondary)
            } else if let snap = state.snapshot {
                SnapshotContent(snapshot: snap)
            }
            Divider()
            HStack {
                Label("Updated \(state.updatedText)", systemImage: state.summary.state.symbolName)
                    .font(.caption).foregroundStyle(state.summary.state == .ok ? Color.secondary : Color.orange)
                Spacer()
                Button("Quit", action: onQuit).buttonStyle(.link).font(.caption)
            }
        }
        .padding(14)
        .frame(width: 320)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(state.snapshot?.account?.name ?? "Cloudflare").font(.headline).lineLimit(1)
            Text(state.summary.title).font(.subheadline).foregroundStyle(.secondary)
        }
    }
}

struct SnapshotContent: View {
    let snapshot: Snapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            section("Zones", count: snapshot.zones.count, failure: snapshot.sections["zones"]) {
                ForEach(snapshot.zones, id: \.id) { zone in
                    HStack {
                        Circle().fill(zone.status == "active" && !zone.paused ? .green : .orange).frame(width: 8, height: 8)
                        Text(zone.name).lineLimit(1)
                        Spacer()
                        Text(zone.plan ?? "").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            section("Workers", count: snapshot.workers.count, failure: snapshot.sections["workers"]) {
                if snapshot.workers.isEmpty { Text("None deployed").font(.callout).foregroundStyle(.secondary) }
                ForEach(snapshot.workers, id: \.name) { Text($0.name).lineLimit(1) }
            }
        }
    }

    @ViewBuilder
    private func section<C: View>(_ title: String, count: Int, failure: Snapshot.Section?, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("\(title) (\(count))").font(.subheadline.weight(.semibold))
                if failure?.ok == false { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            }
            if let failure, !failure.ok, let error = failure.error {
                Text(error).font(.caption).foregroundStyle(.orange).lineLimit(3)
            }
            content()
        }
    }
}
