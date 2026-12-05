import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// The captain's Approve and build (INF-4713, direction A): a card's and a panel's words follow the device's Text Size,
/// as Infinitary's own words already do (docs/ios.md, "Text size"). Their pages draw every Mac size times one factor,
/// the device's body size over the Mac's card body, so a card's body reads at the phone's own 17 points at iOS's default.
/// It grows to iOS's largest standard size and holds there at the accessibility sizes.
public enum PhoneTextSize {
    /// The Mac's card body in points, which a card's and a panel's whole type scale is drawn against.
    public static let macBody: CGFloat = 14

    #if canImport(UIKit)
    /// The factor a card or panel draws at under `category`: the body's size there, held at the largest standard size.
    public static func scale(for category: UIContentSizeCategory) -> Double {
        let held: UIContentSizeCategory = category.isAccessibilityCategory ? .extraExtraExtraLarge : category
        let traits = UITraitCollection(preferredContentSizeCategory: held)
        return Double(UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits).pointSize / macBody)
    }

    public static func scale(for size: DynamicTypeSize) -> Double { scale(for: UIContentSizeCategory(size)) }
    #else
    public static func scale(for size: DynamicTypeSize) -> Double {
        switch size {
        case .xSmall: 11.0 / 14.0
        case .small: 12.0 / 14.0
        case .medium: 13.0 / 14.0
        case .large: 1.0
        case .xLarge: 15.0 / 14.0
        case .xxLarge: 17.0 / 14.0
        case .xxxLarge, .accessibility1, .accessibility2, .accessibility3, .accessibility4, .accessibility5: 19.0 / 14.0
        @unknown default: 1.0
        }
    }
    #endif
}
