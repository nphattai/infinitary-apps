import InfinitaryKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// The empty card stage keeps the desktop's formations, its orbits scaled so eight crewmates fit an upright iPhone. Touch pans the scene instead of paging computers.
public struct PhoneCrewScene<RecordContent: View>: View {
    public let session: ReadOnlySession
    /// The scroller's offset, read on input; the renderer takes it straight from the scroller, never through a body update.
    /// Home's stage keeps it, since the scene is drawn fresh each time the last card leaves (INF-7472).
    public let pan: PanReading
    public let cardsVisible: Bool
    public let recordInPlace: Bool
    public let onDismissKeyboard: @MainActor () -> Void
    public let onTaskID: @MainActor (String?) -> Void
    public let onPointTask: @MainActor (String) -> Void
    @ViewBuilder public let recordContent: (PhoneTask, @escaping @MainActor () -> Void) -> RecordContent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    /// INF-2566: the scene's motion and drawing live on their own render thread; this view only hands it inputs.
    @State private var renderer = PhoneSceneRenderer()
    @State private var rosters = PhoneSceneRoster.Cache()
    @State private var visible = false
    @State private var preview: PhoneTask?
    @State private var computerPreview: String?
    @State private var previewComputer: String?
    @State private var record: PhoneTask?
    @State private var position = ScrollPosition()
    @State private var browsing = false
    @State private var selectedCrew: String?

    public init(
        session: ReadOnlySession,
        pan: PanReading,
        cardsVisible: Bool = true,
        recordInPlace: Bool = false,
        onDismissKeyboard: @escaping @MainActor () -> Void = {},
        onTaskID: @escaping @MainActor (String?) -> Void = { _ in },
        onPointTask: @escaping @MainActor (String) -> Void = { _ in },
        @ViewBuilder recordContent: @escaping (PhoneTask, @escaping @MainActor () -> Void) -> RecordContent
    ) {
        self.session = session
        self.pan = pan
        self.cardsVisible = cardsVisible
        self.recordInPlace = recordInPlace
        self.onDismissKeyboard = onDismissKeyboard
        self.onTaskID = onTaskID
        self.onPointTask = onPointTask
        self.recordContent = recordContent
    }

