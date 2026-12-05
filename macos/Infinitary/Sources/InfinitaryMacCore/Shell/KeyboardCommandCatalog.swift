import AppKit
import Carbon
import InfinitaryKit

/// Identifiers for every desktop keyboard command (`docs/keyboard.md`).
public enum KeyboardCommandID: String, CaseIterable, Sendable, Identifiable {
    case commandsSearch = "commands.search"
    case focusMainMessage = "focus.main-message"
    case focusCardReply = "focus.card-reply"
    case regionsNext = "regions.next"
    case regionsPrevious = "regions.previous"
    case cardsChoice1 = "cards.choice-1"
    case cardsChoice2 = "cards.choice-2"
    case cardsChoice3 = "cards.choice-3"
    case cardsChoice4 = "cards.choice-4"
    case cardsPrevious = "cards.previous"
    case cardsNext = "cards.next"
    case cardsNextNew = "cards.next-new"
    case cardsMinimize = "cards.minimize"
    case cardsMinimizeAll = "cards.minimize-all"
    case cardsFind = "cards.find"
    case cardsFindNext = "cards.find-next"
    case cardsFindPrevious = "cards.find-previous"
    case cardsNextQuestion = "cards.next-question"
    case cardsPreviousQuestion = "cards.previous-question"
    case cardsPointAt = "cards.point-at"
    case viewerSavePicture = "viewer.save-picture"
    case cardsThread = "cards.thread"
    case settingsOpen = "settings.open"
    case sizeLarger = "size.larger"
    case sizeSmaller = "size.smaller"
    case sizeReset = "size.reset"
    case projectFocusOpen = "project-focus.open"
    case ambientToggle = "ambient.toggle"
    case overlayToggle = "overlay.toggle"
    case firstmateReply = "firstmate.reply"
    case messageTakeBack = "message.take-back"
    case escape = "cancel.escape"

    public var id: String { rawValue }
}

public enum KeyContext: String, Sendable, Equatable {
    case global
    case card
    case viewer
}

public struct KeyChord: Hashable, Sendable {
    public let keyCode: UInt16
    public let modifiers: NSEvent.ModifierFlags
    public let label: String

    public init(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, label: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers.intersection([.command, .option, .control, .shift])
        self.label = label
    }

    public static func == (lhs: KeyChord, rhs: KeyChord) -> Bool {
        lhs.keyCode == rhs.keyCode && lhs.modifiers == rhs.modifiers
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(keyCode)
        hasher.combine(modifiers.rawValue)
    }

    public func matches(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        let relevant = modifiers.intersection([.command, .option, .control, .shift])
        return self.keyCode == keyCode && self.modifiers == relevant
    }
}

public struct KeyboardCommandSpec: Sendable, Identifiable {
    public let id: KeyboardCommandID
    public let title: String
    public let description: String
    public let context: KeyContext
    public let defaultChords: [KeyChord]
    public let repeatable: Bool
    public let requiresActiveCard: Bool

    public init(
        id: KeyboardCommandID,
        title: String,
        description: String,
        context: KeyContext,
        defaultChords: [KeyChord],
        repeatable: Bool = false,
        requiresActiveCard: Bool = false
    ) {
        self.id = id
        self.title = title
        self.description = description
        self.context = context
        self.defaultChords = defaultChords
        self.repeatable = repeatable
        self.requiresActiveCard = requiresActiveCard
    }
}

public enum EscapeDisposition: Equatable, Sendable {
    case closeCommandSearch
    case closeModal
    case closeCardFind
    case restoreMaximizedCard
    case blurCardBody
    case closeOverlay
    case none
}

