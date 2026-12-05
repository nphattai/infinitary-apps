import SwiftUI
import InfinitaryUI

/// INF-589 item 17: an iPhone on its side gives the card the height, so the shell keeps only what reading it needs.
/// Native compact height identifies it, not a keyboard shrinking the window.
@MainActor func phoneOnItsSide(_ vertical: UserInterfaceSizeClass?) -> Bool {
    UIDevice.current.userInterfaceIdiom == .phone && vertical == .compact
}

/// INF-1208's direction A: the layout follows the room the window has, never the kind of device. iPhone Duo is a phone
/// to the code in every pose, yet open it has the room of a small iPad.
enum PhoneLayout {
    /// The Mac's cardPlacement rule in points: regular and unspecified cards yield to a docked stage down to 560;
    /// a card that explicitly asks to be wider gets at least 720. Both leave the normal stage gutters.
    static func cardNeedsPanelRoom(width: String?, stage: CGFloat) -> Bool {
        stage - 2 * PhoneTheme.space4 < (width == "wide" || width == "full" ? 720 : PhoneColumn.width)
    }

    /// The flat book layout uses the card's own reading width. A full-width card takes the room.
    static func readingWidth(_ width: String?) -> CGFloat? {
        switch width {
        case "regular": PhoneColumn.width
        case "full": nil
        default: 800
        }
    }

    /// The sidebar stands beside the stage wherever the window is regular both ways and wider than tall: an iPad on its
    /// side, as before, and an open Duo like a book. A large iPhone on its side is compact in height and keeps the strip.
    static func wide(horizontal: UserInterfaceSizeClass?, vertical: UserInterfaceSizeClass?, size: CGSize) -> Bool {
        horizontal == .regular && vertical == .regular && size.width > size.height
    }

    /// What Home's column keeps clear of a fold running down it: the frames of the window's division regions in the
    /// column's own space, each with Apple's margins, and the column's width. The card and the message box take the wider
    /// side of the fold, so neither crosses it; a fold across the window, or one outside the column, moves nothing.
    /// `PhonePagesLayout` works it out from the workspace's one fold reading as it places each part, so no part reads the
    /// fold in its own frame and moves itself by it, which never settled when a frame fell on a third of a point (INF-4838).
    static func keepOff(folds: [CGRect], width: CGFloat) -> FoldInset {
        var inset = FoldInset()
        for fold in folds where fold.height > fold.width && fold.maxX > 0 && fold.minX < width {
            if width - fold.maxX >= fold.minX { inset.leading = max(inset.leading, fold.maxX) }
            else { inset.trailing = max(inset.trailing, width - fold.minX) }
        }
        return inset
    }
    struct FoldInset: Equatable { var leading: CGFloat = 0; var trailing: CGFloat = 0 }

    /// The folds the layout heeds: every one while Split at the fold is on, none while it is off, so an open Duo then
    /// lays out as an iPad does, its sidebar at the iPad's share and Home's card centred across the fold.
    static func heeded(folds: [CGRect], split: Bool) -> [CGRect] { split ? folds : [] }

    /// Whether a window's division regions hold a fold running down it, as an iPhone Duo open like a book has.
    static func foldsDown(_ folds: [CGRect]) -> Bool { folds.contains { $0.height > $0.width } }

    /// The sidebar's width in the wide layout: the iPad's share of the window, or, where a fold runs down the window past
    /// that share, the room up to the fold, so the sidebar fills the page left of it and Home the page right of it, with
    /// no strip of empty stage between the sidebar and the fold. Folds are the window's division regions in the
    /// workspace's own space, each with Apple's margins.
    static func sidebarWidth(width: CGFloat, folds: [CGRect]) -> CGFloat {
        foldPage(width: width, folds: folds) ?? min(320, width * 0.32)
    }

    /// Where the page left of a fold running down the window ends, when that fold stands past the sidebar's usual share;
    /// none on a window with no such fold. INF-1208's direction C opens a record in the panel's place on that page.
    static func foldPage(width: CGFloat, folds: [CGRect]) -> CGFloat? {
        let share = min(320, width * 0.32)
        return folds.filter { $0.height > $0.width && $0.minX > share && $0.maxX < width }.map(\.minX).min()
    }
}

/// INF-1208's direction A: whether a keyboard-will-show notice brings a keyboard on screen. When an iPhone Duo turns, or
/// its window moves between its displays, iOS posts one though no keyboard comes: its keyboard frame has no height, or,
/// once a keyboard has shown in the other pose, it carries that keyboard's frame into the turned window (INF-5183), and
/// no will-hide follows either. The Done button and the message box's keyboard flag leave such a notice alone: a
/// keyboard comes with height, and only for something that takes text. A notice with no frame is believed.
@MainActor func phoneKeyboardArrives(_ note: Notification, takesText: Bool = phoneFocusTakesText()) -> Bool {
    guard takesText else { return false }
    guard let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue else { return true }
    return end.height > 0
}

/// Whether what holds the keyboard's focus in one of the app's windows takes text, as a field or a card's body does;
/// iOS brings a keyboard for nothing else, so the view that only takes the open Duo's panel keys brings none.
@MainActor func phoneFocusTakesText() -> Bool {
    UIApplication.shared.connectedScenes.contains { scene in
        (scene as? UIWindowScene)?.windows.contains { $0.phoneFocusTakesText } ?? false
    }
}

extension UIView {
    var phoneFocusTakesText: Bool { phoneFirstResponder() is UIKeyInput }
}