    public var body: some View {
        let roster = rosters.read(board: session.board, presence: session.computers, homeName: session.mac.name,
                                  inReach: session.contact == "in-reach", generation: session.sceneGeneration, revision: session.workRevision,
                                  grouping: session.crewGrouping, focus: session.projectFocus)
        let still = reduceMotion || phase != .active || !cardsVisible || !visible || record != nil
        GeometryReader { geometry in
            let viewport = PhoneSceneViewport(scene: CGSize(width: roster.width, height: roster.height),
                                              home: CGPoint(x: roster.homeX, y: roster.height / 2),
                                              size: geometry.size, generation: roster.generation)
            ScrollView(geometry.size.height < roster.height ? [.horizontal, .vertical] : [.horizontal]) {
                PhoneSceneControls(roster: roster, crew: renderer.crew, state: session.firstmateBusy ? .working : .idle, observed: session.firstmateObserved,
                                   offset: viewport.offset, preview: $preview, computerPreview: $computerPreview, previewComputer: $previewComputer, selection: selectedCrew)
                    .frame(width: viewport.content.width, height: viewport.content.height)
            }
            .scrollPosition($position).defaultScrollAnchor(.topLeading)
            // The captain pans the scene by touch; scroll bars at its edges say nothing (INF-1328).
            .scrollIndicators(.hidden)
            .onScrollGeometryChange(for: CGPoint.self) { $0.contentOffset } action: { old, point in
                // A fresh scroller reports its zero once as it appears, before the scene's opening placement; that is no
                // place the captain left, so only a move is read (INF-7472).
                guard point != old else { return }
                pan.point = point; pan.viewport = viewport; renderer.pan(to: point)
            }
            // INF-3462, the captain's "never clipped": the scroller takes touch in the middle space only, and Home draws
            // the scene under everything else across its whole window (`PhoneSceneBackdrop`), lined up with this frame.
            .anchorPreference(key: PhoneSceneBackdrop.Key.self, value: .bounds) { stage in
                PhoneSceneBackdrop(stage: stage, renderer: renderer, roster: roster, state: session.firstmateBusy ? .working : .idle,
                                   fold: CharacterFold(folding: session.firstmateFolding, starts: session.firstmateFoldStarts), still: still,
                                   running: !still && preview == nil, offset: viewport.offset, selection: selectedCrew,
                                   bracketed: preview.map { ($0.id, previewComputer ?? roster.groupID($0)) },
                                   lit: PhoneFocusLight.project(held: session.projectFocus, rested: rested(roster)
                                       .map { roster.byProject ? PhoneSceneRoster.computerID($0) : $0.projectId }),
                                   litComputer: roster.byProject && rested(roster) != nil)
            }
            .overlay {
                RoundedRectangle(cornerRadius: PhoneTheme.controlRadius)
                    .stroke(browsing ? PhoneTheme.accent : .clear, lineWidth: 1.5)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .background { keyboardCommands(roster: roster, viewport: viewport) }
            .accessibilityLabel(PhoneMessages.phoneSceneLabel())
            .accessibilityValue(browsing ? PhoneMessages.phoneSceneBrowsing() : PhoneMessages.phoneSceneNotBrowsing())
            .accessibilityHint(PhoneMessages.phoneSceneHint())
            .accessibilityIdentifier("crew-scene")
            .onAppear { place(viewport.placing(pan.point, readIn: pan.viewport), in: viewport) }
            // A fresh scene's opening scroll has not landed yet when the message area resizes the stage, so the place comes
            // from the place the scene last read or asked for and its own viewport, never from the new scroller's zero (INF-7472).
            .onChange(of: viewport) { old, new in
                let next = new.placing(pan.point, readIn: pan.viewport)
                if next != pan.point { position.scrollTo(point: next) }
                pan.point = next; pan.viewport = new
                if old.generation != new.generation { preview = nil; computerPreview = nil; previewComputer = nil; stopBrowsing() }
            }
            .onChange(of: roster.sequence) { _, _ in
                if let selectedCrew, !keyboardTargets(roster: roster).contains(where: { $0.id == selectedCrew }) { self.selectedCrew = nil }
                // An open summary follows its task's newest row while the task is on the board, whatever its state, since
                // a key in the summary can show a task that has no glyph.
                if let selected = preview { preview = roster.allTasks.first { $0.id == selected.id } }
                if let id = computerPreview, !roster.computers.contains(where: { $0.id == id }) { computerPreview = nil }
            }
            .overlay(alignment: .bottom) {
                if let id = computerPreview, let computer = roster.computers.first(where: { $0.id == id }) {
                    ScrollView { computerCard(computer) }.defaultScrollAnchor(.bottom, for: .alignment).frame(maxWidth: 364, maxHeight: max(44, geometry.size.height - 2 * PhoneTheme.space3))
                        .padding(PhoneTheme.space3)
                }
            }
        }
        .onAppear { visible = true; syncClock() }
        .onDisappear { visible = false; stopBrowsing(); syncClock(); CharacterCues.left(renderer.character) }
        .onChange(of: phase) { _, _ in if phase != .active { stopBrowsing() }; syncClock() }
        .onChange(of: reduceMotion) { _, _ in syncClock() }
        .onChange(of: cardsVisible) { _, _ in if !cardsVisible { stopBrowsing() }; syncClock() }
        .onChange(of: record?.id) { _, _ in if record != nil { stopBrowsing() }; syncClock() }
        .onChange(of: preview?.id) { _, _ in if preview != nil { stopBrowsing() }; syncClock() }
        .onChange(of: computerPreview) { _, _ in if computerPreview != nil { stopBrowsing() } }
        #if canImport(UIKit)
        .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { _ in stopBrowsing() }
        .onReceive(NotificationCenter.default.publisher(for: UITextView.textDidBeginEditingNotification)) { _ in stopBrowsing() }
        #elseif canImport(AppKit)
        .onReceive(NotificationCenter.default.publisher(for: NSText.didBeginEditingNotification)) { _ in stopBrowsing() }
        #endif
        // INF-1926: a crewmate's summary is the system's standard sheet; Open task swaps it for the task record.
        .sheet(item: sheet, onDismiss: { if record == nil && !recordInPlace { onTaskID(nil) } }) { shown in
            switch shown {
            case .summary(let task):
                PhoneCrewSummary(session: session, task: task, tasks: roster.allTasks,
                                 show: { task in preview = task; previewComputer = roster.groupID(task) },
                                 open: { task in
                                     // INF-1208's direction C: on a foldable's pages the record opens in the Tasks
                                     // panel's place, as a panel's own press opens it, never as a sheet over both pages.
                                     if recordInPlace {
                                         preview = nil; previewComputer = nil
                                         onPointTask(task.id)
                                     } else {
                                         record = task; preview = nil; onTaskID(task.id)
                                     }
                                 },
                                 close: { preview = nil; previewComputer = nil })
                    .presentationDetents([.medium, .large]).presentationDragIndicator(.visible).phoneSheetSurface()
                    .tint(PhoneTheme.accent)
            case .record(let task):
                recordContent(task) { record = nil }
            }
        }
    }
    /// Asks the scroller for `point` and keeps it as the scene's place in `viewport` until the scroller reads where it landed.
    private func place(_ point: CGPoint, in viewport: PhoneSceneViewport) {
        position.scrollTo(point: point); pan.point = point; pan.viewport = viewport
    }

    private enum Sheet: Identifiable {
        /// One summary sheet whichever task it shows, so a running part or a blocker replaces the words in place. It carries
        /// its task, so the sheet keeps its words while it slides away after the preview has closed.
        case summary(PhoneTask)
        case record(PhoneTask)
        var id: String {
            switch self {
            case .summary: "summary"
            case .record(let task): "record-" + task.id
            }
        }
    }
    private var sheet: Binding<Sheet?> {
        Binding(get: { record.map(Sheet.record) ?? preview.map(Sheet.summary) },
                set: { if $0 == nil { record = nil; preview = nil; previewComputer = nil } })
    }
    @ViewBuilder private func keyboardCommands(roster: PhoneSceneRoster, viewport: PhoneSceneViewport) -> some View {
        if visible && cardsVisible && phase == .active && record == nil && preview == nil && computerPreview == nil {
            Button(PhoneMessages.phoneSceneBrowse()) { onDismissKeyboard(); browsing = true; selectedCrew = nil }
                .keyboardShortcut("c", modifiers: [.command, .shift]).hidden()
            // Unmodified keys reach the app only as priority commands of the current first responder.
            // The scene holds that ownership only while browsing and releases it with every stop.
            PhoneBrowsingKeys(active: browsing) { key in
                switch key {
                case .left: panBy(x: -44, y: 0, viewport: viewport)
                case .right: panBy(x: 44, y: 0, viewport: viewport)
                case .up: panBy(x: 0, y: -44, viewport: viewport)
                case .down: panBy(x: 0, y: 44, viewport: viewport)
                case .next: browseNext(roster: roster, viewport: viewport)
                case .open: openSelected(roster: roster)
                case .stop: stopBrowsing()
                }
            }.frame(width: 0, height: 0).accessibilityHidden(true)
        }
    }
    // INF-1066 / INF-1147: app-owned browsing, never UIKit's unreliable scene focus.
    // Read the drawing owner's current positions only on input; the shell still observes no display tick.
    private struct KeyboardTarget {
        let id: String, task: PhoneTask, computer: String, point: CGPoint
    }
    /// The crewmate whose summary is open, or that crew browsing selects: its light replaces the held focus's.
    private func rested(_ roster: PhoneSceneRoster) -> PhoneTask? { preview ?? selectedCrew.flatMap { roster.task(selected: $0) } }
    private func keyboardTargets(roster: PhoneSceneRoster) -> [KeyboardTarget] {
        let glyphs = renderer.crew.current.glyphs.filter { roster.order[$0.task.id] != nil }.map {
            KeyboardTarget(id: $0.task.id, task: $0.task, computer: $0.group, point: $0.point)
        }
        let marks = renderer.crew.current.marks.filter { mark in
            roster.computers.contains { $0.id == mark.computerID && $0.programs.contains { $0.id == mark.task.id } }
        }.map { KeyboardTarget(id: $0.id, task: $0.task, computer: $0.computerID, point: $0.point) }
        return (glyphs + marks).sorted {
            let left = roster.order[$0.task.id] ?? roster.tasks.count, right = roster.order[$1.task.id] ?? roster.tasks.count
            return left == right ? $0.id < $1.id : left < right
        }
    }
    private func panBy(x: CGFloat, y: CGFloat, viewport: PhoneSceneViewport) {
        position.scrollTo(point: viewport.clamped(CGPoint(x: pan.point.x + x, y: pan.point.y + y)))
    }
    private func browseNext(roster: PhoneSceneRoster, viewport: PhoneSceneViewport) {
        let targets = keyboardTargets(roster: roster)
        guard !targets.isEmpty else { selectedCrew = nil; return }
        let index = selectedCrew.flatMap { selected in targets.firstIndex { $0.id == selected } }
        let target = targets[((index ?? -1) + 1) % targets.count]
        selectedCrew = target.id
        position.scrollTo(point: viewport.clamped(CGPoint(x: target.point.x + viewport.offset.width - viewport.size.width / 2,
                                                         y: target.point.y + viewport.offset.height - viewport.size.height / 2)))
    }
    private func openSelected(roster: PhoneSceneRoster) {
        guard let target = keyboardTargets(roster: roster).first(where: { $0.id == selectedCrew }) else { return }
        preview = target.task; previewComputer = target.computer; computerPreview = nil
    }
    private func stopBrowsing() { browsing = false; selectedCrew = nil }
    private func syncClock() {
        // The captain's pick: the scene stands still where it is while a summary is open, so its brackets stay put.
        let running = visible && cardsVisible && record == nil && preview == nil && !reduceMotion && phase == .active
        if running { CharacterCues.shown.add(renderer.character); CharacterCues.crews.add(renderer.crew) }
        else {
            CharacterCues.shown.remove(renderer.character); CharacterCues.crews.remove(renderer.crew)
            renderer.character.discardReactions(); renderer.crew.discardEffects()
        }
    }
    private func computerCard(_ computer: PhoneSceneRoster.Computer) -> some View {
        VStack(alignment: .leading, spacing: PhoneTheme.space2) {
            HStack {
                Text(computer.name).font(PhoneFont.headline)
                Spacer()
                Button { computerPreview = nil } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
                    .accessibilityLabel(PhoneMessages.phoneSceneCloseComputerPreview())
            }
            if !computer.reachable { Text(PhoneMessages.phoneSceneActivityUnknown()).foregroundStyle(PhoneTheme.secondary) }
            ForEach(computer.tasks) { task in
                Button { preview = task; previewComputer = computer.id; computerPreview = nil } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(task.key).font(PhoneFont.mono).foregroundStyle(PhoneTheme.secondary)
                        Text(task.title).font(PhoneFont.body).foregroundStyle(PhoneTheme.text)
                        Text(PhoneSceneRoster.words(task, computer: computer)).font(PhoneFont.caption).foregroundStyle(PhoneTheme.secondary)
                    }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }.buttonStyle(.plain)
            }
        }.padding(PhoneTheme.space3).background(PhoneTheme.panel, in: RoundedRectangle(cornerRadius: PhoneTheme.cardRadius))
            .overlay(RoundedRectangle(cornerRadius: PhoneTheme.cardRadius).stroke(PhoneTheme.line))
            .accessibilityElement(children: .contain).accessibilityIdentifier("crew-computer-preview")
    }
}

