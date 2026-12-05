#if canImport(AppKit)
import AppKit
import SwiftUI

/// Transparent AppKit `NSButton` backing for SwiftUI buttons on macOS so AppKit accessibility,
/// VoiceOver, keyboard navigation, and mouse clicks all drive the same action while keeping
/// `PhoneChoiceStyle` visuals intact.
@MainActor
private final class PhoneAppKitBackingButtonCell: NSButtonCell {
    override func performClick(_ sender: Any?) {
        guard isEnabled, let control = controlView as? NSControl else { return }
        control.sendAction(action, to: target)
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, let control = controlView as? NSControl else { return false }
        return control.sendAction(action, to: target)
    }
}

@MainActor
public final class PhoneAppKitBackingButton: NSButton {
    public override class var cellClass: AnyClass? {
        get { PhoneAppKitBackingButtonCell.self }
        set {}
    }

    public override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    public override func performClick(_ sender: Any?) {
        guard isEnabled else { return }
        sendAction(action, to: target)
    }

    public override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        return sendAction(action, to: target)
    }
}

public struct PhoneAppKitButtonOverlay: NSViewRepresentable {
    public let identifier: String
    public let title: String
    public let action: @MainActor () -> Void
    @Environment(\.isEnabled) private var isEnabled

    public init(identifier: String, title: String, action: @escaping @MainActor () -> Void) {
        self.identifier = identifier
        self.title = title
        self.action = action
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(action: action)
    }

    public func makeNSView(context: Context) -> PhoneAppKitBackingButton {
        let button = PhoneAppKitBackingButton(frame: .zero)
        button.title = ""
        button.target = context.coordinator
        button.action = #selector(Coordinator.handlePress(_:))
        button.isBordered = false
        button.isTransparent = true
        button.focusRingType = .none
        button.setButtonType(.momentaryPushIn)
        updateNSView(button, context: context)
        return button
    }

    public func updateNSView(_ button: PhoneAppKitBackingButton, context: Context) {
        context.coordinator.action = action
        button.isEnabled = isEnabled
        button.setAccessibilityIdentifier(identifier)
        button.setAccessibilityLabel(title)
        button.setAccessibilityTitle(title)
    }

    public static func dismantleNSView(_ nsView: PhoneAppKitBackingButton, coordinator: Coordinator) {
        nsView.target = nil
        nsView.action = nil
        coordinator.action = {}
    }

    public func sizeThatFits(_ proposal: ProposedViewSize, nsView: PhoneAppKitBackingButton, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        return CGSize(width: width, height: height)
    }

    @MainActor
    public final class Coordinator: NSObject {
        public var action: @MainActor () -> Void

        public init(action: @escaping @MainActor () -> Void) {
            self.action = action
        }

        @objc public func handlePress(_ sender: NSButton) {
            guard sender.isEnabled else { return }
            action()
        }
    }
}

/// Non-hit-testing AppKit static-text backing `NSView` so SwiftUI `Text` labels preserve exact
/// typography and layout while exposing `AXStaticText` (`identifier`, `value`, `label`) in AppKit.
@MainActor
public final class PhoneAppKitStaticTextView: NSView {
    public override var isFlipped: Bool { true }

    public override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

public struct PhoneAppKitStaticTextOverlay: NSViewRepresentable {
    public let identifier: String
    public let value: String

    public init(identifier: String, value: String) {
        self.identifier = identifier
        self.value = value
    }

    public func makeNSView(context: Context) -> PhoneAppKitStaticTextView {
        let view = PhoneAppKitStaticTextView()
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.staticText)
        updateNSView(view, context: context)
        return view
    }

    public func updateNSView(_ view: PhoneAppKitStaticTextView, context: Context) {
        view.setAccessibilityIdentifier(identifier)
        view.setAccessibilityValue(value)
        view.setAccessibilityLabel(value)
    }

    public func sizeThatFits(_ proposal: ProposedViewSize, nsView: PhoneAppKitStaticTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        return CGSize(width: width, height: height)
    }
}

extension View {
    /// Backs a SwiftUI button with a transparent AppKit `NSButton` preserving visual styling and `isEnabled`.
    public func phoneAppKitButton(
        identifier: String,
        title: String,
        action: @escaping @MainActor () -> Void
    ) -> some View {
        accessibilityHidden(true)
            .overlay {
                PhoneAppKitButtonOverlay(identifier: identifier, title: title, action: action)
            }
    }

    /// Backs a SwiftUI text view with a non-blocking AppKit `AXStaticText` `NSView`.
    public func phoneAppKitStaticText(
        identifier: String,
        value: String
    ) -> some View {
        accessibilityHidden(true)
            .overlay {
                PhoneAppKitStaticTextOverlay(identifier: identifier, value: value)
            }
    }
}
#endif
