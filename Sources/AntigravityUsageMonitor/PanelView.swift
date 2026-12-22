import SwiftUI
import UsageCore

struct PanelView: View {
    @Bindable var store: UsageMonitorStore
    @Bindable var preferences: AppPreferences
    @Bindable var tipCenter: TipCenter
    @Bindable var interaction: PanelInteractionState
    let onOpenSettings: () -> Void
    let onRefresh: () -> Void
    let onQuit: () -> Void
    var onToggleDisclosure: (String, Bool) -> Void = { _, _ in }
    var onPreferredHeightChange: @MainActor @Sendable (CGFloat) -> Void = { _ in }

    @LocalState private var headerHeight: CGFloat = 40
    @LocalState private var bodyContentHeight: CGFloat = 0
    @LocalState private var footerHeight: CGFloat = 38
    @LocalState private var routingPillHovered = false

    private var isBodyOverflowing: Bool {
        let budget = max(240, interaction.maxCardHeight)
        let maxMidH = max(100, budget - headerHeight - footerHeight)
        return bodyContentHeight > maxMidH + 1.0
    }

    var body: some View {
        let l10n = preferences.l10n
        let overflowing = isBodyOverflowing
        TopPinnedRootLayout {
            PanelCardLayout(maxCardHeight: interaction.maxCardHeight) {
                headerBar(l10n: l10n)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                        let rounded = ceil(h)
                        if abs(headerHeight - rounded) > 0.5 { headerHeight = rounded }
                    }

                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 0) {
                        if preferences.processesSectionDensity != .hidden {
                            ProcessesSectionView(
                                store: store,
                                preferences: preferences,
                                tipCenter: tipCenter,
                                hoverResetToken: interaction.hoverResetToken
                            )
                            panelDivider
                        }

                        if preferences.quotaSectionDensity != .hidden {
                            LimitsSectionView(
                                store: store,
                                preferences: preferences,
                                tipCenter: tipCenter,
                                interaction: interaction,
                                onToggleDisclosure: onToggleDisclosure
                            )
                            panelDivider
                        }

                        if preferences.showEstimatedOutputSpeed && preferences.contextSectionDensity != .hidden {
                            OutputSpeedSectionView(
                                store: store,
                                preferences: preferences,
                                tipCenter: tipCenter,
                                interaction: interaction,
                                onToggleDisclosure: onToggleDisclosure
                            )
                            panelDivider
                        }

                        if preferences.spendSectionDensity != .hidden {
                            SpendSectionView(
                                store: store,
                                preferences: preferences,
                                tipCenter: tipCenter,
                                hoverResetToken: interaction.hoverResetToken,
                                onOpenSettings: onOpenSettings
                            )
                        }
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                        let rounded = ceil(h)
                        if abs(bodyContentHeight - rounded) > 0.5 { bodyContentHeight = rounded }
                    }
                }
                .scrollDisabled(!overflowing)
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(overflowing ? .automatic : .never)

