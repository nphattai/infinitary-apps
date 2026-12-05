import AppKit
import Carbon
import InfinitaryUI
import SwiftUI
import UniformTypeIdentifiers

/// AppKit `NSTextView` wrapper supporting composer chords (`⌃U/K/W/Y`, `⌘Z`/`⇧⌘Z`), `Enter` action,
/// `↑`/`⌃P` recall, `PageUp`/`PageDown` card scrolling, long-paste auto-chipping, and file drag-and-drop.
public struct ComposerTextView: NSViewRepresentable {
    public let store: ComposerStore
    public let isRecording: Bool
    public let isDisabled: Bool
    public let placeholder: String
    public let onSubmit: @MainActor () -> Void
    public let onScrollCard: @MainActor (Int) -> Void
    public let onDropTargeted: @MainActor (Bool) -> Void
    public let onFocusChanged: @MainActor (Bool) -> Void
    public let onHeightChanged: @MainActor (CGFloat) -> Void
    public let onRegisterFocusRequester: @MainActor (@escaping @MainActor () -> Void) -> Void

    public init(
        store: ComposerStore,
        isRecording: Bool,
        isDisabled: Bool,
        placeholder: String,
        onSubmit: @escaping @MainActor () -> Void,
        onScrollCard: @escaping @MainActor (Int) -> Void = { _ in },
        onDropTargeted: @escaping @MainActor (Bool) -> Void = { _ in },
        onFocusChanged: @escaping @MainActor (Bool) -> Void = { _ in },
        onHeightChanged: @escaping @MainActor (CGFloat) -> Void = { _ in },
        onRegisterFocusRequester: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void = { _ in }
    ) {
        self.store = store
        self.isRecording = isRecording
        self.isDisabled = isDisabled
        self.placeholder = placeholder
        self.onSubmit = onSubmit
        self.onScrollCard = onScrollCard
        self.onDropTargeted = onDropTargeted
        self.onFocusChanged = onFocusChanged
        self.onHeightChanged = onHeightChanged
        self.onRegisterFocusRequester = onRegisterFocusRequester
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    public func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder

        let textView = InfinitaryNSTextView()
        textView.delegate = context.coordinator
        textView.coordinator = context.coordinator
        textView.drawsBackground = false
        textView.isRichText = false
        textView.allowsUndo = false // Custom 200-step ComposerHistory owns undo/redo
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainerInset = NSSize(width: 2, height: 6)
        textView.font = NSFont(name: "SpaceGrotesk-Light", size: 15) ?? NSFont.systemFont(ofSize: 15)
        textView.textColor = NSColor.labelColor
        textView.insertionPointColor = NSColor.labelColor
        textView.registerForDraggedTypes([.fileURL])

        scrollView.documentView = textView
        context.coordinator.textView = textView

        let requester: @MainActor () -> Void = { [weak textView] in
            guard let textView, let window = textView.window else { return }
            window.makeFirstResponder(textView)
        }
        onRegisterFocusRequester(requester)

        return scrollView
    }

    public func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = context.coordinator.textView else { return }
        textView.isEditable = !isDisabled
        textView.isSelectable = !isDisabled
        textView.placeholderText = placeholder

