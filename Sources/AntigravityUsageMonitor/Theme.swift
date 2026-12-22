import AppKit
import SwiftUI
import UsageCore

/// Native `SwiftUI.State<Value>` wrapper exposed via `DynamicProperty`.
/// Avoids Xcode-only `SwiftUIMacros.StateMacro` so CommandLineTools builds get real view-local state.
@MainActor
@propertyWrapper
struct LocalState<Value>: DynamicProperty {
    private var storage: SwiftUI.State<Value>

    init(wrappedValue: Value) {
        self.storage = SwiftUI.State(initialValue: wrappedValue)
    }

    var wrappedValue: Value {
        get { storage.wrappedValue }
        nonmutating set { storage.wrappedValue = newValue }
    }

    var projectedValue: Binding<Value> {
        storage.projectedValue
    }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0,
            opacity: opacity
        )
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1.0) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: alpha
        )
    }
}

/// Translucent dark glass palette + Antigravity Blue (#4F8CFF) accent.
enum Palette {
    static let accentHex: UInt32 = 0x4F8CFF
    static let accent = Color(hex: accentHex)

    static let controlSurface = Color.white.opacity(0.065)
    static let controlSelected = Color.white.opacity(0.14)
    static let previewBar = Color.black.opacity(0.35)

    static let text = Color.white.opacity(0.92)
    static let secondary = Color.white.opacity(0.58)
    static let tertiary = Color.white.opacity(0.38)
    static let quaternary = Color.white.opacity(0.20)

    static let track = Color.white.opacity(0.09)
    static let divider = Color.white.opacity(0.08)
    static let hover = Color.white.opacity(0.055)

    static let safeGreen = Color(hex: 0x5EC27B)
    static let warning = Color(hex: 0xE3A24B)
    static let critical = Color(hex: 0xE5584F)
    static let live = Color(hex: 0x6CC08B)

    // Low-saturation token breakdown palette
    static let cacheRead = accent
    static let input = Color.white.opacity(0.62)
    static let output = Color.white.opacity(0.36)

    static func levelHex(for fraction: Double, overPace: Bool = false) -> UInt32 {
        let safeFraction = fraction.isFinite ? fraction : 0
        if overPace || safeFraction >= 0.90 { return 0xE5584F }
        if safeFraction >= 0.75 { return 0xE57A4B }
        if safeFraction >= 0.55 { return 0xE3A24B }
        if safeFraction >= 0.35 { return 0x9EC95A }
        return 0x5EC27B
    }

    static func levelColor(for fraction: Double, overPace: Bool = false) -> Color {
        Color(hex: levelHex(for: fraction, overPace: overPace))
    }
}

enum Metrics {
    static let popoverWidth: CGFloat = 356
    static let popoverCorner: CGFloat = 14
    static let shadowInset: CGFloat = 18
    static let padding: CGFloat = 16
}

// MARK: - Native macOS Frosted Glass

struct GlassEffect: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .popover
    var cornerRadius: CGFloat = 0

    func makeNSView(context: Context) -> MaskedEffectView {
        let view = MaskedEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        view.cornerRadius = cornerRadius
        return view
    }

    func updateNSView(_ view: MaskedEffectView, context: Context) {
        if view.material != material {
            view.material = material
        }
        if view.cornerRadius != cornerRadius {
            view.cornerRadius = cornerRadius
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MaskedEffectView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

final class MaskedEffectView: NSVisualEffectView {
    var cornerRadius: CGFloat = 0 {
        didSet { if oldValue != cornerRadius { updateMask() } }
    }

    private func updateMask() {
        guard cornerRadius > 0 else {
            maskImage = nil
            return
        }
        let inset = ceil(cornerRadius * 1.6)
        let rect = CGRect(x: 0, y: 0, width: inset * 2 + 1, height: inset * 2 + 1)
        let path = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).path(in: rect).cgPath
        let image = NSImage(size: rect.size, flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.addPath(path)
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.fillPath()
            return true
        }
        image.capInsets = NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
        image.resizingMode = .stretch
        maskImage = image
    }
}

/// Translucent dark glass panel background + subtle dim + 0.5pt border + soft drop shadow.
struct PanelBackground: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Metrics.popoverCorner, style: .continuous)
        ZStack {
            shape.fill(Color.black.opacity(0.32))
                .shadow(color: .black.opacity(0.32), radius: 14, x: 0, y: 8)
            GlassEffect(material: .popover, cornerRadius: Metrics.popoverCorner)
            shape.fill(Color.black.opacity(0.20))
            shape.strokeBorder(Color.white.opacity(0.11), lineWidth: 0.5)
        }
    }
}

struct Hairline: View {
    var body: some View {
        Rectangle()
            .fill(Palette.divider)
            .frame(height: 0.5)
    }
}

/// Plan badge (Pro outlined, Max tinted, Ultra solid gradient).
struct PlanTagView: View {
    let rawTier: String

    private static let tracking: CGFloat = 0.2