public enum KeyboardCommandCatalog {
    public static let all: [KeyboardCommandSpec] = [
        KeyboardCommandSpec(
            id: .commandsSearch,
            title: PhoneMessages.commandCommandsSearch(),
            description: "Search and run any command", // i18n-exempt: palette subtitle pending M4B catalog pass
            context: .global,
            defaultChords: [KeyChord(keyCode: UInt16(kVK_ANSI_K), modifiers: [.command], label: "⌘K")]
        ),
        KeyboardCommandSpec(
            id: .focusMainMessage,
            title: PhoneMessages.commandFocusMainMessage(),
            description: "Move keyboard focus to the main composer", // i18n-exempt: pending M4B catalog pass
            context: .global,
            defaultChords: [KeyChord(keyCode: UInt16(kVK_ANSI_L), modifiers: [.command], label: "⌘L")]
        ),
        KeyboardCommandSpec(
            id: .focusCardReply,
            title: PhoneMessages.commandFocusCardReply(),
            description: PhoneMessages.commandFocusCardReplyWords(),
            context: .card,
            defaultChords: [KeyChord(keyCode: UInt16(kVK_ANSI_L), modifiers: [.command, .shift], label: "⇧⌘L")],
            requiresActiveCard: true
        ),
        KeyboardCommandSpec(
            id: .regionsNext,
            title: PhoneMessages.commandRegionsNext(),
            description: "Move focus to the next region", // i18n-exempt: pending M4B catalog pass
            context: .global,
            defaultChords: [KeyChord(keyCode: UInt16(kVK_F6), modifiers: [], label: "F6")]
        ),
        KeyboardCommandSpec(
            id: .regionsPrevious,
            title: PhoneMessages.commandRegionsPrevious(),
            description: "Move focus to the previous region", // i18n-exempt: pending M4B catalog pass
            context: .global,
            defaultChords: [KeyChord(keyCode: UInt16(kVK_F6), modifiers: [.shift], label: "⇧F6")]
        ),
        KeyboardCommandSpec(
            id: .cardsChoice1,
            title: PhoneMessages.commandCardsChoice1(),
            description: PhoneMessages.commandCardsChoice1Words(),
            context: .card,
            defaultChords: [KeyChord(keyCode: UInt16(kVK_ANSI_1), modifiers: [.command], label: "⌘1")],
            requiresActiveCard: true
        ),
        KeyboardCommandSpec(
            id: .cardsChoice2,
            title: PhoneMessages.commandCardsChoice2(),
            description: PhoneMessages.commandCardsChoice2Words(),
            context: .card,
            defaultChords: [KeyChord(keyCode: UInt16(kVK_ANSI_2), modifiers: [.command], label: "⌘2")],
            requiresActiveCard: true
        ),
        KeyboardCommandSpec(
            id: .cardsChoice3,
            title: PhoneMessages.commandCardsChoice3(),
            description: PhoneMessages.commandCardsChoice3Words(),
            context: .card,
            defaultChords: [KeyChord(keyCode: UInt16(kVK_ANSI_3), modifiers: [.command], label: "⌘3")],
            requiresActiveCard: true
        ),
        KeyboardCommandSpec(
            id: .cardsChoice4,
            title: PhoneMessages.commandCardsChoice4(),
            description: PhoneMessages.commandCardsChoice4Words(),
            context: .card,
            defaultChords: [KeyChord(keyCode: UInt16(kVK_ANSI_4), modifiers: [.command], label: "⌘4")],
            requiresActiveCard: true
        ),
        KeyboardCommandSpec(
            id: .cardsPrevious,
            title: PhoneMessages.commandCardsPrevious(),
            description: "Show the previous card", // i18n-exempt: pending M4B catalog pass
            context: .card,
            defaultChords: [KeyChord(keyCode: UInt16(kVK_ANSI_LeftBracket), modifiers: [.command, .shift], label: "⇧⌘[")],
            requiresActiveCard: true
        ),
        KeyboardCommandSpec(
            id: .cardsNext,
            title: PhoneMessages.commandCardsNext(),
            description: "Show the next card", // i18n-exempt: pending M4B catalog pass
            context: .card,
            defaultChords: [KeyChord(keyCode: UInt16(kVK_ANSI_RightBracket), modifiers: [.command, .shift], label: "⇧⌘]")],
            requiresActiveCard: true
        ),
        KeyboardCommandSpec(
            id: .cardsNextNew,
            title: PhoneMessages.commandCardsNextNew(),
            description: PhoneMessages.commandCardsNextNewWords(),
            context: .card,
            defaultChords: [KeyChord(keyCode: UInt16(kVK_ANSI_RightBracket), modifiers: [.command, .option, .shift], label: "⌥⇧⌘]")],
            requiresActiveCard: true
        ),
        KeyboardCommandSpec(
            id: .cardsMinimize,
            title: PhoneMessages.commandCardsMinimize(),
            description: "Minimize the shown card", // i18n-exempt: pending M4B catalog pass
            context: .card,
            defaultChords: [KeyChord(keyCode: UInt16(kVK_ANSI_M), modifiers: [.command, .shift], label: "⇧⌘M")],
            requiresActiveCard: true
        ),
        KeyboardCommandSpec(
            id: .cardsMinimizeAll,
            title: PhoneMessages.commandCardsMinimizeAll(),
            description: PhoneMessages.commandCardsMinimizeAllWords(),
            context: .card,
            defaultChords: [KeyChord(keyCode: UInt16(kVK_ANSI_M), modifiers: [.command, .option, .shift], label: "⌥⇧⌘M")],
            requiresActiveCard: true
        ),
        KeyboardCommandSpec(
            id: .cardsFind,
            title: PhoneMessages.commandCardsFind(),
            description: PhoneMessages.commandCardsFindWords(),
            context: .card,
            defaultChords: [KeyChord(keyCode: UInt16(kVK_ANSI_F), modifiers: [.command], label: "⌘F")],
            requiresActiveCard: true
        ),
        KeyboardCommandSpec(
            id: .cardsFindNext,
            title: PhoneMessages.commandCardsFindNext(),
            description: "Jump to the next find match", // i18n-exempt: pending M4B catalog pass
            context: .card,
            defaultChords: [KeyChord(keyCode: UInt16(kVK_ANSI_G), modifiers: [.command], label: "⌘G")],
            repeatable: true,
            requiresActiveCard: true
        ),
        KeyboardCommandSpec(
            id: .cardsFindPrevious,
            title: PhoneMessages.commandCardsFindPrevious(),
            description: "Jump to the previous find match", // i18n-exempt: pending M4B catalog pass
            context: .card,
            defaultChords: [KeyChord(keyCode: UInt16(kVK_ANSI_G), modifiers: [.command, .shift], label: "⇧⌘G")],
            repeatable: true,
            requiresActiveCard: true
        ),
        KeyboardCommandSpec(
            id: .cardsNextQuestion,
            title: PhoneMessages.commandCardsUnansweredQuestion(),
            description: "Move to the next unanswered question", // i18n-exempt: pending M4B catalog pass
            context: .card,
            defaultChords: [KeyChord(keyCode: UInt16(kVK_ANSI_J), modifiers: [.command], label: "⌘J")],
            requiresActiveCard: true
        ),
        KeyboardCommandSpec(
            id: .cardsPreviousQuestion,
            title: PhoneMessages.commandCardsUnansweredQuestion(),
            description: "Move to the previous unanswered question", // i18n-exempt: pending M4B catalog pass
            context: .card,
            defaultChords: [KeyChord(keyCode: UInt16(kVK_ANSI_J), modifiers: [.command, .shift], label: "⇧⌘J")],
            requiresActiveCard: true
        ),
        KeyboardCommandSpec(
            id: .cardsPointAt,
            title: "Point at", // i18n-exempt: pending M4B catalog pass
            description: "Point at the active item or picture", // i18n-exempt: pending M4B catalog pass
            context: .card,
            defaultChords: [KeyChord(keyCode: UInt16(kVK_ANSI_A), modifiers: [.command, .shift], label: "⇧⌘A")],
            requiresActiveCard: true
        ),
        KeyboardCommandSpec(
            id: .viewerSavePicture,
            title: PhoneMessages.commandViewerSavePicture(),
            description: PhoneMessages.commandViewerSavePictureWords(),
            context: .viewer,
            defaultChords: [KeyChord(keyCode: UInt16(kVK_ANSI_S), modifiers: [.command], label: "⌘S")],
            requiresActiveCard: true
        ),
        KeyboardCommandSpec(
            id: .cardsThread,
            title: PhoneMessages.commandCardsThread(),
            description: PhoneMessages.commandCardsThreadWords(),
            context: .card,
            defaultChords: [KeyChord(keyCode: UInt16(kVK_ANSI_Backslash), modifiers: [.command], label: "⌘\\")],
            requiresActiveCard: true
        ),
        KeyboardCommandSpec(
            id: .settingsOpen,
            title: PhoneMessages.commandSettingsOpen(),
            description: "Open Settings", // i18n-exempt: pending M4B catalog pass
            context: .global,
            defaultChords: [KeyChord(keyCode: UInt16(kVK_ANSI_Comma), modifiers: [.command], label: "⌘,")]
        ),
        KeyboardCommandSpec(
            id: .sizeLarger,
            title: PhoneMessages.commandSizeLarger(),
            description: "Increase interface text size", // i18n-exempt: pending M4B catalog pass
            context: .global,
            defaultChords: [
                KeyChord(keyCode: UInt16(kVK_ANSI_Equal), modifiers: [.command], label: "⌘+"),
                KeyChord(keyCode: UInt16(kVK_ANSI_Equal), modifiers: [.command, .shift], label: "⌘+"),
            ],
            repeatable: true
        ),
        KeyboardCommandSpec(
            id: .sizeSmaller,
            title: PhoneMessages.commandSizeSmaller(),
            description: "Decrease interface text size", // i18n-exempt: pending M4B catalog pass
            context: .global,
            defaultChords: [KeyChord(keyCode: UInt16(kVK_ANSI_Minus), modifiers: [.command], label: "⌘-")],
            repeatable: true
        ),
        KeyboardCommandSpec(
            id: .sizeReset,
            title: PhoneMessages.commandSizeReset(),
            description: "Reset interface text size", // i18n-exempt: pending M4B catalog pass
            context: .global,
            defaultChords: [KeyChord(keyCode: UInt16(kVK_ANSI_0), modifiers: [.command], label: "⌘0")]
        ),
        KeyboardCommandSpec(
            id: .projectFocusOpen,
            title: PhoneMessages.commandProjectFocusOpen(),
            description: PhoneMessages.commandProjectFocusOpenWords(),
            context: .global,
            defaultChords: [KeyChord(keyCode: UInt16(kVK_ANSI_P), modifiers: [.command, .shift], label: "⇧⌘P")]
        ),
        KeyboardCommandSpec(
            id: .ambientToggle,
            title: PhoneMessages.commandAmbientToggle(),
            description: PhoneMessages.commandAmbientToggleWords(),
            context: .global,
            defaultChords: [KeyChord(keyCode: UInt16(kVK_ANSI_P), modifiers: [.command, .option], label: "⌥⌘P")]
        ),
        KeyboardCommandSpec(
            id: .overlayToggle,
            title: "Toggle Card Overlay", // i18n-exempt: pending M4B catalog pass
            description: "Show or hide the floating card overlay", // i18n-exempt: pending M4B catalog pass
            context: .global,
            defaultChords: [KeyChord(keyCode: UInt16(kVK_ANSI_O), modifiers: [.control, .shift], label: "⌃⇧O")]
        ),
        KeyboardCommandSpec(
            id: .firstmateReply,
            title: PhoneMessages.commandFirstmateReply(),
            description: PhoneMessages.commandFirstmateReplyWords(),
            context: .global,
            defaultChords: []
        ),
        KeyboardCommandSpec(
            id: .messageTakeBack,
            title: PhoneMessages.commandMessageTakeBack(),
            description: PhoneMessages.commandMessageTakeBackWords(),
            context: .global,
            defaultChords: []
        ),
    ]

