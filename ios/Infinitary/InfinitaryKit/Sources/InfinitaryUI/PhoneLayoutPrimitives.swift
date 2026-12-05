import SwiftUI

/// INF-589 item 15: one reading column, centred, holds the card, its pager, the message box, Tasks and Activity on any width.
public enum PhoneColumn {
    /// The column with its gutters: the card stage's own 560 points.
    public static let width: CGFloat = 560
    /// What fills the column inside its gutters: the card itself, and the message box and notice that line up with it.
    public static let inside: CGFloat = width - 2 * PhoneTheme.space4
}

extension View {
    /// A sheet floats over the app, so on iOS 26 it is the system's glass sheet with no backdrop of its own.
    /// Earlier systems draw it on the panel color with a hairline at its edge, as the Mac draws an aside.
    public func phoneSheetSurface() -> some View { modifier(PhoneSheetSurface()) }
}

private struct PhoneSheetSurface: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 26, *) { content } else {
            content.presentationBackground {
                PhoneTheme.panel.overlay { ContainerRelativeShape().strokeBorder(PhoneTheme.line) }
            }
        }
        #else
        content
        #endif
    }
}

/// INF-944 item 5, the captain's pick on INF-945: a card's choices in the Mac's row.
/// INF-1312: every button of the phone's own screens takes this shape too; none fills the width.
/// Rounded rectangles at the Mac's size, the default filled with the accent, a danger choice in a red outline,
/// the rest in a hairline outline. Each is drawn about 37 points tall inside a 44-point touch area.
public struct PhoneChoiceStyle: ButtonStyle {
    /// INF-1524: `muted` is the Mac's default choice while a required question waits, drawn quiet until it is answered.
    /// INF-5448's plan: every choice is drawn `muted` while the card's reply types.
    public enum Kind: Sendable { case primary, secondary, danger, muted }
    public let kind: Kind
    /// INF-1524: on a past card, the choice that was made keeps full contrast with an accent edge, as on the Mac.
    public var chosen = false
    @Environment(\.isEnabled) private var enabled

    public init(_ kind: Kind, chosen: Bool = false) { self.kind = kind; self.chosen = chosen }
    public init(primary: Bool, danger: Bool = false) { kind = primary ? .primary : danger ? .danger : .secondary }

    public func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: PhoneTheme.controlRadius, style: .continuous)
        configuration.label
            .font(PhoneFont.callout)
            .foregroundStyle(kind == .primary ? PhoneTheme.onAccent : kind == .danger ? PhoneTheme.danger : kind == .muted ? PhoneTheme.muted : PhoneTheme.text)
            .padding(.horizontal, PhoneTheme.space4).padding(.vertical, PhoneTheme.space2)
            .frame(minHeight: PhoneChoiceRow.drawnHeight)
            .background { if kind == .primary { shape.fill(PhoneTheme.accent) } }
            .overlay {
                if chosen { shape.strokeBorder(PhoneTheme.accent, lineWidth: 1.5) }
                else if kind != .primary { shape.strokeBorder(kind == .danger ? PhoneTheme.danger : PhoneTheme.line) }
            }
            .opacity(chosen ? 1 : !enabled ? 0.5 : configuration.isPressed ? 0.7 : 1)
            .padding(.vertical, (44 - PhoneChoiceRow.drawnHeight) / 2)
            .contentShape(Rectangle())
    }
}

/// The Mac's footer row: choices keep their own width, sit at the trailing edge and wrap onto another line
/// when they do not fit, the default last. An optional leading fact (the answered count) starts the first line.
public struct PhoneChoiceRow: Layout {
    /// The Mac's button height; the touch area around it stays 44 points.
    public static let drawnHeight: CGFloat = 37
    /// Subviews marked with this key start the first line at the leading edge.
    public struct Leading: LayoutValueKey { public static let defaultValue = false }
    private let gap = PhoneTheme.space2
    /// Each choice carries its own vertical touch padding, so lines sit closer to keep the Mac's drawn gap.
    private var lineGap: CGFloat { max(0, gap - (44 - Self.drawnHeight)) }

    public init() {}

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lines = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = proposal.width ?? lines.map(\.width).max() ?? 0
        return CGSize(width: width, height: lines.reduce(0) { $0 + $1.height } + lineGap * CGFloat(max(0, lines.count - 1)))
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.maxX - line.trailingWidth
            for index in line.items {
                let size = subviews[index].sizeThatFits(.init(width: bounds.width, height: nil))
                let leading = subviews[index][Leading.self]
                subviews[index].place(at: CGPoint(x: leading ? bounds.minX : x, y: y + (line.height - size.height) / 2),
                                      proposal: .init(width: min(size.width, bounds.width), height: size.height))
                if !leading { x += size.width + gap }
            }
            y += line.height + lineGap
        }
    }

    private struct Line { var items: [Int] = []; var width: CGFloat = 0; var trailingWidth: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Line] {
        var lines: [Line] = []
        var line = Line()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.init(width: width, height: nil))
            let leading = subviews[index][Leading.self]
            let added = line.items.isEmpty ? min(size.width, width) : size.width + gap
            if !line.items.isEmpty && line.width + added > width {
                lines.append(line); line = Line()
            }
            let step = line.items.isEmpty ? min(size.width, width) : size.width + gap
            line.items.append(index); line.width += step
            if !leading { line.trailingWidth += line.trailingWidth == 0 ? min(size.width, width) : size.width + gap }
            line.height = max(line.height, size.height)
        }
        if !line.items.isEmpty { lines.append(line) }
        return lines
    }
}

/// The card head's first line: its chips from the leading edge, wrapping onto another line where they do not fit,
/// each centred on its line.
public struct PhoneFlowRow: Layout {
    public var spacing: CGFloat

    public init(spacing: CGFloat) { self.spacing = spacing }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lines = arrange(width: proposal.width ?? .infinity, subviews)
        let width = lines.map(\.width).max() ?? 0
        let height = lines.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, lines.count - 1))
        return CGSize(width: width, height: height)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in arrange(width: bounds.width, subviews) {
            var x = bounds.minX
            for index in line.items {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y + (line.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += line.height + spacing
        }
    }

    private struct Line { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }
    private func arrange(width: CGFloat, _ subviews: Subviews) -> [Line] {
        var lines: [Line] = []
        var line = Line()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let next = line.items.isEmpty ? size.width : line.width + spacing + size.width
            if !line.items.isEmpty && next > width { lines.append(line); line = Line() }
            line.width = line.items.isEmpty ? size.width : line.width + spacing + size.width
            line.height = max(line.height, size.height)
            line.items.append(index)
        }
        if !line.items.isEmpty { lines.append(line) }
        return lines
    }
}
