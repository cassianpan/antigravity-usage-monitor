import SwiftUI
import UsageCore

struct ProcessesSectionView: View {
    @Bindable var store: UsageMonitorStore
    @Bindable var preferences: AppPreferences
    let tipCenter: TipCenter
    let hoverResetToken: UInt64

    /// Local override for disclosure state; `nil` follows `processesSectionDensity == .detailed`.
    @LocalState private var expandedOverride: Bool? = nil

    private var isExpanded: Bool {
        expandedOverride ?? (preferences.processesSectionDensity == .detailed)
    }

    var body: some View {
        let l10n = preferences.l10n
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Button {
                    expandedOverride = !isExpanded
                } label: {
                    HStack(spacing: 5) {
                        Text(l10n.processes)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Palette.secondary)
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Palette.tertiary)
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(l10n.processes)
                .accessibilityValue(isExpanded ? (l10n.zh ? "已展开" : "Expanded") : (l10n.zh ? "已收起" : "Collapsed"))

                if store.runningAgents.totalCount > 0 {
                    runningAgentBadge(count: store.runningAgents.totalCount, l10n: l10n)
                        .panelTip("proc.agents.header", center: tipCenter, alignment: .trailing) {
                            runningAgentsTip(
                                agents: store.runningAgents.allAgents,
                                activities: store.sessionActivities,
                                sessionRoutingEvents: store.localReport.sessionRoutingEvents,
                                preferences: preferences,
                                l10n: l10n
                            )
                        }
                    Text("·")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Palette.quaternary)
                }

                Text("\(store.runningProcesses.count)")
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(store.runningAgents.totalCount > 0 ? Palette.tertiary : Palette.secondary)
            }

            if isExpanded {
                if store.runningProcesses.isEmpty {
                    Text(l10n.noActiveProcess)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.tertiary)
                } else {
                    let attribution = buildProcessAttribution()
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(store.runningProcesses) { proc in
                            ProcessRowView(
                                proc: proc,
                                rowAgents: attribution.agentsByPID[proc.id] ?? [],
                                activities: store.sessionActivities,
                                sessionRoutingEvents: store.localReport.sessionRoutingEvents,
                                preferences: preferences,
                                isTerminating: store.terminatingProcessIds.contains(proc.id),
                                l10n: l10n,
                                tipCenter: tipCenter,
                                hoverResetToken: hoverResetToken,
                                onTerminate: { store.terminateProcess(proc) }
                            )
                        }
                        ForEach(attribution.unattributedGroups) { group in
                            UnattributedSourceAgentsRowView(
                                group: group,
                                activities: store.sessionActivities,
                                sessionRoutingEvents: store.localReport.sessionRoutingEvents,
                                preferences: preferences,
                                l10n: l10n,
                                tipCenter: tipCenter
                            )
                        }
                    }
                    .padding(.horizontal, -5)
                    .padding(.top, 2)
                }
            }
        }
        .padding(.horizontal, Metrics.padding)
        .padding(.vertical, 8)
        .onChange(of: preferences.processesSectionDensity) { _, _ in
            expandedOverride = nil
        }
    }

    private struct ProcessAttributionSnapshot {
        let agentsByPID: [Int32: [RunningAgentInfo]]
        let unattributedGroups: [UnattributedAgentGroup]
    }

    private func buildProcessAttribution() -> ProcessAttributionSnapshot {
        var byPID: [Int32: [RunningAgentInfo]] = [:]
        var unattributedGroups: [UnattributedAgentGroup] = []

        for proc in store.runningProcesses where proc.name == "Antigravity" {
            byPID[proc.id] = store.runningAgents.desktopAgents
        }

        func runnerDescriptor(for proc: RunningProcessInfo) -> ActiveCLIRunnerDescriptor {
            ActiveCLIRunnerDescriptor(
                pid: proc.id,
                isolatedDataRoot: proc.isolatedDataRoot,
                callerLabel: proc.isolatedSourceLabel ?? proc.callerLabel,
                workingDirectory: proc.detail,
                conversationId: proc.conversationId,
                isHeadlessRunner: proc.isHeadlessRunner
            )
        }

        let defaultCLIProcs = store.runningProcesses.filter { $0.name == "agy CLI" && $0.isolatedDataRoot == nil }
        let defaultAttr = RunningAgentDetector.attributeCLIAgentsToProcesses(
            agents: store.runningAgents.cliAgents,
            runners: defaultCLIProcs.map(runnerDescriptor)
        )
        for (pid, agents) in defaultAttr.agentsByPID {
            byPID[pid] = agents
        }
        if !defaultAttr.unattributedAgents.isEmpty {
            unattributedGroups.append(
                UnattributedAgentGroup(
                    id: "cli",
                    label: "agy CLI",
                    agents: defaultAttr.unattributedAgents
                )
            )
        }

        let enabledExternalSources = store.externalSources.filter { $0.status == .enabled }
        for source in enabledExternalSources {
            let sourceProcs = store.runningProcesses.filter { $0.name == "agy CLI" && $0.isolatedDataRoot == source.rootPath }
            let sourceAgents = store.runningAgents.externalAgents.filter { $0.sourceId == source.id }
            let extAttr = RunningAgentDetector.attributeCLIAgentsToProcesses(
                agents: sourceAgents,
                runners: sourceProcs.map(runnerDescriptor)
            )
            for (pid, agents) in extAttr.agentsByPID {
                byPID[pid] = agents
            }
            if !extAttr.unattributedAgents.isEmpty {
                unattributedGroups.append(
                    UnattributedAgentGroup(
                        id: "ext-\(source.id)",
                        label: source.label,
                        agents: extAttr.unattributedAgents
                    )
                )
            }
        }

        return ProcessAttributionSnapshot(agentsByPID: byPID, unattributedGroups: unattributedGroups)
    }
}

