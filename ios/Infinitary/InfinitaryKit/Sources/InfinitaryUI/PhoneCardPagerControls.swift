import InfinitaryKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

#if canImport(UIKit)
/// The count, in the stage's mono words and the app's text color, as SwiftUI's menu drew it, opening the menu of the
/// stack's cards on a tap. INF-2095 and INF-4536: the count is a UIKit button whose menu is set only when the stack's
/// cards change. SwiftUI's own menu kept the open UIKit menu in step with the views around it: an update of those views,
/// such as the one a just-arrived card's notice clearing brought, could rebuild the open menu with its content not run
/// again, and a rebuild inside a quick tap lost the pick and left the menu open. A change to the stack itself still
/// reaches the open menu.
public struct PhoneCardPagerButton: UIViewRepresentable {
    public struct Item: Equatable {
        public let id: String
        public let title: String

        public init(id: String, title: String) {
            self.id = id
            self.title = title
        }
    }

    public let items: [Item]
    public let label: String
    /// The cards view's pick, which reads nothing the menu draws.
    public let pick: (String) -> Void
    @Environment(\.phoneCardMenuHooks) private var menuHooks

    public init(items: [Item], label: String, pick: @escaping (String) -> Void) {
        self.items = items
        self.label = label
        self.pick = pick
    }

    public func makeUIView(context: Context) -> Button { Button() }

    public func updateUIView(_ button: Button, context: Context) {
        button.pick = pick
        button.menuHooks = menuHooks
        button.show(items, label: label)
    }

    /// At least 44 points each way, the size of a control a finger can press.
    public func sizeThatFits(_ proposal: ProposedViewSize, uiView button: Button, context: Context) -> CGSize? {
        let fit = button.intrinsicContentSize
        return CGSize(width: max(44, fit.width), height: max(44, fit.height))
    }

    public final class Button: UIButton {
        var pick: (String) -> Void = { _ in }
        var menuHooks: PhoneCardMenuHooks?
        private var items: [Item]?

        init() {
            super.init(frame: .zero)
            var look = UIButton.Configuration.plain()
            look.contentInsets = .zero
            look.baseForegroundColor = UIColor(PhoneTheme.text)
            look.titleLineBreakMode = .byClipping
            look.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { words in
                var words = words
                // PhoneFont.mono's face and size, scaled with Dynamic Type as its caption role is.
                let mono = UIFont(name: "JetBrainsMono-Regular", size: 12) ?? .monospacedSystemFont(ofSize: 12, weight: .regular)
                words.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(for: mono)
                return words
            }
            configuration = look
            showsMenuAsPrimaryAction = true
            isPointerInteractionEnabled = true
            accessibilityIdentifier = "card-pager"
            registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (button: Button, _: UITraitCollection) in
                button.setNeedsUpdateConfiguration()
                button.invalidateIntrinsicContentSize()
            }
        }

        @available(*, unavailable) required init?(coder: NSCoder) { nil }

        func show(_ items: [Item], label: String) {
            if configuration?.title != label {
                configuration?.title = label
                invalidateIntrinsicContentSize()
            }
            guard items != self.items else { return }
            self.items = items
            menuHooks?.built()
            menu = UIMenu(children: items.map { item in
                UIAction(title: item.title) { [weak self] _ in
                    self?.menuHooks?.picked()
                    self?.pick(item.id)
                }
            })
        }
    }
}

/// INF-1753: Shift-Command-[ and Shift-Command-] page the stage, as `cards.previous` and `cards.next` do on the Mac,
/// and like them never repeat while held. A page turn builds the next card's web view, which on a busy iPad held the
/// main thread past UIKit's key repeat delay, so a SwiftUI shortcut turned a second page before the key-up arrived.
/// The chords are UIKit key commands that never repeat (iOS 26 and later), kept on the window's root view controller
/// beside SwiftUI's own shortcuts while the pager is in the window.
public struct PhonePagerKeys: UIViewRepresentable {
    public let previous: (() -> Void)?
    public let next: (() -> Void)?
    /// INF-4541: Option-Shift-Command-] shows the next new card, as the Mac's `cards.next-new` does.
    public var fresh: (() -> Void)? = nil

