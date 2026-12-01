import SwiftUI
import UsageCore

/// Self-contained panel section for observing Antigravity's background 3-stage safety audit overhead.
/// Intentionally decoupled from `PanelView` so the entire feature can be removed cleanly if Google
/// stops billing internal safety audits against user quotas.
struct SafetyAuditSectionView: View {
    @Bindable var store: UsageMonitorStore
    @Bindable var preferences: AppPreferences
    @Bindable var tipCenter: TipCenter

    @LocalState private var isCollapsedOverride: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let l10n = preferences.l10n
        let zh = l10n.zh
        let tab = preferences.selectedSafetyAuditTab
        let audit = activeAuditSummary(for: tab)
        let visible = activeVisibleSummary(for: tab)
        let isSimpleDensity = preferences.safetyAuditSectionDensity == .simple
        let isCollapsed = isCollapsedOverride || isSimpleDensity
        let sevColor = severityColor(audit: audit, visibleCostUSD: visible.geminiCostUSD)

        VStack(alignment: .leading, spacing: 8) {
            headerRow(
                audit: audit,
                visible: visible,
                tab: tab,
                isCollapsed: isCollapsed,
                isSimpleDensity: isSimpleDensity,
                sevColor: sevColor,
                l10n: l10n
            )

            if !isCollapsed {
                if !audit.hasCloudOverhead {
                    HStack {
                        Text(zh ? "当前窗口无后台安全审查消耗" : "No background safety audit burn in this window")
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.tertiary)
                        Spacer()
                        Text("1.00×")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(Palette.safeGreen)
                    }
                    .contentShape(Rectangle())
                    .panelTip("audit.idle", center: tipCenter, alignment: .center) {
                        detailTip(audit: audit, visible: visible, tab: tab, zh: zh)
                    }
                } else {
                    expandedStyle2Body(
                        audit: audit,
                        visible: visible,
                        tab: tab,
                        sevColor: sevColor,
                        zh: zh
                    )
                }
            }
        }
        .padding(.horizontal, Metrics.padding)
        .padding(.vertical, isCollapsed ? 8.5 : 10)
    }

    // MARK: - Header Row (Unified SF chevron + Collapsed Multiplier/Count + [5h | 今日 | 本周] Capsule)

    private func headerRow(
        audit: SafetyAuditWindowSummary,
        visible: UsageWindowSummary,
        tab: SafetyAuditWindowTab,
        isCollapsed: Bool,
        isSimpleDensity: Bool,
        sevColor: Color,
        l10n: L10n
    ) -> some View {
        let zh = l10n.zh
        return HStack(spacing: 6) {
            Button {
                if isSimpleDensity {
                    preferences.safetyAuditSectionDensity = .detailed
                    isCollapsedOverride = false
                } else {
                    isCollapsedOverride.toggle()
                }
            } label: {
                HStack(spacing: 5) {
                    Text(l10n.safetyAudit)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Palette.secondary)
                        .lineLimit(1)
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Palette.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(l10n.safetyAudit)
            .accessibilityValue(isCollapsed ? (zh ? "已收起" : "Collapsed") : (zh ? "已展开" : "Expanded"))

            Spacer(minLength: 4)

            if isCollapsed {
                collapsedInlineSummary(
                    audit: audit,
                    visible: visible,
                    tab: tab,
                    sevColor: sevColor,
                    zh: zh
                )
            } else if audit.rateLimit429Count > 0 {
                HStack(spacing: 4) {
                    Circle()
                        .fill(Palette.critical)
                        .frame(width: 5, height: 5)
                    Text("429×\(audit.rateLimit429Count)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(Palette.critical)
                }
                .contentShape(Rectangle())
                .panelTip("audit.header.429", center: tipCenter, alignment: .trailing) {
                    detailTip(audit: audit, visible: visible, tab: tab, zh: zh)
                }
            }

            windowCapsuleSwitcher(zh: zh)
        }
    }

    private func collapsedInlineSummary(
        audit: SafetyAuditWindowSummary,
        visible: UsageWindowSummary,
        tab: SafetyAuditWindowTab,
        sevColor: Color,
        zh: Bool
    ) -> some View {
        Group {
            if !audit.hasCloudOverhead {
                Text("1.00×")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(Palette.safeGreen)
            } else {
                let multText = formatMultiplier(audit: audit, visibleCostUSD: visible.geminiCostUSD)
                HStack(spacing: 4.5) {
                    Circle()
                        .fill(sevColor)
                        .frame(width: 5, height: 5)
                    Text(multText)
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(sevColor)
                    Text("·")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Palette.quaternary)
                    if audit.rateLimit429Count > 0 {
                        Text("429×\(audit.rateLimit429Count)")
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(Palette.critical)
                    } else if audit.stage3Calls > 0 {
                        Text(zh ? "\(audit.stage3Calls)次" : "\(audit.stage3Calls)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(Palette.secondary)
                    } else {
                        Text(zh ? "S2 \(audit.stage2Calls)次" : "S2 \(audit.stage2Calls)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(Palette.secondary)
                    }
                }
            }
        }
        .contentShape(Rectangle())
        .panelTip("audit.collapsed", center: tipCenter, alignment: .trailing) {
            detailTip(audit: audit, visible: visible, tab: tab, zh: zh)
        }
    }

    private func windowCapsuleSwitcher(zh: Bool) -> some View {
        HStack(spacing: 1) {
            ForEach(SafetyAuditWindowTab.allCases) { item in
                let selected = preferences.selectedSafetyAuditTab == item
                Button {
                    guard preferences.selectedSafetyAuditTab != item else { return }
                    if reduceMotion {
                        preferences.selectedSafetyAuditTab = item
                    } else {
                        withAnimation(.easeOut(duration: 0.16)) {
                            preferences.selectedSafetyAuditTab = item
                        }
                    }
                } label: {
                    Text(item.label(zh: zh))
                        .font(.system(size: 10, weight: selected ? .medium : .regular))
                        .foregroundStyle(selected ? Palette.text : Palette.tertiary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(
                            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                .fill(selected ? Palette.controlSelected : Color.clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
        .padding(1.5)
        .background(Palette.controlSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    // MARK: - Style 2 Expanded Body (Limits-Sibling Compact Bar)

    private func expandedStyle2Body(
        audit: SafetyAuditWindowSummary,
        visible: UsageWindowSummary,
        tab: SafetyAuditWindowTab,
        sevColor: Color,
        zh: Bool
    ) -> some View {
        let visibleGeminiCost = visible.geminiCostUSD
        let share = audit.overheadShare(visibleCostUSD: visibleGeminiCost)
        let sharePctInt = safePercentageInt(share)
        let multValue = audit.burnMultiplier(visibleCostUSD: visibleGeminiCost) ?? 1.0
        let multText = formatMultiplier(audit: audit, visibleCostUSD: visibleGeminiCost)
        let costText = "+\(preferences.formatMoney(audit.estimatedCostUSD))"
        let convertedCost = preferences.convertUSD(audit.estimatedCostUSD)

        let leftFoot: String = {
            if audit.stage3Calls > 0 {
                let fpText = audit.stage3CompletedCalls > 0
                    ? "\(safePercentageInt(audit.stage3FalsePositiveRate))%"
                    : "--"
                let failSuffix: String = {
                    guard audit.stage3Failed > 0 else { return "" }
                    return zh ? "（失败 \(audit.stage3Failed)）" : " (\(audit.stage3Failed) err)"
                }()
                let avgStr = compactChars(audit.stage3AverageChars)
                return zh
                    ? "S3 \(audit.stage3Calls)次 · 误报 \(fpText)\(failSuffix) · 均 \(avgStr)"
                    : "S3 \(audit.stage3Calls) · \(fpText) FP\(failSuffix) · avg \(avgStr)"
            }
            let avgS2 = compactChars(audit.stage2AverageChars)
            return zh
                ? "S2 预检 \(audit.stage2Calls)次 · 均 \(avgS2)"
                : "S2 \(audit.stage2Calls) checks · avg \(avgS2)"
        }()

        let rightFoot = "~\(UsageFormatter.compactTokens(audit.estimatedInputTokens)) tok"

        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(zh ? "额外消耗" : "Extra burn")
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(Palette.text)

                Button {
                    if reduceMotion {
                        preferences.cycleCurrency()
                    } else {
                        withAnimation(.easeOut(duration: 0.22)) {
                            preferences.cycleCurrency()
                        }
                    }
                    store.onMenuBarUpdate?()
                } label: {
                    Text(zh ? "\(costText) · 占 \(sharePctInt)%" : "\(costText) · \(sharePctInt)%")
                        .font(.system(size: 11, design: .monospaced))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: convertedCost))
                        .foregroundStyle(Palette.tertiary)
                        .lineLimit(1)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(zh ? "额外消耗 \(costText)，占比 \(sharePctInt)%" : "Extra burn \(costText), \(sharePctInt)%")
                .accessibilityHint(zh ? "点击切换货币单位" : "Activate to switch display currency")

                Spacer(minLength: 4)

                Text(multText)
                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: multValue.isFinite ? multValue : 1.0))
                    .foregroundStyle(sevColor)
            }

            dualShareBar(hiddenFraction: share, hiddenColor: sevColor, zh: zh, sharePctInt: sharePctInt)

            HStack(spacing: 6) {
                Text(leftFoot)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(Palette.tertiary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(rightFoot)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(Palette.tertiary)
                    .lineLimit(1)
            }

            if audit.rateLimit429Count > 0 || audit.stage3ParentFallbackCalls > 0 {
                HStack(spacing: 6) {
                    HStack(spacing: 4.5) {
                        Circle()
                            .fill(Palette.critical)
                            .frame(width: 5, height: 5)
                        Text(alertLineText(audit: audit, zh: zh))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Palette.critical)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if audit.totalBlockedSeconds >= 1 {
                        Text(formatBlockedDuration(audit.totalBlockedSeconds, zh: zh))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(Palette.critical.opacity(0.85))
                    }
                }
                .padding(.top, 1)
            }
        }
        .contentShape(Rectangle())
        .panelTip("audit.body", center: tipCenter, alignment: .center) {
            detailTip(audit: audit, visible: visible, tab: tab, zh: zh)
        }
    }

    private func dualShareBar(hiddenFraction: Double, hiddenColor: Color, zh: Bool, sharePctInt: Int) -> some View {
        let clampedHidden = hiddenFraction.isFinite ? max(0, min(1, hiddenFraction)) : 0
        return GeometryReader { geo in
            let w = geo.size.width
            let gap: CGFloat = (clampedHidden > 0.01 && clampedHidden < 0.99) ? 1.5 : 0
            let usable = max(0, w - gap)
            let hiddenW = clampedHidden > 0 ? max(4, usable * clampedHidden) : 0
            let visibleW = max(0, usable - hiddenW)

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Palette.track)
                HStack(spacing: gap) {
                    if visibleW > 0 {
                        UnevenRoundedRectangle(
                            topLeadingRadius: 2,
                            bottomLeadingRadius: 2,
                            bottomTrailingRadius: hiddenW > 0 ? 0.5 : 2,
                            topTrailingRadius: hiddenW > 0 ? 0.5 : 2
                        )
                        .fill(Palette.accent.opacity(0.75))
                        .frame(width: visibleW)
                    }
                    if hiddenW > 0 {
                        UnevenRoundedRectangle(
                            topLeadingRadius: visibleW > 0 ? 0.5 : 2,
                            bottomLeadingRadius: visibleW > 0 ? 0.5 : 2,
                            bottomTrailingRadius: 2,
                            topTrailingRadius: 2
                        )
                        .fill(hiddenColor)
                        .frame(width: hiddenW)
                    }
                }
            }
        }
        .frame(height: 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(zh ? "后台审查消耗占比" : "Safety audit overhead share")
        .accessibilityValue("\(sharePctInt)%")
    }

    // MARK: - Detail Hover Tip

    private func detailTip(
        audit: SafetyAuditWindowSummary,
        visible: UsageWindowSummary,
        tab: SafetyAuditWindowTab,
        zh: Bool
    ) -> Tip {
        let windowTitle: String = {
            switch tab {
            case .fiveHour: return zh ? "5h 窗口" : "5-hour window"
            case .today: return zh ? "今日" : "Today"
            case .week: return zh ? "本周" : "This week"
            }
        }()

        let visibleGeminiCost = visible.geminiCostUSD
        let multText = formatMultiplier(audit: audit, visibleCostUSD: visibleGeminiCost)
        let totalShare = audit.overheadShare(visibleCostUSD: visibleGeminiCost)
        let s3Share = audit.stage3OverheadShare(visibleCostUSD: visibleGeminiCost)
        let costStr = "+\(preferences.formatMoney(audit.estimatedCostUSD))"

        var rows: [Tip.Row] = [
            Tip.Row(
                zh ? "额外 API 等效费用" : "Extra API-equiv. cost",
                audit.hasCloudOverhead ? "\(costStr) (\(multText))" : "\(preferences.formatMoney(0)) (1.00×)",
                color: audit.hasCloudOverhead ? severityColor(audit: audit, visibleCostUSD: visibleGeminiCost) : Palette.safeGreen
            ),
        ]

        if audit.hasCloudOverhead,
           let quotaEst = estimatedQuotaDrainText(tab: tab, s3Share: s3Share, totalShare: totalShare, zh: zh) {
            rows.append(Tip.Row(zh ? "估算多消耗配额" : "Est. quota drain", quotaEst))
        }

        let fpPct = audit.stage3CompletedCalls > 0 ? "\(safePercentageInt(audit.stage3FalsePositiveRate))%" : "--"
        let s3FailSuffix = audit.stage3Failed > 0
            ? (zh ? "（失败 \(audit.stage3Failed)）" : " (\(audit.stage3Failed) err)")
            : ""
        rows.append(Tip.Row(
            zh ? "S3 深度复审" : "Stage 3 deep audit",
            zh ? "\(audit.stage3Calls) 次 · 误报 \(fpPct)\(s3FailSuffix)" : "\(audit.stage3Calls) · \(fpPct) FP\(s3FailSuffix)",
            separated: true
        ))
        if audit.stage3Calls > 0 {
            rows.append(Tip.Row(
                zh ? "S3 均长 / 总字符" : "S3 avg / total chars",
                "\(compactChars(audit.stage3AverageChars)) / \(compactChars(audit.stage3InputChars))"
            ))
        }
        rows.append(Tip.Row(
            zh ? "S2 云端预检" : "Stage 2 pre-check",
            zh ? "\(audit.stage2Calls) 次 · \(compactChars(audit.stage2InputChars))" : "\(audit.stage2Calls) · \(compactChars(audit.stage2InputChars))"
        ))
        if audit.stage1Total > 0 || audit.stage1Triggered > 0 {
            rows.append(Tip.Row(
                zh ? "S1 规则命中" : "Stage 1 triggered",
                zh ? "\(audit.stage1Triggered) / \(audit.stage1Total) 次" : "\(audit.stage1Triggered) / \(audit.stage1Total)"
            ))
        }
        let s2FailureBreakdown = formatFailureBreakdown(audit.stage2FailByKind, zh: zh)
        let failureVal: String = {
            let base = zh
                ? "\(audit.stage2Failed) / \(audit.stage3ParentFallbackCalls) 次"
                : "\(audit.stage2Failed) / \(audit.stage3ParentFallbackCalls)"
            return s2FailureBreakdown.isEmpty ? base : "\(base) (\(s2FailureBreakdown))"
        }()
        rows.append(Tip.Row(
            zh ? "S2 失败 / 强制升级 S3" : "S2 failures / forced S3",
            failureVal,
            color: (audit.rateLimit429Count > 0 || audit.stage3ParentFallbackCalls > 0 || audit.stage2Failed > 0) ? Palette.critical : nil
        ))

        let hiddenTokStr = "~\(UsageFormatter.compactTokens(audit.estimatedInputTokens))"
        let ratioSuffix: String = {
            guard let r = audit.uncachedInputRatio(visibleUncachedInputTokens: visible.geminiUncachedInputTokens), r.isFinite, r >= 0.05 else {
                return ""
            }
            return zh
                ? " (\(String(format: "%.1f×", r)) 可见)"
                : " (\(String(format: "%.1f×", r)) visible)"
        }()
        rows.append(Tip.Row(
            zh ? "隐藏未缓存输入" : "Hidden uncached input",
            hiddenTokStr + ratioSuffix,
            color: audit.estimatedInputTokens > 0 ? Palette.warning : nil,
            separated: true
        ))
        rows.append(Tip.Row(
            zh ? "累计阻塞等待" : "Blocked latency",
            formatBlockedDuration(audit.totalBlockedSeconds, zh: zh)
        ))

        if let lastS3 = store.safetyAuditReport.lastStage3At, store.safetyAuditReport.lastStage3Chars > 0 {
            let age = UsageFormatter.relativeAge(max(0, Date().timeIntervalSince(lastS3)), zh: zh)
            let chars = compactChars(store.safetyAuditReport.lastStage3Chars)
            rows.append(Tip.Row(
                zh ? "最近一次 S3" : "Latest Stage 3",
                zh ? "\(age) · \(chars) 字" : "\(age) · \(chars) chars"
            ))
        }

        if !audit.topStage1Reasons.isEmpty {
            for (idx, item) in audit.topStage1Reasons.prefix(3).enumerated() {
                rows.append(Tip.Row(
                    item.reason,
                    zh ? "\(item.count) 次" : "\(item.count)",
                    separated: idx == 0
                ))
            }
        }

        let note = zh
            ? "只读解析本地 Antigravity 日志，按 ~3.0 字/token 估算（S2 含 12K rubric）；S3 与主模型共享 Gemini 桶，S2 归属未证实故给出配额区间。点击金额切换货币。"
            : "Parsed read-only from local logs (~3.0 chars/tok, +12K S2 rubric). S3 shares the Gemini quota bucket; S2 billing is unconfirmed, so quota drain is shown as a range. Click amount to switch currency."

        return Tip(
            title: zh ? "后台审查明细（\(windowTitle)）" : "Safety audit details (\(windowTitle))",
            rows: rows,
            note: note
        )
    }

    // MARK: - Helpers

    private func activeAuditSummary(for tab: SafetyAuditWindowTab) -> SafetyAuditWindowSummary {
        switch tab {
        case .fiveHour: return store.safetyAuditReport.fiveHour
        case .today: return store.safetyAuditReport.today
        case .week: return store.safetyAuditReport.week
        }
    }

    private func activeVisibleSummary(for tab: SafetyAuditWindowTab) -> UsageWindowSummary {
        switch tab {
        case .fiveHour: return store.localReport.fiveHour
        case .today: return store.localReport.today
        case .week: return store.localReport.week
        }
    }

    private func severityColor(audit: SafetyAuditWindowSummary, visibleCostUSD: Double) -> Color {
        guard audit.hasCloudOverhead else { return Palette.safeGreen }
        let share = audit.overheadShare(visibleCostUSD: visibleCostUSD)
        if audit.rateLimit429Count > 0 || audit.stage3ParentFallbackCalls > 0 || share >= 0.35 {
            return Palette.critical
        }
        if share >= 0.15 || audit.stage3Calls > 0 {
            return Palette.warning
        }
        return Palette.safeGreen
    }

    private func formatMultiplier(audit: SafetyAuditWindowSummary, visibleCostUSD: Double) -> String {
        guard audit.hasCloudOverhead else { return "1.00×" }
        if let mult = audit.burnMultiplier(visibleCostUSD: visibleCostUSD), mult.isFinite {
            if mult >= 10 {
                return String(format: "%.1f×", mult)
            }
            return String(format: "%.2f×", mult)
        }
        return "+\(preferences.formatMoneyCompact(audit.estimatedCostUSD))"
    }

    private func estimatedQuotaDrainText(
        tab: SafetyAuditWindowTab,
        s3Share: Double,
        totalShare: Double,
        zh: Bool
    ) -> String? {
        guard totalShare.isFinite, totalShare > 0.005 else { return nil }
        let bucket: QuotaBucketEvaluation?
        let isWeekly: Bool
        switch tab {
        case .fiveHour:
            bucket = store.officialReport.primaryFiveHour
            isWeekly = false
        case .week:
            bucket = store.officialReport.primaryWeekly
            isWeekly = true
        case .today:
            return nil
        }
        guard let b = bucket, !b.isResetElapsed, b.usedFraction > 0 else { return nil }
        let usedPct = b.usedFraction * 100.0
        let upperPct = usedPct * totalShare
        let lowerPct = usedPct * (s3Share.isFinite ? max(0, s3Share) : 0)
        let suffix = isWeekly
            ? (zh ? String(format: "（本周已用 %.1f%%）", usedPct) : String(format: " (of %.1f%% weekly)", usedPct))
            : (zh ? String(format: "（占已用 %.1f%%）", usedPct) : String(format: " (of %.1f%% used)", usedPct))

        if lowerPct >= 0.05 && (upperPct - lowerPct) >= 0.1 {
            return zh
                ? String(format: "约 %.1f%%–%.1f%%%@", lowerPct, upperPct, suffix)
                : String(format: "~%.1f%%–%.1f%%%@", lowerPct, upperPct, suffix)
        }
        if lowerPct < 0.05 {
            return zh
                ? String(format: "≤%.1f%%%@", upperPct, suffix)
                : String(format: "≤%.1f%%%@", upperPct, suffix)
        }
        return zh
            ? String(format: "约 %.1f%%%@", upperPct, suffix)
            : String(format: "~%.1f%%%@", upperPct, suffix)
    }

    private func formatFailureBreakdown(_ byKind: [String: Int], zh: Bool) -> String {
        let orderedKeys: [(String, String, String)] = [
            ("429", "429", "429"),
            ("5xx", "5xx", "5xx"),
            ("4xx", "4xx", "4xx"),
            ("timeout", "超时", "timeout"),
            ("unmarshal", "解析", "unmarshal"),
            ("canceled", "取消", "canceled"),
            ("other", "其他", "other"),
        ]
        var parts: [String] = []
        for (key, zhLabel, enLabel) in orderedKeys {
            if let count = byKind[key], count > 0 {
                parts.append("\(zh ? zhLabel : enLabel) \(count)")
            }
        }
        return parts.joined(separator: " · ")
    }

    private func alertLineText(audit: SafetyAuditWindowSummary, zh: Bool) -> String {
        let breakdown = formatFailureBreakdown(audit.stage2FailByKind, zh: zh)
        if audit.stage3ParentFallbackCalls > 0 {
            let suffix = breakdown.isEmpty ? "" : (zh ? "（\(breakdown)）" : " (\(breakdown))")
            return zh
                ? "S2 失败触发 \(audit.stage3ParentFallbackCalls) 次强制升级 S3\(suffix)"
                : "\(audit.stage3ParentFallbackCalls) S2 failure fallback escalations\(suffix)"
        }
        return zh
            ? "触发 \(audit.rateLimit429Count) 次 429 限流"
            : "\(audit.rateLimit429Count) HTTP 429 rate limits"
    }

    private func compactChars(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.2fM", Double(count) / 1_000_000.0)
        }
        if count >= 1_000 {
            return String(format: "%.0fK", Double(count) / 1_000.0)
        }
        return "\(count)"
    }

    private func safePercentageInt(_ fraction: Double) -> Int {
        guard fraction.isFinite else { return 0 }
        let clamped = max(0, min(1, fraction))
        return Int((clamped * 100.0).rounded())
    }

    private func formatBlockedDuration(_ seconds: Double, zh: Bool) -> String {
        guard seconds.isFinite && seconds > 0 else { return zh ? "0 秒" : "0s" }
        let total = max(0, Int(min(seconds.rounded(), Double(Int.max / 2))))
        if total < 60 {
            return zh ? "\(total) 秒" : "\(total)s"
        }
        let mins = total / 60
        let secs = total % 60
        if mins < 60 {
            return zh ? "\(mins)分 \(secs)秒" : "\(mins)m \(secs)s"
        }
        let hrs = mins / 60
        let remMins = mins % 60
        return zh ? "\(hrs)小时 \(remMins)分" : "\(hrs)h \(remMins)m"
    }
}