    public static func spec(for id: KeyboardCommandID) -> KeyboardCommandSpec? {
        all.first { $0.id == id }
    }

    public static func match(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        isRepeat: Bool,
        isComposing: Bool,
        viewerOpen: Bool = false
    ) -> KeyboardCommandSpec? {
        if isComposing { return nil }
        if keyCode == UInt16(kVK_Escape) && modifiers.intersection([.command, .option, .control, .shift]).isEmpty {
            return nil // Handled via Escape priority chain
        }
        let matching = all.filter { spec in
            if spec.context == .viewer && !viewerOpen {
                return false
            }
            return spec.defaultChords.contains { $0.matches(keyCode: keyCode, modifiers: modifiers) }
        }
        let prioritized = matching.sorted { a, b in
            if viewerOpen {
                if a.context == .viewer && b.context != .viewer { return true }
                if b.context == .viewer && a.context != .viewer { return false }
            }
            return a.context == .global && b.context != .global
        }
        guard let spec = prioritized.first else { return nil }
        if isRepeat && !spec.repeatable { return nil }
        return spec
    }

    public static func resolveEscapePriority(
        commandSearchOpen: Bool,
        modalOpen: Bool,
        cardFindOpen: Bool,
        cardMaximized: Bool,
        cardFocused: Bool,
        overlayOpen: Bool
    ) -> EscapeDisposition {
        if commandSearchOpen { return .closeCommandSearch }
        if modalOpen { return .closeModal }
        if cardFindOpen { return .closeCardFind }
        if cardMaximized { return .restoreMaximizedCard }
        if cardFocused { return .blurCardBody }
        if overlayOpen { return .closeOverlay }
        return .none
    }

