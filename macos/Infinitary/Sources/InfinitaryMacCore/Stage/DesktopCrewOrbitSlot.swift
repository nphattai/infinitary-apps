import AppKit
import InfinitaryKit
import InfinitaryUI
import SwiftUI

/// Pure state & label mapping for the desktop 4D/3D Metal Crew Orbit stage.
public enum DesktopCrewOrbitState: Sendable {
    /// Resolves `PhoneCharacter.State` from listening and busy flags (listening takes priority while drafting/recording).
    public static func characterState(
        isListening: Bool,
        firstmateBusy: Bool
    ) -> PhoneCharacter.State {
        if isListening { return .listening }
        if firstmateBusy { return .working }
        return .idle
    }

    /// Resolves the `HomeScreen` accessibility stage label (`"Working"`, `"Listening"`, `"Null state"`).
    public static func stageLabel(
        cardsVisible: Bool,
        isListening: Bool
    ) -> String {
        if cardsVisible { return "Working" }      // i18n-exempt: matches HomeScreen stage label
        if isListening { return "Listening" }   // i18n-exempt: matches HomeScreen stage label
        return "Null state"                     // i18n-exempt: matches HomeScreen stage label
    }

    /// Translates `CrewOrbitSlotProviding`'s `cardsVisible` (`true` = cards covering stage) into `stageVisible`.
    public static func stageVisible(cardsVisible: Bool) -> Bool {
        !cardsVisible
    }
}

/// M4B `CrewOrbitSlotProviding` backed by `InfinitaryUI`'s Metal 4D/3D crew orbit primitives (`PhoneSceneRenderer`,
/// `PhoneSceneControls`, `PhoneSceneBackdrop`, `PhoneBrowsingKeys`, `PhoneFocusLight`, `PhoneCrewSummary`).
@MainActor
public struct DesktopCrewOrbitSlot: CrewOrbitSlotProviding {
    public let isListening: Bool
    public let pan: PanReading?
    public let browsing: Binding<Bool>?
    public let onOpenTask: (@MainActor (PhoneTask) -> Void)?
    public let onSelectCard: (@MainActor (String) -> Void)?
    public let onDismissKeyboard: @MainActor () -> Void

    public init() {
        self.isListening = false
        self.pan = nil
        self.browsing = nil
        self.onOpenTask = nil
        self.onSelectCard = nil
        self.onDismissKeyboard = {}
    }

    public init(
        isListening: Bool = false,
        pan: PanReading? = nil,
        browsing: Binding<Bool>? = nil,
        onOpenTask: (@MainActor (PhoneTask) -> Void)? = nil,
        onSelectCard: (@MainActor (String) -> Void)? = nil,
        onDismissKeyboard: @escaping @MainActor () -> Void = {}
    ) {
        self.isListening = isListening
        self.pan = pan
        self.browsing = browsing
        self.onOpenTask = onOpenTask
        self.onSelectCard = onSelectCard
        self.onDismissKeyboard = onDismissKeyboard
    }

    public func makeCrewOrbitView(
        session: ReadOnlySession,
        cardsVisible: Bool,
        onSelectTask: @escaping @MainActor (String) -> Void
    ) -> some View {
        makeCrewOrbitView(
            session: session,
            cardsVisible: cardsVisible,
            isListening: isListening,
            browsing: browsing,
            onSelectTask: onSelectTask,
            onOpenTask: onOpenTask,
            onSelectCard: onSelectCard,
            onDismissKeyboard: onDismissKeyboard
        )
    }