    var body: some View {
        let parsed = parseTier(rawTier)
        Text(parsed.label)
            .font(.system(size: 10.5, weight: .semibold))
            .tracking(Self.tracking)
            .foregroundStyle(parsed.text)
            .padding(.horizontal, 8)
            .frame(height: 19)
            .background {
                if parsed.isUltraGradient {
                    Capsule().fill(
                        LinearGradient(
                            colors: [Color(hex: 0x3B82F6), Color(hex: 0x6366F1)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                } else {
                    Capsule().fill(parsed.fill)
                }
            }
            .overlay(Capsule().strokeBorder(parsed.stroke, lineWidth: 1))
            .fixedSize()
    }

    private func parseTier(_ raw: String) -> (label: String, fill: Color, stroke: Color, text: Color, isUltraGradient: Bool) {
        let lower = raw.lowercased()
        if lower.contains("ultra") {
            return ("Ultra", Color(hex: 0x3B82F6), .clear, .white, true)
        }
        if lower.contains("max") {
            return ("Max", Palette.accent.opacity(0.22), .clear, Color(hex: 0x93C5FD), false)
        }
        if lower.contains("pro") {
            return ("Pro", .clear, Palette.accent.opacity(0.55), Color(hex: 0x93C5FD), false)
        }
        return (raw.capitalized, Color.white.opacity(0.10), .clear, Palette.secondary, false)
    }
}

/// Quiet icon-box hint row with local `@State` hover isolation.
struct QuietNoticeRow: View {
    let systemImage: String
    let title: String
    let subtitle: String
    var actionTitle: String? = nil
    var actionIcon: String = "chevron.forward.square"
    var hoverResetToken: UInt64 = 0
    var onAction: (() -> Void)? = nil

    @LocalState private var isActionHovered: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.white.opacity(0.08))
                Image(systemName: systemImage)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(Palette.secondary)
            }
            .frame(width: 32, height: 32)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Palette.text)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let actionTitle, let onAction {
                    Button(action: onAction) {
                        HStack(spacing: 6) {
                            Image(systemName: actionIcon)
                                .font(.system(size: 11, weight: .medium))
                            Text(actionTitle)
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundStyle(Palette.text)
                        .padding(.horizontal, 11)
                        .frame(height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(isActionHovered ? Color.white.opacity(0.15) : Color.white.opacity(0.08))
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle())
                    .onHover { inside in
                        if reduceMotion {
                            isActionHovered = inside
                        } else {
                            withAnimation(.easeOut(duration: 0.14)) {
                                isActionHovered = inside
                            }
                        }
                    }
                    .onChange(of: hoverResetToken) { _, _ in
                        isActionHovered = false
                    }
                    .padding(.top, 5)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Localization

enum AppLanguage: String, CaseIterable, Identifiable {
    case system = "system"
    case zh = "zh"
    case en = "en"

    var id: String { rawValue }

    var isChinese: Bool {
        switch self {
        case .zh: return true
        case .en: return false
        case .system:
            let preferred = Locale.preferredLanguages.first ?? "en"
            return preferred.lowercased().hasPrefix("zh")
        }
    }

    func label(isChinese uiZh: Bool) -> String {
        switch self {
        case .system: return uiZh ? "跟随系统" : "System"
        case .zh: return "简体中文"
        case .en: return "English"
        }
    }
}

struct L10n {
    let zh: Bool

    var appTitle: String { zh ? "Antigravity 用量" : "Antigravity usage" }
    var processes: String { zh ? "活跃进程" : "Processes" }
    var limits: String { zh ? "用量限额" : "Limits" }
    var context: String { zh ? "活跃上下文" : "Context window" }
    var spend: String { zh ? "本期消耗" : "Spend" }
    var thisMonth: String { zh ? "本月周期" : "This month" }
    var thisWeek: String { zh ? "本周期" : "This week" }
    var today: String { zh ? "每日" : "Today" }
    var tokens: String { zh ? "总 Tokens" : "Tokens" }
    var requests: String { zh ? "请求" : "Requests" }
    var todayShort: String { zh ? "今日" : "Today" }
    var input: String { zh ? "新增输入" : "Input" }
    var output: String { zh ? "输出" : "Output" }
    var cacheRead: String { zh ? "缓存命中" : "Cache read" }
    var cacheHitRate: String { zh ? "缓存命中率" : "Cache hit rate" }
    var savedPrefix: String { zh ? "省 " : "Saved " }
    var settings: String { zh ? "设置..." : "Settings..." }
    var refresh: String { zh ? "立即刷新" : "Refresh" }
    var quit: String { zh ? "退出" : "Quit" }
    var cliSyncTitle: String { zh ? "需要登录 agy CLI" : "agy CLI sign-in required" }
    var cliSyncSubtitle: String {
        zh
            ? "在终端完成一次登录后即可关闭终端，之后自动后台同步官方额度"
            : "Sign in once in Terminal, then close it — official limits sync automatically in the background"
    }
    var openTerminalConnect: String { zh ? "在终端中登录 agy CLI" : "Sign in with agy CLI in Terminal" }
    var unpricedBadge: String { zh ? "含未定价模型" : "Includes unpriced" }
    var unpricedLabel: String { zh ? "未定价" : "Unpriced" }
    var resetsIn: String { zh ? "重置倒计时 " : "Resets in " }
    var resetDone: String { zh ? "已重置" : "Reset" }
    var safeLine: String { zh ? "安全线 " : "Safe line " }
    var contextIdleTitle: String { zh ? "当前没有活跃的 agy 会话" : "No active agy session" }
    var contextIdleSubtitle: String {
        zh
            ? "在 agy CLI 对话后，这里显示当前上下文窗口占比"
            : "Active context window usage appears here while using agy CLI"
    }
    var noActiveProcess: String { zh ? "当前无运行中的 agy / Antigravity 进程" : "No running agy / Antigravity processes" }
    var tabMenuBar: String { zh ? "菜单栏" : "Menu Bar" }
    var tabPanel: String { zh ? "面板" : "Panel" }
    var tabData: String { zh ? "数据" : "Data" }
    var tabGeneral: String { zh ? "通用" : "General" }
}

// MARK: - Gauges & Charts

struct ThinBar: View {
    let fraction: Double
    let color: Color
    var height: CGFloat = 4
    var safeLine: Double? = nil
    var exceeded: Bool = false
    var isPointed: Bool = false
    var accessibilityLabelText: String? = nil
    var accessibilityValueText: String? = nil

    var body: some View {
        let clamped = fraction.isFinite ? max(0, min(1, fraction)) : 0
        let defaultPct = "\(Int((clamped * 100).rounded()))%"
        GeometryReader { geo in
            let width = geo.size.width
            let fillWidth = clamped > 0 ? max(height, width * clamped) : 0
            let markX = safeLine.flatMap { $0.isFinite ? width * max(0, min(1, $0)) : nil }

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Palette.track)

                if isPointed, let markX {
                    Capsule()
                        .fill(Color.white.opacity(0.09))
                        .frame(width: max(height, markX))
                }

                if fillWidth > 0 {
                    Capsule()
                        .fill(color)
                        .frame(width: fillWidth)

                    if exceeded, let markX {
                        Capsule()
                            .fill(Palette.critical)
                            .frame(width: fillWidth)
                            .mask(alignment: .leading) {
                                HStack(spacing: 0) {
                                    Color.clear.frame(width: min(markX, fillWidth))
                                    Color.black
                                }
                            }
                    }
                }
            }
            .frame(width: width, height: height)
            .overlay(alignment: .leading) {
                if let markX {
                    Capsule()
                        .fill(Palette.text)
                        .frame(width: 1.5, height: height + (isPointed ? 8 : 5))
                        .offset(x: max(0, min(width - 1.5, markX - 0.75)))
                }
            }
        }
        .frame(height: height + 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabelText ?? "Progress")
        .accessibilityValue(accessibilityValueText ?? defaultPct)
    }
}

struct MiniBarsView: View {
    let points: [DailyUsagePoint]
    let highlightIndex: Int
    let hoverResetToken: UInt64
    let tipCenter: TipCenter
    let isChinese: Bool
    let formatMoney: (Double) -> String

    @LocalState private var hoveredBarIndex: Int? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let maxVal = max(1, points.map(\.totalTokens).max() ?? 1)
        let totalTokens = points.reduce(0) { $0 + $1.totalTokens }
        let chartLabel = isChinese ? "近 \(points.count) 天用量柱状图" : "\(points.count)-day usage bar chart"
        let chartValue = isChinese
            ? "合计 \(UsageFormatter.compactTokens(totalTokens)) tokens"
            : "Total \(UsageFormatter.compactTokens(totalTokens)) tokens"

        HStack(alignment: .bottom, spacing: 3) {
            ForEach(Array(points.enumerated()), id: \.offset) { idx, point in
                let ratio = Double(point.totalTokens) / Double(maxVal)
                let isToday = idx == highlightIndex
                let isHovered = hoveredBarIndex == idx
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(
                        isToday
                            ? Palette.accent.opacity(isHovered ? 1.0 : 0.92)
                            : (isHovered
                                ? Color.white.opacity(0.65)
                                : (point.totalTokens > 0 ? Color.white.opacity(0.28) : Color.white.opacity(0.08)))
                    )
                    .frame(width: 5, height: point.totalTokens > 0 ? max(3, CGFloat(ratio) * 30) : 2)
                    .frame(height: 32, alignment: .bottom)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        let update = {
                            if inside {
                                if hoveredBarIndex != idx {
                                    hoveredBarIndex = idx
                                }
                            } else if hoveredBarIndex == idx {
                                hoveredBarIndex = nil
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
                    .panelTip("bar.\(idx)", center: tipCenter) {
                        Tip(
                            title: point.dayKey,
                            rows: [
                                Tip.Row("Tokens", UsageFormatter.compactTokens(point.totalTokens)),
                                Tip.Row(isChinese ? "估算花费" : "Est. spend", formatMoney(point.estimatedCostUSD)),
                            ]
                        )
                    }
            }
        }
        .frame(height: 32, alignment: .bottom)
        .onChange(of: hoverResetToken) { _, _ in
            hoveredBarIndex = nil
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(chartLabel)
        .accessibilityValue(chartValue)
    }
}

struct SparklineView: View {
    let samples: [OutputSpeedSample]
    let hoveredIndex: Int?
    let isChinese: Bool
    let onHoverIndex: (Int?) -> Void
    let onTap: () -> Void

    var body: some View {
        let recent = Array(samples.suffix(18))
        let values = recent.map { $0.tokensPerSec.isFinite ? max(0, $0.tokensPerSec) : 0 }
        let latestVal = values.last ?? 0
        let latestRounded = Int(latestVal.rounded())

        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let minV = (values.min() ?? 0) * 0.85
            let maxV = max(minV + 1, (values.max() ?? 1) * 1.05)

            ZStack {
                if values.count >= 2 {
                    let points: [CGPoint] = values.enumerated().map { idx, val in
                        let x = w * CGFloat(idx) / CGFloat(values.count - 1)
                        let norm = (val - minV) / (maxV - minV)
                        let y = h - CGFloat(norm) * (h - 6) - 3
                        return CGPoint(x: x, y: y)
                    }

                    Self.monotoneCubicPath(points)
                        .stroke(Color.white.opacity(hoveredIndex != nil ? 0.68 : 0.50), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))

                    let activeIdx = hoveredIndex ?? (values.count - 1)
                    if activeIdx >= 0 && activeIdx < points.count {
                        let pt = points[activeIdx]
                        if hoveredIndex != nil {
                            Path { p in
                                p.move(to: CGPoint(x: pt.x, y: 0))
                                p.addLine(to: CGPoint(x: pt.x, y: h))
                            }
                            .stroke(Color.white.opacity(0.16), lineWidth: 1)
                        }
                        Circle()
                            .fill(Palette.accent)
                            .frame(width: hoveredIndex != nil ? 6 : 4.5, height: hoveredIndex != nil ? 6 : 4.5)
                            .position(x: pt.x, y: pt.y)
                    }
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let loc):
                    guard values.count >= 2 else { return }
                    let ratio = max(0, min(1, loc.x / max(1, w)))
                    let idx = Int(round(ratio * Double(values.count - 1)))
                    if idx != hoveredIndex {
                        onHoverIndex(idx)
                    }
                case .ended:
                    if hoveredIndex != nil {
                        onHoverIndex(nil)
                    }
                }
            }
            .onTapGesture {
                onTap()
            }
        }
        .frame(width: 104, height: 30)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(isChinese ? "输出速度折线图" : "Output speed sparkline")
        .accessibilityValue(isChinese ? "最新约 \(latestRounded) tok/s，共 \(recent.count) 个样本" : "Latest ~\(latestRounded) tok/s across \(recent.count) samples")
        .accessibilityHint(isChinese ? "点击切换为 1 小时回复散点图" : "Activate to switch to the 1-hour reply dot plot")
        .accessibilityAction {
            onTap()
        }
    }

    /// Monotone cubic Hermite spline (Steffen / D3 monotoneX):
    /// smoothly interpolates through every point without overshooting local extrema.
    private static func monotoneCubicPath(_ p: [CGPoint]) -> Path {
        var path = Path()
        guard let first = p.first else { return path }
        path.move(to: first)
        guard p.count > 2 else {
            path.addLine(to: p.count == 2 ? p[1] : first)
            return path
        }

        let n = p.count
        var h = [CGFloat](repeating: 0, count: n - 1)
        var slope = [CGFloat](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) {
            h[i] = p[i + 1].x - p[i].x
            slope[i] = h[i] > 0 ? (p[i + 1].y - p[i].y) / h[i] : 0
        }

        func sgn(_ x: CGFloat) -> CGFloat {
            x > 0 ? 1 : (x < 0 ? -1 : 0)
        }
        func endTangent(_ s: CGFloat, neighbor: CGFloat) -> CGFloat {
            let t = (3 * s - neighbor) / 2
            if sgn(t) != sgn(s) { return 0 }
            if abs(t) > 3 * abs(s) { return 3 * s }
            return t
        }

        var tangent = [CGFloat](repeating: 0, count: n)
        for i in 1..<(n - 1) {
            let s0 = slope[i - 1]
            let s1 = slope[i]
            let denom = h[i - 1] + h[i]
            let mean = denom > 0 ? (s0 * h[i] + s1 * h[i - 1]) / denom : 0
            let limit = min(abs(s0), abs(s1), abs(mean) / 2)
            tangent[i] = (sgn(s0) + sgn(s1)) * limit
        }
        tangent[0] = endTangent(slope[0], neighbor: tangent[1])
        tangent[n - 1] = endTangent(slope[n - 2], neighbor: tangent[n - 2])

        for i in 0..<(n - 1) {
            let dx = h[i] / 3
            path.addCurve(
                to: p[i + 1],
                control1: CGPoint(x: p[i].x + dx, y: p[i].y + dx * tangent[i]),
                control2: CGPoint(x: p[i + 1].x - dx, y: p[i + 1].y - dx * tangent[i + 1])
            )
        }
        return path
    }
}

/// 1-hour reply dot/heat scatter plot.
/// Tap anywhere to toggle back to the compact sparkline.
struct SpeedDotChartView: View {
    let samples: [OutputSpeedSample]
    let now: Date
    let hoveredSampleId: Int?
    let isChinese: Bool
    let onHoverSample: (Int?) -> Void
    let onTap: () -> Void

