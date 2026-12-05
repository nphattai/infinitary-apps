import InfinitaryKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// INF-2566: the crew answer touch and accessibility from the frame the render thread last drew, read only when a
/// touch or an accessibility query arrives, so the main thread no longer lays out a button per crewmate every frame.
/// Each crewmate and program keeps its 44-point square, nearer centers winning where squares overlap (`PhoneTouchCell`).
public struct PhoneSceneTouches {
    public let crew: PhoneSceneMotion
    public let roster: PhoneSceneRoster
    public let offset: CGSize
    public let selection: String?
    public let open: (PhoneTask, String) -> Void

    public init(crew: PhoneSceneMotion, roster: PhoneSceneRoster, offset: CGSize, selection: String?, open: @escaping (PhoneTask, String) -> Void) {
        self.crew = crew; self.roster = roster; self.offset = offset; self.selection = selection; self.open = open
    }
}

#if canImport(UIKit)
extension PhoneSceneTouches: UIViewRepresentable {
    public func makeUIView(context: Context) -> PhoneSceneTouchView { PhoneSceneTouchView(crew: crew) }
    public func updateUIView(_ view: PhoneSceneTouchView, context: Context) {
        view.roster = roster; view.offset = offset; view.selection = selection; view.open = open; view.latestRead = nil
    }
}

public final class PhoneSceneTouchView: UIView, UIGestureRecognizerDelegate {
    public struct Target {
        public let id: String, task: PhoneTask, computer: String, point: CGPoint, label: String, words: String
    }
    public let crew: PhoneSceneMotion
    public var roster: PhoneSceneRoster?
    public var offset = CGSize.zero
    public var selection: String?
    public var open: (PhoneTask, String) -> Void = { _, _ in }
    private var elements: [String: Element] = [:]
    public var latestRead: (at: Double, targets: [Target])?

    public init(crew: PhoneSceneMotion) {
        self.crew = crew
        super.init(frame: .zero)
        backgroundColor = .clear
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.delegate = self
        addGestureRecognizer(tap)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Every crewmate and program `frame` drew (the last frame by default), in content coordinates, in the roster's order.
    public func targets(in drawn: PhoneSceneMotion.Frame? = nil) -> [Target] {
        guard let drawn else {
            // One accessibility query asks every crewmate for each of its attributes; they share one reading of the
            // latest frame within a display frame, rather than building every target again for each attribute.
            let now = ProcessInfo.processInfo.systemUptime
            if let read = latestRead, now - read.at < 1.0 / 120 { return read.targets }
            let targets = targets(in: crew.current)
            latestRead = (now, targets)
            return targets
        }
        guard let roster else { return [] }
        let frame = drawn
        let glyphs = frame.glyphs.map { glyph -> (Target, Int) in
            let computer = roster.computers.first { $0.id == glyph.group }
            let words = computer.map { PhoneSceneRoster.words(glyph.task, computer: $0) } ?? glyph.task.state
            return (Target(id: glyph.task.id, task: glyph.task, computer: glyph.group, point: shifted(glyph.point),
                           label: glyph.task.key + ", " + glyph.task.title, words: words), roster.order[glyph.task.id] ?? roster.tasks.count)
        }
        let marks = frame.marks.map { mark -> (Target, Int) in
            (Target(id: mark.id, task: mark.task, computer: mark.computerID, point: shifted(mark.point), label: mark.task.key + ", " + mark.task.title,
                    words: PhoneMessages.phoneSceneProgramParts(count: mark.parts.count)), roster.order[mark.task.id] ?? roster.tasks.count)
        }
        return (glyphs + marks).sorted { $0.1 == $1.1 ? $0.0.id < $1.0.id : $0.1 < $1.1 }.map(\.0)
    }
    private func shifted(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x + offset.width, y: point.y + offset.height) }

    /// The target whose 44-point square holds the point, the nearer center winning where squares overlap.
    public func target(at point: CGPoint, in drawn: PhoneSceneMotion.Frame? = nil) -> Target? {
        let all = targets(in: drawn), centers = all.map(\.point)
        return all.first { target in
            PhoneTouchCell(center: target.point, neighbors: centers).path(in: Self.square(target.point)).contains(point)
        }
    }
    public static func square(_ point: CGPoint) -> CGRect { CGRect(x: point.x - 22, y: point.y - 22, width: 44, height: 44) }

