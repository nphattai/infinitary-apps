import AppKit
import InfinitaryKit
import InfinitaryUI
import SwiftUI

/// Desktop-scale design tokens aligning `.claude/skills/infinitary-design/tokens/*` with `InfinitaryUI` (`PhoneTheme`, `PhoneFont`).
public enum DesignTokens {
    // MARK: - Spacing & Radii
    public static let space1: CGFloat = 4
    public static let space2: CGFloat = PhoneTheme.space2      // 8
    public static let space3: CGFloat = PhoneTheme.space3      // 12
    public static let space4: CGFloat = PhoneTheme.space4      // 16
    public static let space5: CGFloat = PhoneTheme.space5      // 24
    public static let space6: CGFloat = 32
    public static let space8: CGFloat = 64
    public static let space9: CGFloat = 96

    public static let controlRadius: CGFloat = PhoneTheme.controlRadius // 10
    public static let cardRadius: CGFloat = PhoneTheme.cardRadius       // 16
    public static let pillRadius: CGFloat = 999

    // MARK: - Prompt & Stage Geometry
    public static let promptHeight: CGFloat = 52
    public static let promptRadius: CGFloat = 26
    public static let promptFloor: CGFloat = 96
    public static let promptFloorShort: CGFloat = 12
    public static let stageLift: CGFloat = 60
    public static let mateFrame: CGFloat = 300
    public static let promptRailMargin: CGFloat = 32
    public static let promptMinWidth: CGFloat = 328
    public static let promptColumnWidth: CGFloat = PhoneColumn.width // 560

    // MARK: - Window & Material
    public static let defaultWindowSize = CGSize(width: 1280, height: 864)
    public static let minWindowSize = CGSize(width: 640, height: 520)
    public static let overlayMinWidth: CGFloat = PhoneColumn.width + 2 * PhoneTheme.space5 // 608
    public static let overlayTrailingInset: CGFloat = 24
    public static let washDefault: Double = 0.40
    public static let washSettingsFloor: Double = 0.65

    // MARK: - Durations & Motion
    public static let durFast: Double = 0.14
    public static let durMedium: Double = 0.24
    public static let durSlow: Double = 0.70

    // MARK: - Typography
    public static let displayGreeting = Font.custom("SpaceGrotesk-Light", size: 44, relativeTo: .largeTitle).weight(.light)
    public static let body = PhoneFont.body
    public static let title = PhoneFont.title
    public static let headline = PhoneFont.headline
    public static let callout = PhoneFont.callout
    public static let subheadline = PhoneFont.subheadline
    public static let mono = PhoneFont.mono
    public static let caption = PhoneFont.caption
    public static let label = PhoneFont.label
    public static let micro = PhoneFont.micro

    // MARK: - Palette Resolution
    public static func palette(for look: PhoneLook, systemIsDark: Bool) -> PhonePalette {
        let dark: Bool = switch look.themeStyle {
        case .unspecified: systemIsDark
        case .dark: true
        case .light: false
        }
        return PhoneTheme.palette(theme: look.traitValue, dark: dark)
    }

    @MainActor
    public static func systemIsDark(appearance: NSAppearance? = NSApp?.effectiveAppearance) -> Bool {
        let match = appearance?.bestMatch(from: [.darkAqua, .aqua])
        return match != .aqua
    }

    public static func accentGlow(colorScheme: ColorScheme, theme: String?) -> Color {
        let palette = PhoneTheme.palette(theme: theme, dark: colorScheme == .dark)
        let opacity: Double = colorScheme == .dark ? 0.35 : 0.25
        return Color(nsColor: palette.accent).opacity(opacity)
    }
}
