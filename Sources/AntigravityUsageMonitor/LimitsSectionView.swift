import SwiftUI
import UsageCore

struct LimitsSectionView: View {
    @Bindable var store: UsageMonitorStore
    @Bindable var preferences: AppPreferences
    let tipCenter: TipCenter
    let interaction: PanelInteractionState
    let onToggleDisclosure: (String, Bool) -> Void

    @LocalState private var isCollapsed: Bool = false
    @LocalState private var cachedGroups: [QuotaBucketGroup] = []

    var body: some View {
        let l10n = preferences.l10n
        VStack(alignment: .leading, spacing: 9) {
            Button {
                isCollapsed.toggle()
            } label: {
                HStack {
                    Text(l10n.limits)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Palette.secondary)
                    Spacer()
                    if store.isSyncingOfficial {
                        Text(l10n.zh ? "正在同步…" : "Syncing…")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Palette.accent)
                    } else if let age = store.officialReport.staleAgeSeconds {
                        let ageText = UsageFormatter.relativeAge(age, zh: l10n.zh)
                        let label = l10n.zh ? "\(ageText)同步" : "Synced \(ageText)"
                        Text(store.officialReport.isStale && l10n.zh ? "\(label) · 建议刷新" : label)
                            .font(.system(size: 10.5))
                            .foregroundStyle(store.officialReport.isStale ? Palette.warning : Palette.tertiary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(l10n.limits)
            .accessibilityValue(isCollapsed ? (l10n.zh ? "已收起" : "Collapsed") : (l10n.zh ? "已展开" : "Expanded"))

            if !isCollapsed {
                let persistentAuthState = store.officialReport.agentState == "authenticating"
                    && (store.officialReport.staleAgeSeconds ?? 0) >= 15
                let needsLogin = store.officialAuthRequired
                    || persistentAuthState
                    || (store.officialReport.hasSnapshot && (store.officialReport.email?.isEmpty ?? true))

                if !store.officialReport.hasSnapshot || store.officialReport.buckets.isEmpty {
                    QuietNoticeRow(
                        systemImage: "chevron.forward.square",
                        title: store.isSyncingOfficial
                            ? (l10n.zh ? "正在后台同步官方额度…" : "Syncing official limits in background…")
                            : l10n.cliSyncTitle,
                        subtitle: l10n.cliSyncSubtitle,
                        actionTitle: l10n.openTerminalConnect,
                        actionIcon: "chevron.forward.square",
                        hoverResetToken: interaction.hoverResetToken,
                        onAction: { store.openTerminalToConnectCLI() }
                    )
                } else {
                    let isSimple = preferences.quotaSectionDensity == .simple
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(cachedGroups.enumerated()), id: \.element.id) { idx, group in
                            if idx > 0 {
                                Hairline()
                            }
                            QuotaGroupView(
                                group: group,
                                l10n: l10n,
                                isSimple: isSimple,
                                tipCenter: tipCenter,
                                interaction: interaction,
                                onToggleDisclosure: onToggleDisclosure
                            )
                        }
                    }

                    if needsLogin {
                        QuietNoticeRow(
                            systemImage: "chevron.forward.square",
                            title: l10n.zh ? "agy CLI 的登录已失效" : "agy CLI sign-in required",
                            subtitle: l10n.zh ? "登录到期或已退出，重新登录后即可关闭终端" : "Session expired or signed out. Sign in once, then close Terminal.",
                            actionTitle: l10n.openTerminalConnect,
                            actionIcon: "chevron.forward.square",
                            hoverResetToken: interaction.hoverResetToken,
                            onAction: { store.openTerminalToConnectCLI() }
                        )
                        .padding(.top, 6)
                    }
                }
            }
        }
        .padding(.horizontal, Metrics.padding)
        .padding(.vertical, 10)
        .onChange(of: store.officialReport.buckets, initial: true) { _, buckets in
            cachedGroups = QuotaBucketGroup.grouped(buckets, isChinese: preferences.language.isChinese)
        }
        .onChange(of: preferences.language) { _, _ in
            cachedGroups = QuotaBucketGroup.grouped(store.officialReport.buckets, isChinese: preferences.language.isChinese)
        }
    }
}

private struct QuotaBucketGroup: Identifiable, Equatable {
    let id: String
    let title: String
    let accent: Color
    let isPrimary: Bool
    let buckets: [QuotaBucketEvaluation]

    var isAllUnused: Bool {
        buckets.allSatisfy { $0.usedPercentageInt == 0 && $0.resetTime == nil && !$0.isResetElapsed }
    }

