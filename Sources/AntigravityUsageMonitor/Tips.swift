import AppKit
import SwiftUI

// MARK: - Tip System

struct Tip: Equatable {
    var title: String?
    var rows: [Row] = []
    var note: String?

    struct Row: Equatable {
        var label: String
        var value: String
        var color: Color?
        var dot: Color?
        var separated = false
        var subtitle: String?
        var subtitleColor: Color?

        init(
            _ label: String,
            _ value: String,
            color: Color? = nil,
            dot: Color? = nil,
            separated: Bool = false,
            subtitle: String? = nil,
            subtitleColor: Color? = nil
        ) {
            self.label = label
            self.value = value
            self.color = color
            self.dot = dot
            self.separated = separated
            self.subtitle = subtitle
            self.subtitleColor = subtitleColor
        }
    }

    init(title: String? = nil, rows: [Row] = [], note: String? = nil) {
        self.title = title
        self.rows = rows
        self.note = note
    }

    init(_ note: String) {
        self.note = note
    }

    var isEmpty: Bool {
        title == nil && rows.isEmpty && (note?.isEmpty ?? true)
    }
}

@MainActor
@Observable
final class TipCenter {
    private(set) var shown: String?
    @ObservationIgnored private var hovered: String?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var hiddenAt = Date.distantPast
    @ObservationIgnored private var active = false

    private static let delay = Duration.milliseconds(180)
    private static let warm: TimeInterval = 0.6

    func setActive(_ active: Bool) {
        self.active = active
        reset()
    }

    func enter(_ id: String) {
        guard active else { return }
        hovered = id
        pending?.cancel()
        pending = nil
        guard shown != id else { return }
        if shown != nil || Date().timeIntervalSince(hiddenAt) < Self.warm {
            show(id)
            return
        }
        pending = Task { [weak self] in
            try? await Task.sleep(for: Self.delay)
            guard !Task.isCancelled else { return }
            self?.show(id)
        }
    }

    func exit(_ id: String) {
        guard hovered == id else { return }
        hovered = nil
        pending?.cancel()
        pending = nil
        if shown == id {
            hide()
        }
    }

    private func reset() {
        hovered = nil
        pending?.cancel()
        pending = nil
        if shown != nil { shown = nil }
        hiddenAt = .distantPast
    }

    private func show(_ id: String) {
        guard active, hovered == id else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            shown = id
        } else {
            withAnimation(.easeOut(duration: 0.12)) {
                shown = id
            }
        }
    }

    private func hide() {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            shown = nil
        } else {
            withAnimation(.easeOut(duration: 0.10)) {
                shown = nil
            }
        }
        hiddenAt = Date()
    }
}

enum TipHorizontalAlignment {
    case leading
    case center
    case trailing
}

struct TipPlacement {
    let id: String
    let tip: Tip
    let anchor: Anchor<CGRect>
    let alignment: TipHorizontalAlignment
}

struct TipAnchorKey: PreferenceKey {
    static let defaultValue: TipPlacement? = nil
    static func reduce(value: inout TipPlacement?, nextValue: () -> TipPlacement?) {
        if let next = nextValue() {
            value = next
        }
    }
}

private struct TipTargetModifier: ViewModifier {
    let id: String
    let center: TipCenter
    let alignment: TipHorizontalAlignment
    let make: () -> Tip?

    func body(content: Content) -> some View {
        let isShown = center.shown == id
        content
            .onHover { inside in
                if inside {
                    center.enter(id)
                } else {
                    center.exit(id)
                }
            }
            .anchorPreference(key: TipAnchorKey.self, value: .bounds) { anchor in
                guard isShown, let tip = make(), !tip.isEmpty else { return nil }
                return TipPlacement(id: id, tip: tip, anchor: anchor, alignment: alignment)
            }
    }
}

extension View {
    func panelTip(
        _ id: String,
        center: TipCenter,
        alignment: TipHorizontalAlignment = .center,
        _ make: @escaping () -> Tip?
    ) -> some View {
        modifier(TipTargetModifier(id: id, center: center, alignment: alignment, make: make))
    }

    func panelTipOverlay(center: TipCenter) -> some View {
        overlayPreferenceValue(TipAnchorKey.self) { placement in
            GeometryReader { proxy in
                if let placement {
                    let targetRect = proxy[placement.anchor]
                    TipBubbleLayout(target: targetRect, alignment: placement.alignment) {
                        TipBubble(tip: placement.tip)
                            .allowsHitTesting(false)
                            .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .allowsHitTesting(false)
        }
    }
}

private struct TipBubbleLayout: Layout {
    let target: CGRect
    let alignment: TipHorizontalAlignment
    private static let gap: CGFloat = 7
    private static let margin: CGFloat = 10

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let bubble = subviews.first else { return }
        let maxW = max(120, bounds.width - Self.margin * 2)
        let idealSize = bubble.sizeThatFits(.unspecified)
        let width = min(idealSize.width, maxW)
        let size = idealSize.width > maxW
            ? bubble.sizeThatFits(ProposedViewSize(width: maxW, height: nil))
            : idealSize
        let height = size.height

        // Prefer placing above target; flip below if insufficient space.
        let aboveY = bounds.minY + target.minY - Self.gap - height
        let y = aboveY >= bounds.minY + Self.margin
            ? aboveY
            : min(bounds.maxY - Self.margin - height, bounds.minY + target.maxY + Self.gap)

        let idealX: CGFloat
        switch alignment {
        case .leading:
            idealX = bounds.minX + target.minX
        case .center:
            idealX = bounds.minX + target.midX - width / 2.0
        case .trailing:
            idealX = bounds.minX + target.maxX - width
        }
        let x = max(bounds.minX + Self.margin, min(bounds.maxX - Self.margin - width, idealX))

        bubble.place(
            at: CGPoint(x: x.rounded(), y: y.rounded()),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: width, height: height)
        )
    }
}

private struct TipBubble: View {
    let tip: Tip