    public init(previous: (() -> Void)?, next: (() -> Void)?, fresh: (() -> Void)? = nil) {
        self.previous = previous
        self.next = next
        self.fresh = fresh
    }

    public func makeUIView(context: Context) -> Anchor { Anchor() }
    public func updateUIView(_ anchor: Anchor, context: Context) {
        anchor.previousPage = previous
        anchor.nextPage = next
        anchor.freshPage = fresh
    }

    public final class Anchor: UIView {
        fileprivate static weak var shown: Anchor?
        public var previousPage: (() -> Void)?
        public var nextPage: (() -> Void)?
        public var freshPage: (() -> Void)?
        private weak var owner: UIViewController?
        /// The new-card chord's `propertyList`, beside -1 and 1 for the chevrons.
        public static let freshDelta = 2
        private let commands = [
            ("[", PhoneMessages.uiCardStackPrevious(), -1, UIKeyModifierFlags([.command, .shift])),
            ("]", PhoneMessages.uiCardStackNext(), 1, UIKeyModifierFlags([.command, .shift])),
            ("]", PhoneMessages.uiCardStackShowNew(), freshDelta, UIKeyModifierFlags([.command, .shift, .alternate])),
        ].map { input, title, delta, flags in
            let command = UIKeyCommand(title: title, action: #selector(UIApplication.infinitaryPageCard(_:)), input: input,
                                       modifierFlags: flags, propertyList: delta)
            if #available(iOS 26, *) { command.repeatBehavior = .nonRepeatable }
            return command
        }
        public override func didMoveToWindow() {
            super.didMoveToWindow()
            if let owner { commands.forEach(owner.removeKeyCommand) }
            owner = window?.rootViewController
            if let owner { commands.forEach(owner.addKeyCommand) }
            if window != nil { Self.shown = self } else if Self.shown === self { Self.shown = nil }
        }
        fileprivate func press(_ command: UIKeyCommand) {
            // A sheet keeps the pager's chords from the stage behind it.
            guard owner?.presentedViewController == nil, let delta = command.propertyList as? Int else { return }
            (delta == Self.freshDelta ? freshPage : delta < 0 ? previousPage : nextPage)?()
        }
    }
}

extension UIApplication {
    /// The pager's chords sit on the root view controller, so their action travels up the responder chain from wherever
    /// focus is; the application ends every such chain.
    @objc fileprivate func infinitaryPageCard(_ command: UIKeyCommand) { PhonePagerKeys.Anchor.shown?.press(command) }
}
#elseif canImport(AppKit)
public struct PhoneCardPagerButton: View {
    public struct Item: Equatable {
        public let id: String
        public let title: String

        public init(id: String, title: String) {
            self.id = id
            self.title = title
        }
    }

    public let items: [Item]
    public let label: String
    public let pick: (String) -> Void
    @Environment(\.phoneCardMenuHooks) private var menuHooks

    public init(items: [Item], label: String, pick: @escaping (String) -> Void) {
        self.items = items
        self.label = label
        self.pick = pick
    }

    public var body: some View {
        Menu {
            ForEach(items, id: \.id) { item in
                Button(item.title) {
                    menuHooks?.picked()
                    pick(item.id)
                }
            }
        } label: {
            Text(label)
                .font(PhoneFont.mono)
                .foregroundStyle(PhoneTheme.text)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityIdentifier("card-pager")
        .onChange(of: items, initial: true) { _, _ in menuHooks?.built() }
    }
}

public struct PhonePagerKeys: View {
    public let previous: (() -> Void)?
    public let next: (() -> Void)?
    public var fresh: (() -> Void)? = nil

    public init(previous: (() -> Void)?, next: (() -> Void)?, fresh: (() -> Void)? = nil) {
        self.previous = previous
        self.next = next
        self.fresh = fresh
    }

    public var body: some View { EmptyView() }
}
#endif