                VStack(spacing: 0) {
                    panelDivider
                    footerBar(l10n: l10n)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                    let rounded = ceil(h)
                    if abs(footerHeight - rounded) > 0.5 { footerHeight = rounded }
                }
            }
            .frame(width: Metrics.popoverWidth)
            .background(PanelBackground())
            .panelTipOverlay(center: tipCenter)
            .padding(Metrics.shadowInset)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { newHeight in
                Task { @MainActor in
                    onPreferredHeightChange(newHeight)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var panelDivider: some View {
        Hairline()
            .padding(.horizontal, Metrics.padding)
    }

    // MARK: - Header

    private func headerBar(l10n: L10n) -> some View {
        HStack(spacing: 8) {
            BrandMarkView(size: 16, isFlowing: store.isSyncingOfficial)

            Text(l10n.appTitle)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(Palette.text)

            Spacer()

            let nowMs = Int64((Date().timeIntervalSince1970 * 1000.0).rounded())
            let unreadRouting = RoutingAnomalyDetector.unreadDashboardRoutingSummary(
                candidates: store.localReport.recentRoutingAnomalies,
                readEventKeys: preferences.routingReadEventKeySet,
                nowMs: nowMs
            )
            let routing = unreadRouting.summary
            if routing.status != .ok {
                let isHard = routing.status == .hard
                let tint = isHard ? Palette.critical : Palette.warning
                let totalCount = isHard ? routing.hardCount : routing.suspectedCount
                let pillLabel: String = {
                    if l10n.zh {
                        let base = isHard ? "模型异常" : "疑似降级"
                        return totalCount > 1 ? "\(base) \(totalCount)" : base
                    }
                    let base = isHard ? "Model issue" : "Suspected"
                    return totalCount > 1 ? "\(base) \(totalCount)" : base
                }()
                let keysToMarkRead = unreadRouting.unreadEventKeys
                Button {
                    preferences.markRoutingEventsRead(keysToMarkRead)
                    tipCenter.exit("header.routing")
                    routingPillHovered = false
                } label: {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(tint)
                            .frame(width: 5.5, height: 5.5)
                        Text(pillLabel)
                            .font(.system(size: 10.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(tint)
                    }
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2.5)
                    .background(tint.opacity(routingPillHovered ? 0.22 : 0.14), in: Capsule())
                    .overlay(Capsule().strokeBorder(tint.opacity(routingPillHovered ? 0.50 : 0.32), lineWidth: 0.75))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    routingPillHovered = inside
                }
                .onChange(of: interaction.hoverResetToken) { _, _ in
                    routingPillHovered = false
                }
                .accessibilityLabel(pillLabel)
                .accessibilityHint(l10n.zh ? "点击标为已读并隐藏" : "Click to mark as read and hide")
                .panelTip("header.routing", center: tipCenter, alignment: .trailing) {
                    var rows: [Tip.Row] = []
                    if routing.hardCount > 0 {
                        rows.append(Tip.Row(
                            l10n.zh ? "确认异常" : "Confirmed",
                            l10n.zh ? "\(routing.hardCount) 次" : "\(routing.hardCount)",
                            color: Palette.critical,
                            dot: Palette.critical
                        ))
                    }
                    if routing.suspectedCount > 0 {
                        rows.append(Tip.Row(
                            l10n.zh ? "疑似降级" : "Suspected",
                            l10n.zh ? "\(routing.suspectedCount) 次" : "\(routing.suspectedCount)",
                            color: Palette.warning,
                            dot: Palette.warning
                        ))
                    }
                    if let ev = routing.latestAnomaly {
                        let rawTitle = routing.latestSessionTitle ?? routing.latestSessionId.map { String($0.prefix(8)) } ?? ""
                        let shortTitle = rawTitle.count > 24 ? String(rawTitle.prefix(23)) + "…" : rawTitle
                        let subtitle = l10n.zh
                            ? ([ev.summaryZh, ev.detailZh].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n"))
                            : ([ev.summaryEn, ev.detailEn].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n"))
                        rows.append(Tip.Row(
                            shortTitle.isEmpty ? (l10n.zh ? "最近一次" : "Latest") : shortTitle,
                            "#\(ev.turnIndex)",
                            color: ev.severity == .hard ? Palette.critical : Palette.warning,
                            separated: true,
                            subtitle: subtitle,
                            subtitleColor: Palette.secondary
                        ))
                    }
                    return Tip(
                        title: l10n.zh ? "近 24 小时模型状态" : "Model status (24h)",
                        rows: rows,
                        note: l10n.zh ? "点击标为已读并隐藏，明细可在插件查看" : "Click to mark as read · Details in plugin"
                    )
                }
            }

            if let tier = store.officialReport.planTier, !tier.isEmpty {
                HStack(spacing: 6) {
                    PlanTagView(rawTier: tier)
                    if preferences.billingDay > 0,
                       let monthPeriod = store.localReport.monthPeriod,
                       monthPeriod.remainingDays <= 5 {
                        let days = monthPeriod.remainingDays
                        Text(l10n.zh ? "还剩 \(days) 天" : "\(days)d left")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(days <= 3 ? Palette.warning : Palette.secondary)
                    }
                }
                .panelTip("header.plan", center: tipCenter, alignment: .trailing) {
                    var rows = [Tip.Row(l10n.zh ? "订阅方案" : "Plan", tier)]
                    if let email = store.officialReport.email, !email.isEmpty {
                        rows.append(Tip.Row(l10n.zh ? "账号" : "Account", email))
                    }
                    if preferences.billingDay > 0, let monthPeriod = store.localReport.monthPeriod {
                        rows.append(Tip.Row(
                            l10n.zh ? "账单日" : "Billing day",
                            l10n.zh ? "每月 \(preferences.billingDay) 日" : "Day \(preferences.billingDay)",
                            separated: true
                        ))
                        rows.append(Tip.Row(
                            l10n.zh ? "本周期剩余" : "Period left",
                            l10n.zh ? "\(monthPeriod.remainingDays) 天" : "\(monthPeriod.remainingDays) days"
                        ))
                    }
                    return Tip(rows: rows)
                }
            }
        }
        .padding(.horizontal, Metrics.padding)
        .padding(.top, 13)
        .padding(.bottom, 9)
    }

    // MARK: - Footer

    private func footerBar(l10n: L10n) -> some View {
        ZStack {
            HStack {
                FooterActionButton(
                    id: "settings",
                    systemImage: "slider.horizontal.3",
                    title: l10n.settings,
                    shortcut: "⌘,",
                    extraTipRows: store.visibleAvailableUpdate.map { update in
                        [Tip.Row(l10n.zh ? "发现新版本" : "Update available", "v\(update.version)", color: Palette.accent)]
                    } ?? [],
                    tipAlignment: .leading,
                    interaction: interaction,
                    tipCenter: tipCenter,
                    isChinese: l10n.zh,
                    action: {
                        if store.showsSettingsUpdateBadge {
                            preferences.selectedSettingsTab = .general
                            store.showUpdateNotes()
                        }
                        onOpenSettings()
                    }
                )
                .overlay(alignment: .topTrailing) {
                    if store.showsSettingsUpdateBadge {
                        Circle()
                            .fill(Palette.accent)
                            .frame(width: 6, height: 6)
                            .offset(x: -2, y: 2)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                Spacer()
                FooterActionButton(
                    id: "quit",
                    systemImage: "power",
                    title: l10n.quit,
                    shortcut: "⌘Q",
                    tipAlignment: .trailing,
                    interaction: interaction,
                    tipCenter: tipCenter,
                    isChinese: l10n.zh,
                    action: onQuit
                )
            }

            let lastSyncText: String = {
                if let age = store.officialReport.staleAgeSeconds {
                    return UsageFormatter.relativeAge(age, zh: l10n.zh)
                }
                return UsageFormatter.relativeAge(max(0, Date().timeIntervalSince(store.localReport.updatedAt)), zh: l10n.zh)
            }()

            FooterActionButton(
                id: "refresh",
                systemImage: "arrow.clockwise",
                title: l10n.refresh,
                shortcut: "⌘R",
                extraTipRows: [
                    Tip.Row(l10n.zh ? "上次同步" : "Last synced", lastSyncText),
                ],
                tipAlignment: .center,
                rotation: interaction.refreshSpinDegrees,
                interaction: interaction,
                tipCenter: tipCenter,
                isChinese: l10n.zh,
                action: onRefresh
            )
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }
}

// MARK: - Panel Layout Primitives

/// Pins header and footer while allowing the middle ScrollView to hug its natural height
/// up to `maxCardHeight` and smoothly scroll only when content overflows small screens.
private struct PanelCardLayout: Layout {
    let maxCardHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 3 else {
            return subviews.first?.sizeThatFits(proposal) ?? .zero
        }
        let width = proposal.width ?? Metrics.popoverWidth
        let headerH = ceil(subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
        let naturalMidH = ceil(subviews[1].sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
        let footerH = ceil(subviews[2].sizeThatFits(ProposedViewSize(width: width, height: nil)).height)

        let budget = max(240, maxCardHeight)
        let maxMidH = max(100, floor(budget - headerH - footerH))
        let actualMidH = min(naturalMidH, maxMidH)
        return CGSize(width: width, height: headerH + actualMidH + footerH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let width = bounds.width
        let headerH = ceil(subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
        let footerH = ceil(subviews[2].sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
        let actualMidH = max(0, bounds.height - headerH - footerH)

        subviews[0].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: width, height: headerH)
        )
        subviews[1].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY + headerH),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: width, height: actualMidH)
        )
        subviews[2].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY + headerH + actualMidH),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: width, height: footerH)
        )
    }
}

private struct TopPinnedRootLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let childSize = child.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        if let proposedHeight = proposal.height, proposedHeight.isFinite, proposedHeight < 10_000 {
            return CGSize(width: childSize.width, height: proposedHeight)
        }
        return childSize
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        let childSize = child.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        child.place(
            at: CGPoint(x: bounds.minX, y: bounds.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: childSize.height)
        )
    }
}