    var body: some View {
        let lone = tip.title == nil && tip.rows.isEmpty
        VStack(alignment: .leading, spacing: 5) {
            if let title = tip.title {
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Palette.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !tip.rows.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(tip.rows.indices, id: \.self) { i in
                        rowView(tip.rows[i])
                            .padding(.top, i > 0 && tip.rows[i].separated ? 4 : 0)
                    }
                }
            }
            if let note = tip.note, !note.isEmpty {
                Text(note)
                    .font(.system(size: lone ? 11 : 10.5))
                    .foregroundStyle(lone ? Palette.text : Palette.secondary)
                    .lineSpacing(1.5)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .monospacedDigit()
        .padding(.horizontal, 10)
        .padding(.vertical, 6.5)
        .background {
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            shape
                .fill(Color(white: 0.11).opacity(0.97))
                .shadow(color: .black.opacity(0.35), radius: 8, x: 0, y: 3)
            shape.strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
        }
    }

    private func rowView(_ row: Tip.Row) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                HStack(spacing: 5) {
                    if let dot = row.dot {
                        Circle()
                            .fill(dot)
                            .frame(width: 5, height: 5)
                    }
                    Text(row.label)
                }
                .foregroundStyle(Palette.secondary)
                .lineLimit(1)
                .fixedSize()
                Spacer(minLength: 14)
                Text(row.value)
                    .foregroundStyle(row.color ?? Palette.text)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: 11))

            if let subtitle = row.subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 9.5))
                    .foregroundStyle(row.subtitleColor ?? Palette.tertiary)
                    .padding(.leading, row.dot != nil ? 10 : 6)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - AppKit-Coordinated Panel Interaction State

/// Holds only state shared between AppKit (`AppDelegate`) and SwiftUI (`PanelView`);
/// pure local hover and section collapse states live inside their own `@State` subviews.
@MainActor
@Observable
final class PanelInteractionState {
    var refreshSpinDegrees: Double = 0
    var expandedUnusedQuotaGroups: Set<String> = []
    /// 0.0 = collapsed, 1.0 = expanded; driven frame-by-frame by CADisplayLink for lockstep window resizing.
    var disclosureProgress: [String: Double] = [:]
    /// Maximum visible card height (excluding shadowInset) computed from the active screen.
    var maxCardHeight: CGFloat = 720
    /// Incremented whenever the panel opens/closes so leaf `@State` hover states clear cleanly.
    var hoverResetToken: UInt64 = 0

    func progress(for key: String, defaultExpanded: Bool) -> Double {
        disclosureProgress[key] ?? (defaultExpanded ? 1.0 : 0.0)
    }

    func triggerRefreshSpin() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        withAnimation(.timingCurve(0.25, 0.1, 0.25, 1, duration: 0.55)) {
            refreshSpinDegrees += 360
        }
    }

    func resetHovers() {
        hoverResetToken &+= 1
    }
}

struct PressableStyle: ButtonStyle {
    var scale: CGFloat = 0.97
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? scale : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

struct FooterActionButton: View {
    let id: String
    let systemImage: String
    let title: String
    let shortcut: String
    var extraTipRows: [Tip.Row] = []
    var tipAlignment: TipHorizontalAlignment = .center
    var rotation: Double = 0
    let interaction: PanelInteractionState
    let tipCenter: TipCenter
    let isChinese: Bool
    let action: () -> Void

    @LocalState private var isHovered: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 11.5, weight: .regular))
                    .rotationEffect(.degrees(reduceMotion ? 0 : rotation))
                Text(title)
                    .font(.system(size: 11.5, weight: .regular))
            }
            .foregroundStyle(isHovered ? Palette.text : Palette.secondary)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovered ? Palette.hover : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(title)
        .accessibilityHint(isChinese ? "快捷键 \(shortcut)" : "Shortcut \(shortcut)")
        .onHover { inside in
            if reduceMotion {
                isHovered = inside
            } else {
                withAnimation(.easeOut(duration: 0.14)) {
                    isHovered = inside
                }
            }
        }
        .onChange(of: interaction.hoverResetToken) { _, _ in
            isHovered = false
        }
        .panelTip("footer.\(id)", center: tipCenter, alignment: tipAlignment) {
            var rows = extraTipRows
            rows.append(Tip.Row(isChinese ? "快捷键" : "Shortcut", shortcut))
            return Tip(rows: rows)
        }
    }
}
