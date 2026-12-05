import InfinitaryUI
import SwiftUI

/// Keyboard focus regions cycled by `F6` / `⇧F6` (`docs/keyboard.md`).
public enum FocusRegion: String, CaseIterable, Sendable, Equatable {
    case stage
    case composer
    case card
    case gate

    public func next(available: [FocusRegion] = FocusRegion.allCases) -> FocusRegion {
        guard !available.isEmpty else { return self }
        guard let idx = available.firstIndex(of: self) else { return available[0] }
        return available[(idx + 1) % available.count]
    }

    public func previous(available: [FocusRegion] = FocusRegion.allCases) -> FocusRegion {
        guard !available.isEmpty else { return self }
        guard let idx = available.firstIndex(of: self) else { return available[0] }
        return available[(idx - 1 + available.count) % available.count]
    }
}

/// Coordinates keyboard focus across shell regions and modal/card layers.
@MainActor @Observable
public final class FocusRouter {
    public var activeRegion: FocusRegion = .composer
    public var isCommandSearchOpen = false
    public var isModalOpen = false
    public var isCardFindOpen = false
    public var isCardMaximized = false
    public var isCardBodyFocused = false
    public var isOverlayOpen = false
    public var isViewerOpen = false
    public var activeCardPresent = false
    public var gateOpen = false

    public var requestMainComposerFocus: (() -> Void)?
    public var requestCardReplyFocus: (() -> Void)?
    public var requestCardBodyFocus: (() -> Void)?
    public var scrollActiveCardAction: (@MainActor (Int) -> Void)?
    public var closeCommandSearchAction: (() -> Void)?
    public var closeModalAction: (() -> Void)?
    public var closeViewerAction: (() -> Void)?
    public var saveViewerPictureAction: (() -> Void)?
    public var toggleViewerPointAtAction: (() -> Void)?
    public var closeCardFindAction: (() -> Void)?
    public var restoreMaximizedCardAction: (() -> Void)?
    public var blurCardBodyAction: (() -> Void)?
    public var closeOverlayAction: (() -> Void)?

    public init() {}

    public var availableRegions: [FocusRegion] {
        var regions: [FocusRegion] = [.stage]
        if gateOpen && !activeCardPresent {
            regions.append(.gate)
        }
        if activeCardPresent {
            regions.append(.card)
        }
        if !gateOpen {
            regions.append(.composer)
        }
        return regions
    }

    public func setActiveCardPresent(_ present: Bool) {
        activeCardPresent = present
        if !present && activeRegion == .card {
            activeRegion = gateOpen ? .gate : .composer
        }
    }

    public func setGateOpen(_ open: Bool) {
        gateOpen = open
        if open && !activeCardPresent && activeRegion == .composer {
            activeRegion = .gate
        } else if open && activeRegion == .composer {
            activeRegion = activeCardPresent ? .card : .gate
        } else if !open && activeRegion == .gate {
            activeRegion = activeCardPresent ? .card : .composer
        }
    }

    public func cycleNext() {
        let next = activeRegion.next(available: availableRegions)
        activateRegion(next)
    }

    public func cyclePrevious() {
        let prev = activeRegion.previous(available: availableRegions)
        activateRegion(prev)
    }

    public func activateRegion(_ region: FocusRegion) {
        activeRegion = region
        switch region {
        case .composer:
            requestMainComposerFocus?()
        case .card:
            requestCardBodyFocus?()
        case .stage, .gate:
            break
        }
    }
}

/// Draws the custom `--focus-ring` (`1pt line2` + `24pt` `-6pt` `accentGlow`) and disables macOS's default blue focus ring.
public struct InfinitaryFocusRingModifier: ViewModifier {
    public let focused: Bool
    public let cornerRadius: CGFloat
    public let inset: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.phoneColorTheme) private var phoneColorTheme

    public init(focused: Bool, cornerRadius: CGFloat = DesignTokens.controlRadius, inset: Bool = false) {
        self.focused = focused
        self.cornerRadius = cornerRadius
        self.inset = inset
    }

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let glow = DesignTokens.accentGlow(colorScheme: colorScheme, theme: phoneColorTheme)
        content
            .focusEffectDisabled()
            .overlay {
                if focused {
                    shape
                        .strokeBorder(PhoneTheme.lineStrong, lineWidth: 1)
                        .padding(inset ? 1 : 0)
                        .shadow(color: glow, radius: 12, x: 0, y: 0)
                        .allowsHitTesting(false)
                }
            }
    }
}

extension View {
    public func infinitaryFocusRing(
        focused: Bool,
        cornerRadius: CGFloat = DesignTokens.controlRadius,
        inset: Bool = false
    ) -> some View {
        modifier(InfinitaryFocusRingModifier(focused: focused, cornerRadius: cornerRadius, inset: inset))
    }
}