private struct UnattributedAgentGroup: Identifiable {
    let id: String
    let label: String
    let agents: [RunningAgentInfo]
}

private struct UnattributedSourceAgentsRowView: View {
    let group: UnattributedAgentGroup
    let activities: [String: SessionActivitySnapshot]
    let sessionRoutingEvents: [String: [RoutingEvent]]
    let preferences: AppPreferences
    let l10n: L10n
    let tipCenter: TipCenter

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Palette.accent)
                .frame(width: 5, height: 5)
            Text(group.label)
                .font(.system(size: 11))
                .foregroundStyle(Palette.secondary)
            Text(l10n.zh ? "未绑定单进程" : "Unassigned")
                .font(.system(size: 9.5))
                .foregroundStyle(Palette.tertiary)
                .lineLimit(1)
            Spacer(minLength: 4)
            runningAgentBadge(count: group.agents.count, l10n: l10n)
                .panelTip("proc.agents.unassigned.\(group.id)", center: tipCenter, alignment: .trailing) {
                    runningAgentsTip(
                        agents: group.agents,
                        activities: activities,
                        sessionRoutingEvents: sessionRoutingEvents,
                        preferences: preferences,
                        l10n: l10n
                    )
                }
        }
        .padding(.vertical, 3)
        .padding(.horizontal, 5)
    }
}

private struct ProcessRowView: View {
    let proc: RunningProcessInfo
    let rowAgents: [RunningAgentInfo]
    let activities: [String: SessionActivitySnapshot]
    let sessionRoutingEvents: [String: [RoutingEvent]]
    let preferences: AppPreferences
    let isTerminating: Bool
    let l10n: L10n
    let tipCenter: TipCenter
    let hoverResetToken: UInt64
    let onTerminate: () -> Void