    /// Where and when the finger landed. The tap is recognized only as the finger lifts, while the crew keep moving on
    /// the render thread; the crewmate under the finger is the one the frame on screen at touch-down drew there, as a
    /// button under the finger is chosen at touch-down. The tap recognizer receives each touch as it lands, so it reads
    /// the landing. The view's own touchesBegan cannot: the scroller holds a touch back from the view, so a quick tap is
    /// recognized before the view hears it land, while a drag the scroller takes over is heard landing and never taps.
    /// The next tap then opened the crewmate where that drag had started, not the one under the finger.
    private var landed: (point: CGPoint, at: Double)?
    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        landed = (touch.location(in: self), touch.timestamp)
        return true
    }

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        let point = recognizer.location(in: self)
        let found = landed.flatMap { target(at: $0.point, in: crew.frame(at: $0.at)) } ?? target(at: point)
        landed = nil
        guard let target = found else { return }
        open(target.task, target.computer)
    }

    // MARK: accessibility

    public override var isAccessibilityElement: Bool { get { false } set {} }
    public override var accessibilityElements: [Any]? {
        get {
            let all = targets()
            var kept: [String: Element] = [:]
            let list = all.map { target -> Element in
                let element = elements[target.id] ?? Element(accessibilityContainer: self)
                element.id = target.id
                kept[target.id] = element
                return element
            }
            elements = kept
            return list
        }
        set {}
    }

    /// One crewmate or program, reading its place and words from the latest frame each time it is asked.
    public final class Element: UIAccessibilityElement {
        public var id = ""
        private var view: PhoneSceneTouchView? { accessibilityContainer as? PhoneSceneTouchView }
        private var target: Target? { view?.targets().first { $0.id == id } }
        public override var accessibilityIdentifier: String? { get { "crew-task-" + id } set {} }
        public override var accessibilityLabel: String? { get { target?.label } set {} }
        public override var accessibilityValue: String? {
            get { target.map { view?.selection == id ? PhoneMessages.phoneSceneSelected(words: $0.words) : $0.words } }
            set {}
        }
        public override var accessibilityTraits: UIAccessibilityTraits {
            get { view?.selection == id ? [.button, .selected] : .button }
            set {}
        }
        public override var accessibilityFrameInContainerSpace: CGRect {
            get { target.map { PhoneSceneTouchView.square($0.point) } ?? .zero }
            set {}
        }
        public override var accessibilityFrame: CGRect {
            get {
                guard let view, let target else { return .zero }
                return UIAccessibility.convertToScreenCoordinates(PhoneSceneTouchView.square(target.point), in: view)
            }
            set {}
        }
        public override func accessibilityActivate() -> Bool {
            guard let target else { return false }
            view?.open(target.task, target.computer)
            return true
        }
    }
}
#elseif canImport(AppKit)
extension PhoneSceneTouches: NSViewRepresentable {
    public func makeNSView(context: Context) -> PhoneSceneTouchView { PhoneSceneTouchView(crew: crew) }
    public func updateNSView(_ view: PhoneSceneTouchView, context: Context) {
        view.roster = roster; view.offset = offset; view.selection = selection; view.open = open; view.latestRead = nil
    }
}

public final class PhoneSceneTouchView: NSView, NSGestureRecognizerDelegate {
    public struct Target {
        public let id: String, task: PhoneTask, computer: String, point: CGPoint, label: String, words: String
    }
    public let crew: PhoneSceneMotion
    public var roster: PhoneSceneRoster?
    public var offset = CGSize.zero
    public var selection: String?
    public var open: (PhoneTask, String) -> Void = { _, _ in }
    private var elements: [String: Element] = [:]
    public var latestRead: (at: Double, targets: [Target])?

    public override var isFlipped: Bool { true }