    /// Extended builder allowing `HomeShellView` to bind dynamic `isListening`, `pan`, `browsing`, and task/card callbacks.
    @ViewBuilder
    public func makeCrewOrbitView(
        session: ReadOnlySession,
        cardsVisible: Bool,
        isListening: Bool,
        pan: PanReading? = nil,
        browsing: Binding<Bool>? = nil,
        onSelectTask: @escaping @MainActor (String) -> Void,
        onOpenTask: (@MainActor (PhoneTask) -> Void)? = nil,
        onSelectCard: (@MainActor (String) -> Void)? = nil,
        onDismissKeyboard: @escaping @MainActor () -> Void = {}
    ) -> some View {
        MacCrewOrbitView(
            session: session,
            externalPan: pan ?? self.pan,
            cardsVisible: cardsVisible,
            isListening: isListening,
            externalBrowsing: browsing,
            onSelectTask: onSelectTask,
            onOpenTask: onOpenTask,
            onSelectCard: onSelectCard,
            onDismissKeyboard: onDismissKeyboard
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("crew-orbit-slot") // i18n-exempt: accessibility identifier
        .accessibilityLabel(DesktopCrewOrbitState.stageLabel(cardsVisible: cardsVisible, isListening: isListening))
    }
}

/// Composes `InfinitaryUI` Metal stage primitives directly so macOS supports `.listening`, `.working`, `.idle`,
/// `PhoneFocusLight`, `PanReading`, `PhoneBrowsingKeys` (`⇧⌘C` + `FocusRouter`), `PhoneCrewSummary`, and `TaskRecordSheetView`.
/// Ancestor views (`HomeShellView`) should apply `.phoneSceneBackdrop()` to render the unclipped Metal layer.
public struct MacCrewOrbitView: View {
    public let session: ReadOnlySession
    public let externalPan: PanReading?
    public let cardsVisible: Bool
    public let isListening: Bool
    public let externalBrowsing: Binding<Bool>?
    public let onSelectTask: @MainActor (String) -> Void
    public let onOpenTask: (@MainActor (PhoneTask) -> Void)?
    public let onSelectCard: (@MainActor (String) -> Void)?
    public let onDismissKeyboard: @MainActor () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @Environment(\.controlActiveState) private var controlActive

    @State private var ownedPan = PanReading()
    @State private var renderer = PhoneSceneRenderer()
    @State private var rosters = PhoneSceneRoster.Cache()
    @State private var visible = false
    @State private var preview: PhoneTask?
    @State private var computerPreview: String?
    @State private var previewComputer: String?
    @State private var record: PhoneTask?
    @State private var position = ScrollPosition()
    @State private var localBrowsing = false
    @State private var selectedCrew: String?

    public init(
        session: ReadOnlySession,
        externalPan: PanReading? = nil,
        cardsVisible: Bool = false,
        isListening: Bool = false,
        externalBrowsing: Binding<Bool>? = nil,
        onSelectTask: @escaping @MainActor (String) -> Void = { _ in },
        onOpenTask: (@MainActor (PhoneTask) -> Void)? = nil,
        onSelectCard: (@MainActor (String) -> Void)? = nil,
        onDismissKeyboard: @escaping @MainActor () -> Void = {}
    ) {
        self.session = session
        self.externalPan = externalPan
        self.cardsVisible = cardsVisible
        self.isListening = isListening
        self.externalBrowsing = externalBrowsing
        self.onSelectTask = onSelectTask
        self.onOpenTask = onOpenTask
        self.onSelectCard = onSelectCard
        self.onDismissKeyboard = onDismissKeyboard
    }

    private var pan: PanReading {
        externalPan ?? ownedPan
    }

    private var stageVisible: Bool {
        DesktopCrewOrbitState.stageVisible(cardsVisible: cardsVisible)
    }

    private var browsingActive: Bool {
        externalBrowsing?.wrappedValue ?? localBrowsing
    }

    private func setBrowsing(_ active: Bool) {
        localBrowsing = active
        if let externalBrowsing, externalBrowsing.wrappedValue != active {
            externalBrowsing.wrappedValue = active
        }
    }

    private var characterState: PhoneCharacter.State {
        DesktopCrewOrbitState.characterState(isListening: isListening, firstmateBusy: session.firstmateBusy)
    }

    private var isAppActive: Bool {
        phase == .active
    }

