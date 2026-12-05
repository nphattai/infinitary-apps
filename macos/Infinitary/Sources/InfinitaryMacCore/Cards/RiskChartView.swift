import InfinitaryKit
import InfinitaryUI
import SwiftUI

/// Pure geometry for the 7-axis risk radar chart (`src/renderer/src/design/cards/riskRadar.ts`).
public struct RiskRadarGeometry: Equatable, Sendable {
    public struct Axis: Equatable, Sendable, Identifiable {
        public enum Anchor: String, Sendable, Equatable {
            case start
            case middle
            case end
        }

        public let id: String
        public let label: String
        public let angle: Double
        public let labelPoint: CGPoint
        public let anchor: Anchor

        public init(id: String, label: String, angle: Double, labelPoint: CGPoint, anchor: Anchor) {
            self.id = id
            self.label = label
            self.angle = angle
            self.labelPoint = labelPoint
            self.anchor = anchor
        }
    }

    public static let defaultHeight: CGFloat = 128
    public static let gap: CGFloat = 16
    public static let ringInset: CGFloat = 24
    public static let labelGap: CGFloat = 11
    public static let labelChar: CGFloat = 6.6
    public static let below: CGFloat = 8
    public static let middle: CGFloat = 4
    public static let oneLineHeadlineToBody: CGFloat = 23 + 12 + 4

    public let width: CGFloat
    public let height: CGFloat
    public let cx: CGFloat
    public let cy: CGFloat
    public let radius: CGFloat
    public let axes: [Axis]

    public var bodyInset: CGSize {
        CGSize(width: width + Self.gap, height: max(0, height - Self.oneLineHeadlineToBody))
    }

    public static func bodyInset(for measuredSize: CGSize) -> CGSize {
        CGSize(
            width: measuredSize.width + gap,
            height: max(0, measuredSize.height - oneLineHeadlineToBody)
        )
    }

    public static func radarPoint(cx: CGFloat, cy: CGFloat, radius: CGFloat, angle: Double) -> CGPoint {
        let radians = (angle - 90.0) * .pi / 180.0
        let x = ((Double(cx) + Double(radius) * cos(radians)) * 10.0).rounded() / 10.0
        let y = ((Double(cy) + Double(radius) * sin(radians)) * 10.0).rounded() / 10.0
        return CGPoint(x: x, y: y)
    }

    public static func riskStep(level: String?) -> Int {
        switch level {
        case "low": 1
        case "medium": 2
        case "high": 3
        default: 1
        }
    }

    public static func riskTone(level: String?) -> String {
        switch level {
        case "low": "ok"
        case "medium": "warn"
        case "high": "danger"
        default: "ok"
        }
    }

    public static func compute(
        dimensions: [PhoneCardCopy.Dimension] = PhoneCardCopy.riskDimensions,
        height: CGFloat = RiskRadarGeometry.defaultHeight
    ) -> RiskRadarGeometry {
        let radius = height / 2 - ringInset
        let count = max(1, dimensions.count)
        var left = radius + 6
        var right = radius + 6

        struct Bearing {
            let dim: PhoneCardCopy.Dimension
            let angle: Double
            let cosVal: Double
            let sinVal: Double
        }

        let bearings: [Bearing] = dimensions.enumerated().map { index, dim in
            let angle = Double(index) * 360.0 / Double(count)
            let radians = (angle - 90.0) * .pi / 180.0
            let cosVal = cos(radians)
            let sinVal = sin(radians)
            let x = (Double(radius + labelGap)) * cosVal
            let labelWidth = Double(dim.label.count) * Double(labelChar)
            if cosVal > 0.2 {
                right = max(right, CGFloat(x + labelWidth))
            } else if cosVal < -0.2 {
                left = max(left, CGFloat(-x + labelWidth))
            } else {
                left = max(left, CGFloat(labelWidth / 2))
                right = max(right, CGFloat(labelWidth / 2))
            }
            return Bearing(dim: dim, angle: angle, cosVal: cosVal, sinVal: sinVal)
        }

        let cx = ceil(left + 2)
        let cy = height / 2
        let width = ceil(left + right + 4)

        let axes: [Axis] = bearings.map { item in
            let pt = radarPoint(cx: cx, cy: cy, radius: radius + labelGap, angle: item.angle)
            let anchor: Axis.Anchor = item.cosVal > 0.2 ? .start : item.cosVal < -0.2 ? .end : .middle
            let drop: CGFloat = item.sinVal > 0.2 ? below : item.sinVal < -0.2 ? 0 : middle
            let roundedY = ((Double(pt.y + drop)) * 10.0).rounded() / 10.0
            return Axis(
                id: item.dim.id,
                label: item.dim.label,
                angle: item.angle,
                labelPoint: CGPoint(x: pt.x, y: roundedY),
                anchor: anchor
            )
        }

        return RiskRadarGeometry(width: width, height: height, cx: cx, cy: cy, radius: radius, axes: axes)
    }
}

