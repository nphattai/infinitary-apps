import InfinitaryKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// The captain's Approve and build on a theme of the phone's own (`PhoneLook`): the one owner of this device's choice.
/// A change is saved at once, so it survives a relaunch and an update, and it is never sent to the computer.
@MainActor @Observable public final class PhoneAppearance {
    public var look: PhoneLook { didSet { look.save(in: defaults) } }
    /// The person's own themes as each kept computer last sent them, by its pin (`PhoneOwnThemes`); this is their one
    /// writer.
    private var ownLists: [String: [PhoneOwnTheme]]
    /// The pin of the computer heard last, whose own themes Yours lists first.
    private var heardFrom: String?
    /// Every kept computer's own themes together, as Yours lists them.
    public private(set) var ownThemes: [PhoneOwnTheme]
    /// The captain's Split at the fold (`PhoneFoldSplit`): off, an open iPhone Duo lays out as an iPad does.
    public var splitAtFold: Bool { didSet { PhoneFoldSplit.save(splitAtFold, in: defaults) } }
    /// The captain's Maximize card (`PhoneCardMaximized`): Home's card takes the window wherever a side panel shares it.
    public var cardMaximized: Bool { didSet { PhoneCardMaximized.save(cardMaximized, in: defaults) } }
    /// An explicit Show panels / Fold panels choice for the open split Duo. No choice means card first.
    private static let duoPanelsKey = "phone-panels-shown"
    public var duoPanelsShown: Bool { didSet { defaults.set(duoPanelsShown, forKey: Self.duoPanelsKey) } }
    /// Whether this device has shown a fold, which brings Split at the fold into Settings → Appearance.
    public private(set) var foldSeen: Bool
    /// The captain's off switch for the Pencil's placement (`PhonePencilTop`): off, the message box keeps to the foot.
    public var pencilTop: Bool { didSet { PhonePencilTop.save(pencilTop, in: defaults) } }
    /// Whether this device has seen an Apple Pencil, which brings that switch into Settings → Appearance.
    public private(set) var pencilSeen: Bool
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        look = PhoneLook.saved(in: defaults)
        let lists = PhoneOwnThemes.saved(in: defaults), together = PhoneOwnThemes.together(lists)
        PhoneOwnPalettes.keep(together)
        ownLists = lists
        ownThemes = together
        splitAtFold = PhoneFoldSplit.saved(in: defaults)
        cardMaximized = PhoneCardMaximized.saved(in: defaults)
        foldSeen = PhoneFoldSplit.foldSeen(in: defaults)
        pencilTop = PhonePencilTop.saved(in: defaults)
        pencilSeen = PhonePencilTop.pencilSeen(in: defaults)
        duoPanelsShown = defaults.bool(forKey: Self.duoPanelsKey)
    }

    /// A window reported a fold running down it, as an iPhone Duo open like a book does.
    public func sawFold() {
        guard !foldSeen else { return }
        foldSeen = true
        PhoneFoldSplit.saveFoldSeen(in: defaults)
    }

    /// The window saw an Apple Pencil touch or hover, or iPadOS expects Pencil input.
    public func sawPencil() {
        guard !pencilSeen else { return }
        pencilSeen = true
        PhonePencilTop.savePencilSeen(in: defaults)
    }

    /// The computer with `pin` sent its own themes again. Another kept computer's list stays, so a pick from it survives
    /// showing this one; a pick no kept computer lists any longer goes back to its base, as the computer's own window
    /// does when the theme it wears is removed.
    public func heard(_ themes: [PhoneOwnTheme], from pin: String) {
        heardFrom = pin
        var lists = ownLists
        lists[pin] = themes
        keep(lists)
    }

    /// The kept computers changed: a forgotten one's own themes leave Yours with it.
    public func kept(_ pins: Set<String>) {
        keep(ownLists.filter { pins.contains($0.key) })
    }

    private func keep(_ lists: [String: [PhoneOwnTheme]]) {
        let together = PhoneOwnThemes.together(lists, first: heardFrom)
        if lists != ownLists { ownLists = lists; PhoneOwnThemes.save(lists, in: defaults) }
        guard together != ownThemes else { return }
        let base = look.themeStyle
        PhoneOwnPalettes.keep(together)
        ownThemes = together
        if case .own(let id) = look, !together.contains(where: { $0.id == id }) {
            look = base == .light ? .light : base == .dark ? .dark : .device
        }
    }

    /// Every choice in the order Settings lists them: Device, Dark, Light, the built-in themes, then Yours.
    public var looks: [PhoneLook] { PhoneLook.allCases + ownThemes.map { .own($0.id) } }

    /// The next choice to the left (-1) or right (1) of the current one, kept at the ends, as a segmented control's
    /// arrows move.
    public func step(by offset: Int) {
        let looks = looks
        guard let at = looks.firstIndex(of: look), looks.indices.contains(at + offset) else { return }
        look = looks[at + offset]
    }
}

