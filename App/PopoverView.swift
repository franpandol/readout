import SwiftUI
import Charts
import CloudflareKit

struct PopoverView: View {
    let state: AppState
    let onQuit: () -> Void
    let onSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if !state.summary.issues.isEmpty { IssuesBanner(issues: state.summary.issues) }
            if let error = state.loadError {
                Text(error).font(.callout).foregroundStyle(Theme.muted)
            } else if let snap = state.snapshot {
                ScrollView { SnapshotContent(snapshot: snap, settings: state.settings).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 520)
            }
            Divider()
            HStack {
                Label("Updated \(state.updatedText)", systemImage: state.summary.state.symbolName)
                    .font(.caption).foregroundStyle(state.summary.state == .ok ? Theme.muted : Theme.warning)
                Spacer()
                Button("Settings…", action: onSettings).buttonStyle(.link).font(.caption)
                Button("Quit", action: onQuit).buttonStyle(.link).font(.caption)
            }
        }
        .padding(14)
        .frame(width: 780)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(state.snapshot?.account?.name ?? "Cloudflare").font(.headline).lineLimit(1)
            Text(state.summary.headline).font(.subheadline).foregroundStyle(Theme.muted)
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
    let settings: AppSettings

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                if settings.shows(.workersAI) { workersAISection }
                if settings.shows(.traffic) { trafficSection }
                if settings.shows(.billing) { billingSection }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            Divider()
            VStack(alignment: .leading, spacing: 12) { inventorySections }
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    @ViewBuilder private var inventorySections: some View {
        if settings.shows(.zones) { section("Zones", count: snapshot.zones.count, key: "zones") {
            ForEach(snapshot.zones, id: \.id) { zone in
                row(dot: zone.status == "active" && !zone.paused ? .green : .orange, zone.name, zone.plan)
            }
        } }
        if settings.shows(.workers) { section("Workers", count: snapshot.workers.count, key: "workers") {
            if snapshot.workers.isEmpty { empty("None deployed") }
            ForEach(snapshot.workers, id: \.name) { row(dot: .green, $0.name, nil) }
        } }
        if settings.shows(.pages) { section("Pages", count: snapshot.pages.count, key: "pages") {
            if snapshot.pages.isEmpty { empty("No projects") }
            ForEach(snapshot.pages, id: \.name) { p in
                row(dot: deploymentColor(p.deploymentStatus), p.name, p.deploymentStatus ?? "no deployments")
            }
        } }
        if settings.shows(.tunnels) { section("Tunnels", count: snapshot.tunnels.count, key: "tunnels") {
            if snapshot.tunnels.isEmpty { empty("No tunnels") }
            ForEach(snapshot.tunnels, id: \.id) { row(dot: tunnelColor($0.status), $0.name, $0.status) }
        } }
        if settings.shows(.storage) { section("Storage", count: nil, key: "r2") {
            row(dot: nil, "R2 buckets", "\(snapshot.r2BucketCount)")
            ForEach(snapshot.r2Storage, id: \.bucket) { b in
                row(dot: nil, "  " + b.bucket, "\(Format.bytes(b.payloadBytes + b.metadataBytes)) · \(Format.compact(Double(b.objectCount))) obj")
                    .font(.callout)
            }
            row(dot: nil, "D1 databases", "\(snapshot.d1Databases.count)")
            ForEach(snapshot.d1Databases, id: \.id) { db in
                row(dot: nil, "  " + db.name, db.fileSize.map { Format.bytes($0) })
                    .font(.callout)
            }
            row(dot: nil, "KV namespaces", "\(snapshot.kvNamespaces.count)")
        } }
    }

    // MARK: Workers AI

    @ViewBuilder private var workersAISection: some View {
        if let status = snapshot.sections["workers_ai"] {
            let allowance = AIAllowance(used: snapshot.usage("ai", "neurons", "today") ?? 0,
                                        limit: Double(settings.alerts.workersAIDailyLimit),
                                        updatedAt: status.updatedAt, now: Date())
            let level = allowance.level(warnPercent: settings.alerts.workersAIWarnPercent)
            let tint: Color = switch level { case .ok: .green; case .warning: .orange; case .exceeded: .red }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Workers AI").font(.subheadline.weight(.semibold))
                    if !status.ok { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                    Spacer()
                    Text("resets in \(allowance.resetDescription)").font(.caption).foregroundStyle(Theme.muted)
                }
                ProgressView(value: min(allowance.fraction, 1)).tint(tint)
                HStack {
                    Text("\(Format.compact(allowance.used)) / \(Format.compact(allowance.limit)) neurons today")
                        .monospacedDigit()
                    Spacer()
                    Text(String(format: "%.0f%%", allowance.fraction * 100)).monospacedDigit().foregroundStyle(tint)
                }
                .font(.callout)
                if !allowance.isStale { workersAIDetails(allowance) }
                aiHistoryChart
                if !status.ok, let error = status.error {
                    Text(error).font(.caption).foregroundStyle(Theme.warning).lineLimit(3)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder private func workersAIDetails(_ allowance: AIAllowance) -> some View {
        if let p = allowance.projection(hourly: snapshot.aiHourly) {
            if allowance.used >= allowance.limit {
                Text("Over the allowance, \(Format.compact(p.neuronsPerHour)) neurons/h right now")
                    .font(.caption).foregroundStyle(.red)
            } else if p.reachesLimitBeforeReset, let hours = p.hoursToLimit {
                Text("At this pace the limit is reached in ~\(AIAllowance.describe(hours: hours))")
                    .font(.caption.weight(.semibold)).foregroundStyle(.red)
            } else {
                Text("\(Format.compact(p.neuronsPerHour))/h now · ~\(Format.compact(p.projectedAtReset)) by reset")
                    .font(.caption).foregroundStyle(Theme.muted)
            }
        }
        let models = snapshot.aiModels.filter { $0.neurons > 0 }
        if !models.isEmpty {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(models.prefix(3), id: \.model) { m in
                    HStack(spacing: 6) {
                        Text(Format.modelName(m.model)).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if let ms = m.avgInferenceMs { Text(duration(ms)).foregroundStyle(Theme.faint) }
                        Text(Format.compact(m.neurons)).monospacedDigit()
                        Text(String(format: "%.0f%%", m.neurons / max(allowance.used, 1) * 100))
                            .monospacedDigit().foregroundStyle(Theme.muted).frame(width: 34, alignment: .trailing)
                    }
                }
                if models.count > 3 {
                    Text("+\(models.count - 3) more models").foregroundStyle(Theme.muted)
                }
            }
            .font(.caption)
        }
        let requests = snapshot.usage("ai", "requests", "today") ?? 0
        if requests > 0 {
            let tokensIn = snapshot.usage("ai", "input_tokens", "today") ?? 0
            let tokensOut = snapshot.usage("ai", "output_tokens", "today") ?? 0
            Text("\(Format.compact(requests)) requests today"
                 + (tokensIn + tokensOut > 0 ? " · \(Format.compact(tokensIn)) in / \(Format.compact(tokensOut)) out tokens" : ""))
                .font(.caption).foregroundStyle(Theme.muted)
        }
        let sources = snapshot.aiSources.filter { $0.neurons > 0 }
        if sources.count > 1 {
            Text("By source: " + sources.map { "\($0.key) \(Format.compact($0.neurons))" }.joined(separator: " · "))
                .font(.caption).foregroundStyle(Theme.muted).lineLimit(2)
        }
        let tags = snapshot.aiTags.filter { !$0.key.isEmpty && $0.neurons > 0 }
        if !tags.isEmpty {
            Text("Tags: " + tags.prefix(4).map { "\($0.key) \(Format.compact($0.neurons))" }.joined(separator: " · "))
                .font(.caption).foregroundStyle(Theme.muted).lineLimit(2)
        }
        if let summary = AIErrorText.summary(snapshot.aiErrors) {
            Text(summary).font(.caption).foregroundStyle(Theme.warning).lineLimit(3).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var aiHistoryChart: some View {
        let points = snapshot.dailySeries.filter { $0.source == "ai" && $0.metric == "neurons" }
        let limit = Double(settings.alerts.workersAIDailyLimit)
        if points.contains(where: { $0.value > 0 }) {
            VStack(alignment: .leading, spacing: 2) {
                Chart {
                    ForEach(points, id: \.date) {
                        BarMark(x: .value("Day", $0.date), y: .value("Neurons", $0.value))
                            .foregroundStyle($0.value >= limit ? Color.red : Color.blue.opacity(0.7))
                    }
                    RuleMark(y: .value("Allowance", limit))
                        .foregroundStyle(Theme.muted).lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
                .chartXAxis(.hidden).chartYAxis(.hidden)
                .frame(height: 36)
                Text(aiHistoryCaption(points, limit: limit)).font(.caption2).foregroundStyle(Theme.muted)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Workers AI neurons per day over the last 14 days")
        }
    }

    private func aiHistoryCaption(_ points: [DailyPoint], limit: Double) -> String {
        var text = "Last 14 days · dashed = allowance"
        if let peak = UsageAggregator.peakDay(points) {
            text += " · peak \(Format.compact(peak.value)) on \(Format.shortDay(peak.date))"
            if peak.value >= limit { text += " (over)" }
        }
        return text
    }

    private func duration(_ ms: Double) -> String { ms >= 1000 ? String(format: "%.1f s", ms / 1000) : String(format: "%.0f ms", ms) }

    // MARK: Traffic

    private var trafficSection: some View {
        let failed = [snapshot.sections["traffic"], snapshot.sections["workers_usage"]].contains { $0?.ok == false }
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Traffic").font(.subheadline.weight(.semibold))
                if failed { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            }
            Grid(alignment: .trailing, horizontalSpacing: 10, verticalSpacing: 2) {
                GridRow {
                    Text("").gridColumnAlignment(.leading)
                    ForEach(["24h", "7d", "Month"], id: \.self) { Text($0).font(.caption).foregroundStyle(Theme.muted) }
                }
                groupHeader("Zones (HTTP, all zones)")
                usageRow("Requests") { Format.compact(snapshot.usage("http", "requests", $0) ?? 0) }
                usageRow("Errors (5xx)") { Format.compact(snapshot.usage("http", "errors", $0) ?? 0) }
                usageRow("Bandwidth") { Format.bytes(Int64(snapshot.usage("http", "bytes", $0) ?? 0)) }
                if (snapshot.usage("workers", "requests", "mtd") ?? 0) > 0 || (snapshot.usage("workers", "requests", "24h") ?? 0) > 0 {
                    groupHeader("Workers")
                    usageRow("Requests") { Format.compact(snapshot.usage("workers", "requests", $0) ?? 0) }
                    usageRow("CPU") { "\(Format.compact(snapshot.usage("workers", "cpu_ms", $0) ?? 0)) ms" }
                }
            }
            .font(.callout)
            sparkline
        }
    }

    private func groupHeader(_ title: String) -> some View {
        GridRow {
            Text(title).font(.caption.weight(.medium)).foregroundStyle(Theme.muted)
                .gridCellColumns(4).gridColumnAlignment(.leading)
        }
    }

    private func usageRow(_ title: String, _ value: @escaping (String) -> String) -> some View {
        GridRow {
            Text(title).gridColumnAlignment(.leading)
            ForEach(["24h", "7d", "mtd"], id: \.self) { Text(value($0)).monospacedDigit() }
        }
    }

    @ViewBuilder private var sparkline: some View {
        let points = snapshot.dailySeries.filter { $0.metric == "requests" }
        if points.count > 1 {
            VStack(alignment: .leading, spacing: 2) {
                Chart(points, id: \.date) {
                    AreaMark(x: .value("Day", $0.date), y: .value("Requests", $0.value)).foregroundStyle(.blue.opacity(0.2))
                    LineMark(x: .value("Day", $0.date), y: .value("Requests", $0.value)).foregroundStyle(.blue)
                }
                .chartXAxis(.hidden).chartYAxis(.hidden)
                .frame(height: 34)
                Text("Zone requests, last 14 days").font(.caption2).foregroundStyle(Theme.muted)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Zone requests over the last 14 days")
        }
    }

    // MARK: Billing

    @ViewBuilder private var billingSection: some View {
        let est = snapshot.costEstimate(prices: settings.prices)
        let failure = snapshot.sections["billing"]
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Billing").font(.subheadline.weight(.semibold))
                if failure?.ok == false { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            }
            if let failure, !failure.ok, let error = failure.error {
                Text(error).font(.caption).foregroundStyle(Theme.warning).lineLimit(3)
            }
            row(dot: nil, "Month to date (estimate)", Format.money(est.total, currency: est.currency))
            ForEach(snapshot.subscriptions, id: \.id) { sub in
                let price = Format.money(sub.price, currency: sub.currency)
                row(dot: nil, sub.name, [price + "/" + String(sub.frequency.prefix(2)), Format.shortDate(sub.periodEnd).map { "renews \($0)" }]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.callout)
            }
            if let last = snapshot.invoices.first {
                row(dot: nil, "Last invoice", "\(Format.money(last.amount, currency: last.currency)) · \(Format.shortDate(last.occurredAt) ?? "")")
            }
            if let next = snapshot.nextInvoice() {
                row(dot: nil, "Next invoice (est.)", Format.money(next.amount, currency: snapshot.invoices.first?.currency ?? "USD"))
            }
            Text("Estimates use list prices; Cloudflare doesn't expose the next invoice amount.")
                .font(.caption2).foregroundStyle(Theme.faint)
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
            if let detail { Text(detail).font(.caption).foregroundStyle(Theme.muted) }
        }
    }

    private func empty(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(Theme.muted)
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
                Text(error).font(.caption).foregroundStyle(Theme.warning).lineLimit(3)
            }
            content()
        }
    }
}

/// Text colours tuned for contrast on the translucent popover background (the system secondary/tertiary
/// greys and plain orange are hard to read on it).
private enum Theme {
    static let muted = Color.primary.opacity(0.78)
    static let faint = Color.primary.opacity(0.62)
    static let warning = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 1.0, green: 0.72, blue: 0.30, alpha: 1)
            : NSColor(red: 0.62, green: 0.28, blue: 0.0, alpha: 1)
    })
}