    public var body: some View {
        let roster = rosters.read(
            board: session.board,
            presence: session.computers,
            homeName: session.mac.name,
            inReach: session.contact == "in-reach",
            generation: session.sceneGeneration,
            revision: session.workRevision,
            grouping: session.crewGrouping,
            focus: session.projectFocus
        )
        let still = reduceMotion || !isAppActive || !stageVisible || !visible || record != nil

        GeometryReader { geometry in
            let viewport = PhoneSceneViewport(
                scene: CGSize(width: roster.width, height: roster.height),
                home: CGPoint(x: roster.homeX, y: roster.height / 2),
                size: geometry.size,
                generation: roster.generation
            )
            stageScrollView(roster: roster, viewport: viewport, size: geometry.size, still: still)
        }
        .onAppear { visible = true; syncClock() }
        .onDisappear { visible = false; stopBrowsing(); syncClock(); CharacterCues.left(renderer.character) }
        .onChange(of: phase) { _, _ in if phase != .active { stopBrowsing() }; syncClock() }
        .onChange(of: controlActive) { _, _ in if controlActive == .inactive { stopBrowsing() }; syncClock() }
        .onChange(of: reduceMotion) { _, _ in syncClock() }
        .onChange(of: stageVisible) { _, _ in if !stageVisible { stopBrowsing() }; syncClock() }
        .onChange(of: record?.id) { _, _ in if record != nil { stopBrowsing() }; syncClock() }
        .onChange(of: preview?.id) { _, _ in if preview != nil { stopBrowsing() }; syncClock() }
        .onChange(of: computerPreview) { _, _ in if computerPreview != nil { stopBrowsing() } }
        .onChange(of: externalBrowsing?.wrappedValue) { _, newValue in
            if let newValue, newValue != localBrowsing {
                localBrowsing = newValue
                if !newValue { selectedCrew = nil }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSText.didBeginEditingNotification)) { _ in
            stopBrowsing()
        }
        .sheet(item: sheet) { shown in
            sheetContent(shown: shown, roster: roster)
        }
    }

