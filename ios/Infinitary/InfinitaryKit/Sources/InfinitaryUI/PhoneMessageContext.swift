import Foundation
import InfinitaryKit
import Observation

/// Only the entry actually on screen points a message at its card or task.
@MainActor @Observable public final class PhoneMessageContext {
    public enum Card: Equatable, Sendable { case current(String), past(String) }
    public var card: Card?
    public var cardsVisible = true
    public var taskID: String?
    /// INF-1517: a card a Tasks row brought back, shown on Home once the computer's stack holds it again.
    public var restoring: String?
    /// INF-1524: a task key pressed on a card, for Tasks to open its record.
    public var openTask: String?
    /// INF-2935: a closed card a task record's Cards row read again, for Home to show as a past card.
    public var pastCard: String?
    /// INF-3830 piece 3: a task a panel pointed at from the captain's own tap, for Tasks to open as a row's tap opens
    /// it, or straight to its record.
    public struct PointTask: Equatable, Sendable {
        public let id: String
        public let record: Bool
        public init(id: String, record: Bool) { self.id = id; self.record = record }
    }
    public var pointTask: PointTask?
    /// INF-3830 piece 3: a card Home brings forward, the computer's or one of a panel's own (`PhonePanelsModel`).
    public var showOnHome: String?
    /// INF-1208's direction C: Tasks shows a record in the panel's place, so the sidebar's picker makes way for its back.
    public var recordInPlace = false
    /// The captain's Maximize card: a side panel shares the window with Home, so the shown card offers its size control.
    public var cardSizeOffered = false
    /// Home shows a card, the computer's or a panel's own, which a maximized card needs; with none the split shows.
    public var cardShown = false
    public var cardWidth: String?
    public var cardFirst = false
    public var replyTucked = false
    /// INF-1524: a card's draft button, or a panel's `point.draft`, for the message box to take its words, unsent.
    public var draft: String?
    /// A panel's `point.openSettings`, for Settings to open there.
    public var openSettings: PhoneSettingsPlace?
    /// INF-2568: the software keyboard is up, and a card's reply field, or a text box in its body (INF-3427), holds its
    /// focus; a phone on its side then has no room for the pager (`PhoneCards`).
    public var keyboardUp = false
    public var replyFocused = false
    /// INF-1208's direction C: the message box holds the keyboard's focus.
    public var composerFocused = false
    /// INF-7417: the widget's message box asked for the message box, ready to type.
    public var focusComposer = false
    /// INF-1208's direction C: a panel's own text field holds the keyboard's focus on a foldable's pages.
    public var panelFieldFocused = false
    /// INF-1208's direction C: a text box in a panel's own card on Home holds the keyboard's focus, which places a
    /// foldable's pages as the message box does.
    public var panelCardTyping = false
    /// The shown card's bring rows take Tab, the arrows, Space and Return (`PhoneCardBring.swift`), so the open Duo's
    /// panel button steps aside for them.
    public var bringRowsTakeKeys = false
    /// INF-3468, the captain: "hide pager and everything below the card (the main chat input etc) to make more space.
    /// they come back when the keyboard gets collapsed". On every device, upright or on its side, while a text box in the
    /// shown card holds the keyboard, the pager and the message box with its last turn step aside for the card, a
    /// computer's card or a panel's own card (INF-4350).
    public var composerAside: Bool { keyboardUp && (replyFocused || panelCardTyping) }
    /// The captain's Approve and build on comfortable Apple Pencil input: where the Pencil's move rule puts the message
    /// box (`PhonePencilPlacement`), and when a touch last came down and whether it was the Pencil, so a field's focus
    /// knows what gave it. Held only while Infinitary runs.
    public var pencil = PhonePencilPlacement()
    public var lastTouch: (pencil: Bool, at: Date)?
    /// The message box stands at the top with a Pencil in hand, so it and a card's reply field keep four lines of room.
    public var pencilRoom = false
    /// Whether the touch that just gave a field focus was the Pencil's: one down under a second ago. A hardware key or a
    /// trackpad gives focus with no Pencil touch.
    public var focusFromPencil: Bool {
        guard let lastTouch else { return false }
        return lastTouch.pencil && Date().timeIntervalSince(lastTouch.at) < 1
    }
    /// INF-2820 piece 2: the project the phone is focused on, which every message and card reply says to the first
    /// mate as a window's focus does; nil at All projects, which says nothing.
    public var projectFocus: String?
    public var fields: [String: String] {
        var fields: [String: String] = projectFocus.map { ["focusedProjectId": $0] } ?? [:]
        if let taskID { fields["taskId"] = taskID; return fields }
        guard cardsVisible else { return fields }
        switch card {
        case .current(let id): fields["visibleCardId"] = id
        case .past(let id): fields["pastCardId"] = id
        case nil: break
        }
        return fields
    }

    public init() {}
}