    private static let span: TimeInterval = 3600

    private struct ChartBounds {
        let minSpeed: Double
        let maxSpeed: Double
        let maxOut: Int
    }

    private var bounds: ChartBounds {
        let speeds = samples.map { $0.tokensPerSec.isFinite ? max(0, $0.tokensPerSec) : 0 }
        let minSpeed = max(0, (speeds.min() ?? 0) * 0.8)
        let maxSpeed = max(minSpeed + 10, (speeds.max() ?? 60) * 1.1)
        let maxOut = max(1, samples.map(\.outputTokens).max() ?? 1)
        return ChartBounds(minSpeed: minSpeed, maxSpeed: maxSpeed, maxOut: maxOut)
    }

    private func dotPoint(for sample: OutputSpeedSample, size: CGSize, bounds: ChartBounds) -> CGPoint {
        let age = max(0, min(Self.span, now.timeIntervalSince(sample.timestamp)))
        let rawX = size.width * CGFloat(1.0 - age / Self.span)
        let x = max(6, min(size.width - 6, rawX))
        let safeSpeed = sample.tokensPerSec.isFinite ? max(0, sample.tokensPerSec) : 0
        let normY = (safeSpeed - bounds.minSpeed) / (bounds.maxSpeed - bounds.minSpeed)
        let y = size.height - CGFloat(normY) * (size.height - 14) - 7
        return CGPoint(x: x, y: y)
    }