    public init(crew: PhoneSceneMotion) {
        self.crew = crew
        super.init(frame: .zero)
        let click = NSClickGestureRecognizer(target: self, action: #selector(clicked(_:)))
        click.delegate = self
        addGestureRecognizer(click)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Every crewmate and program `frame` drew (the last frame by default), in content coordinates, in the roster's order.
    public func targets(in drawn: PhoneSceneMotion.Frame? = nil) -> [Target] {
        guard let drawn else {
            let now = ProcessInfo.processInfo.systemUptime
            if let read = latestRead, now - read.at < 1.0 / 120 { return read.targets }
            let targets = targets(in: crew.current)
            latestRead = (now, targets)
            return targets
        }
        guard let roster else { return [] }
        let frame = drawn
        let glyphs = frame.glyphs.map { glyph -> (Target, Int) in
            let computer = roster.computers.first { $0.id == glyph.group }
            let words = computer.map { PhoneSceneRoster.words(glyph.task, computer: $0) } ?? glyph.task.state
            return (Target(id: glyph.task.id, task: glyph.task, computer: glyph.group, point: shifted(glyph.point),
                           label: glyph.task.key + ", " + glyph.task.title, words: words), roster.order[glyph.task.id] ?? roster.tasks.count)
        }
        let marks = frame.marks.map { mark -> (Target, Int) in
            (Target(id: mark.id, task: mark.task, computer: mark.computerID, point: shifted(mark.point), label: mark.task.key + ", " + mark.task.title,
                    words: PhoneMessages.phoneSceneProgramParts(count: mark.parts.count)), roster.order[mark.task.id] ?? roster.tasks.count)
        }
        return (glyphs + marks).sorted { $0.1 == $1.1 ? $0.0.id < $1.0.id : $0.1 < $1.1 }.map(\.0)
    }
    private func shifted(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x + offset.width, y: point.y + offset.height) }

    /// The target whose 44-point square holds the point, the nearer center winning where squares overlap.
    public func target(at point: CGPoint, in drawn: PhoneSceneMotion.Frame? = nil) -> Target? {
        let all = targets(in: drawn), centers = all.map(\.point)
        return all.first { target in
            PhoneTouchCell(center: target.point, neighbors: centers).path(in: Self.square(target.point)).contains(point)
        }
    }
    public static func square(_ point: CGPoint) -> CGRect { CGRect(x: point.x - 22, y: point.y - 22, width: 44, height: 44) }

    private var landed: (point: CGPoint, at: Double)?
    public func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer, shouldAttemptToRecognizeWith event: NSEvent) -> Bool {
        landed = (convert(event.locationInWindow, from: nil), event.timestamp)
        return true
    }

    @objc private func clicked(_ recognizer: NSClickGestureRecognizer) {
        let point = recognizer.location(in: self)
        let found = landed.flatMap { target(at: $0.point, in: crew.frame(at: $0.at)) } ?? target(at: point)
        landed = nil
        guard let target = found else { return }
        open(target.task, target.computer)
    }

    // MARK: accessibility

    public override func isAccessibilityElement() -> Bool { false }
    public override func accessibilityChildren() -> [Any]? {
        let all = targets()
        var kept: [String: Element] = [:]
        let list = all.map { target -> Element in
            let element = elements[target.id] ?? Element(view: self, id: target.id)
            element.id = target.id
            kept[target.id] = element
            return element
        }
        elements = kept
        return list
    }

    /// One crewmate or program, reading its place and words from the latest frame each time it is asked.
    public final class Element: NSAccessibilityElement {
        nonisolated(unsafe) weak var view: PhoneSceneTouchView?
        public nonisolated(unsafe) var id = ""

        init(view: PhoneSceneTouchView, id: String) {
            self.view = view
            self.id = id
            super.init()
            setAccessibilityParent(view)
            setAccessibilityRole(.button)
        }

        @MainActor private static func target(in view: PhoneSceneTouchView?, id: String) -> Target? {
            view?.targets().first { $0.id == id }
        }

        public override func isAccessibilityElement() -> Bool { true }
        public override func accessibilityIdentifier() -> String { "crew-task-" + id }
        public override func accessibilityLabel() -> String? {
            let view = self.view, id = self.id
            return MainActor.assumeIsolated { Self.target(in: view, id: id)?.label }
        }
        public override func accessibilityValue() -> Any? {
            let view = self.view, id = self.id
            let value: String? = MainActor.assumeIsolated {
                Self.target(in: view, id: id).map { view?.selection == id ? PhoneMessages.phoneSceneSelected(words: $0.words) : $0.words }
            }
            return value
        }
        public override func isAccessibilitySelected() -> Bool {
            let view = self.view, id = self.id
            return MainActor.assumeIsolated { view?.selection == id }
        }
        public override func accessibilityFrame() -> NSRect {
            let view = self.view, id = self.id
            return MainActor.assumeIsolated {
                guard let view, let target = Self.target(in: view, id: id) else { return .zero }
                let rect = PhoneSceneTouchView.square(target.point)
                guard let window = view.window else { return view.convert(rect, to: nil) }
                return window.convertToScreen(view.convert(rect, to: nil))
            }
        }
        public override func accessibilityPerformPress() -> Bool {
            let view = self.view, id = self.id
            return MainActor.assumeIsolated {
                guard let target = Self.target(in: view, id: id) else { return false }
                view?.open(target.task, target.computer)
                return true
            }
        }
    }
}
#endif