    public static func search(_ query: String) -> [KeyboardCommandSpec] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return all }
        return all.filter {
            $0.title.lowercased().contains(needle)
                || $0.description.lowercased().contains(needle)
                || $0.id.rawValue.lowercased().contains(needle)
        }
    }

    public static func refusalReason(
        for spec: KeyboardCommandSpec,
        hasActiveCard: Bool,
        gateOpen: Bool = false,
        viewerOpen: Bool = false
    ) -> String? {
        if spec.requiresActiveCard && !hasActiveCard {
            return "No card is currently shown." // i18n-exempt: pending M4B catalog pass
        }
        if spec.context == .viewer && !viewerOpen {
            return "No picture is open." // i18n-exempt: pending M4B catalog pass
        }
        if spec.id == .focusMainMessage && gateOpen {
            return "Connect a subscription first." // i18n-exempt: pending M4B catalog pass
        }
        return nil
    }
}

/// Dispatches keyboard commands across shell chrome and `CardStackSlot`.
@MainActor @Observable
public final class CommandDispatcher {
    public private(set) var lastNotice: String?
    public var textZoomDelta: CGFloat = 0

    private var cardListeners: [UUID: @MainActor (KeyboardCommandID) -> Void] = [:]
    public var onToggleCommandSearch: (() -> Void)?
    public var onOpenSettings: (() -> Void)?
    public var onToggleOverlay: (() -> Void)?
    public var onToggleAmbient: (() -> Void)?
    public var onOpenProjectFocus: (() -> Void)?
    public var onOpenConversation: (() -> Void)?
    public var onTakeBackLast: (() -> Void)?
    public var onAbandonVoiceRecording: (() -> Bool)?