struct FlatDisclosureButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

struct DisclosureRevealLayout: Layout {
    struct Cache {
        var measuredWidth: CGFloat?
        var fullSize: CGSize = .zero
    }

    var progress: CGFloat

    func makeCache(subviews: Subviews) -> Cache {
        Cache()
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache.measuredWidth = nil
    }

    private func resolvedFullSize(width: CGFloat?, subviews: Subviews, cache: inout Cache) -> CGSize {
        guard let child = subviews.first else { return .zero }
        if let cachedWidth = cache.measuredWidth, cachedWidth == width {
            return cache.fullSize
        }
        let full = child.sizeThatFits(ProposedViewSize(width: width, height: nil))
        cache.measuredWidth = width
        cache.fullSize = full
        return full
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let clamped = progress.isFinite ? max(0, min(1, progress)) : 0
        guard clamped > 0, !subviews.isEmpty else {
            return CGSize(width: proposal.width ?? 0, height: 0)
        }
        let full = resolvedFullSize(width: proposal.width, subviews: subviews, cache: &cache)
        return CGSize(width: full.width, height: full.height * clamped)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        guard progress.isFinite, progress > 0, let child = subviews.first else { return }
        let full = resolvedFullSize(width: bounds.width, subviews: subviews, cache: &cache)
        child.place(
            at: CGPoint(x: bounds.minX, y: bounds.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: full.height)
        )
    }
}

struct DisclosureRevealContainer<Content: View>: View {
    let progress: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        DisclosureRevealLayout(progress: progress) {
            content
        }
        .clipped()
    }
}