public extension PhoneCrewScene where RecordContent == EmptyView {
    init(
        session: ReadOnlySession,
        pan: PanReading,
        cardsVisible: Bool = true,
        recordInPlace: Bool = false,
        onDismissKeyboard: @escaping @MainActor () -> Void = {},
        onTaskID: @escaping @MainActor (String?) -> Void = { _ in },
        onPointTask: @escaping @MainActor (String) -> Void = { _ in }
    ) {
        self.init(
            session: session,
            pan: pan,
            cardsVisible: cardsVisible,
            recordInPlace: recordInPlace,
            onDismissKeyboard: onDismissKeyboard,
            onTaskID: onTaskID,
            onPointTask: onPointTask,
            recordContent: { _, _ in EmptyView() }
        )
    }
}

/// The scene's controls in the scroller's content: the first mate's accessibility, each crewmate's touch square and the
/// other computers' names. None of it observes a display tick; the drawing is `PhoneSceneSurface`'s, on its own thread.
public struct PhoneSceneControls: View {
    public let roster: PhoneSceneRoster
    public let crew: PhoneSceneMotion
    public let state: PhoneCharacter.State
    public let observed: Bool
    public let offset: CGSize
    @Binding public var preview: PhoneTask?
    @Binding public var computerPreview: String?
    @Binding public var previewComputer: String?
    public var selection: String? = nil