    public init() {}

    public func registerCardHandler(_ handler: @escaping @MainActor (KeyboardCommandID) -> Void) -> UUID {
        let id = UUID()
        cardListeners[id] = handler
        return id
    }

    public func unregisterCardHandler(_ id: UUID) {
        cardListeners.removeValue(forKey: id)
    }

    public func dispatch(_ command: KeyboardCommandID, focusRouter: FocusRouter) {
        lastNotice = nil
        if let spec = KeyboardCommandCatalog.spec(for: command),
           let refusal = KeyboardCommandCatalog.refusalReason(
               for: spec,
               hasActiveCard: focusRouter.activeCardPresent,
               gateOpen: focusRouter.gateOpen,
               viewerOpen: focusRouter.isViewerOpen
           ) {
            lastNotice = refusal
            return
        }

        switch command {
        case .commandsSearch:
            onToggleCommandSearch?()
        case .focusMainMessage:
            focusRouter.activateRegion(.composer)
        case .focusCardReply:
            focusRouter.requestCardReplyFocus?()
        case .regionsNext:
            focusRouter.cycleNext()
        case .regionsPrevious:
            focusRouter.cyclePrevious()
        case .settingsOpen:
            onOpenSettings?()
        case .sizeLarger:
            textZoomDelta = min(6, textZoomDelta + 1)
        case .sizeSmaller:
            textZoomDelta = max(-4, textZoomDelta - 1)
        case .sizeReset:
            textZoomDelta = 0
        case .overlayToggle:
            onToggleOverlay?()
        case .ambientToggle:
            onToggleAmbient?()
        case .projectFocusOpen:
            onOpenProjectFocus?()
        case .firstmateReply:
            onOpenConversation?()
        case .messageTakeBack:
            onTakeBackLast?()
        case .viewerSavePicture:
            focusRouter.saveViewerPictureAction?()
        case .cardsPointAt:
            if focusRouter.isViewerOpen {
                focusRouter.toggleViewerPointAtAction?()
            } else {
                for listener in cardListeners.values {
                    listener(command)
                }
            }
        case .escape:
            if onAbandonVoiceRecording?() == true { return }
            switch KeyboardCommandCatalog.resolveEscapePriority(
                commandSearchOpen: focusRouter.isCommandSearchOpen,
                modalOpen: focusRouter.isModalOpen || focusRouter.isViewerOpen,
                cardFindOpen: focusRouter.isCardFindOpen,
                cardMaximized: focusRouter.isCardMaximized,
                cardFocused: focusRouter.isCardBodyFocused,
                overlayOpen: focusRouter.isOverlayOpen
            ) {
            case .closeCommandSearch: focusRouter.closeCommandSearchAction?()
            case .closeModal:
                if focusRouter.isViewerOpen, let closeViewer = focusRouter.closeViewerAction {
                    closeViewer()
                } else {
                    focusRouter.closeModalAction?()
                }
            case .closeCardFind: focusRouter.closeCardFindAction?()
            case .restoreMaximizedCard: focusRouter.restoreMaximizedCardAction?()
            case .blurCardBody: focusRouter.blurCardBodyAction?()
            case .closeOverlay: focusRouter.closeOverlayAction?()
            case .none: break
            }
        default:
            for listener in cardListeners.values {
                listener(command)
            }
        }
    }
}