extension PhoneLook {
    /// Device leaves the window to the system's own setting, so automatic switching keeps working; a built-in
    /// color theme sets its base, so everything that knows only Dark and Light follows that.
    public var themeStyle: PhoneThemeStyle {
        switch self {
        case .device: .unspecified
        case .dark: .dark
        case .light: .light
        case .theme(let theme): theme.themeStyle
        case .own(let id): PhoneOwnPalettes.entry(id: id).map { $0.theme.isDark ? .dark : .light } ?? .unspecified
        }
    }

    #if canImport(UIKit)
    public var style: UIUserInterfaceStyle { themeStyle.uiUserInterfaceStyle }
    #endif

    /// What the window's theme trait carries: a built-in theme's id, an own theme's key, or nothing.
    public var traitValue: String? {
        switch self {
        case .device, .dark, .light: nil
        case .theme(let theme): theme.rawValue
        case .own(let id): PhoneOwnPalettes.entry(id: id)?.key
        }
    }
}

#if canImport(UIKit)
/// Sets the style and the color theme of the window it sits in. Sheets, the keyboard, card web views and the crew all
/// read their appearance from that window, so one setting changes every screen at once. Each window of an iPad's several
/// windows carries its own copy, so a new window starts in the chosen theme too. SwiftUI's own views read the theme
/// through the trait's bridged environment value (`PhoneColorThemeTrait`).
public struct PhoneWindowLook: UIViewRepresentable {
    public let look: PhoneLook
    /// The own themes kept, so a theme saved again under its name reaches the window as its new key.
    public let ownThemes: [PhoneOwnTheme]

    public init(look: PhoneLook, ownThemes: [PhoneOwnTheme]) {
        self.look = look
        self.ownThemes = ownThemes
    }

    public func makeUIView(context: Context) -> Marker {
        let view = Marker()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        return view
    }

    public func updateUIView(_ view: Marker, context: Context) { view.drawn = Marker.Drawn(style: look.style, theme: look.traitValue) }

    public final class Marker: UIView {
        struct Drawn: Equatable { var style: UIUserInterfaceStyle = .unspecified, theme: String? }
        var drawn = Drawn() { didSet { if drawn != oldValue { apply() } } }
        public override func didMoveToWindow() { super.didMoveToWindow(); apply() }
        private func apply() {
            guard let window else { return }
            if window.overrideUserInterfaceStyle != drawn.style { window.overrideUserInterfaceStyle = drawn.style }
            // UIKit raises on reading an override that was never set, so ask whether it is there first.
            let overrides = window.traitOverrides, set = overrides.contains(PhoneColorThemeTrait.self)
            if let theme = drawn.theme {
                if !set || overrides[PhoneColorThemeTrait.self] != theme { window.traitOverrides[PhoneColorThemeTrait.self] = theme }
            } else if set {
                window.traitOverrides.remove(PhoneColorThemeTrait.self)
            }
        }
    }
}
#elseif canImport(AppKit)
public struct PhoneWindowLook: NSViewRepresentable {
    public let look: PhoneLook
    public let ownThemes: [PhoneOwnTheme]

    public init(look: PhoneLook, ownThemes: [PhoneOwnTheme]) {
        self.look = look
        self.ownThemes = ownThemes
    }

    public func makeNSView(context: Context) -> Marker { Marker() }

    public func updateNSView(_ view: Marker, context: Context) { view.drawn = Marker.Drawn(style: look.themeStyle) }

    public final class Marker: NSView {
        struct Drawn: Equatable { var style: PhoneThemeStyle = .unspecified }
        var drawn = Drawn() { didSet { if drawn != oldValue { apply() } } }
        public override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); apply() }
        private func apply() {
            guard let window else { return }
            if window.appearance?.name != drawn.style.nsAppearanceName {
                window.appearance = drawn.style.nsAppearance
            }
        }
    }
}
#endif