    static func grouped(_ buckets: [QuotaBucketEvaluation], isChinese: Bool) -> [QuotaBucketGroup] {
        var bucketMap: [String: [QuotaBucketEvaluation]] = [:]
        for bucket in buckets {
            let key = groupKey(for: bucket.bucketId)
            bucketMap[key, default: []].append(bucket)
        }

        let orderRank: (String) -> Int = { key in
            switch key {
            case "gemini": return 0
            case "3p": return 1
            default: return 2
            }
        }
        let windowRank: (QuotaWindowKind) -> Int = { kind in
            switch kind {
            case .fiveHour: return 0
            case .weekly: return 1
            case .other: return 2
            }
        }

        return bucketMap.keys.sorted { lhs, rhs in
            if orderRank(lhs) != orderRank(rhs) {
                return orderRank(lhs) < orderRank(rhs)
            }
            return lhs < rhs
        }.map { key in
            let sortedBuckets = (bucketMap[key] ?? []).sorted { a, b in
                if windowRank(a.windowKind) != windowRank(b.windowKind) {
                    return windowRank(a.windowKind) < windowRank(b.windowKind)
                }
                return a.bucketId < b.bucketId
            }
            let title: String
            let accent: Color
            switch key {
            case "gemini":
                title = "Gemini"
                accent = Palette.accent
            case "3p":
                title = isChinese ? "第三方模型" : "Third-Party"
                accent = Color(hex: 0xC4B5FD)
            default:
                title = key.capitalized
                accent = Palette.secondary
            }
            return QuotaBucketGroup(
                id: key,
                title: title,
                accent: accent,
                isPrimary: key == "gemini",
                buckets: sortedBuckets
            )
        }
    }

    private static func groupKey(for bucketId: String) -> String {
        let lower = bucketId.lowercased()
        if lower.contains("gemini") { return "gemini" }
        if lower.contains("3p") || lower.contains("third") { return "3p" }
        if lower.contains("claude") { return "claude" }
        if lower.contains("gpt") { return "gpt" }
        return lower
            .replacingOccurrences(of: "-5h", with: "")
            .replacingOccurrences(of: "-weekly", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private struct QuotaGroupView: View {
    let group: QuotaBucketGroup
    let l10n: L10n
    let isSimple: Bool
    let tipCenter: TipCenter
    @Bindable var interaction: PanelInteractionState
    let onToggleDisclosure: (String, Bool) -> Void

    var body: some View {
        let canAutoCollapse = !group.isPrimary && group.isAllUnused
        let isExpanded = !canAutoCollapse || interaction.expandedUnusedQuotaGroups.contains(group.id)
        let disclosureKey = "quota.\(group.id)"
        let revealProgress = canAutoCollapse
            ? interaction.progress(for: disclosureKey, defaultExpanded: isExpanded)
            : 1.0

        VStack(alignment: .leading, spacing: 0) {
            if canAutoCollapse {
                Button {
                    let nextExpanded = !interaction.expandedUnusedQuotaGroups.contains(group.id)
                    if nextExpanded {
                        _ = interaction.expandedUnusedQuotaGroups.insert(group.id)
                    } else {
                        _ = interaction.expandedUnusedQuotaGroups.remove(group.id)
                    }
                    onToggleDisclosure(disclosureKey, nextExpanded)
                } label: {
                    HStack(spacing: 6) {
                        Text(group.title)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(group.accent)
                        Text(l10n.zh ? "本周期未使用" : "Not used yet")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Palette.tertiary)
                            .opacity(max(0, 1.0 - revealProgress * 2.0))
                        Spacer()
                        HStack(spacing: 4) {
                            ZStack(alignment: .trailing) {
                                Text("0%")
                                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(Palette.tertiary)
                                    .opacity(max(0, 1.0 - revealProgress * 2.0))
                                Text(l10n.zh ? "收起" : "Hide")
                                    .font(.system(size: 10.5, weight: .regular))
                                    .foregroundStyle(Palette.tertiary)
                                    .opacity(max(0, (revealProgress - 0.5) * 2.0))
                            }
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(Palette.tertiary)
                                .rotationEffect(.degrees(revealProgress * 180.0))
                        }
                    }
                    .frame(height: 16)
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(FlatDisclosureButtonStyle())
            } else {
                HStack {
                    Text(group.title)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(group.accent)
                    Spacer()
                }
            }

            DisclosureRevealContainer(progress: revealProgress) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(group.buckets) { bucket in
                        LimitRowView(
                            bucket: bucket,
                            rowTitle: quotaRowShortTitle(for: bucket, l10n: l10n),
                            l10n: l10n,
                            isSimple: isSimple,
                            tipCenter: tipCenter,
                            hoverResetToken: interaction.hoverResetToken
                        )
                    }
                }
                .padding(.top, 8)
            }
            .opacity(min(1.0, revealProgress * 1.15))
            .allowsHitTesting(revealProgress > 0.5)
            .accessibilityHidden(revealProgress <= 0.01)
        }
    }

    private func quotaRowShortTitle(for bucket: QuotaBucketEvaluation, l10n: L10n) -> String {
        switch bucket.windowKind {
        case .fiveHour:
            return l10n.zh ? "5 小时" : "5-hour"
        case .weekly:
            return l10n.zh ? "本周" : "Weekly"
        case .other:
            return QuotaEvaluator.displayName(for: bucket.bucketId, kind: bucket.windowKind, zh: l10n.zh)
        }
    }
}

private struct LimitRowView: View {
    let bucket: QuotaBucketEvaluation
    let rowTitle: String
    let l10n: L10n
    let isSimple: Bool
    let tipCenter: TipCenter
    let hoverResetToken: UInt64

