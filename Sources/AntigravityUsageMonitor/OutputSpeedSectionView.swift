import SwiftUI
import UsageCore

struct OutputSpeedSectionView: View {
    @Bindable var store: UsageMonitorStore
    @Bindable var preferences: AppPreferences
    let tipCenter: TipCenter
    @Bindable var interaction: PanelInteractionState
    let onToggleDisclosure: (String, Bool) -> Void

    @LocalState private var isCollapsed: Bool = false
    @LocalState private var showSpeedDotChart: Bool = false
    @LocalState private var hoveredSparkSampleIndex: Int? = nil
    @LocalState private var hoveredDotSampleId: Int? = nil

    var body: some View {
        let l10n = preferences.l10n
        let speed = store.localReport.outputSpeed
        let ctx = store.officialReport.contextWindow
        let rawUsedPct = ctx?.usedPercentage ?? 0
        let usedPct = rawUsedPct.isFinite ? max(0, min(100, rawUsedPct)) : 0
        let usedTokens = (ctx?.totalInputTokens ?? 0) + (ctx?.totalOutputTokens ?? 0)
        let hasActiveCtx = ctx != nil && (usedTokens > 0 || usedPct > 0)

        VStack(alignment: .leading, spacing: 7) {
            Button {
                isCollapsed.toggle()
            } label: {
                HStack {
                    Text(l10n.zh ? "输出速度" : "Output speed")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Palette.secondary)
                    Spacer()
                    if speed.isRecentlyActive, let age = speed.lastResponseAgeSeconds, age.isFinite {
                        let ageSec = max(0, Int(min(age, 86_400)))
                        HStack(spacing: 5) {
                            Circle()
                                .fill(Palette.live)
                                .frame(width: 5, height: 5)
                            Text(l10n.zh ? "生成活跃 · \(ageSec)s 前" : "Active · \(ageSec)s ago")
                                .font(.system(size: 10.5))
                                .foregroundStyle(Palette.secondary)
                        }
                    } else if let modelName = store.officialReport.activeModelName, hasActiveCtx {
                        Text(modelName)
                            .font(.system(size: 10.5))
                            .foregroundStyle(Palette.tertiary)
                            .lineLimit(1)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(l10n.zh ? "输出速度" : "Output speed")
            .accessibilityValue(isCollapsed ? (l10n.zh ? "已收起" : "Collapsed") : (l10n.zh ? "已展开" : "Expanded"))

            if !isCollapsed {
                if let tokPerSec = speed.displayTokPerSec, tokPerSec.isFinite {
                    let roundedSpeed = safeRoundedInt(tokPerSec)
                    let approxPrefix = speed.isExact ? "" : "~"
                    let formattedTtft: String? = {
                        guard speed.isExact, let ms = speed.averageTtftMs, ms.isFinite, ms >= 0 else { return nil }
                        if ms >= 1000 {
                            return String(format: "%.1fs", ms / 1000.0)
                        }
                        return "\(Int(ms.rounded()))ms"
                    }()
                    let recentSpark = Array(speed.samples.suffix(18))
                    let hoveredSparkSample: OutputSpeedSample? = {
                        guard let idx = hoveredSparkSampleIndex, idx >= 0, idx < recentSpark.count else { return nil }
                        return recentSpark[idx]
                    }()
                    let hoveredDotSample: OutputSpeedSample? = {
                        guard let id = hoveredDotSampleId else { return nil }
                        return speed.samples.first(where: { $0.id == id })
                    }()
                    let timeFmt = CachedFormatters.hhmm

                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .center) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(alignment: .lastTextBaseline, spacing: 3) {
                                    Text("\(approxPrefix)\(roundedSpeed)")
                                        .font(.system(size: 24, weight: .semibold, design: .monospaced))
                                        .monospacedDigit()
                                        .contentTransition(.numericText(value: Double(roundedSpeed)))
                                        .foregroundStyle(Palette.text)
                                    Text("tok/s")
                                        .font(.system(size: 11.5, weight: .regular))
                                        .foregroundStyle(Palette.secondary)
                                    if let ttftStr = formattedTtft {
                                        Text("· TTFT \(ttftStr)")
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundStyle(Palette.tertiary)
                                            .padding(.leading, 2)
                                    }
                                }

                                if let hs = hoveredSparkSample {
                                    let pfx = hs.isExact ? "" : "~"
                                    let ttftPart: String = {
                                        guard let f = hs.ttftMs, f >= 0 else { return "" }
                                        return f >= 1000
                                            ? String(format: " · TTFT %.1fs", Double(f) / 1000.0)
                                            : " · TTFT \(f)ms"
                                    }()
                                    Text("\(timeFmt.string(from: hs.timestamp)) · \(pfx)\(safeRoundedInt(hs.tokensPerSec)) tok/s · \(UsageFormatter.compactTokens(hs.outputTokens))\(ttftPart)")
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(Palette.secondary)
                                        .lineLimit(1)
                                } else {
                                    let windowLabel = speed.recent5mTokPerSec != nil
                                        ? (l10n.zh ? "近 5 分钟" : "Last 5 min")
                                        : (l10n.zh ? "近 1 小时" : "Last 1 hr")
                                    let modelSuffix = speed.latestModelName.map { " · \($0)" } ?? ""
                                    Text(windowLabel + modelSuffix)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(Palette.tertiary)
                                        .lineLimit(1)
                                }
                            }
                            .contentShape(Rectangle())
                            .panelTip("speed.approx", center: tipCenter, alignment: .leading) {
                                var rows: [Tip.Row] = []
                                if let s5 = speed.recent5mTokPerSec, s5.isFinite {
                                    rows.append(Tip.Row(l10n.zh ? "近 5 分钟均值" : "Last 5 min avg", "\(approxPrefix)\(safeRoundedInt(s5)) tok/s"))
                                }
                                if let s1 = speed.recent1hTokPerSec, s1.isFinite {
                                    rows.append(Tip.Row(l10n.zh ? "近 1 小时均值" : "Last 1 hr avg", "\(approxPrefix)\(safeRoundedInt(s1)) tok/s · \(speed.recent1hReplyCount)"))
                                }
                                if let ttftStr = formattedTtft {
                                    rows.append(Tip.Row(l10n.zh ? "平均首字延迟 (TTFT)" : "Mean TTFT", ttftStr))
                                }
                                let note: String
                                if speed.isExact {
                                    note = l10n.zh
                                        ? "基于本地会话 DB 真实流式生成耗时加权计算（含思考 Token）。点击右侧图表可切换热点图。"
                                        : "Weighted from local conversation DB streaming durations (including thinking tokens). Click the chart to toggle dot plot."
                                } else {
                                    note = l10n.zh
                                        ? "点击右侧图表可在「折线图」与「1 小时回复热点图」间切换。"
                                        : "Click the chart to toggle between sparkline and 1-hour reply dot plot."
                                }
                                return Tip(
                                    title: speed.isExact
                                        ? (l10n.zh ? "流式输出速度" : "Streaming output speed")
                                        : (l10n.zh ? "近似输出速度" : "Approximate output speed"),
                                    rows: rows,
                                    note: note
                                )
                            }

                            Spacer()

                            if showSpeedDotChart {
                                Button {
                                    showSpeedDotChart = false
                                    hoveredDotSampleId = nil
                                    onToggleDisclosure("speedDotChart", false)
                                } label: {
                                    VStack(alignment: .trailing, spacing: 2) {
                                        if let s1 = speed.recent1hTokPerSec, s1.isFinite {
                                            Text("\(approxPrefix)\(safeRoundedInt(s1)) tok/s")
                                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                                .foregroundStyle(Palette.secondary)
                                        }
                                        Text(l10n.zh ? "近 1 小时 · \(speed.recent1hReplyCount) 次" : "Last 1h · \(speed.recent1hReplyCount)")
                                            .font(.system(size: 10))
                                            .foregroundStyle(Palette.tertiary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityHint(l10n.zh ? "点击切换回紧凑折线图" : "Activate to switch back to sparkline")
                            } else if speed.samples.count >= 2 {
                                SparklineView(
                                    samples: speed.samples,
                                    hoveredIndex: hoveredSparkSampleIndex,
                                    isChinese: l10n.zh,
                                    onHoverIndex: { hoveredSparkSampleIndex = $0 },
                                    onTap: {
                                        hoveredSparkSampleIndex = nil
                                        showSpeedDotChart = true
                                        onToggleDisclosure("speedDotChart", true)
                                    }
                                )
                            }
                        }

                        let speedChartProgress = interaction.progress(
                            for: "speedDotChart",
                            defaultExpanded: showSpeedDotChart
                        )
                        if speedChartProgress > 0 && !speed.samples.isEmpty {
                            DisclosureRevealContainer(progress: speedChartProgress) {
                                VStack(alignment: .leading, spacing: 4) {
                                    SpeedDotChartView(
                                        samples: speed.samples,
                                        now: store.localReport.updatedAt,
                                        hoveredSampleId: hoveredDotSampleId,
                                        isChinese: l10n.zh,
                                        onHoverSample: { hoveredDotSampleId = $0 },
                                        onTap: {
                                            hoveredDotSampleId = nil
                                            showSpeedDotChart = false
                                            onToggleDisclosure("speedDotChart", false)
                                        }
                                    )

                                    HStack {
                                        if let dot = hoveredDotSample {
                                            let pfx = dot.isExact ? "" : "~"
                                            Text("\(timeFmt.string(from: dot.timestamp)) · \(pfx)\(safeRoundedInt(dot.tokensPerSec)) tok/s · \(UsageFormatter.compactTokens(dot.outputTokens)) tokens · \(dot.modelDisplayName)")
                                                .font(.system(size: 10, design: .monospaced))
                                                .foregroundStyle(Palette.secondary)
                                                .lineLimit(1)
                                        } else {
                                            Text(l10n.zh ? "1 小时前" : "1h ago")
                                                .font(.system(size: 9.5))
                                                .foregroundStyle(Palette.tertiary)
                                            Spacer()
                                            Text(l10n.zh ? "点击图表切换折线" : "Click to toggle sparkline")
                                                .font(.system(size: 9.5))
                                                .foregroundStyle(Palette.quaternary)
                                            Spacer()
                                            Text(l10n.zh ? "现在" : "Now")
                                                .font(.system(size: 9.5))
                                                .foregroundStyle(Palette.tertiary)
                                        }
                                    }
                                }
                            }
                            .opacity(min(1.0, speedChartProgress * 1.15))
                        }

                        if hasActiveCtx, let ctx, preferences.contextSectionDensity == .detailed {
                            HStack {
                                Text(l10n.zh ? "活跃上下文" : "Context")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(Palette.tertiary)
                                Spacer()
                                if let size = ctx.contextWindowSize, size > 0 {
                                    Text("\(String(format: "%.1f%%", usedPct)) · \(UsageFormatter.compactTokens(usedTokens)) / \(UsageFormatter.compactTokens(size))")
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(Palette.secondary)
                                }
                            }
                            .padding(.top, 1)
                        }
                    }
                } else {
                    QuietNoticeRow(
                        systemImage: "waveform.path.ecg",
                        title: l10n.zh ? "最近 1 小时没有回复" : "No replies in the last hour",
                        subtitle: l10n.zh
                            ? "Antigravity 写完回复后，这里显示估算的每秒输出 token"
                            : "Approximate tokens per second appear here after a reply"
                    )
                }
            }
        }
        .padding(.horizontal, Metrics.padding)
        .padding(.vertical, 10)
        .onChange(of: interaction.hoverResetToken) { _, _ in
            hoveredSparkSampleIndex = nil
            hoveredDotSampleId = nil
        }
    }

    private func safeRoundedInt(_ value: Double) -> Int {
        guard value.isFinite else { return 0 }
        let clamped = max(0, min(Double(Int.max / 2), value.rounded()))
        return Int(clamped)
    }
}
