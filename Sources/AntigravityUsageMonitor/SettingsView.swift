import AppKit
import SwiftUI
import UsageCore
import UserNotifications

struct SettingsView: View {
    @Bindable var store: UsageMonitorStore
    @Bindable var preferences: AppPreferences

    @LocalState private var isUpdateStatusHovered: Bool = false
    @LocalState private var isUpdateBrowserLinkHovered: Bool = false
    @LocalState private var editingSourceId: String? = nil
    @LocalState private var editingSourceName: String = ""
    @LocalState private var manualCandidateDrafts: [String: ManualSourceDraft] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct ManualSourceDraft: Equatable {
        var label: String
        var includeInQuotaCalibration: Bool
    }

    var body: some View {
        let l10n = preferences.l10n
        VStack(spacing: 0) {
            topTabBar(l10n: l10n)
            Hairline()

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 20) {
                    switch preferences.selectedSettingsTab {
                    case .menuBar:
                        menuBarContent(l10n: l10n)
                    case .panel:
                        panelContent(l10n: l10n)
                    case .data:
                        dataContent(l10n: l10n)
                    case .general:
                        generalContent(l10n: l10n)
                    }
                }
                .padding(.horizontal, 28)
                .padding(.top, 20)
                .padding(.bottom, 28)
            }
        }
        .frame(width: 520, height: 520)
        .background {
            ZStack {
                GlassEffect(material: .hudWindow)
                Color(hex: 0x1C1B1A).opacity(0.84)
            }
            .ignoresSafeArea()
        }
        .preferredColorScheme(.dark)
        .onAppear {
            preferences.syncLaunchAtLoginStatus()
            NotificationManager.shared.refreshAuthorizationStatus()
            store.refreshPluginStatus()
        }
    }

    // MARK: - Top Icon Tab Bar (fused into translucent glass titlebar)

    private func topTabBar(l10n: L10n) -> some View {
        HStack(spacing: 6) {
            tabButton(.menuBar, icon: "menubar.rectangle", title: l10n.tabMenuBar)
            tabButton(.panel, icon: "rectangle.3.group", title: l10n.tabPanel)
            tabButton(.data, icon: "externaldrive", title: l10n.tabData)
            tabButton(.general, icon: "slider.horizontal.3", title: l10n.tabGeneral)
        }
        .padding(.horizontal, 16)
        .padding(.top, 26)
        .padding(.bottom, 10)
    }

    private func tabButton(_ tab: SettingsTab, icon: String, title: String) -> some View {
        let active = preferences.selectedSettingsTab == tab
        return Button {
            guard preferences.selectedSettingsTab != tab else { return }
            if tab == .general {
                store.refreshPluginStatus()
            }
            if reduceMotion {
                preferences.selectedSettingsTab = tab
            } else {
                withAnimation(.easeOut(duration: 0.14)) {
                    preferences.selectedSettingsTab = tab
                }
            }
        } label: {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .regular))
                Text(title)
                    .font(.system(size: 11, weight: active ? .medium : .regular))
            }
            .foregroundStyle(active ? Palette.text : Palette.tertiary)
            .frame(width: 72, height: 48)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(active ? Color.white.opacity(0.09) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? [.isSelected] : [])
    }

    // MARK: - Menu Bar Tab

    private func menuBarContent(l10n: L10n) -> some View {
        let zh = l10n.zh
        let columns = store.menuBarColumns()
        let ctxSample: String = {
            guard let used = store.officialReport.contextWindow?.usedPercentage, used.isFinite else {
                return "--"
            }
            let clamped = max(0.0, min(100.0, used))
            return "\(Int(clamped.rounded()))%"
        }()

        return VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Text(zh ? "菜单栏" : "Menu bar")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Palette.secondary)

                HStack(spacing: 12) {
                    Spacer()
                    Capsule()
                        .fill(Color.white.opacity(0.18))
                        .frame(width: 14, height: 3)

                    HStack(spacing: columns.count == 1 ? 5 : 8) {
                        BrandMarkView(size: 15.5, isFlowing: store.isSyncingOfficial, monochromeWhenIdle: true)
                        if preferences.showRunningAgentsInMenuBar {
                            let previewCount = store.runningAgents.totalCount > 0 ? store.runningAgents.totalCount : 2
                            if columns.count == 1 {
                                HStack(spacing: 3) {
                                    ZStack {
                                        Circle()
                                            .fill(Color(hex: 0x4F8CFF).opacity(0.34))
                                            .frame(width: 8, height: 8)
                                        Circle()
                                            .fill(Color(hex: 0x7AB8FF))
                                            .frame(width: 4.2, height: 4.2)
                                    }
                                    Text("\(previewCount)")
                                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                                        .foregroundStyle(Color(hex: 0x8EC0FF))
                                }
                                .padding(.trailing, 4)
                            } else {
                                VStack(spacing: 1.5) {
                                    ZStack {
                                        Circle()
                                            .fill(Color(hex: 0x4F8CFF).opacity(0.34))
                                            .frame(width: 8, height: 8)
                                        Circle()
                                            .fill(Color(hex: 0x7AB8FF))
                                            .frame(width: 4.2, height: 4.2)
                                    }
                                    Text("\(previewCount)")
                                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                        .foregroundStyle(Color(hex: 0x8EC0FF))
                                }
                            }
                        }
                        if columns.count == 1, let only = columns.first {
                            Text(only.value)
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .foregroundStyle(Color(hex: only.valueHex))
                        } else {
                            ForEach(columns) { col in
                                VStack(spacing: 0) {
                                    Text(col.topLabel)
                                        .font(.system(size: 7, weight: .semibold))
                                        .foregroundStyle(Palette.secondary)
                                    Text(col.value)
                                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(Color(hex: col.valueHex))
                                }
                            }
                        }
                    }

                    Capsule()
                        .fill(Color.white.opacity(0.18))
                        .frame(width: 14, height: 3)

                    Text("9:41")
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(Palette.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Palette.previewBar, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.white.opacity(0.06), lineWidth: 1)
                )
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(zh ? "菜单栏实时预览" : "Menu bar preview")
            }

            Hairline()

            VStack(alignment: .leading, spacing: 8) {
                Text(zh ? "菜单栏显示项" : "Menu bar values")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Palette.text)
                Text(zh ? "亮起的数值会显示在菜单栏，点击即可开启或关闭（Agent 呼吸灯空闲时自动隐藏）。" : "Lit values appear in the menu bar. Click to toggle (Agent light hides when idle).")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.secondary)

                HStack(spacing: 0) {
                    metricTogglePill(
                        label: zh ? "运行" : "AGENTS",
                        sample: "\(store.runningAgents.totalCount)",
                        isOn: $preferences.showRunningAgentsInMenuBar,
                        accentHex: 0x7AB8FF,
                        zh: zh
                    )
                    pillSeparator
                    metricTogglePill(
                        label: "5H",
                        sample: store.officialReport.primaryFiveHour.map { "\($0.usedPercentageInt)%" } ?? "--",
                        isOn: $preferences.showFiveHourInMenuBar,
                        accentHex: 0x5EC27B,
                        zh: zh
                    )
                    pillSeparator
                    metricTogglePill(
                        label: "WEEK",
                        sample: store.officialReport.primaryWeekly.map { "\($0.usedPercentageInt)%" } ?? "--",
                        isOn: $preferences.showWeeklyInMenuBar,
                        accentHex: 0x5EC27B,
                        zh: zh
                    )
                    pillSeparator
                    metricTogglePill(
                        label: "CACHE",
                        sample: store.localReport.today.totalInputTokens > 0
                            ? UsageFormatter.percentage(store.localReport.today.cacheHitRate)
                            : "--",
                        isOn: $preferences.showCacheRateInMenuBar,
                        accentHex: Palette.accentHex,
                        zh: zh
                    )
                    pillSeparator
                    metricTogglePill(
                        label: "TODAY",
                        sample: preferences.formatMoneyCompact(store.localReport.today.estimatedCostUSD),
                        isOn: $preferences.showTodayCostInMenuBar,
                        accentHex: 0xECECEC,
                        zh: zh
                    )
                    pillSeparator
                    metricTogglePill(
                        label: "CTX",
                        sample: ctxSample,
                        isOn: $preferences.showContextInMenuBar,
                        accentHex: 0xE3A24B,
                        zh: zh
                    )
                }
                .padding(.vertical, 7)
                .background(Palette.previewBar, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(Color.white.opacity(0.06), lineWidth: 1)
                )
            }
        }
    }

    private var pillSeparator: some View {
        Rectangle()
            .fill(Palette.divider)
            .frame(width: 1, height: 26)
    }

    private func metricTogglePill(
        label: String,
        sample: String,
        isOn: Binding<Bool>,
        accentHex: UInt32,
        zh: Bool
    ) -> some View {
        Button {
            isOn.wrappedValue.toggle()
            store.onMenuBarUpdate?()
        } label: {
            VStack(spacing: 2) {
                Text(label)
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(isOn.wrappedValue ? Palette.secondary : Palette.quaternary)
                Text(sample)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(isOn.wrappedValue ? Color(hex: accentHex) : Palette.tertiary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(label) \(sample)")
        .accessibilityValue(isOn.wrappedValue ? (zh ? "已开启" : "On") : (zh ? "已关闭" : "Off"))
        .accessibilityAddTraits(isOn.wrappedValue ? [.isSelected] : [])
    }

    // MARK: - Panel Layout Tab

    private func panelContent(l10n: L10n) -> some View {
        let zh = l10n.zh
        return VStack(alignment: .leading, spacing: 14) {
            Text(zh ? "每个区块可设为详细、简洁或隐藏" : "Choose Detailed, Simple, or Hidden for each section")
                .font(.system(size: 11.5))
                .foregroundStyle(Palette.secondary)

            densityRow(title: l10n.processes, selection: $preferences.processesSectionDensity, zh: zh)
            Hairline()
            densityRow(title: l10n.limits, selection: $preferences.quotaSectionDensity, zh: zh)
            Hairline()

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(zh ? "近似输出速度（估算）" : "Estimated output speed")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Palette.text)
                    Text(zh ? "基于本地日志间隔近似估算，非真实生成速度，可随时关闭" : "Approximated from local transcript intervals, not real token timing")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.tertiary)
                }
                Spacer()
                Toggle(zh ? "近似输出速度（估算）" : "Estimated output speed", isOn: $preferences.showEstimatedOutputSpeed)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(Palette.accent)
            }

            if preferences.showEstimatedOutputSpeed {
                densityRow(title: zh ? "输出速度密度" : "Speed section density", selection: $preferences.contextSectionDensity, zh: zh)
            }

            Hairline()
            densityRow(title: l10n.spend, selection: $preferences.spendSectionDensity, zh: zh)
        }
    }

    private func densityRow(title: String, selection: Binding<SectionDensity>, zh: Bool) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 12.5))
                .foregroundStyle(Palette.text)
            Spacer()
            SegmentSwitch(
                options: SectionDensity.allCases,
                selection: selection.wrappedValue,
                label: { $0.label(zh: zh) },
                onSelect: { selection.wrappedValue = $0 }
            )
        }
    }

    // MARK: - Data & CLI Sync Tab

    private func dataContent(l10n: L10n) -> some View {
        let zh = l10n.zh
        let all = store.localReport.allTime
        let sinceText: String? = store.localReport.earliestRecordDate.map { date in
            let fmt = zh ? CachedFormatters.zhDay : CachedFormatters.enDay
            return zh ? "自 \(fmt.string(from: date)) 起" : "Since \(fmt.string(from: date))"
        }

        return VStack(alignment: .leading, spacing: 16) {
            // All-time cumulative API usage summary
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(zh ? "累计 API 等效用量" : "All-time API-equivalent usage")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Palette.text)
                    Spacer()
                    if let sinceText {
                        Text(sinceText)
                            .font(.system(size: 10.5))
                            .foregroundStyle(Palette.tertiary)
                    }
                }

                HStack(alignment: .lastTextBaseline, spacing: 8) {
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
                        Text(preferences.formatMoney(all.estimatedCostUSD))
                            .font(.system(size: 24, weight: .semibold, design: .monospaced))
                            .monospacedDigit()
                            .contentTransition(.numericText(value: preferences.convertUSD(all.estimatedCostUSD)))
                            .foregroundStyle(Palette.text)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(zh ? "累计估算花费 \(preferences.formatMoney(all.estimatedCostUSD))" : "All-time estimated spend \(preferences.formatMoney(all.estimatedCostUSD))")
                    .accessibilityHint(zh ? "点击切换货币单位" : "Activate to switch display currency")

                    if all.cacheSavingsUSD > 0 {
                        Text(zh ? "缓存累计省 \(preferences.formatMoney(all.cacheSavingsUSD))" : "Saved \(preferences.formatMoney(all.cacheSavingsUSD))")
                            .font(.system(size: 11, design: .monospaced))
                            .monospacedDigit()
                            .contentTransition(.numericText(value: preferences.convertUSD(all.cacheSavingsUSD)))
                            .foregroundStyle(Palette.safeGreen)
                    }
                    Spacer()
                }

                HStack(spacing: 14) {
                    cumulativeStat(label: zh ? "总 Tokens" : "Tokens", value: UsageFormatter.compactTokens(all.totalTokens))
                    cumulativeStat(label: zh ? "请求" : "Requests", value: "\(all.requestCount)")
                    cumulativeStat(label: zh ? "会话" : "Sessions", value: "\(store.localReport.conversationCount)")
                    cumulativeStat(label: zh ? "缓存命中" : "Cache hit", value: String(format: "%.1f%%", all.cacheHitRate * 100))
                }

                Hairline()

                HStack(spacing: 14) {
                    cumulativeStat(label: zh ? "新增输入" : "Input", value: UsageFormatter.compactTokens(all.uncachedInputTokens))
                    cumulativeStat(label: zh ? "输出" : "Output", value: UsageFormatter.compactTokens(all.outputTokens))
                    cumulativeStat(label: zh ? "缓存读取" : "Cache read", value: UsageFormatter.compactTokens(all.cacheReadTokens))
                }
            }
            .padding(14)
            .background(Palette.controlSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75)
            )

            QuietNoticeRow(
                systemImage: "chevron.forward.square",
                title: zh ? "后台自动同步官方额度（免值守终端）" : "Silent Background Sync (No Terminal Needed)",
                subtitle: zh
                    ? "App 通过官方 agy --settings 在后台短时拉取官方 5 小时与每周额度，不修改 settings.json，也无需保持终端开启。仅在首次登录或登录失效时打开一次终端即可。"
                    : "Fetches official 5-hour & weekly limits silently via agy --settings without keeping Terminal open or modifying settings.json.",
                actionTitle: l10n.openTerminalConnect,
                actionIcon: "chevron.forward.square",
                onAction: { store.openTerminalToConnectCLI() }
            )

            Hairline()

            HStack {
                Text(zh ? "agy CLI 路径" : "agy CLI binary")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.secondary)
                Spacer()
                if let path = store.cliBinaryPath {
                    Text(path)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Palette.safeGreen)
                        .lineLimit(1)
                } else {
                    Text(zh ? "未找到 agy" : "Not found")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Palette.critical)
                }
            }

            HStack(spacing: 10) {
                Button {
                    Task { await store.syncOfficialInBackground(force: true, userInitiated: true) }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.clockwise")
                        Text(store.isSyncingOfficial ? (zh ? "正在后台同步…" : "Syncing…") : (zh ? "立即后台同步" : "Sync now in background"))
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Palette.text)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(PressableStyle())
                .disabled(store.isSyncingOfficial)

                if store.bridgeStatus.isInstalled {
                    Button {
                        store.uninstallBridge()
                    } label: {
                        Text(zh ? "移除旧版桥接配置" : "Remove legacy bridge")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Palette.secondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Palette.controlSurface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(PressableStyle())
                }
            }

            if let feedback = store.bridgeFeedback {
                Text(feedback)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Hairline()

            externalDataSourcesSection(zh: zh)
        }
    }

    // MARK: - General Tab

    private func generalContent(l10n: L10n) -> some View {
        let zh = l10n.zh
        let notifStatus = NotificationManager.shared.authorizationStatus
        return VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(zh ? "界面语言" : "Language")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Palette.text)
                Spacer()
                SegmentSwitch(
                    options: AppLanguage.allCases,
                    selection: preferences.language,
                    label: { $0.label(isChinese: zh) },
                    onSelect: { preferences.language = $0 }
                )
            }

            Hairline()

            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(zh ? "货币单位" : "Currency")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Palette.text)
                    let fx = ExchangeRates.shared
                    let rateStr = String(format: "%.2f", fx.rate(for: .cny))
                    if preferences.displayCurrency == .cny {
                        let suffix = fx.fetchedAt != nil
                            ? (zh ? "（欧洲央行参考牌价，点击面板金额也可切换）" : " (ECB rate; click panel amount to switch)")
                            : (zh ? "（离线近似汇率，点击面板金额也可切换）" : " (fallback rate; click panel amount to switch)")
                        Text("1 USD ≈ ¥\(rateStr)\(suffix)")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Palette.tertiary)
                    } else {
                        Text(zh ? "点击主面板金额可在美元与人民币间快速切换" : "Click the panel amount to toggle between USD and CNY")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Palette.tertiary)
                    }
                }
                Spacer()
                SegmentSwitch(
                    options: DisplayCurrency.allCases,
                    selection: preferences.displayCurrency,
                    label: { $0 == .usd ? "USD ($)" : "CNY (¥)" },
                    onSelect: { selected in
                        if reduceMotion {
                            preferences.displayCurrency = selected
                        } else {
                            withAnimation(.easeOut(duration: 0.22)) {
                                preferences.displayCurrency = selected
                            }
                        }
                        store.onMenuBarUpdate?()
                    }
                )
            }

            Hairline()

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(zh ? "额度预警通知" : "Usage alerts")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Palette.text)
                    Text(zh ? "超过安全配速线或达到 95% 时发送系统通知" : "Notify once past safe line and again at 95%")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.tertiary)
                }
                Spacer()
                Toggle(zh ? "额度预警通知" : "Usage alerts", isOn: $preferences.enableUsageAlerts)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(Palette.accent)
                    .onChange(of: preferences.enableUsageAlerts) { _, on in
                        if on { NotificationManager.shared.requestPermissionIfNeeded() }
                    }
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(zh ? "订阅到期提醒" : "Billing reminders")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Palette.text)
                    Text(zh ? "账单日前 3 天与前 1 天发送提醒" : "Remind 3 days and 1 day before billing day")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.tertiary)
                }
                Spacer()
                Toggle(zh ? "订阅到期提醒" : "Billing reminders", isOn: $preferences.enableBillingReminders)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(Palette.accent)
                    .onChange(of: preferences.enableBillingReminders) { _, on in
                        if on { NotificationManager.shared.requestPermissionIfNeeded() }
                    }
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(zh ? "模型异常提醒" : "Model anomaly alerts")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Palette.text)
                    Text(zh ? "检测到模型不符、未思考或临时降级时发送通知（疑似降级仅在界面提示）" : "Notify on confirmed model mismatch, missing thinking, or temporary downgrade (suspected cases stay in UI)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.tertiary)
                }
                Spacer()
                Toggle(zh ? "模型异常提醒" : "Model anomaly alerts", isOn: $preferences.enableRoutingAlerts)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(Palette.accent)
                    .onChange(of: preferences.enableRoutingAlerts) { _, on in
                        if on { NotificationManager.shared.requestPermissionIfNeeded() }
                    }
            }

            if (preferences.enableUsageAlerts || preferences.enableBillingReminders || preferences.enableRoutingAlerts) && notifStatus == .denied {
                HStack(spacing: 8) {
                    Image(systemName: "bell.slash.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.warning)
                    Text(zh ? "系统通知权限已关闭，请前往系统设置开启。" : "Notifications are disabled in System Settings.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.warning)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 6)
                    Button {
                        NotificationManager.shared.openSystemNotificationSettings()
                    } label: {
                        Text(zh ? "打开通知设置" : "Open Settings")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Palette.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(Palette.controlSurface, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Palette.warning.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }

            Hairline()

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(zh ? "订阅账单日" : "Billing day")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Palette.text)
                    Text(zh ? "设置后在顶部显示订阅剩余天数，并按账单日切分本月周期" : "Shows days left next to your plan badge and aligns the monthly spend cycle")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.tertiary)
                }
                Spacer()
                Picker(zh ? "订阅账单日" : "Billing day", selection: $preferences.billingDay) {
                    Text(zh ? "未设置" : "Unset").tag(0)
                    ForEach(1...31, id: \.self) { day in
                        Text(zh ? "每月 \(day) 日" : "Day \(day)").tag(day)
                    }
                }
                .labelsHidden()
                .frame(width: 105)
                .onChange(of: preferences.billingDay) {
                    store.refreshNow()
                }
            }

            Hairline()

            HStack {
                Text(zh ? "刷新频率" : "Refresh interval")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Palette.text)
                Spacer()
                Picker(zh ? "刷新频率" : "Refresh interval", selection: $preferences.refreshIntervalSeconds) {
                    Text("10s").tag(10)
                    Text("30s").tag(30)
                    Text("60s").tag(60)
                    Text("5m").tag(300)
                }
                .labelsHidden()
                .frame(width: 90)
                .onChange(of: preferences.refreshIntervalSeconds) {
                    store.restartTimer()
                }
            }

            Hairline()

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(zh ? "开机自动启动" : "Launch at login")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Palette.text)
                    Text(zh ? "登录 macOS 时自动常驻菜单栏" : "Start automatically when you sign in")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.tertiary)
                }
                Spacer()
                Toggle(zh ? "开机自动启动" : "Launch at login", isOn: Binding(
                    get: { preferences.launchAtLoginEnabled },
                    set: { preferences.setLaunchAtLogin($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(Palette.accent)
            }

            if preferences.launchAtLoginRequiresApproval {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.warning)
                    Text(zh ? "需在「系统设置 › 登录项」中允许后台启动。" : "Approval required in System Settings › Login Items.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.warning)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 6)
                    Button {
                        preferences.openSystemLoginItemsSettings()
                    } label: {
                        Text(zh ? "打开登录项" : "Open Login Items")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Palette.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(Palette.controlSurface, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Palette.warning.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }

            if let err = preferences.launchAtLoginError {
                Text(err)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.critical)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Hairline()

            antigravityPluginSection(zh: zh)

            Hairline()

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(zh ? "软件更新" : "App update")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Palette.text)

                        let statusLabel: String = {
                            if let status = store.updateStatusText, !status.isEmpty {
                                return status
                            }
                            return zh ? "当前版本 v\(store.currentAppVersion)" : "Current v\(store.currentAppVersion)"
                        }()

                        if store.availableUpdate != nil {
                            Button {
                                if reduceMotion {
                                    store.toggleUpdateNotes()
                                } else {
                                    withAnimation(.easeOut(duration: 0.16)) {
                                        store.toggleUpdateNotes()
                                    }
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Text(statusLabel)
                                        .underline(isUpdateStatusHovered || store.updateNotesVisible)
                                    Image(systemName: store.updateNotesVisible ? "chevron.up" : "chevron.down")
                                        .font(.system(size: 8.5, weight: .semibold))
                                }
                                .font(.system(size: 11))
                                .foregroundStyle(
                                    isUpdateStatusHovered || store.updateNotesVisible
                                        ? Palette.accent
                                        : Palette.accent.opacity(0.88)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .onHover { isUpdateStatusHovered = $0 }
                            .help(zh ? "点击展开或收起更新说明" : "Click to show or hide release notes")
                        } else {
                            Text(statusLabel)
                                .font(.system(size: 11))
                                .foregroundStyle(Palette.tertiary)
                        }
                    }

                    Spacer(minLength: 10)

                    if let update = store.availableUpdate {
                        HStack(spacing: 8) {
                            if !store.isUpdateDismissed && !store.updatePhase.isBusy {
                                Button {
                                    store.dismissAvailableUpdate()
                                } label: {
                                    Text(zh ? "忽略" : "Skip")
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(Palette.secondary)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(Palette.controlSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .help(zh ? "仅忽略当前版本，下个新版本发布时会再次提醒" : "Skips only this version; a newer release will notify again")
                            }

                            Button {
                                Task { await store.installAvailableUpdate() }
                            } label: {
                                Text(store.updatePhase.isBusy
                                     ? (zh ? "更新中…" : "Updating…")
                                     : (zh ? "立即更新到 v\(update.version)" : "Update to v\(update.version)"))
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(Color(hex: 0x0A1930))
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 5)
                                    .background(Palette.accent, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .disabled(!store.canInstallUpdateInPlace)
                        }
                    } else if store.updateDownloadFraction == nil {
                        Button {
                            Task { await store.checkForUpdates(manual: true) }
                        } label: {
                            Text(store.isCheckingUpdates ? (zh ? "检查中…" : "Checking…") : (zh ? "检查更新" : "Check"))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(Palette.text)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Palette.controlSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(store.updatePhase.isBusy)
                    }
                }

                if let fraction = store.updateDownloadFraction {
                    let safeFraction = fraction.isFinite ? max(0, min(1, fraction)) : 0
                    let pct = Int((safeFraction * 100.0).rounded())
                    HStack(spacing: 8) {
                        ThinBar(
                            fraction: safeFraction,
                            color: Palette.accent,
                            height: 5,
                            accessibilityLabelText: zh ? "更新下载进度" : "Update download progress",
                            accessibilityValueText: "\(pct)%"
                        )
                        Text("\(pct)%")
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(Palette.accent)
                            .frame(width: 34, alignment: .trailing)
                    }
                }

                if store.updateNotesVisible, let update = store.availableUpdate {
                    let renderedBody = MarkdownBlocks.extractLocalizedReleaseNotes(
                        update.releaseNotes,
                        preferChinese: zh
                    )
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(zh ? "版本 v\(update.version) 更新说明" : "Version v\(update.version) notes")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(Palette.text)
                            Spacer()
                            Button {
                                store.openUpdateReleasePage()
                            } label: {
                                HStack(spacing: 3) {
                                    Text(zh ? "在浏览器中打开" : "Open in browser")
                                    Image(systemName: "arrow.up.right")
                                        .font(.system(size: 9, weight: .semibold))
                                }
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(isUpdateBrowserLinkHovered ? Palette.accent : Palette.tertiary)
                            }
                            .buttonStyle(.plain)
                            .onHover { isUpdateBrowserLinkHovered = $0 }
                        }

                        ScrollView(.vertical, showsIndicators: false) {
                            MarkdownNotesView(markdown: renderedBody.isEmpty ? update.releaseNotes : renderedBody)
                                .padding(.vertical, 2)
                        }
                        .frame(maxHeight: 150)
                    }
                    .padding(12)
                    .background(Palette.controlSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75)
                    )
                }

                HStack {
                    Text(zh ? "每 4 小时自动检查新版本并推送提醒" : "Check for new releases automatically every 4h")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.tertiary)
                    Spacer()
                    Toggle(zh ? "自动检查新版本" : "Check for updates automatically", isOn: $preferences.autoCheckUpdates)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .tint(Palette.accent)
                }
            }
        }
    }

    private func antigravityPluginSection(zh: Bool) -> some View {
        let status = store.pluginStatus
        let statusText: String = {
            if !status.isInstalled {
                if status.isBundledAvailable, let bundled = status.bundledVersion, !bundled.isEmpty {
                    return zh ? "未安装（内置 v\(bundled)）" : "Not installed (bundled v\(bundled))"
                }
                return zh ? "未安装（当前构建未内置插件包）" : "Not installed (plugin bundle not included in this build)"
            }
            if status.needsUpdate, let bundled = status.bundledVersion, !bundled.isEmpty {
                let currentText = status.installedVersion.map { "v\($0)" } ?? (zh ? "旧版本" : "older")
                return zh
                    ? "已安装 \(currentText) · 发现内置新版本 v\(bundled) 可更新"
                    : "Installed \(currentText) · Bundled v\(bundled) update available"
            }
            if let installed = status.installedVersion, !installed.isEmpty {
                return zh ? "已安装 v\(installed)" : "Installed v\(installed)"
            }
            return zh ? "已安装" : "Installed"
        }()

        let statusColor: Color = {
            if status.needsUpdate {
                return Palette.accent
            }
            if status.isInstalled {
                return Palette.safeGreen
            }
            return Palette.tertiary
        }()

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(zh ? "Antigravity 插件" : "Antigravity plugin")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Palette.text)

                    Text(statusText)
                        .font(.system(size: 11))
                        .foregroundStyle(statusColor)

                    Text(zh
                         ? "侧边栏与全屏看板、单次请求明细与对话查询；安装或更新后自动通过 agy CLI 触发热重载"
                         : "Sidebar & full dashboard, per-request details, and chat queries. Hot-reloads via agy CLI after install or update.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 10)

                HStack(spacing: 8) {
                    if status.isInstalled {
                        Button {
                            store.uninstallPlugin()
                        } label: {
                            Text(zh ? "卸载" : "Uninstall")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(Palette.secondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Palette.controlSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(store.isManagingPlugin)
                    }

                    if !status.isInstalled || status.needsUpdate {
                        let primaryTitle: String = {
                            if store.isManagingPlugin {
                                return status.isInstalled
                                    ? (zh ? "更新中…" : "Updating…")
                                    : (zh ? "安装中…" : "Installing…")
                            }
                            return status.isInstalled
                                ? (zh ? "更新插件" : "Update plugin")
                                : (zh ? "一键安装插件" : "Install plugin")
                        }()
                        Button {
                            store.installOrUpdatePlugin()
                        } label: {
                            Text(primaryTitle)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(status.isBundledAvailable ? Color(hex: 0x0A1930) : Palette.tertiary)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 5)
                                .background(
                                    status.isBundledAvailable ? Palette.accent : Palette.controlSurface,
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(!status.isBundledAvailable || store.isManagingPlugin)
                    } else if status.isBundledAvailable {
                        Button {
                            store.installOrUpdatePlugin()
                        } label: {
                            Text(store.isManagingPlugin ? (zh ? "更新中…" : "Updating…") : (zh ? "重新安装" : "Reinstall"))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(Palette.text)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Palette.controlSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(store.isManagingPlugin)
                    }
                }
            }

            if !status.nodeAvailable {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.warning)
                        .padding(.top, 1)
                    Text(zh
                         ? "未检测到 Node.js 20+，仍可先安装插件；在 Antigravity 中运行插件需要 Node.js 20+。"
                         : "Node.js 20+ was not detected. You can still install now; running the plugin in Antigravity requires Node.js 20+.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.warning.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            } else if status.isInstalled && status.configuredNodeBroken {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.warning)
                        .padding(.top, 1)
                    Text(zh
                         ? "插件绑定的 Node.js 路径已失效，点击「重新安装」自动绑定当前可用 Node。"
                         : "The Node.js path saved in mcp_config.json no longer exists. Click Reinstall to bind the current Node binary.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.warning.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }

            if let feedback = store.pluginFeedback, !feedback.isEmpty {
                Text(feedback)
                    .font(.system(size: 11))
                    .foregroundStyle(store.pluginFeedbackIsError ? Palette.critical : Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(zh ? "折叠时显示最贵单次金额" : "Show peak request cost when collapsed")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.text)
                    Text(zh
                         ? "在插件单次请求明细折叠条上显示当前会话最贵一次请求的费用"
                         : "Display the single most expensive request cost on the collapsed requests bar")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 10)
                Toggle(
                    zh ? "折叠时显示最贵单次金额" : "Show peak request cost when collapsed",
                    isOn: $preferences.showCollapsedPeakCost
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(Palette.accent)
            }
            .padding(.top, 2)
        }
    }

    private func cumulativeStat(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(Palette.tertiary)
            Text(value)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(Palette.text)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Guided Data Sources Management

    private func externalDataSourcesSection(zh: Bool) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .center, spacing: 8) {
                Text(zh ? "数据来源" : "Data sources")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Palette.text)
                Spacer()
                Button {
                    store.scanExternalSourcesNow()
                } label: {
                    HStack(spacing: 4.5) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 10))
                        Text(store.isScanningExternalSources
                             ? (zh ? "扫描中…" : "Scanning…")
                             : (zh ? "扫描外部工具" : "Scan tools"))
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.text)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.085), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(PressableStyle())
                .disabled(store.isScanningExternalSources)

                Button {
                    openExternalSourceDirectoryPicker(zh: zh)
                } label: {
                    HStack(spacing: 4.5) {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 10))
                        Text(zh ? "添加目录…" : "Add folder…")
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Palette.controlSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75)
                    )
                }
                .buttonStyle(PressableStyle())
                .disabled(store.isInspectingManualDirectory)
                .help(zh ? "选择文件夹时默认显示隐藏目录（如 ~/.t3）" : "Hidden folders such as ~/.t3 are visible in the picker")
            }

            Text(zh
                 ? "默认统计 Antigravity 桌面端与默认 CLI；发现 T3 Code 等隔离目录时自动静默加入，可在此单独关闭或移除。"
                 : "Tracks Antigravity Desktop and default CLI; newly detected folders such as T3 Code are added automatically and can be excluded here.")
                .font(.system(size: 10.5))
                .foregroundStyle(Palette.tertiary)
                .fixedSize(horizontal: false, vertical: true)

            if let feedback = store.externalScanFeedback, !feedback.isEmpty {
                Text(feedback)
                    .font(.system(size: 11))
                    .foregroundStyle(store.externalScanFeedbackIsError ? Palette.critical : Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if store.isInspectingManualDirectory || store.manualInspectionResult != nil {
                manualInspectionWizardCard(zh: zh)
            }

            VStack(spacing: 0) {
                defaultSourceRow(
                    title: zh ? "Antigravity 桌面端" : "Antigravity Desktop",
                    path: "~/.gemini/antigravity",
                    zh: zh
                )
                Hairline()
                defaultSourceRow(
                    title: zh ? "agy 默认 CLI" : "Default agy CLI",
                    path: "~/.gemini/antigravity-cli",
                    zh: zh
                )
                ForEach(store.externalSources) { entry in
                    Hairline()
                    configuredExternalSourceRow(entry, zh: zh)
                }
            }
            .background(Palette.controlSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75)
            )

            Text(zh
                 ? "关闭或移除后会立即从统计与会话中剔除（底层账本保留，重新加入可恢复）。官方额度快照：\(shortenHomePath(store.bridgeInstaller.snapshotURL.path))"
                 : "Disabling or removing immediately excludes a source from stats and sessions while keeping its ledger backup. Official snapshot: \(shortenHomePath(store.bridgeInstaller.snapshotURL.path))")
                .font(.system(size: 10))
                .foregroundStyle(Palette.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func manualInspectionWizardCard(zh: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(zh ? "目录预检" : "Folder check")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Palette.text)
                if let picked = store.manualPickedPath {
                    Text(shortenHomePath(picked))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Palette.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Button {
                    store.clearManualInspection()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Palette.tertiary)
                        .padding(3)
                }
                .buttonStyle(.plain)
            }

            if store.isInspectingManualDirectory {
                Text(zh ? "正在识别 Antigravity 数据结构…" : "Inspecting Antigravity layout…")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.secondary)
            } else if let result = store.manualInspectionResult {
                switch result {
                case .foundWithData(let candidates, let hitLimit):
                    HStack(spacing: 6) {
                        Circle().fill(Palette.safeGreen).frame(width: 5.5, height: 5.5)
                        Text(zh
                             ? "识别到 \(candidates.count) 个包含对话记录的数据目录\(hitLimit ? "（更深层未展开）" : "")"
                             : "Found \(candidates.count) data folder(s) with transcripts\(hitLimit ? " (deepest skipped)" : "")")
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.safeGreen)
                    }
                    ForEach(Array(candidates.enumerated()), id: \.element.rootPath) { idx, cand in
                        if idx > 0 { Hairline() }
                        manualCandidateJoinRow(cand, isEmptyData: false, zh: zh)
                    }

                case .foundEmptyStructure(let candidates, _):
                    HStack(alignment: .top, spacing: 6) {
                        Circle().fill(Palette.warning).frame(width: 5.5, height: 5.5).padding(.top, 4)
                        Text(zh
                             ? "目录结构有效，暂无历史对话；加入后新增对话将自动统计"
                             : "Valid Antigravity layout with no transcripts yet; future chats will be tracked automatically")
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.warning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(Array(candidates.enumerated()), id: \.element.rootPath) { idx, cand in
                        if idx > 0 { Hairline() }
                        manualCandidateJoinRow(cand, isEmptyData: true, zh: zh)
                    }

                case .scanLimitReached(let visited, let maxDepth):
                    Text(zh
                         ? "已在最多 \(maxDepth) 层内检查 \(visited) 个目录未找到目标，建议选更靠近工具的子目录（如 antigravity-acp）。"
                         : "Checked \(visited) folders within depth \(maxDepth) without match. Choose a more specific subfolder.")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.warning)
                        .fixedSize(horizontal: false, vertical: true)
                    retryPickerButton(zh: zh)

                case .notDataDirectory:
                    Text(zh
                         ? "未识别到 Antigravity 数据目录（需含 brain 与对话记录/数据库）。不确定位置时，可先在外部工具跑一次对话后点「扫描外部工具」。"
                         : "Not an Antigravity data folder. Run one chat in the tool and click Scan tools above.")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    retryPickerButton(zh: zh)

                case .symlinkRejected:
                    Text(zh
                         ? "安全限制：不允许添加包含符号链接的目录路径。"
                         : "Security check: paths containing symbolic links cannot be added.")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.critical)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(12)
        .background(Palette.controlSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75)
        )
    }

    private func manualCandidateJoinRow(_ cand: DiscoveredExternalSource, isEmptyData: Bool, zh: Bool) -> some View {
        let draftBinding = Binding<ManualSourceDraft>(
            get: {
                manualCandidateDrafts[cand.rootPath]
                    ?? ManualSourceDraft(label: cand.label, includeInQuotaCalibration: false)
            },
            set: { newVal in
                manualCandidateDrafts[cand.rootPath] = newVal
            }
        )
        let statusNote = cand.transcriptCount > 0
            ? (zh ? "已有 \(cand.transcriptCount) 条对话" : "\(cand.transcriptCount) chats")
            : (zh ? "暂无对话" : "Empty")

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField(zh ? "来源名称" : "Source label", text: draftBinding.label)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.text)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75)
                    )
                    .frame(maxWidth: 190)

                Text(statusNote)
                    .font(.system(size: 10.5))
                    .foregroundStyle(cand.transcriptCount > 0 ? Palette.safeGreen : Palette.warning)

                Spacer()

                Button {
                    let draft = manualCandidateDrafts[cand.rootPath]
                        ?? ManualSourceDraft(label: cand.label, includeInQuotaCalibration: false)
                    let res = store.addManualExternalSource(
                        rootPath: cand.rootPath,
                        label: draft.label,
                        includeInQuotaCalibration: draft.includeInQuotaCalibration
                    )
                    if case .added = res {
                        manualCandidateDrafts.removeValue(forKey: cand.rootPath)
                        store.clearManualInspection()
                    } else if case .reactivated = res {
                        manualCandidateDrafts.removeValue(forKey: cand.rootPath)
                        store.clearManualInspection()
                    }
                } label: {
                    Text(isEmptyData ? (zh ? "仍然加入" : "Add anyway") : (zh ? "确认加入" : "Add source"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color(hex: 0x7AB8FF))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Palette.accent.opacity(0.18), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(PressableStyle())
            }

            HStack(spacing: 8) {
                Text(shortenHomePath(cand.rootPath))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Palette.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 6)
                calibrationPillToggle(isOn: draftBinding.includeInQuotaCalibration, zh: zh)
            }
        }
        .padding(.top, 2)
    }

    private func retryPickerButton(zh: Bool) -> some View {
        Button {
            openExternalSourceDirectoryPicker(zh: zh)
        } label: {
            Text(zh ? "重新选择目录…" : "Choose another folder…")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color(hex: 0x7AB8FF))
                .padding(.horizontal, 10)
                .padding(.vertical, 4.5)
                .background(Palette.accent.opacity(0.16), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func defaultSourceRow(title: String, path: String, zh: Bool) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.text)
                Text(path)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Palette.tertiary)
            }
            Spacer()
            HStack(spacing: 5) {
                Circle()
                    .fill(Palette.safeGreen)
                    .frame(width: 5, height: 5)
                Text(zh ? "默认开启" : "Always on")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Palette.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private func configuredExternalSourceRow(_ entry: ExternalSourceEntry, zh: Bool) -> some View {
        let isEditing = (editingSourceId == entry.id)
        let originTag = entry.origin == .discovered
            ? (zh ? "自动发现" : "Auto")
            : (zh ? "手动添加" : "Manual")

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                if isEditing {
                    TextField(zh ? "来源名称" : "Label", text: $editingSourceName)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.text)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75)
                        )
                        .frame(maxWidth: 165)

                    Button(zh ? "保存" : "Save") {
                        store.renameExternalSource(id: entry.id, label: editingSourceName)
                        editingSourceId = nil
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Palette.accent)
                    .buttonStyle(.plain)

                    Button(zh ? "取消" : "Cancel") {
                        editingSourceId = nil
                    }
                    .font(.system(size: 10.5))
                    .foregroundStyle(Palette.tertiary)
                    .buttonStyle(.plain)
                } else {
                    Text(entry.label)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(entry.status == .enabled ? Palette.text : Palette.secondary)
                    Text(originTag)
                        .font(.system(size: 9.5))
                        .foregroundStyle(Palette.tertiary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.white.opacity(0.06)))
                    Button {
                        editingSourceId = entry.id
                        editingSourceName = entry.label
                    } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 10))
                            .foregroundStyle(Palette.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help(zh ? "重命名来源标签" : "Rename source label")
                }

                Spacer()

                Toggle(
                    zh ? "启用统计" : "Enable source",
                    isOn: Binding(
                        get: { entry.status == .enabled },
                        set: { store.setExternalSourceEnabled(id: entry.id, enabled: $0) }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(Palette.accent)

                Button {
                    store.removeExternalSource(id: entry.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.tertiary)
                }
                .buttonStyle(.plain)
                .help(zh ? "移除此来源" : "Remove source")
            }

            HStack(spacing: 8) {
                Text(shortenHomePath(entry.rootPath))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Palette.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 6)
                if entry.status == .enabled {
                    calibrationPillToggle(
                        isOn: Binding(
                            get: { entry.includeInQuotaCalibration },
                            set: { store.setExternalSourceQuotaCalibration(id: entry.id, included: $0) }
                        ),
                        zh: zh
                    )
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private func calibrationPillToggle(isOn: Binding<Bool>, zh: Bool) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: isOn.wrappedValue ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 9.5))
                Text(isOn.wrappedValue ? (zh ? "已计入周校准" : "In calibration") : (zh ? "不计入周校准" : "Exclude calibration"))
                    .font(.system(size: 10, weight: isOn.wrappedValue ? .medium : .regular))
            }
            .foregroundStyle(isOn.wrappedValue ? Color(hex: 0x7AB8FF) : Palette.tertiary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(
                isOn.wrappedValue ? Palette.accent.opacity(0.16) : Color.white.opacity(0.05),
                in: Capsule()
            )
        }
        .buttonStyle(.plain)
        .help(
            zh
                ? "与当前桌面端/CLI 为同一 Google 账号时开启，以纳入本周限额校准计算"
                : "Enable only if this directory shares the same Google account as your primary quota"
        )
    }

    private func openExternalSourceDirectoryPicker(zh: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.canCreateDirectories = false
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        panel.prompt = zh ? "选择并识别" : "Inspect Folder"
        panel.message = zh
            ? "请选择外部工具的数据目录（如 ~/.t3/userdata/providers/antigravity/...，已显示隐藏文件夹）"
            : "Select an external tool data directory (hidden folders are shown)"

        NSApp.activate()
        let handleSelection: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            store.inspectManualDirectory(atPath: url.path)
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: handleSelection)
        } else {
            panel.begin(completionHandler: handleSelection)
        }
    }

    private func shortenHomePath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) {
            return "~" + String(path.dropFirst(home.count))
        }
        return path
    }
}