    @LocalState private var isHovered: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let levelColor = Palette.levelColor(for: bucket.usedFraction, overPace: bucket.isOverPace)
        let accessibilitySummary: String = {
            if let safePct = bucket.safeLinePercentageInt, !bucket.isResetElapsed {
                return l10n.zh
                    ? "已用 \(bucket.usedPercentageInt)%，安全线 \(safePct)%"
                    : "\(bucket.usedPercentageInt)% used, safe line \(safePct)%"
            }
            return l10n.zh ? "已用 \(bucket.usedPercentageInt)%" : "\(bucket.usedPercentageInt)% used"
        }()

        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(rowTitle)
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(Palette.text)
                Spacer()
                Text("\(bucket.usedPercentageInt)%")
                    .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: Double(bucket.usedPercentageInt)))
                    .foregroundStyle(bucket.isResetElapsed ? Palette.safeGreen : levelColor)
            }

            ThinBar(
                fraction: bucket.usedFraction,
                color: Palette.levelColor(for: bucket.usedFraction, overPace: false),
                height: 4,
                safeLine: bucket.safeLineFraction,
                exceeded: bucket.isOverPace,
                isPointed: isHovered,
                accessibilityLabelText: rowTitle,
                accessibilityValueText: accessibilitySummary
            )
            .contentShape(Rectangle())
            .onHover { inside in
                if reduceMotion {
                    isHovered = inside
                } else {
                    withAnimation(.easeOut(duration: 0.14)) {
                        isHovered = inside
                    }
                }
            }
            .onChange(of: hoverResetToken) { _, _ in
                isHovered = false
            }
            .panelTip("limit.\(bucket.bucketId)", center: tipCenter) {
                limitTip(bucket: bucket, l10n: l10n)
            }

            if !isSimple {
                HStack {
                    if isHovered, let safePct = bucket.safeLinePercentageInt, !bucket.isResetElapsed {
                        let headroomPct = max(0, safePct - bucket.usedPercentageInt)
                        let paceText: String = {
                            if bucket.isPaceSettling {
                                return "\(l10n.safeLine)\(safePct)% · \(l10n.zh ? "刚开启周期" : "Settling")"
                            }
                            if bucket.isOverPace {
                                return "\(l10n.safeLine)\(safePct)% · \(l10n.zh ? "已超速" : "Over pace")"
                            }
                            return "\(l10n.safeLine)\(safePct)% · \(l10n.zh ? "安全余量 " : "Headroom ")\(headroomPct)%"
                        }()
                        Text(paceText)
                            .font(.system(size: 10.5))
                            .foregroundStyle(bucket.isOverPace ? Palette.critical : Palette.secondary)
                            .lineLimit(1)
                    } else if bucket.isResetElapsed {
                        Text(l10n.resetDone)
                            .font(.system(size: 10.5))
                            .foregroundStyle(Palette.tertiary)
                    } else if let secs = bucket.remainingSecondsUntilReset {
                        Text("\(l10n.resetsIn)\(UsageFormatter.countdown(secs, zh: l10n.zh))")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Palette.tertiary)
                    } else {
                        Text(l10n.zh ? "本周期未使用" : "Not used yet")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Palette.tertiary)
                    }
                    Spacer()
                }
            }
        }
    }

    private func limitTip(bucket: QuotaBucketEvaluation, l10n: L10n) -> Tip {
        var rows: [Tip.Row] = [
            Tip.Row(l10n.zh ? "已用" : "Used", "\(bucket.usedPercentageInt)%"),
            Tip.Row(l10n.zh ? "剩余" : "Remaining", "\(bucket.remainingPercentageInt)%"),
        ]
        if let safePct = bucket.safeLinePercentageInt, !bucket.isResetElapsed {
            rows.append(Tip.Row(
                l10n.zh ? "此刻安全线" : "Safe line",
                "\(safePct)%",
                color: bucket.isOverPace ? Palette.critical : Palette.safeGreen
            ))
        }
        if let secs = bucket.remainingSecondsUntilReset, !bucket.isResetElapsed {
            rows.append(Tip.Row(l10n.zh ? "距离重置" : "Resets in", UsageFormatter.countdown(secs, zh: l10n.zh), separated: true))
        } else if bucket.resetTime == nil && !bucket.isResetElapsed {
            rows.append(Tip.Row(l10n.zh ? "周期状态" : "Window", l10n.zh ? "本周期未使用" : "Not used yet", separated: true))
        }
        return Tip(
            title: QuotaEvaluator.displayName(for: bucket.bucketId, kind: bucket.windowKind, zh: l10n.zh),
            rows: rows
        )
    }
}
