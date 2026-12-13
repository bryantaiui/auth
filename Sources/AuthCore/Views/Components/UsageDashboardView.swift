import SwiftUI

/// Modal dashboard comparing Antigravity vs Claude usage across requests, tokens, models, and tools.
struct UsageDashboardView: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession
    @EnvironmentObject var agents: AgentManager
    @ObservedObject var quotaService: QuotaService

    @State private var timeframe: UsageTimeframe = .month
    @State private var confirmReset = false
    @State private var cachedComparison: UsageComparison?
    @State private var cachedCodex: ProviderUsageSummary?

    init(quotaService: QuotaService) {
        self.quotaService = quotaService
    }

    var body: some View {
        let comparison = cachedComparison ?? controller.usageTracker.comparison(timeframe: timeframe)

        VStack(alignment: .leading, spacing: 14) {
            header

            liveQuotasCard

            comparisonCard(comparison)

            HStack(alignment: .top, spacing: 12) {
                providerCard(comparison.antigravity)
                providerCard(comparison.claude)
            }

            if let codex = cachedCodex { providerCard(codex) }

            if let cli = controller.usageTracker.claudeCLIStats, cli.messageCount > 0 {
                cliFootnote(cli)
            }

            footer
        }
        .padding(20)
        .frame(width: 630)
        .onAppear {
            cachedComparison = controller.usageTracker.comparison(timeframe: timeframe)
            cachedCodex = controller.usageTracker.summary(for: .codex, timeframe: timeframe)
            quotaService.refreshIfNeeded(
                agyBinaryPath: controller.preferences.binaryOverride(for: .antigravity)
            )
        }
        .onChange(of: timeframe) { _, tf in
            cachedComparison = controller.usageTracker.comparison(timeframe: tf)
            cachedCodex = controller.usageTracker.summary(for: .codex, timeframe: tf)
        }
        .onChange(of: controller.usageTracker.events) { _, _ in
            cachedComparison = controller.usageTracker.comparison(timeframe: timeframe)
            cachedCodex = controller.usageTracker.summary(for: .codex, timeframe: timeframe)
        }
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Theme.popoverBackground)
                .shadow(color: .black.opacity(0.42), radius: 32, y: 12)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Theme.popoverBorder, lineWidth: 1)
        )
        .confirmationDialog("Reset local usage stats?", isPresented: $confirmReset) {
            Button("Reset Usage Stats", role: .destructive) {
                controller.usageTracker.resetAllStats()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Clears Auth's tracked Antigravity and Claude usage history. Your canvases and conversations are not touched.")
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            AuthLogoMark(size: 20, style: .subtleCrimson)
            VStack(alignment: .leading, spacing: 1) {
                Text("Usage")
                    .font(Theme.font(16, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text("Antigravity vs Claude activity inside Auth")
                    .font(Theme.font(11.5))
                    .foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            HStack(spacing: 2) {
                ForEach(UsageTimeframe.allCases) { tf in
                    let selected = tf == timeframe
                    Button { timeframe = tf } label: {
                        Text(tf.rawValue)
                            .font(Theme.font(11.5, weight: selected ? .semibold : .medium))
                            .foregroundStyle(selected ? Theme.textPrimary : Theme.textSecondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(selected ? Theme.sidebarSelected : .clear))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.subtleFill))

            Button { session.showUsageModal = false } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Theme.subtleFill))
            }
            .buttonStyle(.plain)
            .help("Close (Esc)")
        }
    }

    // MARK: Live Quotas & Local Analytics

    private var liveQuotasCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Live Quotas & Cost")
                    .font(Theme.font(12, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                Spacer()
                Button {
                    Task { await agents.refreshCodexRateLimits() }
                    quotaService.refreshIfNeeded(
                        agyBinaryPath: controller.preferences.binaryOverride(for: .antigravity),
                        force: true
                    )
                } label: {
                    HStack(spacing: 4) {
                        if quotaService.isRefreshing {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise").font(.system(size: 10, weight: .semibold))
                        }
                        Text(quotaService.isRefreshing ? "Probing…" : "Refresh")
                            .font(Theme.font(11, weight: .medium))
                    }
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(Theme.subtleFill))
                }
                .buttonStyle(.plain)
                .disabled(quotaService.isRefreshing)
            }

            HStack(alignment: .top, spacing: 12) {
                // Antigravity `agy usage --json`
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 5) {
                        AgentIconView(provider: .antigravity, size: 12)
                        Text("Antigravity Quota")
                            .font(Theme.font(11.5, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                        Spacer()
                    }
                    if let agy = quotaService.antigravityQuota {
                        if let err = agy.errorMessage, agy.buckets.isEmpty {
                            Text(err)
                                .font(Theme.font(11))
                                .foregroundStyle(Theme.textTertiary)
                        } else if agy.buckets.isEmpty {
                            Text("No quota buckets reported")
                                .font(Theme.font(11))
                                .foregroundStyle(Theme.textTertiary)
                        } else {
                            ForEach(Array(agy.buckets.prefix(3).enumerated()), id: \.offset) { _, b in
                                let pct = b.remainingFraction.map { Int(($0 * 100).rounded()) }
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack {
                                        Text("\(b.name) (\(b.window))")
                                            .font(Theme.font(10.5))
                                            .foregroundStyle(Theme.textSecondary)
                                            .lineLimit(1)
                                        Spacer()
                                        Text(pct.map { "\($0)% left" } ?? "—")
                                            .font(Theme.font(10.5, weight: .medium).monospacedDigit())
                                            .foregroundStyle((pct ?? 100) <= 15 ? Theme.accent : Theme.textPrimary)
                                    }
                                    if let frac = b.remainingFraction {
                                        GeometryReader { g in
                                            ZStack(alignment: .leading) {
                                                Capsule().fill(Theme.subtleFill)
                                                Capsule()
                                                    .fill(frac <= 0.15 ? Theme.accent : Theme.textPrimary.opacity(0.82))
                                                    .frame(width: max(3, g.size.width * CGFloat(min(1, max(0, frac)))))
                                            }
                                        }
                                        .frame(height: 4)
                                    }
                                    if let reset = b.resetTime, reset > Date() {
                                        Text("Resets in \(QuotaService.formatCountdown(to: reset))")
                                            .font(Theme.font(10))
                                            .foregroundStyle(Theme.textTertiary)
                                    }
                                }
                            }
                        }
                    } else {
                        Text("Click Refresh to query live quota")
                            .font(Theme.font(11))
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.subtleFill.opacity(0.65)))

                // Claude ~/.claude/projects JSONL + observed rate limits
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 5) {
                        AgentIconView(provider: .claude, size: 12)
                        Text("Claude Local Spend")
                            .font(Theme.font(11.5, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                        Spacer()
                        if let c = quotaService.claudeAnalytics {
                            Text(String(format: "$%.2f", c.estimatedCostUSD))
                                .font(Theme.font(11.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(Theme.accent)
                        }
                    }
                    if let c = quotaService.claudeAnalytics {
                        HStack(spacing: 10) {
                            Text("In \(UsageTracker.formatTokens(c.inputTokens))")
                            Text("Out \(UsageTracker.formatTokens(c.outputTokens))")
                            Text("Cache \(UsageTracker.formatTokens(c.cacheReadTokens))")
                        }
                        .font(Theme.font(10.5).monospacedDigit())
                        .foregroundStyle(Theme.textSecondary)
                        Text("Scanned \(c.fileCount) Claude JSONL logs (deduped)")
                            .font(Theme.font(10))
                            .foregroundStyle(Theme.textTertiary)
                    } else {
                        Text("Scanning local ~/.claude logs…")
                            .font(Theme.font(11))
                            .foregroundStyle(Theme.textTertiary)
                    }
                    if let obs = quotaService.observedWindows[.claude] {
                        let suffix = obs.resetAt.map { " · resets in \(QuotaService.formatCountdown(to: $0))" } ?? ""
                        Text("Window \(obs.windowLabel ?? "active")\(suffix)")
                            .font(Theme.font(10.5, weight: .medium))
                            .foregroundStyle(Theme.warning)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.subtleFill.opacity(0.65)))
            }
            if let codex = quotaService.observedWindows[.codex] {
                HStack(spacing: 8) {
                    AgentIconView(provider: .codex, size: 12)
                    Text("Codex account").font(Theme.font(11.5, weight: .semibold))
                    if let remaining = codex.remainingFraction {
                        Text("\(Int((remaining * 100).rounded()))% remaining").font(Theme.font(11))
                    }
                    if let reset = codex.resetAt {
                        Text("Resets in \(QuotaService.formatCountdown(to: reset))").font(Theme.font(11))
                    }
                }
                .foregroundStyle(Theme.textSecondary)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.cardBackground))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.cardBorder))
    }

    // MARK: Split Comparison

    private func comparisonCard(_ c: UsageComparison) -> some View {
        let agyPct = Int((c.antigravityTokenShare * 100).rounded())
        let claudePct = 100 - agyPct

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Share Comparison")
                    .font(Theme.font(12, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                Spacer()
                Text("\(c.totalRequests) requests · \(UsageTracker.formatTokens(c.totalTokens)) tokens")
                    .font(Theme.font(12, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.textPrimary)
            }

            GeometryReader { geo in
                let w = max(1, geo.size.width)
                let agyW = c.totalTokens > 0 ? max(4, w * CGFloat(c.antigravityTokenShare)) : w / 2
                HStack(spacing: 2) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Theme.textPrimary.opacity(0.88))
                        .frame(width: agyW)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Theme.accent)
                }
            }
            .frame(height: 8)

            HStack {
                HStack(spacing: 6) {
                    Circle().fill(Theme.textPrimary.opacity(0.88)).frame(width: 7, height: 7)
                    Text("Antigravity \(c.totalTokens > 0 ? "\(agyPct)%" : "—")")
                        .font(Theme.font(11.5, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                    Text("(\(c.antigravity.requestCount) turns)")
                        .font(Theme.font(11))
                        .foregroundStyle(Theme.textTertiary)
                }
                Spacer()
                HStack(spacing: 6) {
                    Text("(\(c.claude.requestCount) turns)")
                        .font(Theme.font(11))
                        .foregroundStyle(Theme.textTertiary)
                    Text("Claude \(c.totalTokens > 0 ? "\(claudePct)%" : "—")")
                        .font(Theme.font(11.5, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                    Circle().fill(Theme.accent).frame(width: 7, height: 7)
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.cardBackground))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.cardBorder))
    }

    // MARK: Provider Card

    private func providerCard(_ summary: ProviderUsageSummary) -> some View {
        let p = summary.provider
        let maxModelTokens = max(1, summary.modelBreakdown.first?.tokens ?? 1)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                AgentIconView(provider: p, size: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(p.displayName)
                        .font(Theme.font(13.5, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    Text(agents.accountLabels[p] ?? agents.state(p).label)
                        .font(Theme.font(11))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }
                Spacer()
                AgentStatusDot(state: agents.state(p), size: 7)
            }

            HStack(spacing: 14) {
                metricCell("Requests", "\(summary.requestCount)")
                metricCell(
                    summary.estimatedTokens > 0 && summary.reportedTokens == 0 ? "Tokens (est.)" : "Tokens",
                    UsageTracker.formatTokens(summary.totalTokens)
                )
                metricCell("Tools", "\(summary.toolCallCount)")
            }

            if let used = summary.latestContextUsed, let limit = summary.latestContextLimit, limit > 0 {
                let ratio = min(1.0, Double(used) / Double(limit))
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Last Context Window")
                            .font(Theme.font(10.5))
                            .foregroundStyle(Theme.textTertiary)
                        Spacer()
                        Text("\(UsageTracker.formatTokens(used)) / \(UsageTracker.formatTokens(limit))")
                            .font(Theme.font(10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(Theme.textSecondary)
                    }
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Theme.subtleFill)
                            Capsule()
                                .fill(ratio > 0.8 ? Theme.accent : Theme.textSecondary)
                                .frame(width: max(3, g.size.width * CGFloat(ratio)))
                        }
                    }
                    .frame(height: 4)
                }
            }

            Rectangle().fill(Theme.divider).frame(height: 1)

            VStack(alignment: .leading, spacing: 7) {
                Text("Models")
                    .font(Theme.font(11, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)

                if summary.modelBreakdown.isEmpty {
                    Text("No turns recorded in this period.")
                        .font(Theme.font(11.5))
                        .foregroundStyle(Theme.textTertiary)
                        .padding(.vertical, 6)
                } else {
                    ForEach(summary.modelBreakdown.prefix(5)) { row in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                ModelIconView(provider: p, modelValue: row.modelLabel, modelName: row.modelLabel, size: 11)
                                Text(row.modelLabel)
                                    .font(Theme.font(11.5, weight: .medium))
                                    .foregroundStyle(Theme.textPrimary)
                                    .lineLimit(1)
                                Spacer()
                                Text("\(row.requests)× · \(UsageTracker.formatTokens(row.tokens))")
                                    .font(Theme.font(11).monospacedDigit())
                                    .foregroundStyle(Theme.textSecondary)
                            }
                            GeometryReader { g in
                                Capsule()
                                    .fill(p == .claude ? Theme.accent.opacity(0.75) : Theme.textPrimary.opacity(0.65))
                                    .frame(width: max(4, g.size.width * CGFloat(Double(row.tokens) / Double(maxModelTokens))))
                            }
                            .frame(height: 3)
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.cardBackground))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.cardBorder))
    }

    private func metricCell(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(Theme.font(10.5))
                .foregroundStyle(Theme.textTertiary)
            Text(value)
                .font(Theme.font(15, weight: .semibold).monospacedDigit())
                .foregroundStyle(Theme.textPrimary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func cliFootnote(_ cli: LocalClaudeCLIStats) -> some View {
        HStack(spacing: 8) {
            ClaudeIcon(size: 12)
            Text("Local Claude CLI history: \(cli.messageCount) messages across \(cli.sessionCount) sessions (\(cli.toolCallCount) tools)")
                .font(Theme.font(11))
                .foregroundStyle(Theme.textSecondary)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.subtleFill))
    }

    private var footer: some View {
        HStack {
            Text("Tracked locally from ACP usage updates & response sizes.")
                .font(Theme.font(11))
                .foregroundStyle(Theme.textTertiary)
            Spacer()
            if !controller.usageTracker.events.isEmpty {
                Button("Reset Stats") { confirmReset = true }
                    .buttonStyle(.plain)
                    .font(Theme.font(11.5, weight: .medium))
                    .foregroundStyle(Theme.danger)
            }
        }
    }
}
