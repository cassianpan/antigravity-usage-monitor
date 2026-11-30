import AppKit
import CoreGraphics
import Foundation

/// Renders the menu bar item with a crisp vector 4-point star (supports smooth spin animation during sync)
/// and an adaptive breathing indicator + count for running agents, supporting both dark and light menu bars.
enum MenuBarRenderer {
    private struct LayoutCacheKey: Equatable {
        let columns: [MenuBarColumnItem]
        let isDarkMenuBar: Bool
    }

    private struct MeasuredMultiColumn {
        let top: NSAttributedString
        let topSize: CGSize
        let val: NSAttributedString
        let valSize: CGSize
        let width: CGFloat
    }

    private struct CachedColumnLayout {
        let key: LayoutCacheKey
        let singleValue: (str: NSAttributedString, size: CGSize)?
        let multiColumns: [MeasuredMultiColumn]
        let multiColumnsWidth: CGFloat
    }

    @MainActor
    private static var layoutCache: CachedColumnLayout?

    @MainActor private static let singleValFont = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
    @MainActor private static let singleAgentFont = NSFont.monospacedDigitSystemFont(ofSize: 11.0, weight: .bold)
    @MainActor private static let multiTopFont = NSFont.systemFont(ofSize: 7.0, weight: .semibold)
    @MainActor private static let multiValFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
    @MainActor private static let multiAgentFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .bold)

    @MainActor
    static func render(
        columns: [MenuBarColumnItem],
        spinAngleRadians: CGFloat = 0,
        runningAgentCount: Int = 0,
        breathingPhase: CGFloat = .pi,
        isDarkMenuBar: Bool = true
    ) -> NSImage {
        let height: CGFloat = 22
        let iconSize: CGFloat = 15
        let leftPadding: CGFloat = 4
        let rightPadding: CGFloat = 4
        let showAgents = runningAgentCount > 0

        // Nonlinear breathing curve: deeper dim valley, fuller glowing peak.
        // At breathingPhase == .pi (Reduce Motion steady state), breath == 1.0.
        let rawPulse = CGFloat((1.0 - cos(Double(breathingPhase))) * 0.5)
        let breath = CGFloat(pow(Double(rawPulse), 1.35))

        let agentTextColor: NSColor = isDarkMenuBar
            ? NSColor(srgbRed: 0.557, green: 0.753, blue: 1.000, alpha: 0.74 + 0.26 * breath)
            : NSColor(srgbRed: 0.114, green: 0.306, blue: 0.847, alpha: 0.78 + 0.22 * breath)

        let cached = cachedLayout(for: columns, isDarkMenuBar: isDarkMenuBar)

        if columns.count == 1, let single = cached.singleValue {
            let valStr = single.str
            let valSize = single.size

            if showAgents {
                let agentStr = NSAttributedString(
                    string: "\(runningAgentCount)",
                    attributes: [
                        .font: singleAgentFont,
                        .foregroundColor: agentTextColor,
                    ]
                )
                let agentSize = agentStr.size()
                let starToDotGap: CGFloat = 4.0
                let dotSlotWidth: CGFloat = 9.0
                let dotToCountGap: CGFloat = 1.0
                let countToValGap: CGFloat = 9.5

                let totalWidth = ceil(
                    leftPadding + iconSize + starToDotGap + dotSlotWidth + dotToCountGap
                    + agentSize.width + countToValGap
                    + valSize.width + rightPadding
                )

                let image = NSImage(size: NSSize(width: totalWidth, height: height), flipped: false) { _ in
                    drawFourPointStar(
                        cx: leftPadding + iconSize / 2.0,
                        cy: height / 2.0,
                        radius: iconSize / 2.0,
                        angle: spinAngleRadians,
                        isDarkMenuBar: isDarkMenuBar
                    )
                    var x = leftPadding + iconSize + starToDotGap
                    drawBreathingDot(
                        cx: x + dotSlotWidth / 2.0,
                        cy: height / 2.0,
                        breath: breath,
                        isDarkMenuBar: isDarkMenuBar
                    )
                    x += dotSlotWidth + dotToCountGap
                    agentStr.draw(at: NSPoint(x: x, y: (height - agentSize.height) / 2.0))
                    x += agentSize.width + countToValGap
                    valStr.draw(at: NSPoint(x: x, y: (height - valSize.height) / 2.0))
                    return true
                }
                image.isTemplate = false
                return image
            }

            let gap: CGFloat = 5
            let totalWidth = ceil(leftPadding + iconSize + gap + valSize.width + rightPadding)
            let image = NSImage(size: NSSize(width: totalWidth, height: height), flipped: false) { _ in
                drawFourPointStar(
                    cx: leftPadding + iconSize / 2.0,
                    cy: height / 2.0,
                    radius: iconSize / 2.0,
                    angle: spinAngleRadians,
                    isDarkMenuBar: isDarkMenuBar
                )
                let valY = (height - valSize.height) / 2.0
                valStr.draw(at: NSPoint(x: leftPadding + iconSize + gap, y: valY))
                return true
            }
            image.isTemplate = false
            return image
        }

        let iconToContentGap: CGFloat = (columns.isEmpty && !showAgents) ? 0 : 7
        let colGap: CGFloat = 9

        let agentCountStr: NSAttributedString?
        let agentCountSize: CGSize
        let agentColWidth: CGFloat
        if showAgents {
            let str = NSAttributedString(
                string: "\(runningAgentCount)",
                attributes: [
                    .font: multiAgentFont,
                    .foregroundColor: agentTextColor,
                ]
            )
            let sz = str.size()
            agentCountStr = str
            agentCountSize = sz
            agentColWidth = ceil(max(11.0, sz.width))
        } else {
            agentCountStr = nil
            agentCountSize = .zero
            agentColWidth = 0
        }

        let agentToColsGap: CGFloat = (showAgents && !columns.isEmpty) ? 10.0 : 0
        let measured = cached.multiColumns
        let columnsWidth = cached.multiColumnsWidth
        let agentSectionWidth = showAgents ? (agentColWidth + agentToColsGap) : 0
        let totalWidth = max(24, ceil(leftPadding + iconSize + iconToContentGap + agentSectionWidth + columnsWidth + rightPadding))

        let image = NSImage(size: NSSize(width: totalWidth, height: height), flipped: false) { _ in
            drawFourPointStar(
                cx: leftPadding + iconSize / 2.0,
                cy: height / 2.0,
                radius: iconSize / 2.0,
                angle: spinAngleRadians,
                isDarkMenuBar: isDarkMenuBar
            )

            var x = leftPadding + iconSize + iconToContentGap

            if let agentCountStr {
                drawBreathingDot(
                    cx: x + agentColWidth / 2.0,
                    cy: 15.5,
                    breath: breath,
                    isDarkMenuBar: isDarkMenuBar
                )
                agentCountStr.draw(at: NSPoint(x: x + (agentColWidth - agentCountSize.width) / 2.0, y: 0.5))
                x += agentColWidth + agentToColsGap
            }

            for item in measured {
                let topX = x + (item.width - item.topSize.width) / 2.0
                let valX = x + (item.width - item.valSize.width) / 2.0

                item.top.draw(at: NSPoint(x: topX, y: 12.0))
                item.val.draw(at: NSPoint(x: valX, y: 0.5))

                x += item.width + colGap
            }
            return true
        }
        image.isTemplate = false
        return image
    }

    @MainActor
    private static func cachedLayout(
        for columns: [MenuBarColumnItem],
        isDarkMenuBar: Bool
    ) -> CachedColumnLayout {
        let key = LayoutCacheKey(columns: columns, isDarkMenuBar: isDarkMenuBar)
        if let existing = layoutCache, existing.key == key {
            return existing
        }

        let singleValue: (str: NSAttributedString, size: CGSize)?
        if columns.count == 1, let only = columns.first {
            let valAttrs: [NSAttributedString.Key: Any] = [
                .font: singleValFont,
                .foregroundColor: adaptedValueColor(hex: only.valueHex, isDarkMenuBar: isDarkMenuBar),
            ]
            let valStr = NSAttributedString(string: only.value, attributes: valAttrs)
            singleValue = (valStr, valStr.size())
        } else {
            singleValue = nil
        }

        let topColor: NSColor = isDarkMenuBar
            ? NSColor.white.withAlphaComponent(0.55)
            : NSColor.black.withAlphaComponent(0.62)
        let topAttrs: [NSAttributedString.Key: Any] = [
            .font: multiTopFont,
            .foregroundColor: topColor,
        ]

        let colGap: CGFloat = 9
        var measured: [MeasuredMultiColumn] = []
        measured.reserveCapacity(columns.count)
        for col in columns {
            let topStr = NSAttributedString(string: col.topLabel, attributes: topAttrs)
            let topSize = topStr.size()
            let valAttrs: [NSAttributedString.Key: Any] = [
                .font: multiValFont,
                .foregroundColor: adaptedValueColor(hex: col.valueHex, isDarkMenuBar: isDarkMenuBar),
            ]
            let valStr = NSAttributedString(string: col.value, attributes: valAttrs)
            let valSize = valStr.size()
            let w = ceil(max(topSize.width, valSize.width))
            measured.append(MeasuredMultiColumn(top: topStr, topSize: topSize, val: valStr, valSize: valSize, width: w))
        }
        let multiWidth = measured.reduce(0) { $0 + $1.width } + max(0, CGFloat(measured.count - 1)) * colGap

        let created = CachedColumnLayout(
            key: key,
            singleValue: singleValue,
            multiColumns: measured,
            multiColumnsWidth: multiWidth
        )
        layoutCache = created
        return created
    }

    private static func adaptedValueColor(hex: UInt32, isDarkMenuBar: Bool) -> NSColor {
        if isDarkMenuBar {
            return NSColor(hex: hex)
        }
        switch hex {
        case 0xECECEC:
            return NSColor(hex: 0x1A1A1A)
        case 0x9A9A9A:
            return NSColor(hex: 0x555555)
        case 0x5EC27B:
            return NSColor(hex: 0x15803D)
        case 0x9EC95A:
            return NSColor(hex: 0x4D7C0F)
        case 0xE3A24B:
            return NSColor(hex: 0xB45309)
        case 0xE57A4B:
            return NSColor(hex: 0xC2410C)
        case 0xE5584F:
            return NSColor(hex: 0xDC2626)
        case 0x4F8CFF:
            return NSColor(hex: 0x1D4ED8)
        default:
            let r = CGFloat((hex >> 16) & 0xFF) / 255.0 * 0.55
            let g = CGFloat((hex >> 8) & 0xFF) / 255.0 * 0.55
            let b = CGFloat(hex & 0xFF) / 255.0 * 0.55
            return NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
        }
    }

    private static func drawBreathingDot(cx: CGFloat, cy: CGFloat, breath: CGFloat, isDarkMenuBar: Bool) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()

        let center = CGPoint(x: cx, y: cy)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        if isDarkMenuBar {
            // 1. Soft radial gradient bloom (#4F8CFF, exact star core blue -> transparent)
            let bloomRadius = 2.4 + 2.1 * breath
            let bloomAlpha = 0.06 + 0.44 * breath
            let bloomColors = [
                CGColor(colorSpace: colorSpace, components: [0.310, 0.549, 1.000, bloomAlpha])!,
                CGColor(colorSpace: colorSpace, components: [0.310, 0.549, 1.000, 0.0])!,
            ] as CFArray
            if let grad = CGGradient(colorsSpace: colorSpace, colors: bloomColors, locations: [0.0, 1.0]) {
                ctx.drawRadialGradient(
                    grad,
                    startCenter: center,
                    startRadius: 0,
                    endCenter: center,
                    endRadius: bloomRadius,
                    options: []
                )
            }

            // 2. Subtle expanding pulse ring (#7AB8FF, exact star highlight blue)
            let ringRadius = 2.05 + 1.15 * breath
            ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [0.478, 0.722, 1.000, 0.10 + 0.34 * breath])!)
            ctx.setLineWidth(0.7)
            ctx.strokeEllipse(in: CGRect(x: cx - ringRadius, y: cy - ringRadius, width: ringRadius * 2, height: ringRadius * 2))

            // 3. High-contrast solid core interpolating from #4F8CFF (valley) to #C7E0FF (peak)
            let coreRadius = 1.90 + 0.35 * breath
            let r = 0.310 + (0.780 - 0.310) * breath
            let g = 0.549 + (0.878 - 0.549) * breath
            let b: CGFloat = 1.000
            let coreAlpha = 0.30 + 0.70 * breath
            ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [r, g, b, coreAlpha])!)
            ctx.fillEllipse(in: CGRect(x: cx - coreRadius, y: cy - coreRadius, width: coreRadius * 2, height: coreRadius * 2))
        } else {
            // Light menu bar: crisp cobalt blue indicator with high contrast even at the breath valley.
            let bloomRadius = 2.2 + 1.9 * breath
            let bloomAlpha = 0.08 + 0.30 * breath
            let bloomColors = [
                CGColor(colorSpace: colorSpace, components: [0.145, 0.388, 0.922, bloomAlpha])!,
                CGColor(colorSpace: colorSpace, components: [0.145, 0.388, 0.922, 0.0])!,
            ] as CFArray
            if let grad = CGGradient(colorsSpace: colorSpace, colors: bloomColors, locations: [0.0, 1.0]) {
                ctx.drawRadialGradient(
                    grad,
                    startCenter: center,
                    startRadius: 0,
                    endCenter: center,
                    endRadius: bloomRadius,
                    options: []
                )
            }

            let ringRadius = 2.05 + 1.10 * breath
            ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [0.114, 0.306, 0.847, 0.16 + 0.34 * breath])!)
            ctx.setLineWidth(0.75)
            ctx.strokeEllipse(in: CGRect(x: cx - ringRadius, y: cy - ringRadius, width: ringRadius * 2, height: ringRadius * 2))

            let coreRadius = 1.90 + 0.35 * breath
            let r = 0.114 + (0.231 - 0.114) * breath
            let g = 0.306 + (0.510 - 0.306) * breath
            let b = 0.847 + (0.965 - 0.847) * breath
            let coreAlpha = 0.55 + 0.45 * breath
            ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [r, g, b, coreAlpha])!)
            ctx.fillEllipse(in: CGRect(x: cx - coreRadius, y: cy - coreRadius, width: coreRadius * 2, height: coreRadius * 2))
        }

        ctx.restoreGState()
    }

    private static func drawFourPointStar(
        cx: CGFloat,
        cy: CGFloat,
        radius r: CGFloat,
        angle: CGFloat,
        isDarkMenuBar: Bool
    ) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.translateBy(x: cx, y: cy)
        // Base 30-degree clockwise tilt + optional sync spin angle
        let baseTilt: CGFloat = 30.0 * .pi / 180.0
        ctx.rotate(by: -(baseTilt + angle))

        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: r))
        path.addQuadCurve(to: CGPoint(x: r, y: 0), control: CGPoint(x: r * 0.14, y: r * 0.14))
        path.addQuadCurve(to: CGPoint(x: 0, y: -r), control: CGPoint(x: r * 0.14, y: -r * 0.14))
        path.addQuadCurve(to: CGPoint(x: -r, y: 0), control: CGPoint(x: -r * 0.14, y: -r * 0.14))
        path.addQuadCurve(to: CGPoint(x: 0, y: r), control: CGPoint(x: -r * 0.14, y: r * 0.14))
        path.closeSubpath()

        ctx.addPath(path)
        ctx.clip()

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let colors: CFArray = isDarkMenuBar
            ? ([
                CGColor(srgbRed: 0.48, green: 0.72, blue: 1.0, alpha: 1.0),
                CGColor(srgbRed: 0.31, green: 0.55, blue: 1.0, alpha: 1.0),
                CGColor(srgbRed: 0.45, green: 0.38, blue: 0.98, alpha: 1.0),
            ] as CFArray)
            : ([
                CGColor(srgbRed: 0.23, green: 0.51, blue: 0.96, alpha: 1.0),
                CGColor(srgbRed: 0.15, green: 0.39, blue: 0.92, alpha: 1.0),
                CGColor(srgbRed: 0.31, green: 0.27, blue: 0.90, alpha: 1.0),
            ] as CFArray)
        if let grad = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 0.55, 1.0]) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: -r, y: r),
                end: CGPoint(x: r, y: -r),
                options: []
            )
        }
        ctx.restoreGState()
    }
}