    public init(
        roster: PhoneSceneRoster,
        crew: PhoneSceneMotion,
        state: PhoneCharacter.State,
        observed: Bool,
        offset: CGSize,
        preview: Binding<PhoneTask?>,
        computerPreview: Binding<String?>,
        previewComputer: Binding<String?>,
        selection: String? = nil
    ) {
        self.roster = roster; self.crew = crew; self.state = state; self.observed = observed
        self.offset = offset; _preview = preview; _computerPreview = computerPreview
        _previewComputer = previewComputer; self.selection = selection
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            PhoneSceneTouches(crew: crew, roster: roster, offset: offset, selection: selection) { task, computer in
                preview = task; previewComputer = computer; computerPreview = nil
            }
            Color.clear.frame(width: 280, height: 280)
                .accessibilityElement(children: .ignore).accessibilityLabel(PhoneMessages.phoneCharacterFirstMate())
                .accessibilityValue(observed ? state.rawValue : PhoneMessages.phoneSceneActivityUnknown()).accessibilityIdentifier("phone-character")
                .position(x: roster.homeX + offset.width, y: roster.height / 2 + offset.height)
                .allowsHitTesting(false)
            if roster.computers.count > 1 {
                // An unnamed group, the first mate's ring with no project of its own, shows no name to press.
                ForEach(roster.computers.filter { !$0.name.isEmpty }) { computer in
                    VStack(spacing: 2) {
                        Button(computer.name) { preview = nil; computerPreview = computer.id }
                            .font(PhoneFont.caption).foregroundStyle(PhoneTheme.secondary).frame(minWidth: 44, minHeight: 44)
                            .accessibilityIdentifier("crew-computer-" + computer.id)
                        if !computer.reachable { Text(PhoneMessages.phoneSceneActivityUnknown()).font(PhoneFont.caption).foregroundStyle(PhoneTheme.muted) }
                    }.position(x: computer.x + offset.width, y: roster.height / 2 + computer.radius + 24 + offset.height)
                }
            }
        }
    }
}

