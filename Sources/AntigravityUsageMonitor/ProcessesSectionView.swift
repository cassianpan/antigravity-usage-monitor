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
                            runningAgentsTip(agents: store.runningAgents.allAgents, l10n: l10n)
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
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(store.runningProcesses) { proc in
                            ProcessRowView(
                                proc: proc,
                                rowAgents: agentsForProcess(proc),
                                isTerminating: store.terminatingProcessIds.contains(proc.id),
                                l10n: l10n,
                                tipCenter: tipCenter,
                                hoverResetToken: hoverResetToken,
                                onTerminate: { store.terminateProcess(proc) }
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

    private func agentsForProcess(_ proc: RunningProcessInfo) -> [RunningAgentInfo] {
        if proc.name == "Antigravity" {
            return store.runningAgents.desktopAgents
        }
        if proc.name == "agy CLI" {
            return store.runningAgents.cliAgents
        }
        return []
    }
}

private struct ProcessRowView: View {
    let proc: RunningProcessInfo
    let rowAgents: [RunningAgentInfo]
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
            if !rowAgents.isEmpty {
                runningAgentBadge(count: rowAgents.count, l10n: l10n)
                    .panelTip("proc.agents.row.\(proc.id)", center: tipCenter, alignment: .leading) {
                        runningAgentsTip(agents: rowAgents, l10n: l10n)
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

private func runningAgentsTip(agents: [RunningAgentInfo], l10n: L10n) -> Tip? {
    guard !agents.isEmpty else { return nil }
    let now = Date()
    let rows: [Tip.Row] = agents.prefix(8).map { agent in
        let title = agent.title.count > 30 ? String(agent.title.prefix(29)) + "…" : agent.title
        let ageText: String = {
            guard let modified = agent.lastModifiedAt else { return "" }
            let age = max(0, now.timeIntervalSince(modified))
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
        return Tip.Row(title, rightValue, color: Palette.secondary, dot: Color(hex: 0x7AB8FF))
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