    private func dotView(for sample: OutputSpeedSample, size: CGSize, bounds: ChartBounds) -> some View {
        let age = max(0, min(Self.span, now.timeIntervalSince(sample.timestamp)))
        let point = dotPoint(for: sample, size: size, bounds: bounds)
        let sizeRatio = sqrt(Double(max(0, sample.outputTokens)) / Double(bounds.maxOut))
        let baseSize = CGFloat(4.5 + sizeRatio * 5.0)
        let isHovered = hoveredSampleId == sample.id
        let isLatest = sample.id == samples.last?.id
        let diameter = isHovered ? baseSize + 3 : baseSize
        let fillColor: Color = (isHovered || isLatest)
            ? Palette.accent
            : Color.white.opacity(0.25 + 0.45 * (1.0 - age / Self.span))
        let shadowColor: Color = (isHovered || isLatest) ? Palette.accent.opacity(0.55) : .clear

        return Circle()
            .fill(fillColor)
            .frame(width: diameter, height: diameter)
            .shadow(color: shadowColor, radius: 4)
            .position(x: point.x, y: point.y)
    }

    private func nearestSampleId(at location: CGPoint, size: CGSize, bounds: ChartBounds) -> Int? {
        var bestId: Int?
        var bestDist: CGFloat = 24
        for sample in samples {
            let pt = dotPoint(for: sample, size: size, bounds: bounds)
            let d = hypot(location.x - pt.x, location.y - pt.y)
            if d < bestDist {
                bestDist = d
                bestId = sample.id
            }
        }
        return bestId
    }