/// INF-1066: each crewmate answers touch across its 44-point square, except where another crewmate's center is nearer,
/// so overlapping squares never let a neighbor take a tap aimed at a crewmate's own center.
public struct PhoneTouchCell: Shape {
    public let center: CGPoint
    public let neighbors: [CGPoint]

    public init(center: CGPoint, neighbors: [CGPoint]) {
        self.center = center
        self.neighbors = neighbors
    }

    public func path(in rect: CGRect) -> Path {
        var polygon = [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                       CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)]
        let mid = CGPoint(x: rect.midX, y: rect.midY)
        for other in neighbors {
            let n = CGVector(dx: other.x - center.x, dy: other.y - center.y)
            let reach = n.dx * n.dx + n.dy * n.dy
            if reach == 0 || reach > 2 * rect.width * rect.width { continue }
            // Keep the half nearer this center: (p - mid) · n <= |n|² / 2.
            let side = { (p: CGPoint) in (p.x - mid.x) * n.dx + (p.y - mid.y) * n.dy - reach / 2 }
            var kept: [CGPoint] = []
            for (i, a) in polygon.enumerated() {
                let b = polygon[(i + 1) % polygon.count], sa = side(a), sb = side(b)
                if sa <= 0 { kept.append(a) }
                if (sa < 0) != (sb < 0) && sa != sb {
                    let t = sa / (sa - sb)
                    kept.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
                }
            }
            polygon = kept
        }
        var path = Path()
        if !polygon.isEmpty { path.addLines(polygon); path.closeSubpath() }
        return path
    }
}

