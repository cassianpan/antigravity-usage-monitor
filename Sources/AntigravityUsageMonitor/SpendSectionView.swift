import SwiftUI
import UsageCore

struct SpendSectionView: View {
    @Bindable var store: UsageMonitorStore
    @Bindable var preferences: AppPreferences
    let tipCenter: TipCenter
    let hoverResetToken: UInt64
    let onOpenSettings: () -> Void

    @LocalState private var isCollapsed: Bool = false
    @LocalState private var hoveredTab: SpendWindowTab? = nil
    @LocalState private var cachedModelRows: [ModelDisplayRow] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct ModelRowsKey: Equatable {
        let tab: SpendWindowTab
        let models: [ModelUsageSummary]
        let totalCostUSD: Double
        let currency: DisplayCurrency
        let rate: Double
        let isChinese: Bool
    }

    private var activeSummary: UsageWindowSummary {
        switch preferences.selectedSpendTab {
        case .month: return store.localReport.month
        case .week: return store.localReport.week
        case .today: return store.localReport.today
        }
    }

    private var activeModels: [ModelUsageSummary] {
        switch preferences.selectedSpendTab {
        case .month: return store.localReport.monthByModel
        case .week: return store.localReport.byModel
        case .today: return store.localReport.todayByModel
        }
    }

    private var modelRowsKey: ModelRowsKey {
        ModelRowsKey(
            tab: preferences.selectedSpendTab,
            models: activeModels,
            totalCostUSD: activeSummary.estimatedCostUSD,
            currency: preferences.displayCurrency,
            rate: preferences.currentExchangeRate,
            isChinese: preferences.language.isChinese
        )
    }