/// AppKit local `keyDown` monitor checking IME `hasMarkedText()`, non-repeat rules, and `Escape` priority.
@MainActor
public final class WindowKeyboardMonitor {
    private nonisolated(unsafe) var monitor: Any?
    private let dispatcher: CommandDispatcher
    private let focusRouter: FocusRouter

    public init(dispatcher: CommandDispatcher, focusRouter: FocusRouter) {
        self.dispatcher = dispatcher
        self.focusRouter = focusRouter
    }

    public func start() {
        guard monitor == nil else { return }
        let dispatcher = self.dispatcher
        let focusRouter = self.focusRouter
        struct MainThreadEventBox: @unchecked Sendable { let event: NSEvent }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            let box = MainThreadEventBox(event: event)
            let consume = MainActor.assumeIsolated {
                let ev = box.event
                let composing = (ev.window?.firstResponder as? NSTextInputClient)?.hasMarkedText() ?? false
                if composing { return false }

                let mods = ev.modifierFlags.intersection([.command, .option, .control, .shift])
                if ev.keyCode == UInt16(kVK_Escape), mods.isEmpty {
                    let handled = dispatcher.onAbandonVoiceRecording?() == true
                    if handled { return true }
                    let disp = KeyboardCommandCatalog.resolveEscapePriority(
                        commandSearchOpen: focusRouter.isCommandSearchOpen,
                        modalOpen: focusRouter.isModalOpen || focusRouter.isViewerOpen,
                        cardFindOpen: focusRouter.isCardFindOpen,
                        cardMaximized: focusRouter.isCardMaximized,
                        cardFocused: focusRouter.isCardBodyFocused,
                        overlayOpen: focusRouter.isOverlayOpen
                    )
                    if disp != .none {
                        dispatcher.dispatch(.escape, focusRouter: focusRouter)
                        return true
                    }
                    return false
                }

                if let spec = KeyboardCommandCatalog.match(
                    keyCode: ev.keyCode,
                    modifiers: mods,
                    isRepeat: ev.isARepeat,
                    isComposing: false,
                    viewerOpen: focusRouter.isViewerOpen
                ) {
                    dispatcher.dispatch(spec.id, focusRouter: focusRouter)
                    return true
                }
                return false
            }
            return consume ? nil : event
        }
    }

    public func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    deinit {
        if let monitor {
            let m = monitor
            DispatchQueue.main.async { NSEvent.removeMonitor(m) }
        }
    }
}
