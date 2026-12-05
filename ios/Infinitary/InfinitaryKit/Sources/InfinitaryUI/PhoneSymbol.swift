import CoreGraphics
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// The approved phone preview's Lucide outlines, drawn once as native template images.
/// System bars supply their own tint, size and accessibility treatment.
public enum PhoneSymbol: CaseIterable, Sendable {
    case cards, activity, tasks, computer, scan, settings
    /// INF-1312: the welcome screen's ways in, a row's chevron and the key box's copy mark.
    case link, at, chevron, copy
    /// INF-3746: Point at's outline pointer, the Mac's own (`AnnotationControls.tsx`).
    case pointer
    /// INF-5265: Your computer's Add another computer, Lucide's plus.
    case plus

    @MainActor public var image: Image { Image(phoneImage: Self.images[self]!) }

    /// A row's chevron points the way a line reads, so it turns over in a right-to-left language (the phone's
    /// languages, piece 4); the other outlines are pictures, the same either way.
    @MainActor public static var rowChevron: some View { chevron.image.flipsForRightToLeftLayoutDirection(true) }

    @MainActor private static let images: [PhoneSymbol: PhonePlatformImage] = Dictionary(uniqueKeysWithValues: allCases.map { symbol in
        #if canImport(UIKit)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).image { renderer in
            draw(symbol, into: renderer.cgContext, stroke: UIColor.label.cgColor)
        }.withRenderingMode(.alwaysTemplate)
        #elseif canImport(AppKit)
        let image = NSImage(size: NSSize(width: 24, height: 24), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            draw(symbol, into: context, stroke: NSColor.labelColor.cgColor)
            return true
        }
        image.isTemplate = true
        #endif
        return (symbol, image)
    })

    private static func draw(_ symbol: PhoneSymbol, into context: CGContext, stroke: CGColor) {
        context.setStrokeColor(stroke)
        context.setLineWidth(1.5)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        func line(_ points: [CGPoint]) {
            guard let first = points.first else { return }
            context.move(to: first)
            for point in points.dropFirst() { context.addLine(to: point) }
            context.strokePath()
        }
        func points(_ values: [(CGFloat, CGFloat)]) { line(values.map { CGPoint(x: $0.0, y: $0.1) }) }
        switch symbol {
        case .cards, .copy:
            let path = CGMutablePath()
            path.addRoundedRect(in: CGRect(x: 8, y: 8, width: 14, height: 14), cornerWidth: 2, cornerHeight: 2)
            context.addPath(path)
            context.strokePath()
            points([(4, 16), (4, 4), (18, 4)])
        case .activity: points([(2, 12), (6, 12), (9, 3), (15, 21), (18, 12), (22, 12)])
        case .tasks:
            points([(3, 7), (5, 9), (9, 5)]); points([(3, 17), (5, 19), (9, 15)])
            for y: CGFloat in [6, 12, 18] { points([(13, y), (21, y)]) }
        case .computer:
            let path = CGMutablePath()
            path.addRoundedRect(in: CGRect(x: 4, y: 5, width: 16, height: 11), cornerWidth: 2, cornerHeight: 2)
            context.addPath(path)
            context.strokePath(); points([(4, 16), (2, 20), (22, 20), (20, 16)])
        case .scan:
            points([(3, 7), (3, 3), (7, 3)]); points([(17, 3), (21, 3), (21, 7)])
            points([(21, 17), (21, 21), (17, 21)]); points([(7, 21), (3, 21), (3, 17)])
            points([(7, 12), (17, 12)])
        case .link:
            // Lucide's link-2: two open ends of a chain and the bar between them.
            let left = CGMutablePath()
            left.move(to: CGPoint(x: 9, y: 17)); left.addLine(to: CGPoint(x: 7, y: 17))
            left.addArc(center: CGPoint(x: 7, y: 12), radius: 5, startAngle: .pi / 2, endAngle: 3 * .pi / 2, clockwise: false)
            left.addLine(to: CGPoint(x: 9, y: 7))
            let right = CGMutablePath()
            right.move(to: CGPoint(x: 15, y: 7)); right.addLine(to: CGPoint(x: 17, y: 7))
            right.addArc(center: CGPoint(x: 17, y: 12), radius: 5, startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: false)
            right.addLine(to: CGPoint(x: 15, y: 17))
            context.addPath(left); context.addPath(right); context.strokePath()
            points([(8, 12), (16, 12)])
        case .at:
            // Lucide's at-sign: a ring, and the stroke that leaves it to curl round it.
            context.addEllipse(in: CGRect(x: 8, y: 8, width: 8, height: 8)); context.strokePath()
            let tail = CGMutablePath()
            tail.move(to: CGPoint(x: 16, y: 8)); tail.addLine(to: CGPoint(x: 16, y: 13))
            tail.addArc(center: CGPoint(x: 19, y: 13), radius: 3, startAngle: .pi, endAngle: 0, clockwise: true)
            tail.addLine(to: CGPoint(x: 22, y: 12))
            tail.addArc(center: CGPoint(x: 12, y: 12), radius: 10, startAngle: 0, endAngle: atan2(8, 6), clockwise: true)
            context.addPath(tail); context.strokePath()
        case .chevron: points([(9, 6), (15, 12), (9, 18)])
        case .plus: points([(5, 12), (19, 12)]); points([(12, 5), (12, 19)])
        case .pointer: points([(4, 4), (11.07, 21), (13.58, 13.61), (21, 11.07), (4, 4)])
        case .settings:
            // Lucide's settings: a six-toothed wheel whose every corner is rounded at radius 2, around a hub.
            context.addEllipse(in: CGRect(x: 9, y: 9, width: 6, height: 6)); context.strokePath()
            let corners: [(CGFloat, CGFloat)] = [
                (9.78, 2), (9.78, 5.33), (7.35, 6.74), (4.47, 5.08), (2.25, 8.92), (5.12, 10.59), (5.13, 13.41), (2.25, 15.08),
                (4.47, 18.92), (7.35, 17.26), (9.78, 18.67), (9.78, 22), (14.22, 22), (14.22, 18.67), (16.65, 17.26), (19.53, 18.92),
                (21.75, 15.07), (18.87, 13.41), (18.87, 10.59), (21.75, 8.92), (19.53, 5.08), (16.65, 6.74), (14.22, 5.33), (14.22, 2),
            ]
            context.move(to: CGPoint(x: 12, y: 2))
            for (index, corner) in corners.enumerated() {
                let next = corners[(index + 1) % corners.count]
                context.addArc(tangent1End: CGPoint(x: corner.0, y: corner.1), tangent2End: CGPoint(x: next.0, y: next.1), radius: 2)
            }
            context.closePath(); context.strokePath()
        }
    }
}