/// INF-1066: SwiftUI shortcuts for unmodified arrows, Tab and Space lose to the system's focus and text handling.
/// While browsing, a scene-owned responder takes first-responder status and offers them as priority key commands;
/// it resigns as soon as browsing stops, so previews, records, editing, leaving and backgrounding get the keys back.
public struct PhoneBrowsingKeys {
    public enum Key: CaseIterable, Sendable { case left, right, up, down, next, open, stop }
    public let active: Bool
    /// A section list opens with Return too; scene browsing keeps its existing Space-only activation.
    public var returnOpens = false
    public var keys = Key.allCases
    public var yieldsToPresentations = false
    /// Return alone, for a list where Space and Return do different things, as a bring card's tick rows do; in place of
    /// `returnOpens`.
    public var onReturn: (() -> Void)?
    public let handle: (Key) -> Void

    public init(
        active: Bool,
        returnOpens: Bool = false,
        keys: [Key] = Key.allCases,
        yieldsToPresentations: Bool = false,
        onReturn: (() -> Void)? = nil,
        handle: @escaping (Key) -> Void
    ) {
        self.active = active
        self.returnOpens = returnOpens
        self.keys = keys
        self.yieldsToPresentations = yieldsToPresentations
        self.onReturn = onReturn
        self.handle = handle
    }
}

#if canImport(UIKit)
extension PhoneBrowsingKeys: UIViewRepresentable {
    public func makeUIView(context: Context) -> Responder { Responder() }
    public func updateUIView(_ view: Responder, context: Context) {
        view.handle = handle
        view.returnOpens = returnOpens
        view.onReturn = onReturn
        view.keys = keys
        view.yieldsToPresentations = yieldsToPresentations
        view.active = active
        view.sync()
    }
    public static func dismantleUIView(_ view: Responder, coordinator: ()) {
        view.active = false
        view.sync()
    }

    public final class Responder: UIView {
        var handle: (Key) -> Void = { _ in }
        var active = false
        var returnOpens = false
        var onReturn: (() -> Void)?
        var keys = Key.allCases
        var yieldsToPresentations = false
        private var takesKeys: Bool {
            guard active else { return false }
            guard yieldsToPresentations else { return true }
            guard let window, window.isKeyWindow, let root = window.rootViewController else { return false }
            return !Self.hasPresentation(root)
        }
        // A card or sidebar can present from a child controller, not just the window root.
        private static func hasPresentation(_ controller: UIViewController) -> Bool {
            controller.presentedViewController != nil || controller.children.contains { hasPresentation($0) }
        }
        // UIKit can restore the active responder after a sheet; sync still never claims it behind one.
        public override var canBecomeFirstResponder: Bool { active }
        public override func didMoveToWindow() { super.didMoveToWindow(); sync() }
        func sync() {
            if takesKeys, window != nil, !isFirstResponder { becomeFirstResponder() }
            else if !active, isFirstResponder { resignFirstResponder() }
        }
        public override var keyCommands: [UIKeyCommand]? {
            guard takesKeys else { return nil }
            var commands = keys.map { key in
                let input: String
                switch key {
                case .left: input = UIKeyCommand.inputLeftArrow
                case .right: input = UIKeyCommand.inputRightArrow
                case .up: input = UIKeyCommand.inputUpArrow
                case .down: input = UIKeyCommand.inputDownArrow
                case .next: input = "\t"
                case .open: input = " "
                case .stop: input = UIKeyCommand.inputEscape
                }
                let command = UIKeyCommand(input: input, modifierFlags: [], action: #selector(press(_:)))
                command.wantsPriorityOverSystemBehavior = true
                return command
            }
            if returnOpens || onReturn != nil {
                let command = UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(press(_:)))
                command.wantsPriorityOverSystemBehavior = true
                commands.append(command)
            }
            return commands
        }
        @objc private func press(_ command: UIKeyCommand) {
            // A previously registered command can arrive after a sheet takes the window.
            guard takesKeys else { return }
            if command.input == "\r", let onReturn { onReturn(); return }
            let key: Key?
            switch command.input {
            case UIKeyCommand.inputLeftArrow: key = .left
            case UIKeyCommand.inputRightArrow: key = .right
            case UIKeyCommand.inputUpArrow: key = .up
            case UIKeyCommand.inputDownArrow: key = .down
            case "\t": key = .next
            case " ", "\r": key = .open
            case UIKeyCommand.inputEscape: key = .stop
            default: key = nil
            }
            if let key { handle(key) }
        }
    }
}
#elseif canImport(AppKit)
extension PhoneBrowsingKeys: NSViewRepresentable {
    public func makeNSView(context: Context) -> Responder { Responder() }
    public func updateNSView(_ view: Responder, context: Context) {
        view.handle = handle
        view.returnOpens = returnOpens
        view.onReturn = onReturn
        view.keys = keys
        view.yieldsToPresentations = yieldsToPresentations
        view.active = active
        view.sync()
    }
    public static func dismantleNSView(_ view: Responder, coordinator: ()) {
        view.active = false
        view.sync()
    }

