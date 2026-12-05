import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// INF-589 item 17: an iPhone on its side gives the card the height, so the shell keeps only what reading it needs.
/// Native compact height identifies it, not a keyboard shrinking the window.
@MainActor public func phoneOnItsSide(_ vertical: UserInterfaceSizeClass?) -> Bool {
    #if os(iOS)
    UIDevice.current.userInterfaceIdiom == .phone && vertical == .compact
    #else
    false
    #endif
}

@MainActor public func dismissPhoneKeyboard() {
    #if canImport(UIKit)
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    #endif
}

#if canImport(UIKit)
extension UIView {
    /// The view in this one's subtree that holds the keyboard's focus, if any.
    public func phoneFirstResponder() -> UIView? {
        if isFirstResponder { return self }
        for child in subviews { if let found = child.phoneFirstResponder() { return found } }
        return nil
    }
}
#endif

/// INF-3468, the captain: "have a little margin between the focused textbox and the bottom edge of the card".
public enum PhoneTyping {
    /// The room under a card's text box that holds the keyboard: 16 points, the same as the box's inset from the card's
    /// sides (the captain's pick).
    public static let margin = PhoneTheme.space4
}

public struct PhoneFieldStyle: TextFieldStyle {
    public init() {}
    public func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .padding(.horizontal, PhoneTheme.space3).padding(.vertical, PhoneTheme.space2)
            .frame(minHeight: 44)
            .background(PhoneTheme.panel, in: RoundedRectangle(cornerRadius: PhoneTheme.controlRadius))
            .overlay(RoundedRectangle(cornerRadius: PhoneTheme.controlRadius).strokeBorder(PhoneTheme.line))
    }
}

extension TextFieldStyle where Self == PhoneFieldStyle {
    public static var phone: PhoneFieldStyle { PhoneFieldStyle() }
}

/// The Mac's input: one shape holding its field and send arrow, a pill at one line and a rounded rectangle taller.
/// Floating at the foot it is native glass on iOS 26, its corners concentric with the screen's (INF-944 item 4);
/// elsewhere it is the app's field fill and hairline.
private struct PhoneInputSurface: ViewModifier {
    let floating: Bool
    private let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 26, *) {
            if floating { content.glassEffect(.regular, in: ConcentricRectangle(corners: .concentric(minimum: 22), isUniform: true)) } else { plain(content) }
        } else { plain(content) }
        #else
        plain(content)
        #endif
    }
    private func plain(_ content: Content) -> some View {
        content.background(PhoneTheme.panel, in: shape).overlay { shape.strokeBorder(PhoneTheme.line) }
    }
}

extension View {
    public func phoneInput(floating: Bool = false) -> some View { modifier(PhoneInputSurface(floating: floating)) }
}

extension SensoryFeedback {
    /// INF-589 item 12: the one soft tap when something is sent, a task starts or stops, or the computer comes back.
    public static let phone = SensoryFeedback.impact(flexibility: .soft)
}

private struct PhoneTitleModifier: ViewModifier {
    let title: String
    @Environment(\.phoneOneRowBarApply) private var applyOneRowBar

    func body(content: Content) -> some View {
        let titled = AnyView(
            content
                .navigationTitle(title)
                .toolbar {
                    // A longer word in another language shrinks a little before it cuts off.
                    ToolbarItem(placement: .principal) {
                        Text(title).font(PhoneFont.headline).lineLimit(1).minimumScaleFactor(0.75).accessibilityAddTraits(.isHeader)
                    }
                }
        )
        #if os(iOS)
        let platform = AnyView(titled.navigationBarTitleDisplayMode(.inline))
        #else
        let platform = titled
        #endif
        return applyOneRowBar?(platform) ?? platform
    }
}

extension View {
    /// A sheet's title, inline in the app's own type, drawn as the joined computer's name is.
    public func phoneTitle(_ title: String) -> some View {
        modifier(PhoneTitleModifier(title: title))
    }
}

/// A caption with small links after it on the same line when they fit, or as the caption's next line when they do
/// not, with no gap, so a choice made elsewhere stays in view without a second row of full-size choices: an approval
/// card's foot then keeps its choices made here on one row.
public struct PhoneCaptionLinks<Caption: View, Links: View>: View {
    @ViewBuilder public let caption: Caption
    @ViewBuilder public let links: Links

    public init(@ViewBuilder caption: () -> Caption, @ViewBuilder links: () -> Links) {
        self.caption = caption()
        self.links = links()
    }

    public var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: PhoneTheme.space3) { caption.fixedSize(); Spacer(minLength: 0); links.fixedSize() }
            VStack(alignment: .leading, spacing: 0) { caption; HStack(spacing: PhoneTheme.space3) { links } }
        }
    }
}

/// INF-1312: a list of rows where a choice is a way in or a thing to pick rather than a decision.
/// The rows sit on the panel fill inside a hairline, as the Mac draws a list, with a hairline between them.
public struct PhoneList<Content: View>: View {
    @ViewBuilder public let content: Content
    private let shape = RoundedRectangle(cornerRadius: PhoneTheme.cardRadius, style: .continuous)

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(rows) { row in
                    if row.id != rows.first?.id { Rectangle().fill(PhoneTheme.line).frame(height: 1) }
                    row
                }
            }
        }
        .background(PhoneTheme.panel, in: shape).clipShape(shape)
        .overlay { shape.strokeBorder(PhoneTheme.line) }
    }
}

/// One row of a `PhoneList`: an optional symbol in the accent, the row's name, one line under it, and a chevron
/// when the row opens something. It fills the row, so the whole row is its touch area.
public struct PhoneRow: View {
    public var symbol: PhoneSymbol?
    public let title: String
    public let line: String
    public var lineFont: Font = PhoneFont.caption
    public var chevron = false

    public init(symbol: PhoneSymbol? = nil, title: String, line: String, lineFont: Font = PhoneFont.caption, chevron: Bool = false) {
        self.symbol = symbol; self.title = title; self.line = line; self.lineFont = lineFont; self.chevron = chevron
    }

    public var body: some View {
        HStack(spacing: PhoneTheme.space3) {
            if let symbol { symbol.image.foregroundStyle(PhoneTheme.accent).accessibilityHidden(true) }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(PhoneFont.body).foregroundStyle(PhoneTheme.text)
                Text(line).font(lineFont).foregroundStyle(PhoneTheme.secondary)
            }.multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            if chevron { PhoneSymbol.rowChevron.foregroundStyle(PhoneTheme.muted).accessibilityHidden(true) }
        }
        .padding(.horizontal, PhoneTheme.space4).padding(.vertical, PhoneTheme.space3)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
    }
}

public struct PhoneRowStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background { if configuration.isPressed { PhoneTheme.surface } }
            .opacity(enabled ? 1 : 0.5)
    }
}

public struct PhoneSectionLabel: View {
    public let words: String
    public init(_ words: String) { self.words = words }
    public var body: some View {
        Text(words).font(PhoneFont.micro).textCase(.uppercase).tracking(PhoneFont.labelTracking).foregroundStyle(PhoneTheme.secondary)
            .accessibilityAddTraits(.isHeader)
    }
}