    @LocalState private var isHovered: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(proc.isDetached ? Palette.warning : Palette.live)
                .frame(width: 5, height: 5)
            Text(proc.name)
                .font(.system(size: 11))
                .foregroundStyle(Palette.text)
            let rowBadgeLabel = proc.isolatedSourceLabel ?? proc.callerLabel
            if let sourceLabel = rowBadgeLabel, !sourceLabel.isEmpty {
                Text(sourceLabel)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(Palette.accent)
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 1)
                    .background(
                        Capsule().fill(Palette.accent.opacity(0.14))
                    )
            }
            if !rowAgents.isEmpty {
                runningAgentBadge(count: rowAgents.count, l10n: l10n)
                    .panelTip("proc.agents.row.\(proc.id)", center: tipCenter, alignment: .leading) {
                        runningAgentsTip(
                            agents: rowAgents,
                            activities: activities,
                            sessionRoutingEvents: sessionRoutingEvents,
                            preferences: preferences,
                            l10n: l10n
                        )
                    }
            }
            if proc.isDetached {
                Text(l10n.zh ? "无终端" : "Detached")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(Palette.warning)
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 1)
                    .background(
                        Capsule().fill(Palette.warning.opacity(0.14))
                    )
            }
            if let detail = proc.detail, !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Palette.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 6)
            if isTerminating {
                Text(l10n.zh ? "结束中…" : "Stopping…")
                    .font(.system(size: 10))
                    .foregroundStyle(Palette.tertiary)
            } else if isHovered {
                Button(action: onTerminate) {
                    HStack(spacing: 3) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                        Text(l10n.zh ? "结束" : "Stop")
                            .font(.system(size: 10, weight: .medium))
                    }
                    .foregroundStyle(Palette.critical)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Palette.critical.opacity(0.14))
                    )
                }
                .buttonStyle(PressableStyle(scale: 0.94))
                .accessibilityLabel(l10n.zh ? "结束 \(proc.name)" : "Stop \(proc.name)")
                .panelTip("proc.kill.\(proc.id)", center: tipCenter, alignment: .trailing) {
                    let count = proc.memberPIDs.count
                    let note = l10n.zh
                        ? (count > 1 ? "结束 \(proc.name) 及全部 \(count) 个关联进程" : "结束 \(proc.name)（PID \(proc.id)）")
                        : (count > 1 ? "Terminate \(proc.name) and all \(count) related processes" : "Terminate \(proc.name) (PID \(proc.id))")
                    return Tip(note)
                }
            } else {
                Text(proc.memoryBytes > 0
                     ? CachedFormatters.memoryBytes.string(fromByteCount: proc.memoryBytes)
                     : "PID \(proc.id)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(Palette.tertiary)
            }
        }
        .frame(height: 18)
        .padding(.horizontal, 5)
        .padding(.vertical, 2.5)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(isHovered ? Palette.hover : Color.clear)
        )
        .contentShape(Rectangle())
        .onHover { inside in
            if reduceMotion {
                isHovered = inside
            } else {
                withAnimation(.easeOut(duration: 0.12)) {
                    isHovered = inside
                }
            }
        }
        .onChange(of: hoverResetToken) { _, _ in
            isHovered = false
        }
    }
}