    @ViewBuilder
    private func stageScrollView(
        roster: PhoneSceneRoster,
        viewport: PhoneSceneViewport,
        size: CGSize,
        still: Bool
    ) -> some View {
        let axes: Axis.Set = size.height < roster.height ? [.horizontal, .vertical] : [.horizontal]
        ScrollView(axes) {
            PhoneSceneControls(
                roster: roster,
                crew: renderer.crew,
                state: characterState,
                observed: session.firstmateObserved,
                offset: viewport.offset,
                preview: $preview,
                computerPreview: $computerPreview,
                previewComputer: $previewComputer,
                selection: selectedCrew
            )
            .frame(width: viewport.content.width, height: viewport.content.height)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.topLeading)
        .scrollIndicators(.hidden)
        .onScrollGeometryChange(for: CGPoint.self) { $0.contentOffset } action: { old, point in
            guard point != old else { return }
            pan.point = point
            pan.viewport = viewport
            renderer.pan(to: point)
        }
        .anchorPreference(key: PhoneSceneBackdrop.Key.self, value: .bounds) { stage in
            makeBackdrop(stage: stage, roster: roster, viewport: viewport, still: still)
        }
        .overlay {
            RoundedRectangle(cornerRadius: PhoneTheme.controlRadius, style: .continuous)
                .stroke(browsingActive ? PhoneTheme.accent : .clear, lineWidth: 1.5)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .background { keyboardCommands(roster: roster, viewport: viewport) }
        .accessibilityLabel(PhoneMessages.phoneSceneLabel())
        .accessibilityValue(browsingActive ? PhoneMessages.phoneSceneBrowsing() : PhoneMessages.phoneSceneNotBrowsing())
        .accessibilityHint(PhoneMessages.phoneSceneHint())
        .accessibilityIdentifier("crew-scene") // i18n-exempt: accessibility identifier
        .onAppear {
            place(viewport.placing(pan.point, readIn: pan.viewport), in: viewport)
        }
        .onChange(of: viewport) { old, new in
            let next = new.placing(pan.point, readIn: pan.viewport)
            if next != pan.point { position.scrollTo(point: next) }
            pan.point = next
            pan.viewport = new
            if old.generation != new.generation {
                preview = nil
                computerPreview = nil
                previewComputer = nil
                stopBrowsing()
            }
        }
        .onChange(of: roster.sequence) { _, _ in
            if let selectedCrew, !Self.keyboardTargets(roster: roster, frame: renderer.crew.current).contains(where: { $0.id == selectedCrew }) {
                self.selectedCrew = nil
            }
            if let selected = preview {
                preview = roster.allTasks.first { $0.id == selected.id }
            }
            if let id = computerPreview, !roster.computers.contains(where: { $0.id == id }) {
                computerPreview = nil
            }
        }
        .overlay(alignment: .bottom) {
            if let id = computerPreview, let computer = roster.computers.first(where: { $0.id == id }) {
                ScrollView { computerCard(computer) }
                    .defaultScrollAnchor(.bottom, for: .alignment)
                    .frame(maxWidth: 364, maxHeight: max(44, size.height - 2 * PhoneTheme.space3))
                    .padding(PhoneTheme.space3)
            }
        }
    }

    private func makeBackdrop(
        stage: Anchor<CGRect>,
        roster: PhoneSceneRoster,
        viewport: PhoneSceneViewport,
        still: Bool
    ) -> PhoneSceneBackdrop {
        let restedTask = rested(roster)
        let litTarget = PhoneFocusLight.project(
            held: session.projectFocus,
            rested: restedTask.map { roster.byProject ? PhoneSceneRoster.computerID($0) : $0.projectId }
        )
        let bracketed: (String, String)? = preview.map { ($0.id, previewComputer ?? roster.groupID($0)) }
        return PhoneSceneBackdrop(
            stage: stage,
            renderer: renderer,
            roster: roster,
            state: characterState,
            fold: CharacterFold(folding: session.firstmateFolding, starts: session.firstmateFoldStarts),
            still: still,
            running: !still && preview == nil,
            offset: viewport.offset,
            selection: selectedCrew,
            bracketed: bracketed,
            lit: litTarget,
            litComputer: roster.byProject && restedTask != nil
        )
    }

    @ViewBuilder
    private func sheetContent(shown: Sheet, roster: PhoneSceneRoster) -> some View {
        switch shown {
        case .summary(let task):
            summarySheet(task: task, roster: roster)
        case .record(let task):
            recordSheet(task: task)
        }
    }

    private func summarySheet(task: PhoneTask, roster: PhoneSceneRoster) -> some View {
        PhoneCrewSummary(
            session: session,
            task: task,
            tasks: roster.allTasks,
            show: { next in
                preview = next
                previewComputer = roster.groupID(next)
            },
            open: { opened in
                preview = nil
                previewComputer = nil
                onSelectTask(opened.id)
                if let onOpenTask {
                    onOpenTask(opened)
                } else {
                    record = opened
                }
            },
            close: {
                preview = nil
                previewComputer = nil
            }
        )
        .frame(minWidth: 420, idealWidth: 480, minHeight: 340, idealHeight: 480)
        .background(PhoneTheme.panel)
        .tint(PhoneTheme.accent)
    }

    private func recordSheet(task: PhoneTask) -> some View {
        let selectAction: (@MainActor (String) -> Void)?
        if let onSelectCard {
            selectAction = { @MainActor cardID in
                record = nil
                onSelectCard(cardID)
            }
        } else {
            selectAction = nil
        }
        return TaskRecordSheetView(
            task: task,
            session: session,
            onClose: { record = nil },
            onSelectCard: selectAction
        )
    }

    private func place(_ point: CGPoint, in viewport: PhoneSceneViewport) {
        position.scrollTo(point: point)
        pan.point = point
        pan.viewport = viewport
    }

    private enum Sheet: Identifiable {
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
        Binding(
            get: { record.map(Sheet.record) ?? preview.map(Sheet.summary) },
            set: { if $0 == nil { record = nil; preview = nil; previewComputer = nil } }
        )
    }

    @ViewBuilder
    private func keyboardCommands(roster: PhoneSceneRoster, viewport: PhoneSceneViewport) -> some View {
        if visible && stageVisible && isAppActive && controlActive != .inactive && record == nil && preview == nil && computerPreview == nil {
            Button(PhoneMessages.phoneSceneBrowse()) {
                onDismissKeyboard()
                setBrowsing(true)
                selectedCrew = nil
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .hidden()

            PhoneBrowsingKeys(active: browsingActive, yieldsToPresentations: true) { key in
                switch key {
                case .left: panBy(x: -44, y: 0, viewport: viewport)
                case .right: panBy(x: 44, y: 0, viewport: viewport)
                case .up: panBy(x: 0, y: -44, viewport: viewport)
                case .down: panBy(x: 0, y: 44, viewport: viewport)
                case .next: browseNext(roster: roster, viewport: viewport)
                case .open: openSelected(roster: roster)
                case .stop: stopBrowsing()
                }
            }
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
    }

    public struct KeyboardTarget: Sendable, Identifiable {
        public let id: String
        public let task: PhoneTask
        public let computer: String
        public let point: CGPoint
    }

    public static func keyboardTargets(roster: PhoneSceneRoster, frame: PhoneSceneMotion.Frame) -> [KeyboardTarget] {
        let glyphs = frame.glyphs.filter { roster.order[$0.task.id] != nil }.map {
            KeyboardTarget(id: $0.task.id, task: $0.task, computer: $0.group, point: $0.point)
        }
        let marks = frame.marks.filter { mark in
            roster.computers.contains { $0.id == mark.computerID && $0.programs.contains { $0.id == mark.task.id } }
        }.map { KeyboardTarget(id: $0.id, task: $0.task, computer: $0.computerID, point: $0.point) }
        return (glyphs + marks).sorted {
            let left = roster.order[$0.task.id] ?? roster.tasks.count
            let right = roster.order[$1.task.id] ?? roster.tasks.count
            return left == right ? $0.id < $1.id : left < right
        }
    }

    private func rested(_ roster: PhoneSceneRoster) -> PhoneTask? {
        preview ?? selectedCrew.flatMap { roster.task(selected: $0) }
    }

    private func panBy(x: CGFloat, y: CGFloat, viewport: PhoneSceneViewport) {
        position.scrollTo(point: viewport.clamped(CGPoint(x: pan.point.x + x, y: pan.point.y + y)))
    }

    private func browseNext(roster: PhoneSceneRoster, viewport: PhoneSceneViewport) {
        let targets = Self.keyboardTargets(roster: roster, frame: renderer.crew.current)
        guard !targets.isEmpty else {
            selectedCrew = nil
            return
        }
        let index = selectedCrew.flatMap { selected in targets.firstIndex { $0.id == selected } }
        let target = targets[((index ?? -1) + 1) % targets.count]
        selectedCrew = target.id
        position.scrollTo(point: viewport.clamped(
            CGPoint(
                x: target.point.x + viewport.offset.width - viewport.size.width / 2,
                y: target.point.y + viewport.offset.height - viewport.size.height / 2
            )
        ))
    }

    private func openSelected(roster: PhoneSceneRoster) {
        guard let target = Self.keyboardTargets(roster: roster, frame: renderer.crew.current).first(where: { $0.id == selectedCrew }) else { return }
        preview = target.task
        previewComputer = target.computer
        computerPreview = nil
    }

    private func stopBrowsing() {
        setBrowsing(false)
        selectedCrew = nil
    }

    private func syncClock() {
        let running = visible && stageVisible && record == nil && preview == nil && !reduceMotion && isAppActive
        if running {
            CharacterCues.shown.add(renderer.character)
            CharacterCues.crews.add(renderer.crew)
        } else {
            CharacterCues.shown.remove(renderer.character)
            CharacterCues.crews.remove(renderer.crew)
            renderer.character.discardReactions()
            renderer.crew.discardEffects()
        }
    }

    private func computerCard(_ computer: PhoneSceneRoster.Computer) -> some View {
        VStack(alignment: .leading, spacing: PhoneTheme.space2) {
            HStack {
                Text(computer.name).font(PhoneFont.headline)
                Spacer()
                Button { computerPreview = nil } label: {
                    Image(systemName: "xmark").frame(width: 36, height: 36)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(PhoneMessages.phoneSceneCloseComputerPreview())
            }
            if !computer.reachable {
                Text(PhoneMessages.phoneSceneActivityUnknown()).foregroundStyle(PhoneTheme.secondary)
            }
            ForEach(computer.tasks) { task in
                Button {
                    preview = task
                    previewComputer = computer.id
                    computerPreview = nil
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(task.key).font(PhoneFont.mono).foregroundStyle(PhoneTheme.secondary)
                        Text(task.title).font(PhoneFont.body).foregroundStyle(PhoneTheme.text)
                        Text(PhoneSceneRoster.words(task, computer: computer)).font(PhoneFont.caption).foregroundStyle(PhoneTheme.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(PhoneTheme.space3)
        .background(PhoneTheme.panel, in: RoundedRectangle(cornerRadius: PhoneTheme.cardRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: PhoneTheme.cardRadius, style: .continuous).stroke(PhoneTheme.line))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("crew-computer-preview") // i18n-exempt: accessibility identifier
    }
}