    var body: some View {
        let l10n = preferences.l10n
        let summary = activeSummary

        let activePeriod: BillingPeriodInfo? = {
            switch preferences.selectedSpendTab {
            case .month: return store.localReport.monthPeriod
            case .week: return store.localReport.weekPeriod
            case .today: return nil
            }
        }()

        let periodHeaderText: String = {
            if let period = activePeriod {
                let fmt = l10n.zh ? CachedFormatters.zhPeriodDateTime : CachedFormatters.enPeriodDateTime
                return "\(fmt.string(from: period.start)) – \(fmt.string(from: period.end))"
            } else {
                let fmt = l10n.zh ? CachedFormatters.zhDay : CachedFormatters.enDay
                return fmt.string(from: store.localReport.updatedAt)
            }
        }()

        let needsBillingDayPrompt = preferences.selectedSpendTab == .month && activePeriod == nil

        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Button {
                    isCollapsed.toggle()
                } label: {
                    Text(l10n.spend)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Palette.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(l10n.spend)
                .accessibilityValue(isCollapsed ? (l10n.zh ? "已收起" : "Collapsed") : (l10n.zh ? "已展开" : "Expanded"))

                Spacer()

                if needsBillingDayPrompt {
                    Button {
                        preferences.selectedSettingsTab = .general
                        onOpenSettings()
                    } label: {
                        Text(l10n.zh ? "设置订阅日…" : "Set billing day…")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Palette.accent)
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(periodHeaderText)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(Palette.tertiary)
                        .lineLimit(1)
                        .panelTip("spend.period", center: tipCenter, alignment: .trailing) {
                            Tip(rows: [
                                Tip.Row(l10n.zh ? "本地扫描会话" : "Local sessions", "\(store.localReport.conversationCount)"),
                            ])
                        }
                }
            }

            if !isCollapsed {
                spendTabSwitcher(l10n: l10n)

                let projection = computeProjection(summary: summary, activePeriod: activePeriod)
                let convertedCost = preferences.convertUSD(summary.estimatedCostUSD)

                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .lastTextBaseline, spacing: 6) {
                            Button {
                                cycleCurrencyWithAnimation()
                            } label: {
                                Text(preferences.formatMoney(summary.estimatedCostUSD))
                                    .font(.system(size: 25, weight: .semibold, design: .monospaced))
                                    .tracking(-0.4)
                                    .foregroundStyle(Palette.text)
                                    .monospacedDigit()
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.55)
                                    .contentTransition(.numericText(value: convertedCost))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(l10n.zh ? "本期估算花费 \(preferences.formatMoney(summary.estimatedCostUSD))" : "Estimated spend \(preferences.formatMoney(summary.estimatedCostUSD))")
                            .accessibilityHint(l10n.zh ? "点击切换货币单位" : "Activate to switch display currency")
                            .panelTip("spend.cost", center: tipCenter, alignment: .leading) {
                                var rows: [Tip.Row] = []
                                if preferences.displayCurrency != .usd {
                                    let rateStr = String(format: "%.2f", preferences.currentExchangeRate)
                                    rows.append(Tip.Row(
                                        l10n.zh ? "参考汇率" : "FX rate",
                                        "1 USD ≈ \(preferences.displayCurrency.symbol)\(rateStr)"
                                    ))
                                }
                                let baseNote = l10n.zh
                                    ? "按各模型公开 API 单价折算本机历史会话消耗，并非订阅实际扣费。\n点击金额切换货币"
                                    : "Estimated from published API list prices for local sessions, not your subscription bill.\nClick the amount to change currency"
                                return Tip(
                                    title: l10n.zh ? "API 等价花费估算" : "API-equivalent spend estimate",
                                    rows: rows,
                                    note: baseNote
                                )
                            }

                            if let proj = projection {
                                let projCostStr = preferences.formatMoneyCompact(proj.costUSD)
                                let convertedProj = preferences.convertUSD(proj.costUSD)
                                Button {
                                    cycleCurrencyWithAnimation()
                                } label: {
                                    Text(l10n.zh ? "预计 \(projCostStr)" : "→ \(projCostStr)")
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .foregroundStyle(Palette.tertiary)
                                        .monospacedDigit()
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.7)
                                        .contentTransition(.numericText(value: convertedProj))
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(l10n.zh ? "预计总花费 \(projCostStr)" : "Projected spend \(projCostStr)")
                                .accessibilityHint(l10n.zh ? "点击切换货币单位" : "Activate to switch display currency")
                                .panelTip("spend.projected", center: tipCenter, alignment: .leading) {
                                    let note: String = {
                                        if proj.isRunRate {
                                            if preferences.selectedSpendTab == .month {
                                                return l10n.zh
                                                    ? "按本周期日均消耗推算。"
                                                    : "Extrapolated from current daily pace."
                                            }
                                            return l10n.zh
                                                ? "本周有效配额样本尚不足，暂按本周期日均消耗推算；累计到 ≥ 2% 用量与 5 次请求后自动切换为官方配额校准模型。"
                                                : "Not enough weekly quota samples yet; extrapolated from current daily pace until ≥ 2% usage and 5 requests."
                                        }
                                        return l10n.zh
                                            ? "结合多点斜率与历史周期先验推算用满 100% 周额度时的大致总量，仅供体感参考。"
                                            : "Calibrated from active-cycle slope and prior-cycle history assuming 100% weekly quota usage."
                                    }()
                                    return Tip(
                                        title: proj.isRunRate
                                            ? (l10n.zh ? "按当前节奏预计" : "Projected at current pace")
                                            : (l10n.zh ? "满额预计用量" : "Projected full-limit usage"),
                                        rows: [
                                            Tip.Row(l10n.zh ? "预计花费" : "Projected spend", projCostStr),
                                            Tip.Row(l10n.zh ? "预计 Tokens" : "Projected tokens", "~\(UsageFormatter.compactTokens(proj.tokens))"),
                                        ],
                                        note: note
                                    )
                                }
                            }
                        }

                        if summary.hasUnpricedModels {
                            Text(l10n.unpricedBadge)
                                .font(.system(size: 10))
                                .foregroundStyle(Palette.warning)
                                .panelTip("spend.unpriced", center: tipCenter, alignment: .leading) {
                                    Tip(
                                        title: l10n.zh ? "未收录单价的模型" : "Unpriced models",
                                        note: summary.unpricedModels.joined(separator: ", ")
                                    )
                                }
                        } else if let period = activePeriod {
                            let dayLabel = l10n.zh
                                ? "第 \(period.currentDay) / \(period.totalDays) 天"
                                : "Day \(period.currentDay) of \(period.totalDays)"
                            let extraPart: (text: String, numeric: Double) = {
                                if let proj = projection {
                                    let left = max(0, proj.remainingCostUSD)
                                    let leftStr = preferences.formatMoneyCompact(left)
                                    return (l10n.zh ? " · 预计还剩 \(leftStr)" : " · \(leftStr) left", preferences.convertUSD(left))
                                }
                                return ("", 0)
                            }()
                            Text(dayLabel + extraPart.text)
                                .font(.system(size: 10.5, design: .monospaced))
                                .monospacedDigit()
                                .contentTransition(.numericText(value: extraPart.numeric))
                                .foregroundStyle(Palette.tertiary)
                        } else {
                            Text(l10n.zh ? "当天" : "Today")
                                .font(.system(size: 10.5))
                                .foregroundStyle(Palette.tertiary)
                        }
                    }

