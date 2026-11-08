import SwiftUI
import CloudflareKit

struct PopoverView: View {
    let state: AppState
    let onQuit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if !state.summary.issues.isEmpty { IssuesBanner(issues: state.summary.issues) }
            if let error = state.loadError {
                Text(error).font(.callout).foregroundStyle(.secondary)
            } else if let snap = state.snapshot {
                ScrollView { SnapshotContent(snapshot: snap).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 420)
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
        .frame(width: 340)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(state.snapshot?.account?.name ?? "Cloudflare").font(.headline).lineLimit(1)
            Text(state.summary.title).font(.subheadline).foregroundStyle(.secondary)
        }
    }
}

struct IssuesBanner: View {
    let issues: [String]
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(issues, id: \.self) { issue in
                Label(issue, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.red)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
    }
}

struct SnapshotContent: View {
    let snapshot: Snapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            section("Zones", count: snapshot.zones.count, key: "zones") {
                ForEach(snapshot.zones, id: \.id) { zone in
                    row(dot: zone.status == "active" && !zone.paused ? .green : .orange, zone.name, zone.plan)
                }
            }
            section("Workers", count: snapshot.workers.count, key: "workers") {
                if snapshot.workers.isEmpty { empty("None deployed") }
                ForEach(snapshot.workers, id: \.name) { row(dot: .green, $0.name, nil) }
            }
            section("Pages", count: snapshot.pages.count, key: "pages") {
                if snapshot.pages.isEmpty { empty("No projects") }
                ForEach(snapshot.pages, id: \.name) { p in
                    row(dot: deploymentColor(p.deploymentStatus), p.name, p.deploymentStatus ?? "no deployments")
                }
            }
            section("Tunnels", count: snapshot.tunnels.count, key: "tunnels") {
                if snapshot.tunnels.isEmpty { empty("No tunnels") }
                ForEach(snapshot.tunnels, id: \.id) { row(dot: tunnelColor($0.status), $0.name, $0.status) }
            }
            section("Storage", count: nil, key: "r2") {
                row(dot: nil, "R2 buckets", "\(snapshot.r2Buckets.count)")
                row(dot: nil, "D1 databases", "\(snapshot.d1Databases.count)")
                row(dot: nil, "KV namespaces", "\(snapshot.kvNamespaces.count)")
            }
        }
    }

    private func deploymentColor(_ status: String?) -> Color {
        switch status {
        case "success": .green
        case "failure": .red
        case nil: .gray
        default: .orange
        }
    }

    private func tunnelColor(_ status: String) -> Color {
        switch status {
        case "healthy": .green
        case "down": .red
        case "degraded": .orange
        default: .gray
        }
    }

    private func row(dot: Color?, _ title: String, _ detail: String?) -> some View {
        HStack {
            if let dot { Circle().fill(dot).frame(width: 8, height: 8) }
            Text(title).lineLimit(1)
            Spacer()
            if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func empty(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func section<C: View>(_ title: String, count: Int?, key: String, @ViewBuilder content: () -> C) -> some View {
        let failure = snapshot.sections[key]
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(count.map { "\(title) (\($0))" } ?? title).font(.subheadline.weight(.semibold))
                if failure?.ok == false { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            }
            if let failure, !failure.ok, let error = failure.error {
                Text(error).font(.caption).foregroundStyle(.orange).lineLimit(3)
            }
            content()
        }
    }
}