        if textView.string != store.draft {
            context.coordinator.suppressTextChange = true
            textView.string = store.draft
            let nsLen = (store.draft as NSString).length
            let start = max(0, min(store.selectionStart, nsLen))
            let end = max(start, min(store.selectionEnd, nsLen))
            textView.setSelectedRange(NSRange(location: start, length: end - start))
            context.coordinator.suppressTextChange = false
        }
        textView.needsDisplay = true
        context.coordinator.reportContentHeight()
    }

    @MainActor
    public final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerTextView
        weak var textView: InfinitaryNSTextView?
        var suppressTextChange = false
        private var lastKillWasConsecutive = false

        init(parent: ComposerTextView) {
            self.parent = parent
        }

        public func textDidChange(_ notification: Notification) {
            guard !suppressTextChange, let textView else { return }
            lastKillWasConsecutive = false
            let selected = textView.selectedRange()
            parent.store.updateDraft(
                textView.string,
                start: selected.location,
                end: selected.location + selected.length,
                kind: .type
            )
            reportContentHeight()
        }

        public func textViewDidChangeSelection(_ notification: Notification) {
            guard !suppressTextChange, let textView else { return }
            let selected = textView.selectedRange()
            parent.store.noteCaret(start: selected.location, end: selected.location + selected.length)
        }

        public func textDidBeginEditing(_ notification: Notification) {
            parent.onFocusChanged(true)
        }

        public func textDidEndEditing(_ notification: Notification) {
            parent.onFocusChanged(false)
        }

        func reportContentHeight() {
            guard let textView, let layoutManager = textView.layoutManager, let container = textView.textContainer else {
                return
            }
            layoutManager.ensureLayout(for: container)
            let rect = layoutManager.usedRect(for: container)
            let total = rect.height + textView.textContainerInset.height * 2
            parent.onHeightChanged(max(32, total))
        }

        func handleKeyDown(_ event: NSEvent) -> Bool {
            guard let textView else { return false }
            if textView.hasMarkedText() { return false }

            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])

            // Enter / Return handling
            if event.keyCode == UInt16(kVK_Return) || event.keyCode == UInt16(kVK_ANSI_KeypadEnter) {
                let selected = textView.selectedRange()
                let action = ComposerKeys.enterAction(
                    composing: textView.hasMarkedText(),
                    recording: parent.isRecording,
                    meta: mods.contains(.command),
                    ctrl: mods.contains(.control),
                    shift: mods.contains(.shift),
                    alt: mods.contains(.option),
                    isRepeat: event.isARepeat,
                    text: textView.string,
                    caret: selected.location
                )
                switch action {
                case .ignore:
                    return true
                case .send:
                    parent.onSubmit()
                    return true
                case .newline:
                    lastKillWasConsecutive = false
                    let range = textView.selectedRange()
                    let ns = textView.string as NSString
                    let next = ns.replacingCharacters(in: range, with: "\n")
                    let caret = range.location + 1
                    parent.store.updateDraft(next, start: caret, end: caret, kind: .line)
                    syncTextViewSelection()
                    return true
                }
            }

            // Custom Undo / Redo: ⌘Z / ⇧⌘Z
            if mods == [.command], event.keyCode == UInt16(kVK_ANSI_Z) {
                lastKillWasConsecutive = false
                if parent.store.undo() { syncTextViewSelection() }
                return true
            }
            if mods == [.command, .shift], event.keyCode == UInt16(kVK_ANSI_Z) {
                lastKillWasConsecutive = false
                if parent.store.redo() { syncTextViewSelection() }
                return true
            }

            // Recall: ↑ or ⌃P (non-repeat) when empty
            let isRecallUp = (mods.isEmpty && event.keyCode == UInt16(kVK_UpArrow))
                || (mods == [.control] && event.keyCode == UInt16(kVK_ANSI_P))
            if isRecallUp, !event.isARepeat, !parent.isRecording {
                if parent.store.recallLastSent() {
                    syncTextViewSelection()
                    return true
                }
            }

            // Escape drops replacing mode first if active
            if mods.isEmpty && event.keyCode == UInt16(kVK_Escape), parent.store.replacingAskId != nil {
                parent.store.dropReplacing()
                return true
            }

            // Kill chords: ⌃U, ⌃K, ⌃W, ⌃Y
            if mods == [.control] {
                switch event.keyCode {
                case UInt16(kVK_ANSI_U):
                    if parent.store.performKill(.lineBefore, consecutive: lastKillWasConsecutive) {
                        lastKillWasConsecutive = true
                        syncTextViewSelection()
                    }
                    return true
                case UInt16(kVK_ANSI_K):
                    if parent.store.performKill(.lineAfter, consecutive: lastKillWasConsecutive) {
                        lastKillWasConsecutive = true
                        syncTextViewSelection()
                    }
                    return true
                case UInt16(kVK_ANSI_W):
                    if parent.store.performKill(.wordBefore, consecutive: lastKillWasConsecutive) {
                        lastKillWasConsecutive = true
                        syncTextViewSelection()
                    }
                    return true
                case UInt16(kVK_ANSI_Y):
                    lastKillWasConsecutive = false
                    if parent.store.performYank() {
                        syncTextViewSelection()
                    }
                    return true
                default:
                    break
                }
            }

            // Card scroll: PageUp / PageDown
            if mods.isEmpty && event.keyCode == UInt16(kVK_PageUp) {
                parent.onScrollCard(-1)
                return true
            }
            if mods.isEmpty && event.keyCode == UInt16(kVK_PageDown) {
                parent.onScrollCard(1)
                return true
            }

            lastKillWasConsecutive = false
            return false
        }

        func handlePaste() -> Bool {
            let pb = NSPasteboard.general
            if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
               !urls.isEmpty {
                Task { @MainActor in
                    await parent.store.ingestFiles(urls, allowFolderOffer: false)
                }
                return true
            }
            if let text = pb.string(forType: .string) {
                _ = parent.store.handlePasteText(text)
                syncTextViewSelection()
                return true
            }
            return false
        }

        private func syncTextViewSelection() {
            guard let textView else { return }
            suppressTextChange = true
            textView.string = parent.store.draft
            let nsLen = (parent.store.draft as NSString).length
            let start = max(0, min(parent.store.selectionStart, nsLen))
            let end = max(start, min(parent.store.selectionEnd, nsLen))
            textView.setSelectedRange(NSRange(location: start, length: end - start))
            suppressTextChange = false
            reportContentHeight()
        }
    }
}

public final class InfinitaryNSTextView: NSTextView {
    weak var coordinator: ComposerTextView.Coordinator?
    var placeholderText: String = ""

    public override func keyDown(with event: NSEvent) {
        if coordinator?.handleKeyDown(event) == true {
            return
        }
        super.keyDown(with: event)
    }

    public override func paste(_ sender: Any?) {
        if coordinator?.handlePaste() == true {
            return
        }
        super.paste(sender)
    }

    public override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        coordinator?.parent.onDropTargeted(true)
        return .copy
    }

    public override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        coordinator?.parent.onDropTargeted(false)
    }

    public override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        coordinator?.parent.onDropTargeted(false)
        let pb = sender.draggingPasteboard
        guard let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty
        else { return false }
        Task { @MainActor [weak self] in
            await self?.coordinator?.parent.store.ingestFiles(urls, allowFolderOffer: true)
        }
        return true
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if string.isEmpty && !placeholderText.isEmpty {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font ?? NSFont.systemFont(ofSize: 15),
                .foregroundColor: NSColor.placeholderTextColor,
            ]
            let inset = textContainerInset
            let point = NSPoint(x: inset.width + 5, y: inset.height)
            (placeholderText as NSString).draw(at: point, withAttributes: attrs)
        }
    }
}