    public final class Responder: NSView {
        var handle: (Key) -> Void = { _ in }
        var active = false
        var returnOpens = false
        var onReturn: (() -> Void)?
        var keys = Key.allCases
        var yieldsToPresentations = false
        nonisolated(unsafe) private var monitor: Any?

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }

        private var takesKeys: Bool {
            guard active, let window, window.isKeyWindow else { return false }
            if yieldsToPresentations {
                if !window.sheets.isEmpty || window.attachedSheet != nil || NSApp.modalWindow != nil { return false }
            }
            return true
        }

        public override var acceptsFirstResponder: Bool { active }
        public override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); sync() }

        func sync() {
            if active, window != nil {
                if monitor == nil {
                    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                        let keyCode = event.keyCode
                        let chars = event.charactersIgnoringModifiers
                        let windowNumber = event.windowNumber
                        let hasModifiers = !event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
                        let consumed = MainActor.assumeIsolated { [weak self] () -> Bool in
                            guard let self, !hasModifiers, self.takesKeys, self.window?.windowNumber == windowNumber else { return false }
                            return self.dispatch(keyCode: keyCode, characters: chars)
                        }
                        return consumed ? nil : event
                    }
                }
                if takesKeys, window?.firstResponder !== self {
                    window?.makeFirstResponder(self)
                }
            } else {
                if let monitor {
                    NSEvent.removeMonitor(monitor)
                    self.monitor = nil
                }
                if !active, window?.firstResponder === self {
                    window?.makeFirstResponder(nil)
                }
            }
        }

        @discardableResult
        func dispatch(keyCode: UInt16, characters: String?) -> Bool {
            guard takesKeys else { return false }
            if characters == "\r" || keyCode == 36 || keyCode == 76 {
                if let onReturn { onReturn(); return true }
                if returnOpens, keys.contains(.open) { handle(.open); return true }
                return false
            }
            let leftArrow = String(UnicodeScalar(NSLeftArrowFunctionKey)!)
            let rightArrow = String(UnicodeScalar(NSRightArrowFunctionKey)!)
            let downArrow = String(UnicodeScalar(NSDownArrowFunctionKey)!)
            let upArrow = String(UnicodeScalar(NSUpArrowFunctionKey)!)
            let key: Key?
            if keyCode == 123 || characters == leftArrow { key = .left }
            else if keyCode == 124 || characters == rightArrow { key = .right }
            else if keyCode == 125 || characters == downArrow { key = .down }
            else if keyCode == 126 || characters == upArrow { key = .up }
            else if keyCode == 48 || characters == "\t" { key = .next }
            else if keyCode == 49 || characters == " " { key = .open }
            else if keyCode == 53 || characters == "\u{1B}" { key = .stop }
            else { key = nil }
            guard let key, keys.contains(key) else { return false }
            handle(key)
            return true
        }
    }
}
#endif

/// The scene's place: the scroller's latest offset, or the one the scene last asked for until the scroller reads it,
/// with the viewport that place is in. Kept outside SwiftUI's observation so a pan never re-runs the scene's body. No
/// viewport means no place yet.
public final class PanReading {
    public var point = CGPoint.zero
    public var viewport: PhoneSceneViewport?
    public init() {}
}