@MainActor
private func runningAgentsTip(
    agents: [RunningAgentInfo],
    activities: [String: SessionActivitySnapshot],
    sessionRoutingEvents: [String: [RoutingEvent]],
    preferences: AppPreferences,
    l10n: L10n
) -> Tip? {
    guard !agents.isEmpty else { return nil }
    let now = Date()
    let nowMs = Int64((now.timeIntervalSince1970 * 1000.0).rounded())
    let recentCutoffMs = nowMs - RoutingAnomalyDetector.summaryRecentWindowMs
    let readEventKeys = preferences.routingReadEventKeySet
    let rows: [Tip.Row] = agents.prefix(8).enumerated().map { idx, agent in
        let displayTitleRaw: String = {
            let isShortHexFallback = agent.source == .cli
                && !agent.id.hasPrefix("cli-runner-")
                && agent.title == String(agent.id.prefix(8))
            if isShortHexFallback {
                if let label = agent.sourceLabel, !label.isEmpty {
                    return "\(label) · \(agent.title)"
                }
                if let cwd = agent.workingDirectory, !cwd.isEmpty, cwd != "~" {
                    return "\(cwd) · \(agent.title)"
                }
            }
            return agent.title
        }()
        let title = displayTitleRaw.count > 28 ? String(displayTitleRaw.prefix(27)) + "…" : displayTitleRaw
        let activity = activities[agent.id]
        let refTime = activity?.lastResponseAt ?? agent.lastModifiedAt
        let ageSeconds: TimeInterval? = refTime.map { max(0, now.timeIntervalSince($0)) }
        let ageText: String = {
            guard let age = ageSeconds else { return "" }
            if age < 60 { return l10n.zh ? "刚刚" : "now" }
            return UsageFormatter.relativeAge(age, zh: l10n.zh)
        }()
        let rightValue: String
        if agent.subagentCount > 0 {
            let subLabel = l10n.zh ? "+\(agent.subagentCount) 子任务" : "+\(agent.subagentCount) sub"
            rightValue = ageText.isEmpty ? subLabel : "\(subLabel) · \(ageText)"
        } else {
            rightValue = ageText.isEmpty ? (l10n.zh ? "运行中" : "Running") : ageText
        }

        let isLongSilent = (ageSeconds ?? 0) >= 20 * 60
        let dotColor: Color = isLongSilent ? Palette.warning : Color(hex: 0x7AB8FF)
        let rightColor: Color = isLongSilent ? Palette.warning : Palette.secondary

        var subLines: [String] = []
        if agent.source == .external, let sourceLabel = agent.sourceLabel, !sourceLabel.isEmpty {
            let cwd = agent.workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !cwd.isEmpty && cwd != "~" && cwd.lowercased() != sourceLabel.lowercased() {
                subLines.append(l10n.zh ? "来源：\(sourceLabel)（\(cwd)）" : "Source: \(sourceLabel) (\(cwd))")
            } else {
                subLines.append(l10n.zh ? "来源：\(sourceLabel)" : "Source: \(sourceLabel)")
            }
        } else if agent.source == .cli {
            subLines.append(
                CLIRunnerClassifier.formatCLISourceDetail(
                    callerLabel: agent.sourceLabel,
                    workingDirectory: agent.workingDirectory,
                    zh: l10n.zh
                )
            )
        }
        if let act = activity {
            var line1: [String] = []
            if let modelName = act.latestModelDisplayName, !modelName.isEmpty {
                line1.append(modelName)
            }
            if act.todayRequestCount > 0 {
                let turns = l10n.zh ? "\(act.todayRequestCount) 轮" : "\(act.todayRequestCount) turns"
                if act.todayCostUSD > 0 {
                    line1.append("\(preferences.formatMoney(act.todayCostUSD)) · \(turns)")
                } else {
                    line1.append(turns)
                }
            }
            if act.latestContextTokens > 0 {
                let ctx = UsageFormatter.compactTokens(act.latestContextTokens)
                line1.append(l10n.zh ? "上下文 \(ctx)" : "Ctx \(ctx)")
            }
            if !line1.isEmpty {
                subLines.append(line1.joined(separator: " · "))
            }

            var line2: [String] = []
            if let tool = act.latestToolName, !tool.isEmpty {
                line2.append(tool)
            }
            if act.hasRecentToolCounts {
                var counts: [String] = []
                if act.recent1hEditCount > 0 {
                    counts.append(l10n.zh ? "编辑 \(act.recent1hEditCount)" : "edit \(act.recent1hEditCount)")
                }
                if act.recent1hCommandCount > 0 {
                    counts.append(l10n.zh ? "命令 \(act.recent1hCommandCount)" : "cmd \(act.recent1hCommandCount)")
                }
                if act.recent1hReadCount > 0 {
                    counts.append(l10n.zh ? "读 \(act.recent1hReadCount)" : "read \(act.recent1hReadCount)")
                }
                if !counts.isEmpty {
                    line2.append(counts.joined(separator: " · "))
                }
            }
            if !line2.isEmpty {
                subLines.append(line2.joined(separator: " · "))
            }

            if let child = act.childSummary, child.hasModelDrift {
                let modeName = child.mode.displayName(zh: l10n.zh)
                let driftText = l10n.zh
                    ? "↳ \(modeName) ×\(child.childCount)（模型不一致：\(child.childPrimaryModelDisplayName)）"
                    : "↳ \(modeName) ×\(child.childCount) (drift: \(child.childPrimaryModelDisplayName))"
                subLines.append(driftText)
            }
        }

        let unreadRouting: SessionRoutingHealth? = {
            if let events = sessionRoutingEvents[agent.id] {
                return RoutingAnomalyDetector.unreadSessionRoutingHealth(
                    conversationId: agent.id,
                    events: events,
                    readEventKeys: readEventKeys,
                    cutoffMs: recentCutoffMs,
                    evidenceRevision: activity?.routingHealth?.evidenceRevision ?? "0"
                )
            }
            guard let routing = activity?.routingHealth, routing.status != .ok else { return nil }
            if let latest = routing.latestAnomaly {
                if latest.anchorTimestampMs < recentCutoffMs { return nil }
                let key = RoutingAnomalyDetector.eventKey(conversationId: agent.id, event: latest)
                if readEventKeys.contains(key) { return nil }
            }
            return routing
        }()

        if let routing = unreadRouting {
            let isHard = routing.status == .hard
            if let latest = routing.latestAnomaly {
                let msg = l10n.zh ? latest.summaryZh : latest.summaryEn
                subLines.append(isHard
                    ? msg
                    : (l10n.zh ? "疑似降级：\(msg)" : "Suspected downgrade: \(msg)"))
            } else {
                subLines.append(l10n.zh
                    ? (isHard ? "检测到模型异常" : "疑似模型降级")
                    : (isHard ? "Model issue detected" : "Suspected model downgrade"))
            }
        }

        let subtitle = subLines.isEmpty ? nil : subLines.joined(separator: "\n")
        let routingStatus = unreadRouting?.status
        let hasDrift = activity?.childSummary?.hasModelDrift == true
        let resolvedDotColor: Color = routingStatus == .hard
            ? Palette.critical
            : (routingStatus == .suspected ? Palette.warning : dotColor)
        let resolvedSubtitleColor: Color = routingStatus == .hard
            ? Palette.critical
            : ((routingStatus == .suspected || hasDrift) ? Palette.warning : Palette.tertiary)
        return Tip.Row(
            title,
            rightValue,
            color: rightColor,
            dot: resolvedDotColor,
            separated: idx > 0 && subtitle != nil,
            subtitle: subtitle,
            subtitleColor: resolvedSubtitleColor
        )
    }
    let extra = agents.count - 8
    let note = extra > 0
        ? (l10n.zh ? "另有 \(extra) 个运行中会话" : "+\(extra) more running")
        : nil
    return Tip(
        title: l10n.zh ? "运行中的 Agent（\(agents.count)）" : "Running Agents (\(agents.count))",
        rows: rows,
        note: note
    )
}

private func runningAgentBadge(count: Int, l10n: L10n) -> some View {
    HStack(spacing: 4.5) {
        ZStack {
            Circle()
                .fill(Color(hex: 0x4F8CFF).opacity(0.28))
                .frame(width: 8, height: 8)
            Circle()
                .fill(Color(hex: 0x7AB8FF))
                .frame(width: 4.2, height: 4.2)
        }
        Text(l10n.zh ? "\(count) 运行中" : "\(count) running")
            .font(.system(size: 11, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(Color(hex: 0x7AB8FF).opacity(0.92))
    }
    .contentShape(Rectangle())
}