/// Interactive 7-axis risk radar chart rendered at the top-right of merge cards (`RiskChart.tsx`).
public struct RiskChartView: View {
    public let declared: PhoneJSON
    public var scrollDismissToken: Int = 0
    public var onDotFocused: (@MainActor () -> Void)? = nil
    public var onSizeChange: (@MainActor (CGSize) -> Void)? = nil

    @State private var hoveredAxis: String?
    @FocusState private var focusedAxis: String?
    @State private var returningFromFocus = false

    private static let dotRadius: CGFloat = 4
    private static let dotLitRadius: CGFloat = 6
    private static let hitSize: CGFloat = 20
    private static let tooltipWidth: CGFloat = 236
    private static let tooltipGap: CGFloat = 10

    public init(
        declared: PhoneJSON,
        scrollDismissToken: Int = 0,
        initialHoveredAxis: String? = nil,
        onDotFocused: (@MainActor () -> Void)? = nil,
        onSizeChange: (@MainActor (CGSize) -> Void)? = nil
    ) {
        self.declared = declared
        self.scrollDismissToken = scrollDismissToken
        _hoveredAxis = State(initialValue: initialHoveredAxis)
        self.onDotFocused = onDotFocused
        self.onSizeChange = onSizeChange
    }

    private var activeAxis: String? {
        focusedAxis ?? hoveredAxis
    }

    public var body: some View {
        let dimensions = PhoneCardCopy.riskDimensions
        let geometry = RiskRadarGeometry.compute(dimensions: dimensions)
        let points: [(axis: RiskRadarGeometry.Axis, level: String?, point: CGPoint, dim: PhoneCardCopy.Dimension)] =
            zip(geometry.axes, dimensions).map { axis, dim in
                let level = declared[axis.id]["level"].text
                let step = RiskRadarGeometry.riskStep(level: level)
                let pt = RiskRadarGeometry.radarPoint(
                    cx: geometry.cx,
                    cy: geometry.cy,
                    radius: geometry.radius * CGFloat(step) / 3.0,
                    angle: axis.angle
                )
                return (axis, level, pt, dim)
            }

        ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                // 3 concentric heptagons
                for step in 1...3 {
                    var ring = Path()
                    for (idx, axis) in geometry.axes.enumerated() {
                        let pt = RiskRadarGeometry.radarPoint(
                            cx: geometry.cx,
                            cy: geometry.cy,
                            radius: geometry.radius * CGFloat(step) / 3.0,
                            angle: axis.angle
                        )
                        if idx == 0 { ring.move(to: pt) } else { ring.addLine(to: pt) }
                    }
                    ring.closeSubpath()
                    context.stroke(ring, with: .color(PhoneTheme.line), lineWidth: 1)
                }

                // 7 radial lines
                for axis in geometry.axes {
                    let end = RiskRadarGeometry.radarPoint(
                        cx: geometry.cx,
                        cy: geometry.cy,
                        radius: geometry.radius,
                        angle: axis.angle
                    )
                    var radial = Path()
                    radial.move(to: CGPoint(x: geometry.cx, y: geometry.cy))
                    radial.addLine(to: end)
                    context.stroke(radial, with: .color(PhoneTheme.line), lineWidth: 1)
                }

                // Risk polygon
                var shape = Path()
                for (idx, item) in points.enumerated() {
                    if idx == 0 { shape.move(to: item.point) } else { shape.addLine(to: item.point) }
                }
                shape.closeSubpath()
                context.fill(shape, with: .color(PhoneTheme.accentDim))
                context.stroke(
                    shape,
                    with: .color(PhoneTheme.accent),
                    style: StrokeStyle(lineWidth: 1.25, lineJoin: .round)
                )
            }
            .frame(width: geometry.width, height: geometry.height)
            .allowsHitTesting(false)