    var body: some View {
        let chartBounds = bounds

        GeometryReader { geo in
            ZStack {
                VStack {
                    Hairline().opacity(0.45)
                    Spacer()
                    Hairline().opacity(0.45)
                    Spacer()
                    Hairline().opacity(0.45)
                }

                ForEach(samples) { sample in
                    dotView(for: sample, size: geo.size, bounds: chartBounds)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let loc):
                    let bestId = nearestSampleId(at: loc, size: geo.size, bounds: chartBounds)
                    if bestId != hoveredSampleId {
                        onHoverSample(bestId)
                    }
                case .ended:
                    if hoveredSampleId != nil {
                        onHoverSample(nil)
                    }
                }
            }
            .onTapGesture {
                onTap()
            }
        }
        .frame(height: 62)
        .padding(.horizontal, 4)
        .background(Color.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(isChinese ? "近 1 小时回复速度散点图" : "1-hour reply speed dot plot")
        .accessibilityValue(isChinese ? "共 \(samples.count) 次回复" : "\(samples.count) replies")
        .accessibilityHint(isChinese ? "点击切换回紧凑折线图" : "Activate to switch back to sparkline")
        .accessibilityAction {
            onTap()
        }
    }
}

@MainActor
enum CachedFormatters {
    static let hhmm: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    static let zhPeriodDateTime: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 HH:mm:ss"
        return f
    }()

    static let enPeriodDateTime: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM d, HH:mm:ss"
        return f
    }()

    static let zhDay: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日"
        return f
    }()

    static let enDay: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM d"
        return f
    }()

    static let memoryBytes: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .memory
        return f
    }()
}

/// Unified zero-lag segmented switch with full-area hit targets and accessibility traits.
struct SegmentSwitch<Option: Hashable & Identifiable>: View {
    let options: [Option]
    let selection: Option
    let label: (Option) -> String
    var fullWidth: Bool = false
    let onSelect: (Option) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let active = selection == option
                Button {
                    guard selection != option else { return }
                    if reduceMotion {
                        onSelect(option)
                    } else {
                        withAnimation(.easeOut(duration: 0.14)) {
                            onSelect(option)
                        }
                    }
                } label: {
                    Text(label(option))
                        .font(.system(size: fullWidth ? 11.5 : 11, weight: active ? .medium : .regular))
                        .foregroundStyle(active ? Palette.text : Palette.secondary)
                        .frame(maxWidth: fullWidth ? .infinity : nil)
                        .padding(.horizontal, fullWidth ? 6 : 10)
                        .padding(.vertical, fullWidth ? 5 : 4)
                        .background(
                            RoundedRectangle(cornerRadius: fullWidth ? 6 : 5, style: .continuous)
                                .fill(active ? Palette.controlSelected : Color.clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? [.isSelected] : [])
            }
        }
        .padding(2)
        .background(Palette.controlSurface, in: RoundedRectangle(cornerRadius: fullWidth ? 8 : 7, style: .continuous))
    }
}