                    Spacer()

                    if preferences.spendSectionDensity == .detailed, !store.localReport.dailyTrend.isEmpty {
                        MiniBarsView(
                            points: store.localReport.dailyTrend,
                            highlightIndex: max(0, store.localReport.dailyTrend.count - 1),
                            hoverResetToken: hoverResetToken,
                            tipCenter: tipCenter,
                            isChinese: l10n.zh,
                            formatMoney: { preferences.formatMoney($0) }
                        )
                    }
                }

                // Compact summary row: Tokens · Requests · Today
                HStack {
                    inlineStat(
                        label: l10n.tokens,
                        value: UsageFormatter.compactTokens(summary.totalTokens),
                        numericValue: Double(summary.totalTokens)
                    )
                    .panelTip("spend.tokens", center: tipCenter, alignment: .leading) {
                        var rows: [Tip.Row] = [
                            Tip.Row(l10n.input, "\(summary.uncachedInputTokens)", dot: Palette.input),
                            Tip.Row(l10n.output, "\(summary.outputTokens)", dot: Palette.output),
                            Tip.Row(l10n.cacheRead, "\(summary.cacheReadTokens)", dot: Palette.cacheRead),
                        ]
                        if summary.thinkingTokens > 0 {
                            let sharePct = Int((summary.thinkingShare * 100.0).rounded())
                            rows.append(Tip.Row(
                                l10n.zh ? "思考 Token" : "Thinking",
                                "\(UsageFormatter.compactTokens(summary.thinkingTokens)) (\(sharePct)%)",
                                color: Palette.accent
                            ))
                        }
                        return Tip(
                            title: l10n.zh ? "总 Token 构成" : "Total tokens",
                            rows: rows
                        )
                    }
                    Spacer()
                    inlineStat(
                        label: l10n.requests,
                        value: "\(summary.requestCount)",
                        numericValue: Double(summary.requestCount)
                    )
                    .panelTip("spend.requests", center: tipCenter, alignment: .center) {
                        Tip(
                            l10n.zh
                                ? "当前周期内本机记录到的模型响应总次数（含桌面端与 agy CLI）。"
                                : "Total recorded model responses on this Mac in the selected period."
                        )
                    }
                    Spacer()
                    inlineStat(
                        label: l10n.todayShort,
                        value: preferences.formatMoney(store.localReport.today.estimatedCostUSD),
                        numericValue: preferences.convertUSD(store.localReport.today.estimatedCostUSD)
                    )
                    .panelTip("spend.today", center: tipCenter, alignment: .trailing) {
                        let resetNote: String? = {
                            if preferences.selectedSpendTab == .week,
                               store.localReport.today.estimatedCostUSD > store.localReport.week.estimatedCostUSD + 0.01,
                               let weekStart = store.localReport.weekPeriod?.start {
                                let hhmm = CachedFormatters.hhmm.string(from: weekStart)
                                return l10n.zh
                                    ? "今日自 00:00 起算，包含今天 \(hhmm) 本周期重置前的消耗。"
                                    : "Today starts at 00:00 and includes spend before today's \(hhmm) weekly reset."
                            }
                            return nil
                        }()
                        return Tip(
                            title: l10n.zh ? "今日消耗" : "Today's spend",
                            rows: [
                                Tip.Row("Tokens", UsageFormatter.compactTokens(store.localReport.today.totalTokens)),
                                Tip.Row(l10n.requests, "\(store.localReport.today.requestCount)"),
                                Tip.Row(l10n.cacheHitRate, UsageFormatter.percentageOneDecimal(store.localReport.today.cacheHitRate)),
                            ],
                            note: resetNote
                        )
                    }
                }

                // Token breakdown columns with colored dots
                HStack(spacing: 0) {
                    tokenDotColumn(
                        dot: Palette.input,
                        label: l10n.input,
                        value: UsageFormatter.compactTokens(summary.uncachedInputTokens),
                        numericValue: Double(summary.uncachedInputTokens)
                    )
                    .panelTip("spend.input", center: tipCenter, alignment: .leading) {
                        Tip(
                            l10n.zh
                                ? "未命中缓存、新发送给模型的输入 token。"
                                : "Uncached input tokens sent fresh to the model."
                        )
                    }
                    tokenDotColumn(
                        dot: Palette.output,
                        label: l10n.output,
                        value: UsageFormatter.compactTokens(summary.outputTokens),
                        numericValue: Double(summary.outputTokens)
                    )
                    .panelTip("spend.output", center: tipCenter, alignment: .center) {
                        if summary.thinkingTokens > 0 {
                            let sharePct = Int((summary.thinkingShare * 100.0).rounded())
                            return Tip(
                                title: l10n.output,
                                rows: [
                                    Tip.Row(l10n.zh ? "思考 Token" : "Thinking", "\(UsageFormatter.compactTokens(summary.thinkingTokens)) (\(sharePct)%)", color: Palette.accent),
                                    Tip.Row(l10n.zh ? "可见输出" : "Visible", UsageFormatter.compactTokens(max(0, summary.outputTokens - summary.thinkingTokens))),
                                ],
                                note: l10n.zh
                                    ? "模型生成的回复 token（包含内部思考推理 token）。"
                                    : "Output tokens generated by the model (including thinking tokens)."
                            )
                        }
                        return Tip(
                            l10n.zh
                                ? "模型生成的回复 token（包含内部思考推理 token）。"
                                : "Output tokens generated by the model (including thinking tokens)."
                        )
                    }
                    tokenDotColumn(
                        dot: Palette.cacheRead,
                        label: l10n.cacheRead,
                        value: UsageFormatter.compactTokens(summary.cacheReadTokens),
                        numericValue: Double(summary.cacheReadTokens)
                    )
                    .panelTip("spend.cacheRead", center: tipCenter, alignment: .trailing) {
                        Tip(
                            l10n.zh
                                ? "直接复用上下文缓存的输入 token，按低价折扣计费。"
                                : "Input tokens served from prompt cache at discounted read rates."
                        )
                    }
                }

                // Cache hit rate bar
                let cacheRateStr = summary.totalInputTokens > 0
                    ? UsageFormatter.percentageOneDecimal(summary.cacheHitRate)
                    : "--"
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(l10n.cacheHitRate)
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.text)
                        Spacer()
                        if summary.cacheSavingsUSD > 0 {
                            Text("\(l10n.savedPrefix)\(preferences.formatMoney(summary.cacheSavingsUSD))")
                                .font(.system(size: 11, design: .monospaced))
                                .monospacedDigit()
                                .contentTransition(.numericText(value: preferences.convertUSD(summary.cacheSavingsUSD)))
                                .foregroundStyle(Palette.tertiary)
                                .panelTip("spend.saved.bar", center: tipCenter, alignment: .trailing) {
                                    Tip(
                                        l10n.zh
                                            ? "如果没有 Prompt Caching，这些命中缓存的 token 需要按原价计费。"
                                            : "Without prompt caching, these tokens would be billed at full input price."
                                    )
                                }
                        }
                        Text(cacheRateStr)
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .monospacedDigit()
                            .contentTransition(.numericText(value: summary.cacheHitRate))
                            .foregroundStyle(Palette.text)
                    }

                    ThinBar(
                        fraction: summary.cacheHitRate,
                        color: Color.white.opacity(0.45),
                        height: 3.5,
                        accessibilityLabelText: l10n.cacheHitRate,
                        accessibilityValueText: cacheRateStr
                    )
                }
                .contentShape(Rectangle())
                .panelTip("spend.cacheRate", center: tipCenter, alignment: .center) {
                    Tip(
                        title: l10n.cacheHitRate,
                        rows: [
                            Tip.Row(l10n.cacheRead, UsageFormatter.compactTokens(summary.cacheReadTokens), dot: Palette.cacheRead),
                            Tip.Row(l10n.input, UsageFormatter.compactTokens(summary.uncachedInputTokens), dot: Palette.input),
                        ],
                        note: l10n.zh
                            ? "缓存命中 token 占全部输入 token（新增输入 + 缓存命中）的比例。"
                            : "Share of all input tokens served from prompt cache."
                    )
                }

                // Per-model breakdown (precomputed via onChange so hovers/animations do zero apportionment work)
                if preferences.spendSectionDensity == .detailed, !cachedModelRows.isEmpty {
                    VStack(spacing: 5) {
                        ForEach(cachedModelRows) { row in
                            HStack(spacing: 8) {
                                Text(row.name)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Palette.secondary)
                                    .lineLimit(1)
                                Spacer()
                                Text(row.shareText)
                                    .font(.system(size: 11, design: .monospaced))
                                    .monospacedDigit()
                                    .contentTransition(.numericText(value: row.shareValue))
                                    .foregroundStyle(Palette.tertiary)
                                    .frame(width: 44, alignment: .trailing)
                                if let amountText = row.amountText {
                                    Text(amountText)
                                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                        .monospacedDigit()
                                        .contentTransition(.numericText(value: preferences.convertUSD(row.costUSD)))
                                        .foregroundStyle(Palette.text)
                                        .frame(minWidth: 62, alignment: .trailing)
                                } else {
                                    Text(l10n.unpricedLabel)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(Palette.warning)
                                        .frame(minWidth: 62, alignment: .trailing)
                                }
                            }
                            .contentShape(Rectangle())
                            .panelTip("model.\(preferences.selectedSpendTab.rawValue).\(row.id)", center: tipCenter, alignment: .center) {
                                if row.members.count == 1, let model = row.members.first {
                                    var tipRows: [Tip.Row] = [
                                        Tip.Row(l10n.input, UsageFormatter.compactTokens(model.uncachedInputTokens), dot: Palette.input),
                                        Tip.Row(l10n.output, UsageFormatter.compactTokens(model.outputTokens), dot: Palette.output),
                                        Tip.Row(l10n.cacheRead, UsageFormatter.compactTokens(model.cacheReadTokens), dot: Palette.cacheRead),
                                    ]
                                    if model.thinkingTokens > 0 {
                                        let sharePct = Int((model.thinkingShare * 100.0).rounded())
                                        tipRows.append(Tip.Row(
                                            l10n.zh ? "思考 Token" : "Thinking",
                                            "\(UsageFormatter.compactTokens(model.thinkingTokens)) (\(sharePct)%)",
                                            color: Palette.accent
                                        ))
                                    }
                                    tipRows.append(Tip.Row(l10n.cacheHitRate, UsageFormatter.percentageOneDecimal(model.cacheHitRate), separated: true))
                                    tipRows.append(Tip.Row(l10n.requests, "\(model.requestCount)"))
                                    if let saved = model.cacheSavingsUSD, saved > 0 {
                                        tipRows.append(Tip.Row(l10n.zh ? "缓存节省" : "Cache saved", preferences.formatMoney(saved), color: Palette.safeGreen))
                                    }
                                    if model.hasNonSoloSources {
                                        for (srcIdx, src) in model.sourceBreakdown.prefix(3).enumerated() {
                                            let pct = UsageFormatter.percentageOneDecimal(src.share)
                                            let countText = l10n.zh ? "\(src.conversationCount) 会话" : "\(src.conversationCount) sess"
                                            let label = srcIdx == 0
                                                ? (l10n.zh ? "来源 · \(src.mode.displayName(zh: true))" : "Source · \(src.mode.displayName(zh: false))")
                                                : src.mode.displayName(zh: l10n.zh)
                                            tipRows.append(Tip.Row(
                                                label,
                                                "\(pct) · \(countText)",
                                                color: src.mode == .teamwork ? Palette.warning : Palette.secondary,
                                                separated: srcIdx == 0
                                            ))
                                        }
                                    }
                                    return Tip(title: model.displayName, rows: tipRows)
                                } else {
                                    let title = l10n.zh ? "其他 \(row.members.count) 个模型" : "\(row.members.count) other models"
                                    let tipRows = row.members.map { m -> Tip.Row in
                                        let detail = l10n.zh
                                            ? "\(m.requestCount) 次 · \(UsageFormatter.compactTokens(m.totalTokens))"
                                            : "\(m.requestCount) req · \(UsageFormatter.compactTokens(m.totalTokens))"
                                        let sourceSubtitle: String?
                                        let sourceColor: Color?
                                        if m.hasNonSoloSources {
                                            let parts = m.sourceBreakdown.prefix(2).map { src -> String in
                                                let pct = UsageFormatter.percentageOneDecimal(src.share)
                                                let name = src.mode.displayName(zh: l10n.zh)
                                                if src.mode != .solo {
                                                    return l10n.zh
                                                        ? "\(name) \(pct)（\(src.conversationCount) 子会话）"
                                                        : "\(name) \(pct) (\(src.conversationCount) sub)"
                                                }
                                                return "\(name) \(pct)"
                                            }
                                            let prefix = l10n.zh ? "来源：" : "Source: "
                                            sourceSubtitle = prefix + parts.joined(separator: " · ")
                                            sourceColor = m.sourceBreakdown.first?.mode == .teamwork ? Palette.warning : Palette.tertiary
                                        } else {
                                            sourceSubtitle = nil
                                            sourceColor = nil
                                        }
                                        return Tip.Row(
                                            m.displayName,
                                            detail,
                                            subtitle: sourceSubtitle,
                                            subtitleColor: sourceColor
                                        )
                                    }
                                    return Tip(title: title, rows: tipRows)
                                }
                            }
                        }
                    }
                    .padding(.top, 1)
                }
            }
        }
        .padding(.horizontal, Metrics.padding)
        .padding(.vertical, 10)
        .onChange(of: hoverResetToken) { _, _ in
            hoveredTab = nil
        }
        .onChange(of: modelRowsKey, initial: true) { _, key in
            cachedModelRows = Self.buildModelDisplayRows(
                models: key.models,
                totalCostUSD: key.totalCostUSD,
                currency: key.currency,
                ratePerUSD: key.rate,
                isChinese: key.isChinese
            )
        }
    }

    private func cycleCurrencyWithAnimation() {
        if reduceMotion {
            preferences.cycleCurrency()
        } else {
            withAnimation(.easeOut(duration: 0.22)) {
                preferences.cycleCurrency()
            }
        }
        store.onMenuBarUpdate?()
    }

    private func spendTabSwitcher(l10n: L10n) -> some View {
        let allTabs = SpendWindowTab.allCases
        let selectedIndex = CGFloat(allTabs.firstIndex(of: preferences.selectedSpendTab) ?? 0)
        return HStack(spacing: 2) {
            ForEach(allTabs) { tab in
                let selected = preferences.selectedSpendTab == tab
                let hovered = hoveredTab == tab && !selected
                Button {
                    guard preferences.selectedSpendTab != tab else { return }
                    if reduceMotion {
                        preferences.selectedSpendTab = tab
                    } else {
                        withAnimation(.timingCurve(0.25, 0.1, 0.25, 1, duration: 0.3)) {
                            preferences.selectedSpendTab = tab
                        }
                    }
                } label: {
                    ZStack {
                        Text(tab.label(l10n: l10n))
                            .font(.system(size: 11.5, weight: .regular))
                            .foregroundStyle(hovered ? Palette.text.opacity(0.8) : Palette.secondary)
                            .opacity(selected ? 0 : 1)
                        Text(tab.label(l10n: l10n))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Palette.text)
                            .opacity(selected ? 1 : 0)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(hovered ? Palette.hover : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? [.isSelected] : [])
                .onHover { inside in
                    let update = {
                        if inside {
                            hoveredTab = tab
                        } else if hoveredTab == tab {
                            hoveredTab = nil
                        }
                    }
                    if reduceMotion {
                        update()
                    } else {
                        withAnimation(.easeOut(duration: 0.12)) {
                            update()
                        }
                    }
                }
            }
        }
        .background(alignment: .leading) {
            GeometryReader { geo in
                let width = (geo.size.width - 2 * CGFloat(allTabs.count - 1)) / CGFloat(allTabs.count)
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Palette.controlSelected)
                    .frame(width: max(0, width), height: geo.size.height)
                    .offset(x: selectedIndex * (width + 2))
            }
        }
        .padding(2)
        .background(Palette.controlSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func computeProjection(
        summary: UsageWindowSummary,
        activePeriod: BillingPeriodInfo?
    ) -> SpendProjection? {
        switch preferences.selectedSpendTab {
        case .today:
            return nil
        case .month:
            return UsageAggregator.projectMonth(
                summary: summary,
                period: activePeriod,
                trailing7dCostUSD: store.localReport.trailing7dCostUSD,
                trailing7dTokens: store.localReport.trailing7dTokens
            )
        case .week:
            let calibrated: (cost: Double, tokens: Int)? = {
                if let est = store.weeklyCapacityEstimate, est.fullCostUSD > 0, est.fullCostUSD.isFinite {
                    return (est.fullCostUSD, max(0, est.fullTokens))
                }
                if preferences.savedFullWeekCostUSD > 0, preferences.savedFullWeekCostUSD.isFinite {
                    return (preferences.savedFullWeekCostUSD, max(0, preferences.savedFullWeekTokens))
                }
                return nil
            }()
            return UsageAggregator.projectWeek(
                summary: summary,
                period: activePeriod,
                calibratedFullWeekCostUSD: calibrated?.cost,
                calibratedFullWeekTokens: calibrated?.tokens,
                officialWeeklyUsedFraction: store.officialReport.primaryWeekly?.usedFraction,
                officialQuotaIsStale: store.officialReport.isStale,
                officialWeeklyResetElapsed: store.officialReport.primaryWeekly?.isResetElapsed ?? false,
                calibrationWeekGeminiCostUSD: store.calibrationWeekGeminiCostUSD
            )
        }
    }

    private struct ModelDisplayRow: Identifiable {
        let id: String
        let name: String
        let shareText: String
        let shareValue: Double
        let amountText: String?
        let costUSD: Double
        let members: [ModelUsageSummary]
    }

    private static func buildModelDisplayRows(
        models: [ModelUsageSummary],
        totalCostUSD: Double,
        currency: DisplayCurrency,
        ratePerUSD: Double,
        isChinese: Bool
    ) -> [ModelDisplayRow] {
        guard !models.isEmpty else { return [] }
        let keep = models.count > 3 ? 2 : models.count
        var groups: [(id: String, name: String, members: [ModelUsageSummary])] = models.prefix(keep).map {
            (id: $0.id, name: $0.displayName, members: [$0])
        }
        let remainder = Array(models.dropFirst(keep))
        if !remainder.isEmpty {
            groups.append((id: "__other__", name: isChinese ? "其他" : "Other", members: remainder))
        }

        let groupCosts: [Double] = groups.map { grp in
            grp.members.reduce(0.0) { $0 + ($1.estimatedCostUSD ?? 0) }
        }
        let hasPricedCost = totalCostUSD > 0 && groupCosts.reduce(0, +) > 0
        let weights: [Double] = hasPricedCost
            ? groupCosts
            : groups.map { grp in Double(grp.members.reduce(0) { $0 + $1.totalTokens }) }

        let weightSum = max(1e-9, weights.reduce(0, +))
        let shareTexts = UsageFormatter.apportionedShares(weights)
        let amountTexts = hasPricedCost
            ? UsageFormatter.apportionedMoney(
                totalUSD: totalCostUSD,
                partsUSD: groupCosts,
                currency: currency,
                ratePerUSD: ratePerUSD
            )
            : []

        return groups.indices.map { idx in
            let grp = groups[idx]
            let allUnpriced = grp.members.allSatisfy { $0.estimatedCostUSD == nil }
            let amountText: String? = allUnpriced
                ? nil
                : (hasPricedCost ? amountTexts[idx] : UsageFormatter.money(groupCosts[idx], currency: currency, ratePerUSD: ratePerUSD))
            return ModelDisplayRow(
                id: grp.id,
                name: grp.name,
                shareText: shareTexts[idx],
                shareValue: weights[idx] / weightSum,
                amountText: amountText,
                costUSD: groupCosts[idx],
                members: grp.members
            )
        }
    }

    private func inlineStat(label: String, value: String, numericValue: Double? = nil) -> some View {
        HStack(spacing: 5) {
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(Palette.tertiary)
            Group {
                if let numericValue {
                    Text(value)
                        .contentTransition(.numericText(value: numericValue))
                } else {
                    Text(value)
                        .contentTransition(.numericText())
                }
            }
            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
            .monospacedDigit()
            .foregroundStyle(Palette.text)
        }
    }

    private func tokenDotColumn(dot: Color, label: String, value: String, numericValue: Double? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Circle()
                    .fill(dot)
                    .frame(width: 5, height: 5)
                Text(label)
                    .font(.system(size: 10))
                    .foregroundStyle(Palette.tertiary)
            }
            Group {
                if let numericValue {
                    Text(value)
                        .contentTransition(.numericText(value: numericValue))
                } else {
                    Text(value)
                        .contentTransition(.numericText())
                }
            }
            .font(.system(size: 12.5, weight: .medium, design: .monospaced))
            .monospacedDigit()
            .foregroundStyle(Palette.text)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