            // Outer-ring mono label for active axis
            ForEach(geometry.axes) { axis in
                if activeAxis == axis.id {
                    let anchorPoint: UnitPoint = switch axis.anchor {
                    case .start: .bottomLeading
                    case .end: .bottomTrailing
                    case .middle: .bottom
                    }
                    Text(axis.label)
                        .font(.custom("JetBrainsMono-Regular", size: 11, relativeTo: .caption2))
                        .foregroundStyle(PhoneTheme.text)
                        .fixedSize()
                        .position(axis.labelPoint)
                        .offset(
                            x: axis.anchor == .start ? 0 : axis.anchor == .end ? 0 : 0,
                            y: anchorPoint == .bottom ? -4 : -4
                        )
                        .allowsHitTesting(false)
                }
            }

            // 7 interactive 20x20pt dots
            ForEach(points, id: \.axis.id) { item in
                let isActive = activeAxis == item.axis.id
                let radius = isActive ? Self.dotLitRadius : Self.dotRadius
                let dotColor = PhoneRiskDots.color(item.level)
                let levelLabel = item.level.flatMap { item.dim.levels[$0] } ?? ""
                Button {
                    if focusedAxis == item.axis.id {
                        focusedAxis = nil
                    } else {
                        focusedAxis = item.axis.id
                    }
                } label: {
                    ZStack {
                        Circle()
                            .fill(dotColor)
                            .frame(width: radius * 2, height: radius * 2)
                            .overlay {
                                Circle().strokeBorder(PhoneTheme.surface, lineWidth: 1.5)
                            }
                    }
                    .frame(width: Self.hitSize, height: Self.hitSize)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .focused($focusedAxis, equals: item.axis.id)
                .onHover { inside in
                    if inside {
                        hoveredAxis = item.axis.id
                    } else if hoveredAxis == item.axis.id {
                        hoveredAxis = nil
                    }
                }
                .onKeyPress(.escape) {
                    if activeAxis != nil {
                        hoveredAxis = nil
                        focusedAxis = nil
                        return .handled
                    }
                    return .ignored
                }
                .position(item.point)
                .accessibilityLabel("\(item.dim.label): \(levelLabel)")
                .accessibilityIdentifier("risk-dot-\(item.axis.id)")
            }
        }
        .frame(width: geometry.width, height: geometry.height)
        .overlay(alignment: .topLeading) {
            if let activeID = activeAxis,
               let activePoint = points.first(where: { $0.axis.id == activeID }) {
                tooltipCard(for: activePoint)
                    .offset(
                        x: -(Self.tooltipWidth + Self.tooltipGap),
                        y: max(-8, activePoint.point.y - 28)
                    )
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { newSize in
            onSizeChange?(newSize)
        }
        .onChange(of: focusedAxis) { _, newValue in
            if newValue != nil {
                returningFromFocus = true
                onDotFocused?()
            }
        }
        .onChange(of: scrollDismissToken) { _, _ in
            if returningFromFocus {
                returningFromFocus = false
            } else {
                hoveredAxis = nil
                focusedAxis = nil
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("risk-chart")
    }

    private func tooltipCard(
        for item: (axis: RiskRadarGeometry.Axis, level: String?, point: CGPoint, dim: PhoneCardCopy.Dimension)
    ) -> some View {
        let levelText = item.level.flatMap { item.dim.levels[$0] } ?? ""
        let why = declared[item.axis.id]["why"].text ?? ""
        return VStack(alignment: .leading, spacing: DesignTokens.space2) {
            Text("\(Text(item.dim.label).fontWeight(.medium)) · \(levelText)")
                .font(DesignTokens.callout)
                .foregroundStyle(PhoneTheme.text)
            if !why.isEmpty {
                Text(why)
                    .font(DesignTokens.callout)
                    .foregroundStyle(PhoneTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, DesignTokens.space3)
        .padding(.vertical, DesignTokens.space2)
        .frame(width: Self.tooltipWidth, alignment: .leading)
        .background(PhoneTheme.raised, in: RoundedRectangle(cornerRadius: DesignTokens.controlRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: DesignTokens.controlRadius, style: .continuous)
                .strokeBorder(PhoneTheme.line)
        }
        .shadow(color: .black.opacity(0.24), radius: 12, y: 6)
        .accessibilityIdentifier("risk-tooltip-\(item.axis.id)")
    }
}