/// Shared vector renderer for the inverted colorful Antigravity brand mark.
/// Supports both static canonical colors (`flowPhase == 0`) and smooth continuous liquid-gradient
/// flow (`flowPhase` in `0 ..< 2π`) during quota refresh while keeping the silhouette upright-locked.
enum AntigravityMarkRenderer {
    /// Tight optically-centered square viewBox (`18...162` on both axes in 180×180 canonical space).
    private static let viewMin: CGFloat = 18.0
    private static let viewSpan: CGFloat = 144.0

    static func cgPath(in rect: CGRect, isFlippedCoordinates: Bool) -> CGPath {
        let sx = rect.width / viewSpan
        let sy = rect.height / viewSpan
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            let nx = x - viewMin
            let ny = y - viewMin
            if isFlippedCoordinates {
                return CGPoint(x: rect.minX + nx * sx, y: rect.minY + ny * sy)
            } else {
                return CGPoint(x: rect.minX + nx * sx, y: rect.maxY - ny * sy)
            }
        }
        // Vertically inverted official Antigravity arch (y' = 180 - y in 180×180 canonical coordinates)
        let path = CGMutablePath()
        path.move(to: pt(144.248, 30.938))
        path.addCurve(to: pt(152.685, 39.375), control1: pt(151.748, 25.312), control2: pt(162.998, 29.062))
        path.addCurve(to: pt(89.873, 151.875), control1: pt(121.748, 69.375), control2: pt(128.310, 151.875))
        path.addCurve(to: pt(27.060, 39.375), control1: pt(51.435, 151.875), control2: pt(57.998, 69.375))
        path.addCurve(to: pt(35.498, 30.938), control1: pt(15.810, 28.125), control2: pt(27.998, 25.312))
        path.addCurve(to: pt(89.873, 85.313), control1: pt(64.560, 50.625), control2: pt(62.685, 85.313))
        path.addCurve(to: pt(144.248, 30.938), control1: pt(117.060, 85.313), control2: pt(115.185, 50.625))
        path.closeSubpath()
        return path
    }

    static func draw(
        in ctx: CGContext,
        rect: CGRect,
        flowPhase: CGFloat = 0,
        colorMix: CGFloat = 1.0,
        isDarkSurface: Bool = true,
        isFlippedCoordinates: Bool
    ) {
        ctx.saveGState()
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let clipPath = cgPath(in: rect, isFlippedCoordinates: isFlippedCoordinates)
        ctx.addPath(clipPath)
        ctx.clip()

        let clampedMix = min(1.0, max(0.0, colorMix))
        let needsFadeLayer = clampedMix < 0.999

        // Monochrome macOS template base when idle or cross-fading in/out of refresh flow.
        if needsFadeLayer {
            let monoColor = isDarkSurface
                ? CGColor(colorSpace: cs, components: [0.95, 0.96, 0.98, 0.92])!
                : CGColor(colorSpace: cs, components: [0.10, 0.11, 0.13, 0.88])!
            ctx.setFillColor(monoColor)
            ctx.fill(rect)
            if clampedMix <= 0.001 {
                ctx.restoreGState()
                return
            }
            // Composite the full multicolor lobes as one atomic layer so cross-fade stays clean.
            ctx.setAlpha(clampedMix)
            ctx.beginTransparencyLayer(in: rect, auxiliaryInfo: nil)
        }

        let sx = rect.width / viewSpan
        let sy = rect.height / viewSpan
        let scale = min(sx, sy)
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            let nx = x - viewMin
            let ny = y - viewMin
            if isFlippedCoordinates {
                return CGPoint(x: rect.minX + nx * sx, y: rect.minY + ny * sy)
            } else {
                return CGPoint(x: rect.minX + nx * sx, y: rect.maxY - ny * sy)
            }
        }

        // 1. Base luminous Antigravity blue (slightly deeper on light menu bars for crisp contrast)
        let baseTop = isDarkSurface
            ? CGColor(colorSpace: cs, components: [0.22, 0.57, 1.00, 1.0])!
            : CGColor(colorSpace: cs, components: [0.16, 0.49, 0.96, 1.0])!
        let baseBot = isDarkSurface
            ? CGColor(colorSpace: cs, components: [0.26, 0.58, 1.00, 1.0])!
            : CGColor(colorSpace: cs, components: [0.20, 0.50, 0.97, 1.0])!
        if let baseGrad = CGGradient(colorsSpace: cs, colors: [baseTop, baseBot] as CFArray, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(
                baseGrad,
                start: pt(90, 26),
                end: pt(90, 154),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }

        // Rotate all color lobes together clockwise around visual center (90, 92) in top-down SVG space
        // so complementary hues (red & green) keep fixed separation and stay luminous while flowing.
        let ocx: CGFloat = 90.0
        let ocy: CGFloat = 92.0
        let cosP = cos(flowPhase)
        let sinP = sin(flowPhase)
        func orbit(_ x: CGFloat, _ y: CGFloat) -> (CGFloat, CGFloat) {
            let dx = x - ocx
            let dy = y - ocy
            return (ocx + dx * cosP - dy * sinP, ocy + dx * sinP + dy * cosP)
        }

        func drawLobe(cx: CGFloat, cy: CGFloat, r: CGFloat, stops: [(CGFloat, [CGFloat])]) {
            let colors = stops.map { CGColor(colorSpace: cs, components: $0.1)! } as CFArray
            let locations = stops.map { $0.0 }
            if let grad = CGGradient(colorsSpace: cs, colors: colors, locations: locations) {
                let center = pt(cx, cy)
                ctx.drawRadialGradient(
                    grad,
                    startCenter: center,
                    startRadius: 0,
                    endCenter: center,
                    endRadius: r * scale,
                    options: []
                )
            }
        }

        let rBoost: CGFloat = abs(flowPhase) > 0.0001 ? 1.08 : 1.0

        // 2. Left waist emerald green -> teal fade
        let gPos = orbit(54, 106)
        drawLobe(cx: gPos.0, cy: gPos.1, r: 62 * rBoost, stops: isDarkSurface ? [
            (0.00, [0.23, 0.80, 0.38, 0.98]),
            (0.42, [0.20, 0.74, 0.52, 0.68]),
            (0.76, [0.19, 0.66, 0.80, 0.22]),
            (1.00, [0.22, 0.58, 0.98, 0.00]),
        ] : [
            (0.00, [0.16, 0.74, 0.32, 0.98]),
            (0.42, [0.15, 0.68, 0.46, 0.68]),
            (0.76, [0.16, 0.60, 0.74, 0.22]),
            (1.00, [0.18, 0.52, 0.95, 0.00]),
        ])

        // 3. Lower-left golden yellow
        let yPos = orbit(76, 144)
        drawLobe(cx: yPos.0, cy: yPos.1, r: 52 * rBoost, stops: isDarkSurface ? [
            (0.00, [1.00, 0.82, 0.14, 1.00]),
            (0.40, [0.94, 0.76, 0.19, 0.82]),
            (0.74, [0.68, 0.73, 0.32, 0.30]),
            (1.00, [0.55, 0.70, 0.45, 0.00]),
        ] : [
            (0.00, [0.96, 0.74, 0.08, 1.00]),
            (0.40, [0.90, 0.68, 0.13, 0.82]),
            (0.74, [0.64, 0.66, 0.26, 0.30]),
            (1.00, [0.50, 0.64, 0.40, 0.00]),
        ])

        // 4. Lower-right coral red-orange
        let rPos = orbit(118, 132)
        drawLobe(cx: rPos.0, cy: rPos.1, r: 60 * rBoost, stops: isDarkSurface ? [
            (0.00, [0.99, 0.30, 0.24, 1.00]),
            (0.36, [0.95, 0.35, 0.31, 0.84]),
            (0.68, [0.74, 0.45, 0.62, 0.34]),
            (1.00, [0.32, 0.52, 0.98, 0.00]),
        ] : [
            (0.00, [0.95, 0.24, 0.19, 1.00]),
            (0.36, [0.90, 0.30, 0.26, 0.84]),
            (0.68, [0.68, 0.40, 0.58, 0.34]),
            (1.00, [0.26, 0.46, 0.94, 0.00]),
        ])

        // 5. Warm orange apex bridge at the inverted arch tip
        let oPos = orbit(96, 151)
        drawLobe(cx: oPos.0, cy: oPos.1, r: 32 * rBoost, stops: [
            (0.00, [0.99, 0.54, 0.16, 0.92]),
            (0.55, [0.96, 0.48, 0.22, 0.36]),
            (1.00, [0.96, 0.48, 0.22, 0.00]),
        ])

        // 6. Luminous sky-cyan wave sweeping opposite the warm apex
        let cPos = orbit(90, 34)
        drawLobe(cx: cPos.0, cy: cPos.1, r: 54 * rBoost, stops: [
            (0.00, [0.38, 0.72, 1.00, 0.65]),
            (0.55, [0.28, 0.60, 1.00, 0.25]),
            (1.00, [0.24, 0.56, 1.00, 0.00]),
        ])

        if needsFadeLayer {
            ctx.endTransparencyLayer()
        }

        ctx.restoreGState()
    }
}

struct BrandMarkView: View {
    var size: CGFloat = 16
    var isFlowing: Bool = false
    var monochromeWhenIdle: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @LocalState private var flowStartedAt: Date? = nil
    @LocalState private var settlingFromPhase: CGFloat? = nil
    @LocalState private var settlingStartedAt: Date? = nil
    @LocalState private var colorMixFrom: CGFloat = 0
    @LocalState private var colorMixTarget: CGFloat = 0
    @LocalState private var colorMixChangedAt: Date? = nil

    private static let fullCycleSeconds: TimeInterval = 1.45
    private static let settleAngularSpeed: CGFloat = (.pi * 2.0) / 0.85
    private static let fadeInSeconds: TimeInterval = 0.22
    private static let fadeOutSeconds: TimeInterval = 0.35

    private var shouldRunTimeline: Bool {
        !reduceMotion && (isFlowing || settlingFromPhase != nil || (monochromeWhenIdle && colorMixChangedAt != nil))
    }

    var body: some View {
        Group {
            if shouldRunTimeline {
                TimelineView(.animation) { timeline in
                    let phase = currentFlowPhase(at: timeline.date)
                    let mix = currentColorMix(at: timeline.date)
                    brandCanvas(phase: phase, colorMix: mix)
                        .onChange(of: timeline.date) { _, now in
                            finishSettlingIfComplete(at: now)
                        }
                }
            } else {
                let staticMix: CGFloat = monochromeWhenIdle ? (isFlowing ? 1.0 : 0.0) : 1.0
                brandCanvas(phase: 0, colorMix: staticMix)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .onAppear {
            if isFlowing && !reduceMotion && flowStartedAt == nil {
                flowStartedAt = Date()
            }
            if monochromeWhenIdle {
                let initial: CGFloat = isFlowing ? 1.0 : 0.0
                colorMixFrom = initial
                colorMixTarget = initial
                colorMixChangedAt = nil
            }
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced {
                flowStartedAt = nil
                settlingFromPhase = nil
                settlingStartedAt = nil
                colorMixChangedAt = nil
                colorMixFrom = isFlowing ? 1.0 : 0.0
                colorMixTarget = colorMixFrom
            } else if isFlowing && flowStartedAt == nil {
                flowStartedAt = Date()
            }
        }
        .onChange(of: isFlowing) { _, active in
            let now = Date()
            if monochromeWhenIdle {
                let cur = currentColorMix(at: now)
                colorMixFrom = cur
                colorMixTarget = active ? 1.0 : 0.0
                colorMixChangedAt = reduceMotion ? nil : now
            }
            guard !reduceMotion else {
                flowStartedAt = nil
                settlingFromPhase = nil
                settlingStartedAt = nil
                return
            }
            if active {
                if let settled = settlingFromPhase, let settleStart = settlingStartedAt {
                    let current = settlingPhase(from: settled, startedAt: settleStart, now: now)
                        .truncatingRemainder(dividingBy: .pi * 2.0)
                    flowStartedAt = now.addingTimeInterval(-Double(current / (.pi * 2.0)) * Self.fullCycleSeconds)
                } else if flowStartedAt == nil {
                    flowStartedAt = now
                }
                settlingFromPhase = nil
                settlingStartedAt = nil
            } else if let start = flowStartedAt {
                let raw = CGFloat(now.timeIntervalSince(start) / Self.fullCycleSeconds) * (.pi * 2.0)
                let wrapped = raw.truncatingRemainder(dividingBy: .pi * 2.0)
                flowStartedAt = nil
                if monochromeWhenIdle {
                    // Keep flowing gently while fading back to monochrome.
                    settlingFromPhase = wrapped
                    settlingStartedAt = now
                } else if wrapped > 0.08 && wrapped < (.pi * 2.0 - 0.08) {
                    settlingFromPhase = wrapped
                    settlingStartedAt = now
                } else {
                    settlingFromPhase = nil
                    settlingStartedAt = nil
                }
            }
        }
    }

    private func brandCanvas(phase: CGFloat, colorMix: CGFloat) -> some View {
        Canvas { context, canvasSize in
            let rect = CGRect(origin: .zero, size: canvasSize)
            context.withCGContext { cgContext in
                AntigravityMarkRenderer.draw(
                    in: cgContext,
                    rect: rect,
                    flowPhase: phase,
                    colorMix: colorMix,
                    isDarkSurface: true,
                    isFlippedCoordinates: true
                )
            }
        }
    }

    private func currentColorMix(at now: Date) -> CGFloat {
        guard monochromeWhenIdle else { return 1.0 }
        guard let changedAt = colorMixChangedAt else { return colorMixTarget }
        let duration = colorMixTarget > colorMixFrom ? Self.fadeInSeconds : Self.fadeOutSeconds
        let t = min(1.0, max(0.0, now.timeIntervalSince(changedAt) / duration))
        return colorMixFrom + (colorMixTarget - colorMixFrom) * CGFloat(t)
    }

    private func settlingPhase(from startPhase: CGFloat, startedAt: Date, now: Date) -> CGFloat {
        let elapsed = max(0, now.timeIntervalSince(startedAt))
        let advanced = startPhase + CGFloat(elapsed) * Self.settleAngularSpeed
        return monochromeWhenIdle
            ? advanced.truncatingRemainder(dividingBy: .pi * 2.0)
            : min(.pi * 2.0, advanced)
    }

    private func currentFlowPhase(at now: Date) -> CGFloat {
        if isFlowing, let start = flowStartedAt {
            let elapsed = max(0, now.timeIntervalSince(start))
            return CGFloat((elapsed / Self.fullCycleSeconds).truncatingRemainder(dividingBy: 1.0)) * (.pi * 2.0)
        }
        if let startPhase = settlingFromPhase, let settleStart = settlingStartedAt {
            let p = settlingPhase(from: startPhase, startedAt: settleStart, now: now)
            return (!monochromeWhenIdle && p >= (.pi * 2.0 - 0.001)) ? 0 : p
        }
        return 0
    }

    private func finishSettlingIfComplete(at now: Date) {
        if monochromeWhenIdle, let changedAt = colorMixChangedAt {
            let duration = colorMixTarget > colorMixFrom ? Self.fadeInSeconds : Self.fadeOutSeconds
            if now.timeIntervalSince(changedAt) >= duration {
                colorMixFrom = colorMixTarget
                colorMixChangedAt = nil
                if !isFlowing && colorMixTarget <= 0.001 {
                    settlingFromPhase = nil
                    settlingStartedAt = nil
                }
            }
            return
        }
        guard !isFlowing, let startPhase = settlingFromPhase, let settleStart = settlingStartedAt else { return }
        if settlingPhase(from: startPhase, startedAt: settleStart, now: now) >= (.pi * 2.0 - 0.001) {
            settlingFromPhase = nil
            settlingStartedAt = nil
        }
    }
}
